import Foundation
import GRDB
import CryptoKit

enum BankReviewChoice {
    case independent
    case hinted
    case wrong
}

@MainActor
final class AgentBankCenter: ObservableObject {
    static let shared = AgentBankCenter()

    @Published var jobs: [AgentJob] = []
    @Published var lastMessage: String = ""
    /// 入库后递增，题库页监听后即时刷新列表
    @Published var dataRevision: Int = 0

    private var tasks: [String: Task<Void, Never>] = [:]
    private var cancelledJobs: Set<String> = []

    private init() {}

    func enqueueBuildAll(database: AppDatabase) {
        if jobs.contains(where: { $0.kind == "bank" && $0.isRunning }) { return }
        let jobId = UUID().uuidString
        TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                              status: "pending", resultText: "", userNote: "")
        let job = AgentJob(
            id: jobId,
            kind: "bank",
            targetId: "all",
            title: "建题库+知识库",
            statusText: "准备中…",
            isRunning: true,
            isFailed: false
        )
        jobs.insert(job, at: 0)
        cancelledJobs.remove(jobId)
        lastMessage = "正在准备建题库+知识库…"

        let task = Task { [weak self, weak database] in
            guard let self, let database else { return }
            await self.runBuildAll(jobId: jobId, database: database)
        }
        tasks[jobId] = task
    }

    /// 资料整理完成后自动调用：只提取这一份资料进题库+知识库
    func enqueueBuildMaterial(database: AppDatabase, materialId: String) {
        if jobs.contains(where: { $0.kind == "bank-material" && $0.targetId == materialId && $0.isRunning }) {
            return
        }
        let jobId = UUID().uuidString
        jobs.insert(AgentJob(id: jobId, kind: "bank-material", targetId: materialId,
                             title: "进题库+知识库", statusText: "排队中…",
                             isRunning: true, isFailed: false), at: 0)
        TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                              status: "pending", resultText: "", userNote: "")
        cancelledJobs.remove(jobId)
        let task = Task { [weak self, weak database] in
            guard let self, let database else { return }
            await self.runBuildMaterial(jobId: jobId, database: database, materialId: materialId)
        }
        tasks[jobId] = task
    }

    func retryJob(database: AppDatabase, job: AgentJob) {
        jobs.removeAll { $0.id == job.id }
        if job.kind == "bank-material" {
            enqueueBuildMaterial(database: database, materialId: job.targetId)
        } else {
            enqueueBuildAll(database: database)
        }
    }

    /// 已有资料里还没进过题库/知识库的份数（空状态主动提示用）
    func unbuiltMaterialCount(database: AppDatabase) -> Int {
        (try? database.agentRead { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM materials m
                WHERE NOT EXISTS (SELECT 1 FROM question_bank q WHERE q.sourceMaterialId = m.id)
                  AND NOT EXISTS (SELECT 1 FROM knowledge_base k WHERE k.sourceMaterialId = m.id)
                """) ?? 0
        }) ?? 0
    }

    private func runBuildMaterial(jobId: String, database: AppDatabase, materialId: String) async {
        defer { tasks[jobId] = nil; cancelledJobs.remove(jobId) }
        let startedAt = Date()
        TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                              status: "running", resultText: "", userNote: "", attemptDelta: 1)
        DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                             stage: "建库开始", model: AIConfig.load().model)
        do {
            try checkCancelled(jobId)
            let config = AIConfig.load()
            guard config.isConfigured else {
                let msg = "还没配置 AI 密钥，资料已保存，配置后点重试就能进题库+知识库"
                updateJob(id: jobId, statusText: msg, isRunning: false, isFailed: true)
                lastMessage = msg
                TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                      status: "failed", resultText: msg, userNote: "")
                DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                     stage: "建库失败", startedAt: startedAt,
                                     errorType: "notConfigured", message: msg)
                return
            }
            let fetched: Material? = try database.agentRead { db in try Material.fetchOne(db, key: materialId) }
            guard let material = fetched else { throw AgentError.missingMaterial }
            updateJob(id: jobId, statusText: "提取《\(material.title)》的习题与知识…", isRunning: true, isFailed: false)
            let result = try await buildFromMaterial(jobId: jobId, database: database, material: material, config: config)
            dataRevision += 1
            database.bumpDataVersion()
            // 详解只补一小批，不卡提取；剩下的下次建库或手动建库时补
            updateJob(id: jobId, statusText: "补详解（最多 10 道）…", isRunning: true, isFailed: false)
            let explained = (try? await explainEmptyQuestions(jobId: jobId, database: database, config: config, maxTotal: 10)) ?? 0
            dataRevision += 1
            database.bumpDataVersion()
            updateJob(id: jobId, statusText: "完成：题库 +\(result.questions) 道，知识库 +\(result.knowledge) 条", isRunning: false, isFailed: false)
            lastMessage = "《\(material.title)》已进库：题库新增 \(result.questions) 道，知识库新增 \(result.knowledge) 条，详解补了 \(explained) 道。"
            TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                  status: "done", resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                 stage: "建库完成", startedAt: startedAt,
                                 model: config.model, message: lastMessage)
        } catch is CancellationError {
            updateJob(id: jobId, statusText: "已取消", isRunning: false, isFailed: false)
            TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                  status: "skipped", resultText: "已取消", userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                 stage: "建库取消", startedAt: startedAt)
        } catch {
            let msg = chineseErrorMessage(error)
            updateJob(id: jobId, statusText: "失败：\(msg)，可点重试", isRunning: false, isFailed: true)
            lastMessage = "进题库+知识库失败：\(msg)"
            TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                  status: "failed", resultText: msg, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                 stage: "建库失败", startedAt: startedAt, error: error)
        }
    }

    func cancelJob(_ id: String, database: AppDatabase? = nil) {
        cancelledJobs.insert(id)
        tasks[id]?.cancel()
        if let database, let job = jobs.first(where: { $0.id == id }) {
            TaskQueueStore.upsert(database: database, kind: job.kind, targetId: job.targetId,
                                  status: "skipped", resultText: "已取消", userNote: "")
        }
        updateJob(id: id, statusText: "正在取消…", isRunning: true, isFailed: false)
        lastMessage = "正在取消…"
    }

    func bankStats(database: AppDatabase) -> (questions: Int, knowledge: Int, due: Int) {
        let questions = (try? database.agentRead { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM question_bank") ?? 0
        }) ?? 0

        let knowledge = (try? database.agentRead { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_base") ?? 0
        }) ?? 0

        let due = (try? database.agentRead { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM question_bank WHERE nextReviewDate IS NULL OR nextReviewDate <= ?",
                arguments: [Date()]
            ) ?? 0
        }) ?? 0

        return (questions, knowledge, due)
    }

    private func runBuildAll(jobId: String, database: AppDatabase) async {
        defer {
            tasks[jobId] = nil
            cancelledJobs.remove(jobId)
        }
        let startedAt = Date()
        TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                              status: "running", resultText: "", userNote: "", attemptDelta: 1)
        DiagnosticLog.record(database: database, taskId: "bank-all",
                             stage: "全量建库开始", model: AIConfig.load().model)

        var addedQuestions = 0
        var addedKnowledge = 0
        var explained = 0
        var failedMaterials = 0

        do {
            try checkCancelled(jobId)
            updateJob(id: jobId, statusText: "读取资料与错题…", isRunning: true, isFailed: false)

            let config = AIConfig.load()
            let materials = Array(database.fetchMaterials(subject: nil, searchText: "").prefix(20))
            let allMistakes = try database.agentRead { db in
                try Mistake.fetchAll(db)
            }
            let validMistakes = allMistakes.filter {
                !$0.questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let emptyExplainCount = try database.agentRead { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM question_bank WHERE explanationText IS NULL OR explanationText = ''"
                ) ?? 0
            }

            lastMessage = "预估：教辅资料 \(materials.count) 份，可入题库错题 \(validMistakes.count) 道，待 AI 详解 \(emptyExplainCount) 道。"

            try checkCancelled(jobId)
            updateJob(id: jobId, statusText: "a) 错题入题库（本地）…", isRunning: true, isFailed: false)
            addedQuestions += try await buildFromMistakes(
                jobId: jobId,
                database: database,
                mistakes: validMistakes
            )

            let needsAI = !materials.isEmpty || emptyExplainCount > 0
            if needsAI && !config.isConfigured {
                updateJob(id: jobId, statusText: "失败：未配置 AI Key", isRunning: false, isFailed: true)
                lastMessage = "建库未完成：未配置 AI Key。已完成错题入库 \(addedQuestions) 道。请先在设置中配置 AI Key。"
                TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                      status: "failed", resultText: lastMessage, userNote: "")
                DiagnosticLog.record(database: database, taskId: "bank-all",
                                     stage: "全量建库失败", startedAt: startedAt,
                                     errorType: "notConfigured", message: lastMessage)
                return
            }

            if !materials.isEmpty {
                for (index, material) in materials.enumerated() {
                    try checkCancelled(jobId)
                    updateJob(
                        id: jobId,
                        statusText: "b) 教辅例题+知识库 \(index + 1)/\(materials.count)：\(material.title)",
                        isRunning: true,
                        isFailed: false
                    )

                    do {
                        let result = try await buildFromMaterial(
                            jobId: jobId,
                            database: database,
                            material: material,
                            config: config
                        )
                        addedQuestions += result.questions
                        addedKnowledge += result.knowledge
                        dataRevision += 1
                        database.bumpDataVersion()
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedMaterials += 1
                        lastMessage = "资料《\(material.title)》处理失败，已跳过：\(chineseErrorMessage(error))"
                        DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                             stage: "建库单份失败", error: error,
                                             message: lastMessage)
                    }
                }
            }

            if needsAI {
                try checkCancelled(jobId)
                updateJob(id: jobId, statusText: "c) 主 AI 详解题库…", isRunning: true, isFailed: false)
                explained = try await explainEmptyQuestions(
                    jobId: jobId,
                    database: database,
                    config: config,
                    maxTotal: 30
                )
            }

            try checkCancelled(jobId)
            updateJob(id: jobId, statusText: "完成", isRunning: false, isFailed: false)
            dataRevision += 1
            database.bumpDataVersion()
            lastMessage = "完成：新增题库 \(addedQuestions) 道，知识库 \(addedKnowledge) 条，AI 详解 \(explained) 道，失败资料 \(failedMaterials) 份。"
            TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                  status: failedMaterials > 0 ? "failed" : "done",
                                  resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-all",
                                 stage: "全量建库完成", startedAt: startedAt,
                                 model: config.model, message: lastMessage)
        } catch is CancellationError {
            updateJob(id: jobId, statusText: "已取消", isRunning: false, isFailed: false)
            lastMessage = "已取消建题库+知识库。"
            TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                  status: "skipped", resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-all",
                                 stage: "全量建库取消", startedAt: startedAt)
        } catch {
            updateJob(id: jobId, statusText: "失败：\(chineseErrorMessage(error))", isRunning: false, isFailed: true)
            lastMessage = "建题库+知识库失败：\(chineseErrorMessage(error))"
            TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                  status: "failed", resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-all",
                                 stage: "全量建库失败", startedAt: startedAt, error: error)
        }
    }

    private func buildFromMistakes(
        jobId: String,
        database: AppDatabase,
        mistakes: [Mistake]
    ) async throws -> Int {
        var added = 0

        for (index, mistake) in mistakes.enumerated() {
            try checkCancelled(jobId)
            if index % 10 == 0 {
                updateJob(
                    id: jobId,
                    statusText: "a) 错题入题库 \(index + 1)/\(mistakes.count)…",
                    isRunning: true,
                    isFailed: false
                )
            }

            let text = mistake.questionText
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let hash = questionHash(text)
            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM question_bank WHERE contentHash = ?",
                    arguments: [hash]
                ) ?? 0) > 0
            }
            if exists { continue }

            let difficulty = min(5, max(1, mistake.wrongCount))
            let question = BankQuestion(
                id: UUID().uuidString,
                subjectRaw: mistake.subjectRaw,
                unit: mistake.chapter,
                chapter: mistake.chapter,
                knowledgePointsJSON: mistake.knowledgePointsJSON,
                difficulty: difficulty,
                questionText: text,
                correctAnswer: mistake.correctAnswer,
                explanationText: mistake.explanationText,
                methodsText: mistake.solutionMethodsText,
                errorReasonRaw: mistake.errorReasonRaw,
                sourceKind: "mistake",
                sourceMaterialId: mistake.sourceMaterialId ?? "",
                sourceMaterialTitle: "",
                sourcePageId: mistake.sourcePageId ?? "",
                sourcePageIndex: 0,
                sourceMistakeId: mistake.id,
                contentHash: hash,
                masteryRaw: mistake.masteryRaw,
                intervalDays: mistake.intervalDays,
                nextReviewDate: mistake.nextReviewDate,
                reviewCount: mistake.reviewCount,
                createdAt: Date(),
                updatedAt: Date()
            )

            try database.agentWrite { db in
                try question.insert(db)
            }
            added += 1
        }

        return added
    }

    private func buildFromMaterial(
        jobId: String,
        database: AppDatabase,
        material: Material,
        config: AIConfig
    ) async throws -> (questions: Int, knowledge: Int) {
        let pages = database.fetchPages(materialId: material.id)
        guard !pages.isEmpty else { return (0, 0) }

        // 分块提取：每块约 6000 字，8 页小资料一次跑完，长资料也不截断丢页
        var chunks: [[MaterialPage]] = []
        var current: [MaterialPage] = []
        var currentCount = 0
        for page in pages {
            let body = pageBody(page)
            if body.isEmpty { continue }
            if !current.isEmpty && currentCount + body.count > 6000 {
                chunks.append(current); current = []; currentCount = 0
            }
            current.append(page); currentCount += body.count
        }
        if !current.isEmpty { chunks.append(current) }
        guard !chunks.isEmpty else { return (0, 0) }

        var totalQuestions = 0
        var totalKnowledge = 0
        for (index, chunk) in chunks.enumerated() {
            try checkCancelled(jobId)
            if chunks.count > 1 {
                updateJob(id: jobId, statusText: "提取《\(material.title)》第 \(index + 1)/\(chunks.count) 块…", isRunning: true, isFailed: false)
            }
            let result = try await extractChunk(jobId: jobId, database: database, material: material, pages: chunk, config: config)
            totalQuestions += result.questions
            totalKnowledge += result.knowledge
            dataRevision += 1
            database.bumpDataVersion()
        }
        return (totalQuestions, totalKnowledge)
    }

    private func pageBody(_ page: MaterialPage) -> String {
        [page.correctedText, page.ocrText, page.latexText]
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
    }

    private func extractChunk(
        jobId: String,
        database: AppDatabase,
        material: Material,
        pages: [MaterialPage],
        config: AIConfig
    ) async throws -> (questions: Int, knowledge: Int) {
        // 页码标注与 pageIndex 对齐：第 N 页对应 pageIndex=N-1，避免模型差一位丢页
        let pageText = pages.map { page in
            "【第\(page.pageIndex + 1)页 pageIndex=\(page.pageIndex)】\n\(pageBody(page))"
        }.joined(separator: "\n\n")

        let prompt = """
        你是教辅资料结构化提取助手。请从资料文本中提取全部例题、习题与知识条目。
        只输出合法 JSON，不要 Markdown，不要解释。格式：
        {"questions":[{"questionText":"","unit":"","chapter":"","knowledgePoints":[],"difficulty":3,"pageIndex":0}],"knowledge":[{"unit":"","section":"","title":"","content":"","knowledgePoints":[],"pageIndex":0}]}
        规则：
        1. 例题和习题尽量完整提取（包括课后练习、思考题），pageIndex 必须照抄文本标注里的 pageIndex 数值，不得编造。
        2. 知识条目严格按单元/小结组织，重点内容整理成条目，不要漏掉正文知识点。
        3. 科目：\(material.subjectRaw)；年级：\(material.grade)；标题：\(material.title)。
        资料文本：
        \(pageText)
        """

        let messages = [
            AIChatMessage(role: .system, text: "只输出合法 JSON。"),
            AIChatMessage(role: .user, text: prompt)
        ]

        let stream = AIService.streamChat(
            config: config,
            messages: messages,
            purpose: "agent-tag-bank-extract",
            contextId: material.id,
            useCache: true,
            database: database,
            maxTokens: 4096,
            requestTimeout: 120,
            forceStrongModel: false
        )

        let raw = try await collect(stream)
        var payload = AgentJSON.decode(ExtractedBankPayload.self, from: raw)
        if payload == nil {
            let retryStream = AIService.streamChat(config: config,
                messages: messages + [AIChatMessage(role: .user, text: "上次输出不是合法 JSON。只输出一个合法 JSON 对象，不要代码块，不要解释。")],
                purpose: "agent-tag-bank-extract", contextId: material.id, useCache: false,
                database: database, maxTokens: 4096, requestTimeout: 120, forceStrongModel: false)
            payload = AgentJSON.decode(ExtractedBankPayload.self, from: try await collect(retryStream))
        }
        guard let payload else {
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "题库提取解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: raw)
            throw AgentError.parseFailed
        }
        // 业务校验：题与知识全空视为提取失败可重试，不静默当成功
        if (payload.questions ?? []).isEmpty && (payload.knowledge ?? []).isEmpty {
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "题库提取校验失败", model: config.model,
                                 errorType: "emptyPayload", snippet: raw)
            throw AgentError.parseFailed
        }

        let validPageIndexes = Set(pages.map { $0.pageIndex })
        var pageByIndex: [Int: MaterialPage] = [:]
        for page in pages {
            pageByIndex[page.pageIndex] = page
        }
        // 模型偶尔按 1 开始数页码：越界时尝试减一对齐，仍越界才丢弃
        func normalize(_ raw: Int?) -> Int? {
            guard let raw else { return nil }
            if validPageIndexes.contains(raw) { return raw }
            if validPageIndexes.contains(raw - 1) { return raw - 1 }
            return nil
        }

        var addedQuestions = 0
        var addedKnowledge = 0

        for item in payload.questions ?? [] {
            try checkCancelled(jobId)

            let text = (item.questionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let pageIndex = normalize(item.pageIndex) else {
                continue
            }

            let hash = questionHash(text)
            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM question_bank WHERE contentHash = ?",
                    arguments: [hash]
                ) ?? 0) > 0
            }
            if exists { continue }

            let page = pageByIndex[pageIndex]
            let question = BankQuestion(
                id: UUID().uuidString,
                subjectRaw: material.subjectRaw,
                unit: item.unit ?? "",
                chapter: item.chapter ?? "",
                knowledgePointsJSON: encodeStringArray(item.knowledgePoints ?? []),
                difficulty: min(5, max(1, item.difficulty ?? 3)),
                questionText: text,
                correctAnswer: "",
                explanationText: "",
                methodsText: "",
                errorReasonRaw: "",
                sourceKind: "material",
                sourceMaterialId: material.id,
                sourceMaterialTitle: material.title,
                sourcePageId: page?.id ?? "",
                sourcePageIndex: pageIndex,
                sourceMistakeId: "",
                contentHash: hash,
                masteryRaw: "new",
                intervalDays: 0,
                nextReviewDate: Date(),
                reviewCount: 0,
                createdAt: Date(),
                updatedAt: Date()
            )

            try database.agentWrite { db in
                try question.insert(db)
            }
            addedQuestions += 1
        }

        for item in payload.knowledge ?? [] {
            try checkCancelled(jobId)

            guard let pageIndex = normalize(item.pageIndex) else {
                continue
            }

            let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM knowledge_base WHERE sourceMaterialId = ? AND title = ? AND sourcePageIndex = ?",
                    arguments: [material.id, title, pageIndex]
                ) ?? 0) > 0
            }
            if exists { continue }

            let page = pageByIndex[pageIndex]
            let entry = KnowledgeBaseEntry(
                id: UUID().uuidString,
                subjectRaw: material.subjectRaw,
                unit: item.unit ?? "",
                section: item.section ?? "",
                title: title,
                content: item.content ?? "",
                knowledgePointsJSON: encodeStringArray(item.knowledgePoints ?? []),
                sourceMaterialId: material.id,
                sourceMaterialTitle: material.title,
                sourcePageId: page?.id ?? "",
                sourcePageIndex: pageIndex,
                createdAt: Date(),
                updatedAt: Date()
            )

            try database.agentWrite { db in
                try entry.insert(db)
            }
            addedKnowledge += 1
        }

        return (addedQuestions, addedKnowledge)
    }

    private func explainEmptyQuestions(
        jobId: String,
        database: AppDatabase,
        config: AIConfig,
        maxTotal: Int = 10
    ) async throws -> Int {
        var total = 0

        for round in 1...10 {
            if total >= maxTotal { break }
            try checkCancelled(jobId)

            let questions = try database.agentRead { db in
                try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank WHERE explanationText IS NULL OR explanationText = '' ORDER BY createdAt ASC LIMIT \(max(1, min(10, maxTotal - total)))"
                )
            }
            if questions.isEmpty { break }

            updateJob(
                id: jobId,
                statusText: "c) 主 AI 详解 第\(round)轮 \(questions.count) 道…",
                isRunning: true,
                isFailed: false
            )

            for (index, question) in questions.enumerated() {
                try checkCancelled(jobId)

                updateJob(
                    id: jobId,
                    statusText: "c) 主 AI 详解 第\(round)轮 \(index + 1)/\(questions.count)…",
                    isRunning: true,
                    isFailed: false
                )

                let prompt = """
                请为下面题目给出答案、详细解析和多解法。只输出合法 JSON：
                {"correctAnswer":"","explanation":"","methods":"多解法文本"}
                题目：\(question.questionText)
                知识点：\(question.knowledgePoints.joined(separator: "、"))
                错因/提示：\(question.errorReasonRaw)
                """

                let messages = [
                    AIChatMessage(role: .system, text: "只输出合法 JSON。"),
                    AIChatMessage(role: .user, text: prompt)
                ]

                let stream = AIService.streamChat(
                    config: config,
                    messages: messages,
                    purpose: "agent-bank-explain",
                    contextId: question.id,
                    useCache: false,
                    database: database,
                    maxTokens: 2048,
                    requestTimeout: 120,
                    forceStrongModel: true
                )

                let raw = try await collect(stream)
                guard let payload = AgentJSON.decode(ExplainPayload.self, from: raw),
                      AgentJSON.isNonEmpty(payload.explanation) || AgentJSON.isNonEmpty(payload.correctAnswer) else {
                    DiagnosticLog.record(database: database, taskId: "bank-explain-\(question.id)",
                                         stage: "题库详解解析失败", model: config.model,
                                         errorType: "parseFailed", snippet: raw)
                    continue
                }

                var updated = question
                if let answer = payload.correctAnswer, !answer.isEmpty {
                    updated.correctAnswer = answer
                }
                updated.explanationText = "【AI生成】\(payload.explanation ?? "")"
                updated.methodsText = payload.methods ?? updated.methodsText
                updated.updatedAt = Date()

                try database.agentWrite { db in
                    try updated.update(db)
                }
                total += 1
            }
        }

        return total
    }

    private func collect(_ stream: AsyncThrowingStream<AIStreamEvent, Error>) async throws -> String {
        var text = ""
        for try await event in stream {
            switch event {
            case .delta(let delta):
                text += delta
            case .finished:
                break
            }
        }
        return text
    }

    private func checkCancelled(_ jobId: String) throws {
        if Task.isCancelled || cancelledJobs.contains(jobId) {
            throw CancellationError()
        }
    }

    private func updateJob(
        id: String,
        statusText: String? = nil,
        isRunning: Bool? = nil,
        isFailed: Bool? = nil
    ) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let old = jobs[index]
        jobs[index] = AgentJob(
            id: old.id,
            kind: old.kind,
            targetId: old.targetId,
            title: old.title,
            statusText: statusText ?? old.statusText,
            isRunning: isRunning ?? old.isRunning,
            isFailed: isFailed ?? old.isFailed
        )
    }

    private func questionHash(_ text: String) -> String {
        let compact = String(text.filter { !$0.isWhitespace }.prefix(200)).lowercased()
        let digest = SHA256.hash(data: Data(compact.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func encodeStringArray(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }

}

private struct ExtractedBankPayload: Decodable {
    let questions: [ExtractedQuestion]?
    let knowledge: [ExtractedKnowledge]?
    private enum CodingKeys: String, CodingKey { case questions, knowledge }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questions = try? c.decode([ExtractedQuestion].self, forKey: .questions)
        knowledge = try? c.decode([ExtractedKnowledge].self, forKey: .knowledge)
    }
}

private struct ExtractedQuestion: Decodable {
    let questionText: String?
    let unit: String?
    let chapter: String?
    let knowledgePoints: [String]?
    let difficulty: Int?
    let pageIndex: Int?
    private enum CodingKeys: String, CodingKey { case questionText, unit, chapter, knowledgePoints, difficulty, pageIndex }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionText = try? c.decode(String.self, forKey: .questionText)
        unit = try? c.decode(String.self, forKey: .unit)
        chapter = try? c.decode(String.self, forKey: .chapter)
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values
        difficulty = (try? c.decode(FlexInt.self, forKey: .difficulty))?.value
        pageIndex = (try? c.decode(FlexInt.self, forKey: .pageIndex))?.value
    }
}

private struct ExtractedKnowledge: Decodable {
    let unit: String?
    let section: String?
    let title: String?
    let content: String?
    let knowledgePoints: [String]?
    let pageIndex: Int?
    private enum CodingKeys: String, CodingKey { case unit, section, title, content, knowledgePoints, pageIndex }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unit = try? c.decode(String.self, forKey: .unit)
        section = try? c.decode(String.self, forKey: .section)
        title = try? c.decode(String.self, forKey: .title)
        content = try? c.decode(String.self, forKey: .content)
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values
        pageIndex = (try? c.decode(FlexInt.self, forKey: .pageIndex))?.value
    }
}

private struct ExplainPayload: Decodable {
    let correctAnswer: String?
    let explanation: String?
    let methods: String?
}

extension AppDatabase {
    func fetchBankQuestions(subject: Subject?, searchText: String) -> [BankQuestion] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? agentRead { db -> [BankQuestion] in
            var sql = "SELECT * FROM question_bank"
            var clauses: [String] = []
            var arguments: [DatabaseValueConvertible] = []

            if let subject {
                clauses.append("subjectRaw = ?")
                arguments.append(subject.rawValue)
            }

            if !query.isEmpty {
                clauses.append("(questionText LIKE ? OR correctAnswer LIKE ? OR explanationText LIKE ? OR methodsText LIKE ? OR knowledgePointsJSON LIKE ?)")
                let like = "%\(query)%"
                arguments.append(contentsOf: [like, like, like, like, like])
            }

            if !clauses.isEmpty {
                sql += " WHERE " + clauses.joined(separator: " AND ")
            }

            sql += " ORDER BY updatedAt DESC"
            return try BankQuestion.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }) ?? []
    }

    func fetchKnowledgeBase(subject: Subject?, searchText: String) -> [KnowledgeBaseEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? agentRead { db -> [KnowledgeBaseEntry] in
            var sql = "SELECT * FROM knowledge_base"
            var clauses: [String] = []
            var arguments: [DatabaseValueConvertible] = []

            if let subject {
                clauses.append("subjectRaw = ?")
                arguments.append(subject.rawValue)
            }

            if !query.isEmpty {
                clauses.append("(title LIKE ? OR content LIKE ? OR unit LIKE ? OR section LIKE ? OR knowledgePointsJSON LIKE ?)")
                let like = "%\(query)%"
                arguments.append(contentsOf: [like, like, like, like, like])
            }

            if !clauses.isEmpty {
                sql += " WHERE " + clauses.joined(separator: " AND ")
            }

            sql += " ORDER BY unit ASC, section ASC, title ASC"
            return try KnowledgeBaseEntry.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }) ?? []
    }

    func relatedBankQuestions(knowledgePoints: [String], limit: Int) -> [BankQuestion] {
        let targets = Set(
            knowledgePoints
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard !targets.isEmpty, limit > 0 else { return [] }

        return (try? agentRead { db -> [BankQuestion] in
            let all = try BankQuestion.fetchAll(
                db,
                sql: "SELECT * FROM question_bank WHERE knowledgePointsJSON IS NOT NULL AND knowledgePointsJSON != '' ORDER BY updatedAt DESC"
            )

            var result: [BankQuestion] = []
            for question in all {
                let set = Set(question.knowledgePoints)
                if !set.isDisjoint(with: targets) {
                    result.append(question)
                    if result.count >= limit { break }
                }
            }
            return result
        }) ?? []
    }

    func applyBankReview(questionId: String, result: ReviewResult) {
        let description = String(describing: result).lowercased()
        let choice: BankReviewChoice

        if description.contains("wrong") || description.contains("incorrect") || description.contains("again") {
            choice = .wrong
        } else if description.contains("hint") || description.contains("hard") {
            choice = .hinted
        } else {
            choice = .independent
        }

        applyBankReview(questionId: questionId, result: choice)
    }

    func applyBankReview(questionId: String, result: BankReviewChoice) {
        _ = try? agentWrite { db -> Void in
            guard var question = try BankQuestion.fetchOne(
                db,
                sql: "SELECT * FROM question_bank WHERE id = ?",
                arguments: [questionId]
            ) else {
                return
            }

            let interval: Int

            switch result {
            case .independent:
                interval = min(60, max(1, Int(Double(max(1, question.intervalDays)) * 2.5)))
                question.masteryRaw = "mastered"
            case .hinted:
                interval = min(60, max(1, Int(Double(max(1, question.intervalDays)) * 1.3)))
                question.masteryRaw = "reviewing"
            case .wrong:
                interval = 1
                question.masteryRaw = "notMastered"
            }

            question.intervalDays = interval
            question.reviewCount += 1
            question.nextReviewDate = Calendar.current.date(byAdding: .day, value: interval, to: Date()) ?? Date()
            question.updatedAt = Date()

            try question.update(db)
        }
    }
}
