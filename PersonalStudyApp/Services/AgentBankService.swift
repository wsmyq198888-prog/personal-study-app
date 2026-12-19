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

    private var tasks: [String: Task<Void, Never>] = [:]
    private var cancelledJobs: Set<String> = []

    private init() {}

    func enqueueBuildAll(database: AppDatabase) {
        let jobId = UUID().uuidString
        let job = AgentJob(
            id: jobId,
            kind: "bank",
            targetId: jobId,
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

    func cancelJob(_ id: String) {
        cancelledJobs.insert(id)
        tasks[id]?.cancel()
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
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failedMaterials += 1
                        lastMessage = "资料《\(material.title)》处理失败，已跳过：\(chineseErrorMessage(error))"
                    }
                }
            }

            if needsAI {
                try checkCancelled(jobId)
                updateJob(id: jobId, statusText: "c) 主 AI 详解题库…", isRunning: true, isFailed: false)
                explained = try await explainEmptyQuestions(
                    jobId: jobId,
                    database: database,
                    config: config
                )
            }

            try checkCancelled(jobId)
            updateJob(id: jobId, statusText: "完成", isRunning: false, isFailed: false)
            lastMessage = "完成：新增题库 \(addedQuestions) 道，知识库 \(addedKnowledge) 条，AI 详解 \(explained) 道，失败资料 \(failedMaterials) 份。"
        } catch is CancellationError {
            updateJob(id: jobId, statusText: "已取消", isRunning: false, isFailed: false)
            lastMessage = "已取消建题库+知识库。"
        } catch {
            updateJob(id: jobId, statusText: "失败：\(chineseErrorMessage(error))", isRunning: false, isFailed: true)
            lastMessage = "建题库+知识库失败：\(chineseErrorMessage(error))"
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

        var pageText = pages.map { page -> String in
            let body = [page.correctedText, page.ocrText, page.latexText]
                .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
            return "【第\(page.pageIndex)页】\n\(body)"
        }.joined(separator: "\n\n")

        if pageText.count > 8000 {
            pageText = String(pageText.prefix(8000))
        }

        let prompt = """
        你是教辅资料结构化提取助手。请从资料文本中提取例题与知识条目。
        只输出合法 JSON，不要 Markdown，不要解释。格式：
        {"questions":[{"questionText":"","unit":"","chapter":"","knowledgePoints":[],"difficulty":3,"pageIndex":0}],"knowledge":[{"unit":"","section":"","title":"","content":"","knowledgePoints":[],"pageIndex":0}]}
        规则：
        1. 例题尽量完整提取，pageIndex 必须来自文本中的【第N页】的 N，不得编造。
        2. 知识条目严格按单元/小结组织。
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
        guard let payload else { throw AgentError.parseFailed }

        let validPageIndexes = Set(pages.map { $0.pageIndex })
        var pageByIndex: [Int: MaterialPage] = [:]
        for page in pages {
            pageByIndex[page.pageIndex] = page
        }

        var addedQuestions = 0
        var addedKnowledge = 0

        for item in payload.questions ?? [] {
            try checkCancelled(jobId)

            let text = (item.questionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  let pageIndex = item.pageIndex,
                  validPageIndexes.contains(pageIndex) else {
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

            guard let pageIndex = item.pageIndex,
                  validPageIndexes.contains(pageIndex) else {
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
        config: AIConfig
    ) async throws -> Int {
        var total = 0

        for round in 1...10 {
            try checkCancelled(jobId)

            let questions = try database.agentRead { db in
                try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank WHERE explanationText IS NULL OR explanationText = '' ORDER BY createdAt ASC LIMIT 10"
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
                guard let payload = AgentJSON.decode(ExplainPayload.self, from: raw) else {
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

    private func extractJSONObject(_ text: String) -> String {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else {
            return text
        }
        return String(text[start...end])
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
}

private struct ExtractedKnowledge: Decodable {
    let unit: String?
    let section: String?
    let title: String?
    let content: String?
    let knowledgePoints: [String]?
    let pageIndex: Int?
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
