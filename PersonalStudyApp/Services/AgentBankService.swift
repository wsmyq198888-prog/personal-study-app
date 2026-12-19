import Foundation
import UIKit
import GRDB
import Network

/// S20 离线等待：断网时整任务暂停（剩余页保持待处理），网络恢复自动续跑。
enum BankBuildPause: Error { case offline(String) }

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
    /// S20 手动暂停的 job（与取消区分：暂停可继续，取消不续跑）
    @Published var pausedJobIds: Set<String> = []
    private var manuallyPausedJobs: Set<String> = []
    /// 离线自动暂停等待网络恢复的目标（kind, targetId）
    private var offlinePausedTargets: [(kind: String, targetId: String)] = []
    private weak var pausedDatabase: AppDatabase?
    private let pathMonitor = NWPathMonitor()

    private init() {
        // S20 网络恢复自动续跑离线暂停的建库（手动暂停不自动续）
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in self?.resumeOfflinePaused() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "sage.bank.pathmonitor"))
    }

    private func resumeOfflinePaused() {
        guard let database = pausedDatabase, !offlinePausedTargets.isEmpty else { return }
        let targets = offlinePausedTargets
        offlinePausedTargets = []
        lastMessage = "网络已恢复，自动继续建库（已完成的页不重复处理）。"
        for t in targets {
            if t.kind == "bank-material" {
                enqueueBuildMaterial(database: database, materialId: t.targetId)
            } else {
                enqueueBuildAll(database: database)
            }
        }
    }

    /// S20 手动暂停：停当前任务，逐页状态已落盘，点「继续」从未完成页续跑。
    func pauseJob(_ id: String, database: AppDatabase? = nil) {
        manuallyPausedJobs.insert(id)
        pausedJobIds.insert(id)
        tasks[id]?.cancel()
        if let database, let job = jobs.first(where: { $0.id == id }) {
            TaskQueueStore.upsert(database: database, kind: job.kind, targetId: job.targetId,
                                  status: "paused", resultText: "已暂停，点继续从未完成页续跑", userNote: "")
        }
        updateJob(id: id, statusText: "已暂停（已完成的页已保存，点继续续跑）", isRunning: false, isFailed: false)
        lastMessage = "建库已暂停，已完成的页不会重复处理。"
    }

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
        pausedJobIds.remove(job.id)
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
            // S17：部分页失败/截断救回必须可见可重试，禁止只报成功数把失败页吞掉
            let hasPageIssues = !result.failedPages.isEmpty
            let issueText = hasPageIssues
                ? "；未完成页：" + result.failedPages.joined(separator: "；") + "。点重试可补齐（已入库的不重复）"
                : ""
            updateJob(id: jobId,
                      statusText: "完成：题库 +\(result.questions) 道，知识库 +\(result.knowledge) 条。\(BankBuildCore.summaryText(result.coverage))" + issueText,
                      isRunning: false, isFailed: hasPageIssues)
            lastMessage = "《\(material.title)》已进库：题库新增 \(result.questions) 道，知识库新增 \(result.knowledge) 条，详解补了 \(explained) 道。" + issueText
            TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                  status: hasPageIssues ? "failed" : "done", resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                 stage: "建库完成", startedAt: startedAt,
                                 model: config.model, message: lastMessage)
        } catch BankBuildPause.offline(let reason) {
            pausedJobIds.insert(jobId); pausedDatabase = database
            if !offlinePausedTargets.contains(where: { $0.kind == "bank-material" && $0.targetId == materialId }) {
                offlinePausedTargets.append((kind: "bank-material", targetId: materialId))
            }
            let msg = "网络中断已暂停（\(reason)）：已完成的页已保存，网络恢复会自动继续，也可点继续"
            updateJob(id: jobId, statusText: msg, isRunning: false, isFailed: false)
            lastMessage = msg
            TaskQueueStore.upsert(database: database, kind: "bank-material", targetId: materialId,
                                  status: "paused", resultText: msg, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                 stage: "建库离线暂停", startedAt: startedAt, message: msg)
        } catch is CancellationError {
            if manuallyPausedJobs.contains(jobId) {
                manuallyPausedJobs.remove(jobId)
                DiagnosticLog.record(database: database, taskId: "bank-material-\(materialId)",
                                     stage: "建库手动暂停", startedAt: startedAt)
                return
            }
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

    /// S24：详解完成/待生成分开统计，待生成绝不计入已完成。
    func explanationStats(database: AppDatabase) -> (done: Int, pending: Int) {
        let items: [(explanation: String, answer: String)] = (try? database.agentRead { db in
            try BankQuestion.fetchAll(db).map { (explanation: $0.explanationText, answer: $0.correctAnswer) }
        }) ?? []
        return ExplanationCore.counts(items: items)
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
        var failureReasons: [String] = []
        var totalPagesAll = 0
        var donePagesAll = 0

        do {
            try checkCancelled(jobId)
            updateJob(id: jobId, statusText: "读取资料与错题…", isRunning: true, isFailed: false)

            let config = AIConfig.load()
            let materials = database.fetchMaterials(subject: nil, searchText: "") // S21 整本/全部资料分批逐页处理，不再截断前 20 份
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
                        totalPagesAll += result.coverage.total
                        donePagesAll += result.coverage.done
                        if !result.failedPages.isEmpty {
                            failedMaterials += 1
                            failureReasons.append("《\(material.title)》未完成页：" + result.failedPages.joined(separator: "；"))
                        }
                        dataRevision += 1
                        database.bumpDataVersion()
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch BankBuildPause.offline(let reason) {
                        throw BankBuildPause.offline(reason)
                    } catch {
                        failedMaterials += 1
                        failureReasons.append("《\(material.title)》：\(chineseErrorMessage(error))")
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
            dataRevision += 1
            database.bumpDataVersion()
            lastMessage = "完成：新增题库 \(addedQuestions) 道，知识库 \(addedKnowledge) 条，AI 详解 \(explained) 道，失败资料 \(failedMaterials) 份。资料页覆盖 \(donePagesAll)/\(totalPagesAll) 页。"
                + (failureReasons.isEmpty ? "" : " 失败原因：" + failureReasons.joined(separator: "；") + "。可点重试。")
            updateJob(id: jobId, statusText: lastMessage, isRunning: false, isFailed: failedMaterials > 0)
            TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                  status: failedMaterials > 0 ? "failed" : "done",
                                  resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-all",
                                 stage: "全量建库完成", startedAt: startedAt,
                                 model: config.model, message: lastMessage)
        } catch BankBuildPause.offline(let reason) {
            pausedJobIds.insert(jobId); pausedDatabase = database
            if !offlinePausedTargets.contains(where: { $0.kind == "bank" }) {
                offlinePausedTargets.append((kind: "bank", targetId: "all"))
            }
            lastMessage = "网络中断已暂停（\(reason)）：已完成的页已保存，网络恢复会自动继续，也可点继续。已新增题库 \(addedQuestions) 道、知识库 \(addedKnowledge) 条。"
            updateJob(id: jobId, statusText: lastMessage, isRunning: false, isFailed: false)
            TaskQueueStore.upsert(database: database, kind: "bank", targetId: "all",
                                  status: "paused", resultText: lastMessage, userNote: "")
            DiagnosticLog.record(database: database, taskId: "bank-all",
                                 stage: "全量建库离线暂停", startedAt: startedAt, message: lastMessage)
        } catch is CancellationError {
            if manuallyPausedJobs.contains(jobId) {
                manuallyPausedJobs.remove(jobId)
                DiagnosticLog.record(database: database, taskId: "bank-all",
                                     stage: "全量建库手动暂停", startedAt: startedAt)
                return
            }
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

            // S24 去重哈希：全文归一化新哈希 + 旧哈希双查，旧入库题不重复入
            let hash = BankDedupCore.questionHash(subjectRaw: mistake.subjectRaw, text: text)
            let legacyHash = BankDedupCore.legacyQuestionHash(text)
            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM question_bank WHERE subjectRaw = ? AND contentHash IN (?, ?)",
                    arguments: [mistake.subjectRaw, hash, legacyHash]
                ) ?? 0) > 0
            }
            if exists { continue }

            let difficulty = mistake.difficulty > 0 ? mistake.difficulty : min(5, max(1, mistake.wrongCount))
            var question = BankQuestion(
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
            // 阶段2：错题入题库带上题型/主次考点/易错点，核验状态随错题
            question.questionType = mistake.questionType
            question.primaryNodeId = mistake.primaryNodeId
            question.secondaryNodeIdsJSON = mistake.secondaryNodeIdsJSON
            question.pitfallsText = mistake.pitfallsText
            question.classifyState = mistake.classifyState
            question.verifyStatus = mistake.verifyStatus

            try database.agentWrite { db in
                try question.insert(db)
            }
            added += 1
        }

        return added
    }

    /// S18 单页分流 + S19 一页切题 + S20 断点续跑 + S21 整本覆盖：
    /// 逐页状态落 bank_page_states；已完成且内容指纹未变的页直接跳过（不重复调 AI、
    /// 不重复入库）；失败/部分/无内容页持久化进清单可单独重试；断网整任务暂停，
    /// 剩余页保持待处理，网络恢复自动续。串行处理（并发固定 1）。
    private func buildFromMaterial(
        jobId: String,
        database: AppDatabase,
        material: Material,
        config: AIConfig
    ) async throws -> (questions: Int, knowledge: Int, failedPages: [String], coverage: BankBuildCore.Coverage) {
        let pages = database.fetchPages(materialId: material.id).sorted(by: { $0.pageIndex < $1.pageIndex })
        guard !pages.isEmpty else {
            throw AgentError.custom("这份资料没有页面，先重新导入或扫描")
        }
        var states = BankPageStateStore.load(database: database, materialId: material.id)
        var totalQuestions = 0
        var totalKnowledge = 0
        var failures: [String] = []
        var skippedDone = 0

        func fingerprint(_ page: MaterialPage) -> String {
            ContentFingerprint.hash(pageBody(page) + "|" + page.imagePath)
        }
        func record(_ page: MaterialPage, _ status: BankPageStatus,
                    q: Int = 0, k: Int = 0, error: String = "") {
            let old = states[page.id]
            let rec = BankPageStateRecord(
                pageId: page.id, pageIndex: page.pageIndex, status: status,
                fingerprint: fingerprint(page),
                questionsAdded: (old?.questionsAdded ?? 0) + q,
                knowledgeAdded: (old?.knowledgeAdded ?? 0) + k,
                lastError: error, attemptCount: (old?.attemptCount ?? 0) + 1)
            states[page.id] = rec
            BankPageStateStore.upsert(database: database, materialId: material.id, record: rec)
        }
        func isOffline(_ error: Error) -> Bool {
            if let u = error as? URLError {
                return u.code == .notConnectedToInternet || u.code == .networkConnectionLost
            }
            return BankBuildCore.isOfflineErrorText(chineseErrorMessage(error))
                || BankBuildCore.isOfflineErrorText(String(describing: error))
        }

        for page in pages {
            try checkCancelled(jobId)
            if BankBuildCore.shouldSkip(status: states[page.id]?.status,
                                        storedFingerprint: states[page.id]?.fingerprint ?? "",
                                        currentFingerprint: fingerprint(page)) {
                skippedDone += 1
                continue
            }
            let body = pageBody(page)
            var pageQ = 0
            var pageK = 0
            var pageNotes: [String] = []
            var pageFailed = false
            switch ExtractSalvageCore.pageRoute(bodyCount: body.count, hasImage: !page.imagePath.isEmpty) {
            case "none":
                record(page, .empty, error: "没有识别文字也没有原图")
                failures.append("第\(page.pageIndex + 1)页：没有识别文字也没有原图，重新导入这一页后再重试")
            case "vision":
                updateJob(id: jobId, statusText: "原图识别提取《\(material.title)》第 \(page.pageIndex + 1)/\(pages.count) 页…", isRunning: true, isFailed: false)
                do {
                    let r = try await extractVisionWithRetry(jobId: jobId, database: database, material: material, page: page, config: config)
                    pageQ += r.questions; pageK += r.knowledge
                    if let note = r.partialNote { pageNotes.append(note) }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if isOffline(error) {
                        record(page, .pending, error: chineseErrorMessage(error))
                        throw BankBuildPause.offline(chineseErrorMessage(error))
                    }
                    pageFailed = true
                    pageNotes.append(chineseErrorMessage(error))
                }
                record(page, pageFailed ? .failed : (pageNotes.isEmpty ? .done : .partial),
                       q: pageQ, k: pageK, error: pageNotes.joined(separator: "；"))
                if pageFailed {
                    failures.append("第\(page.pageIndex + 1)页：\(pageNotes.joined(separator: "；"))")
                } else if !pageNotes.isEmpty {
                    failures.append("第\(page.pageIndex + 1)页部分完成：\(pageNotes.joined(separator: "；"))")
                }
            default: // text：一页一次，超长分段逐段提取（同页码标注）
                let segments = ExtractSalvageCore.segments(body: body, limit: 4000)
                var segFailures = 0
                for (segIndex, segment) in segments.enumerated() {
                    try checkCancelled(jobId)
                    updateJob(id: jobId, statusText: "提取《\(material.title)》第 \(page.pageIndex + 1)/\(pages.count) 页\(segments.count > 1 ? "（段 \(segIndex + 1)/\(segments.count)）" : "")…", isRunning: true, isFailed: false)
                    do {
                        let r = try await extractChunk(jobId: jobId, database: database, material: material,
                                                       pages: [page], config: config, segmentText: segment)
                        pageQ += r.questions; pageK += r.knowledge
                        if let note = r.partialNote { pageNotes.append(note) }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        if isOffline(error) {
                            record(page, .pending, q: pageQ, k: pageK, error: chineseErrorMessage(error))
                            throw BankBuildPause.offline(chineseErrorMessage(error))
                        }
                        // 文本提取失败降级：这一页原图视觉提取（分段失败只降级一次整页）
                        if segIndex == 0, !page.imagePath.isEmpty {
                            do {
                                let r = try await extractVisionWithRetry(jobId: jobId, database: database, material: material, page: page, config: config)
                                pageQ += r.questions; pageK += r.knowledge
                                if let note = r.partialNote { pageNotes.append(note) }
                                break
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                if isOffline(error) {
                                    record(page, .pending, q: pageQ, k: pageK, error: chineseErrorMessage(error))
                                    throw BankBuildPause.offline(chineseErrorMessage(error))
                                }
                                pageFailed = true
                                pageNotes.append(chineseErrorMessage(error))
                                break
                            }
                        }
                        // 单段失败不拖垮同页其余段（继续救回），清单标注段号不混淆
                        segFailures += 1
                        failures.append("第\(page.pageIndex + 1)页\(segments.count > 1 ? "段\(segIndex + 1)" : "")：\(chineseErrorMessage(error))")
                    }
                }
                if segFailures == segments.count { pageFailed = true }
                else if segFailures > 0 { pageNotes.append("\(segFailures) 段提取失败") }
                record(page, pageFailed ? .failed : (pageNotes.isEmpty ? .done : .partial),
                       q: pageQ, k: pageK, error: pageNotes.joined(separator: "；"))
                if !pageFailed && !pageNotes.isEmpty {
                    failures.append("第\(page.pageIndex + 1)页部分完成：\(pageNotes.joined(separator: "；"))")
                }
            }
            totalQuestions += pageQ
            totalKnowledge += pageK
            dataRevision += 1; database.bumpDataVersion()
        }
        // 覆盖率按页在资料中的位置对齐，防 pageIndex 不连续时统计错位
        let positionStates: [BankPageStateRecord] = pages.enumerated().compactMap { pos, page in
            guard var rec = states[page.id] else { return nil }
            rec.pageIndex = pos
            return rec
        }
        let coverage = BankBuildCore.coverage(totalPages: pages.count, states: positionStates)
        if totalQuestions == 0 && totalKnowledge == 0 && skippedDone == 0 && coverage.done == 0 {
            throw AgentError.custom(failures.isEmpty ? "AI 没从这份资料里提取到题目和知识，请确认页面清晰后重试" : "提取失败：" + failures.prefix(3).joined(separator: "；"))
        }
        return (totalQuestions, totalKnowledge, failures, coverage)
    }

    /// S20/S21 失败页清单（持久化，重启可见）：按资料汇总剩余页与原因，供题库页展示+一键处理剩余。
    func remainingPageSummaries(database: AppDatabase) -> [(materialId: String, title: String, remaining: Int, detail: String)] {
        let rows = (try? database.agentRead { db in
            try Row.fetchAll(db, sql: """
                SELECT s.materialId AS mid, m.title AS title, s.pageIndex AS idx,
                       s.status AS status, s.lastError AS err
                FROM bank_page_states s JOIN materials m ON m.id = s.materialId
                WHERE s.status IN ('partial', 'failed', 'empty', 'pending')
                ORDER BY m.title ASC, s.pageIndex ASC
                """)
        }) ?? []
        var order: [String] = []
        var grouped: [String: (title: String, items: [String])] = [:]
        for row in rows {
            let mid: String = (row["mid"] as String?) ?? ""
            let title: String = (row["title"] as String?) ?? ""
            let idx: Int = (row["idx"] as Int?) ?? 0
            let status: String = (row["status"] as String?) ?? ""
            let err: String = (row["err"] as String?) ?? ""
            let label = status == "partial" ? "待确认" : status == "empty" ? "无内容需重导" : status == "pending" ? "待处理" : "失败"
            if grouped[mid] == nil { order.append(mid); grouped[mid] = (title, []) }
            grouped[mid]?.items.append("第\(idx + 1)页\(label)\(err.isEmpty ? "" : "：\(err)")")
        }
        return order.map { mid in
            let g = grouped[mid] ?? ("", [])
            return (materialId: mid, title: g.title, remaining: g.items.count,
                    detail: g.items.prefix(6).joined(separator: "；") + (g.items.count > 6 ? " 等\(g.items.count)页" : ""))
        }
    }

    private func pageBody(_ page: MaterialPage) -> String {
        [page.correctedText, page.ocrText, page.latexText]
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
    }

    /// 逐页视觉提取：失败自动重试 2 次（退避 3s/8s），单页失败不拖垮整批；
    /// 成功页在 extractChunk 内即时入库，后续页失败已入库内容不丢。
    private func extractVisionWithRetry(
        jobId: String,
        database: AppDatabase,
        material: Material,
        page: MaterialPage,
        config: AIConfig
    ) async throws -> (questions: Int, knowledge: Int, partialNote: String?) {
        var lastError: Error?
        for attempt in 0...2 {
            try checkCancelled(jobId)
            if attempt > 0 {
                updateJob(id: jobId, statusText: "第 \(page.pageIndex + 1) 页提取失败，自动重试第 \(attempt) 次…", isRunning: true, isFailed: false)
                try await Task.sleep(nanoseconds: UInt64(attempt == 1 ? 3_000_000_000 : 8_000_000_000))
            }
            do {
                return try await extractChunk(jobId: jobId, database: database, material: material, pages: [page], config: config, vision: true)
            } catch is CancellationError { throw CancellationError() }
            catch {
                // S20 断网不空转重试，立即上抛走离线暂停
                if let u = error as? URLError,
                   u.code == .notConnectedToInternet || u.code == .networkConnectionLost { throw error }
                lastError = error
            }
        }
        throw lastError ?? AgentError.parseFailed
    }

    private func extractChunk(
        jobId: String,
        database: AppDatabase,
        material: Material,
        pages: [MaterialPage],
        config: AIConfig,
        vision: Bool = false,
        segmentText: String? = nil
    ) async throws -> (questions: Int, knowledge: Int, partialNote: String?) {
        // 页码标注与 pageIndex 对齐：第 N 页对应 pageIndex=N-1，避免模型差一位丢页
        let pageText = pages.map { page in
            "【第\(page.pageIndex + 1)页 pageIndex=\(page.pageIndex)】\n\(segmentText ?? pageBody(page))"
        }.joined(separator: "\n\n")

        // 阶段2：本地召回候选考点，提取题目只能从候选 ID 选主/次考点
        let extractCandidates = KnowledgeTree.candidates(
            database: database, subject: material.subject,
            text: material.title + " " + material.chapter + " " + String(pageText.prefix(2000)))
        let extractCandidateText = KnowledgeTree.candidatePromptText(
            database: database, candidates: extractCandidates)

        let prompt = """
        你是教辅资料结构化提取助手。请从资料文本中提取全部例题、习题与知识条目。
        \(FourStagePrompt.recognition)
        \(FourStagePrompt.classification(candidatesText: extractCandidateText, correctionsText: KnowledgeTree.correctionsPrompt(database: database, subject: material.subject)))
        \(FourStagePrompt.validation)
        只输出合法 JSON，不要 Markdown，不要解释。格式：
        {"questions":[{"questionText":"","sourceKind":"material_example","unit":"","chapter":"","knowledgePoints":[],"questionType":"题型枚举之一","difficulty":3,"primaryNodeId":"候选ID或unmatched","secondaryNodeIds":[],"pageIndex":0}],"knowledge":[{"unit":"","section":"","title":"","content":"","knowledgePoints":[],"mappedNodeId":"候选ID或空","pageIndex":0}]}
        规则：
        1. 例题和习题尽量完整提取（包括课后练习、思考题），pageIndex 必须照抄文本标注里的 pageIndex 数值，不得编造；题干忠实还原，看不清标 unknown。sourceKind 只能填 material_example（教辅例题）/material_exercise（教辅习题）/exam（试卷题），按题目在资料中的实际身份填，不得把习题标成例题。
        2. 知识条目严格按单元/小结组织，content 每条不超过80字、knowledgePoints 每条不超过4个，输出尽量紧凑防截断；mappedNodeId 把教辅小节映射到候选节点，无合适填空。
        3. questionType 只能是：\(QuestionTypeOptions.all.joined(separator: "、"))；difficulty 填 1-5。
        4. 科目：\(material.subjectRaw)；年级：\(material.grade)；标题：\(material.title)。
        资料文本：
        \(pageText)
        """

        var userMessage = AIChatMessage(role: .user, text: vision
            ? prompt + "\n注意：附图是这一页原图，文本可能为空，请直接读图提取，pageIndex 照抄标注。"
            : prompt)
        if vision, let page = pages.first, let image = ImageStore.loadImage(fileName: page.imagePath) {
            let maxSide: CGFloat = 1200
            let scale = min(1, maxSide / max(image.size.width, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            userMessage.imageData = resized.jpegData(compressionQuality: 0.65)
        }
        let messages = [AIChatMessage(role: .system, text: "只输出合法 JSON。"), userMessage]
        var extractConfig = config
        extractConfig.streaming = true
        let stream = AIService.streamChat(
            config: extractConfig, messages: messages, purpose: "agent-tag-bank-extract",
            contextId: material.id, useCache: !vision, database: database,
            maxTokens: 8192, requestTimeout: 240, forceStrongModel: vision, bypassCircuit: true
        )

        let raw = try await collect(stream)
        // S17：截断先逐题救回已完整条目；救回>0 直接入库并明示部分完成，不再整批 parseFailed
        var decoded = AgentJSON.decodeSalvaged(ExtractedBankPayload.self, from: raw)
        var payload = decoded.value
        var salvage = decoded.salvage
        if payload == nil {
            // S00：首次解析失败先落记录再重试，首次原因不被重试结果覆盖。
            // 重试加大输出额度+紧凑指令（同参数重试必然再次截断，是真实日志的根因之一）
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "题库提取首次解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: raw)
            let retryStream = AIService.streamChat(config: extractConfig,
                messages: messages + [AIChatMessage(role: .user, text: "上次输出被截断或不是合法 JSON。这次只输出一个合法 JSON 对象，不要代码块，不要解释；每道题字段尽量短，knowledge 的 content 每条不超过50字，确保完整输出不截断。")],
                purpose: "agent-tag-bank-extract", contextId: material.id, useCache: false,
                database: database, maxTokens: vision ? 12288 : 16384, requestTimeout: 240, forceStrongModel: true, bypassCircuit: true)
            decoded = AgentJSON.decodeSalvaged(ExtractedBankPayload.self, from: try await collect(retryStream))
            payload = decoded.value
            salvage = decoded.salvage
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
            if let raw {
                if validPageIndexes.contains(raw) { return raw }
                if validPageIndexes.contains(raw - 1) { return raw - 1 }
            }
            // 一页一次提取：页码缺失/写错时归到这一页，禁止因页码问题静默丢题
            return pages.count == 1 ? pages[0].pageIndex : nil
        }

        var addedQuestions = 0
        var addedKnowledge = 0
        var droppedInvalid = 0
        var droppedPageRefs: [String] = []
        var duplicates = 0

        for item in payload.questions ?? [] {
            try checkCancelled(jobId)

            let text = (item.questionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { droppedInvalid += 1; continue }
            guard let pageIndex = normalize(item.pageIndex) else {
                // S23 门禁：引用不存在页的条目丢弃并记录原始页码，不静默
                droppedPageRefs.append("题目引用第\(item.pageIndex.map(String.init) ?? "缺失")页不存在，已丢弃")
                continue
            }

            let hash = BankDedupCore.questionHash(subjectRaw: material.subjectRaw, text: text)
            let legacyHash = BankDedupCore.legacyQuestionHash(text)
            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM question_bank WHERE subjectRaw = ? AND contentHash IN (?, ?)",
                    arguments: [material.subjectRaw, hash, legacyHash]
                ) ?? 0) > 0
            }
            if exists { duplicates += 1; continue }

            let page = pageByIndex[pageIndex]
            var question = BankQuestion(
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
                sourceKind: QuestionSourceKind.normalized(item.sourceKind).rawValue,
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
            // 阶段2：候选 ID 校验，unmatched 进待归类；AI 入库默认待核验
            let validated = KnowledgeTree.validated(
                database: database, primary: item.primaryNodeId,
                secondary: item.secondaryNodeIds ?? [], candidates: extractCandidates)
            question.questionType = QuestionTypeOptions.normalized(item.questionType)
            question.primaryNodeId = validated.primary
            question.secondaryNodeIds = validated.secondary
            question.classifyState = validated.primary.isEmpty ? "待归类" : "已归类"
            question.verifyStatus = VerifyStatus.pending.rawValue

            try database.agentWrite { db in
                try question.insert(db)
            }
            addedQuestions += 1
        }

        for item in payload.knowledge ?? [] {
            try checkCancelled(jobId)

            guard let pageIndex = normalize(item.pageIndex) else {
                droppedPageRefs.append("知识条目引用第\(item.pageIndex.map(String.init) ?? "缺失")页不存在，已丢弃")
                continue
            }

            let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { droppedInvalid += 1; continue }

            // S25 层级完整性：单元/小结缺失用资料章节兜底并标未分，不生成无层级孤儿节点；
            // 去重：科目|单元|小结|标题归一化哈希，重复导入不无限生成（旧数据走三元组校验）
            let hierarchy = KnowledgeHierarchyCore.normalized(
                unit: item.unit, section: item.section, fallbackUnit: material.chapter)
            let knowledgeHash = BankDedupCore.knowledgeHash(
                subjectRaw: material.subjectRaw, unit: hierarchy.unit,
                section: hierarchy.section, title: title)
            let exists = try database.agentRead { db in
                (try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM knowledge_base WHERE contentHash = ? OR (sourceMaterialId = ? AND title = ? AND sourcePageIndex = ?)",
                    arguments: [knowledgeHash, material.id, title, pageIndex]
                ) ?? 0) > 0
            }
            if exists { duplicates += 1; continue }

            let page = pageByIndex[pageIndex]
            var entry = KnowledgeBaseEntry(
                id: UUID().uuidString,
                subjectRaw: material.subjectRaw,
                unit: hierarchy.unit,
                section: hierarchy.section,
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
            // 阶段2：知识库条目映射课标节点（校验 ID）+ 默认待核验
            let mappedId = (item.mappedNodeId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if extractCandidates.contains(where: { $0.id == mappedId }),
               KnowledgeTree.nodeExists(database: database, id: mappedId) {
                entry.mappedNodeId = mappedId
            } else {
                entry.mappedNodeId = KnowledgeTree.localMapNode(
                    database: database, subject: material.subject,
                    text: title + " " + (item.unit ?? "") + " " + (item.section ?? ""),
                    knowledgePoints: item.knowledgePoints ?? [])
            }
            entry.verifyStatus = VerifyStatus.pending.rawValue
            entry.contentHash = knowledgeHash

            try database.agentWrite { db in
                try entry.insert(db)
            }
            addedKnowledge += 1
        }

        // 禁止静默丢题：截断救回/无效条目都明示为部分完成，上层进失败页清单可重试
        var notes: [String] = []
        if salvage.truncated {
            notes.append("AI 返回被截断，已救回完整条目 \(salvage.totalSalvaged) 条入库，尾部可能还有没提取完的")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "题库提取截断救回", model: config.model,
                                 errorType: "truncatedSalvaged",
                                 message: "救回 \(salvage.totalSalvaged) 条（\(salvage.salvagedByKey)），入库题 \(addedQuestions) 知识 \(addedKnowledge)")
        }
        if !droppedPageRefs.isEmpty {
            notes.append("\(droppedPageRefs.count) 条因引用不存在的页被丢弃")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "建库丢弃不存在页码引用", model: config.model,
                                 errorType: "invalidPageRef",
                                 message: droppedPageRefs.joined(separator: "；"))
        }
        if droppedInvalid > 0 {
            notes.append("\(droppedInvalid) 条因题干/标题为空被跳过")
            DiagnosticLog.record(database: database, taskId: "bank-material-\(material.id)",
                                 stage: "题库提取跳过无效条目", model: config.model,
                                 errorType: "droppedInvalid", message: "跳过 \(droppedInvalid) 条，重复 \(duplicates) 条")
        }
        if addedQuestions == 0 && addedKnowledge == 0 && duplicates == 0 && (droppedInvalid > 0 || !droppedPageRefs.isEmpty) {
            throw AgentError.custom("提取到的条目题干/标题为空，没能入库，点重试再试一次")
        }
        return (addedQuestions, addedKnowledge, notes.isEmpty ? nil : notes.joined(separator: "；"))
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

                // 阶段2：详解前本地召回候选，顺带补题型/难度/主次考点
                let explainCandidates = KnowledgeTree.candidates(
                    database: database, subject: question.subject,
                    text: question.questionText, knowledgePoints: question.knowledgePoints)
                let explainCandidateText = KnowledgeTree.candidatePromptText(
                    database: database, candidates: explainCandidates)
                let prompt = """
                请为下面题目给出答案、标准解析、易错点提示和多解法。
                \(FourStagePrompt.explanation)
                \(FourStagePrompt.classification(candidatesText: explainCandidateText, correctionsText: KnowledgeTree.correctionsPrompt(database: database, subject: question.subject)))
                \(FourStagePrompt.validation)
                只输出合法 JSON：
                {"correctAnswer":"","explanation":"","pitfalls":"易错点提示","methods":"多解法文本","questionType":"题型枚举之一","difficulty":3,"primaryNodeId":"候选ID或unmatched","secondaryNodeIds":[]}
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
                    requestTimeout: 240,
                    forceStrongModel: true,
                    bypassCircuit: true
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
                // S24：重新生成详解保留旧详解历史（最近 5 条），不覆盖丢失
                updated.explanationHistoryJSON = ExplanationCore.appendingHistory(
                    oldHistoryJSON: question.explanationHistoryJSON,
                    oldExplanation: question.explanationText)
                if let answer = payload.correctAnswer, !answer.isEmpty {
                    updated.correctAnswer = answer
                }
                updated.explanationText = "【AI生成】\(payload.explanation ?? "")"
                updated.methodsText = payload.methods ?? updated.methodsText
                // 阶段2：补易错点/题型/难度/主次考点；AI 详解默认待核验（已纠错不降级）
                if let pitfalls = payload.pitfalls?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pitfalls.isEmpty, updated.pitfallsText.isEmpty {
                    updated.pitfallsText = pitfalls
                }
                let parsedType = QuestionTypeOptions.normalized(payload.questionType)
                if !parsedType.isEmpty && updated.questionType.isEmpty {
                    updated.questionType = parsedType
                }
                if let difficulty = payload.difficulty {
                    updated.difficulty = min(5, max(1, difficulty))
                }
                if updated.primaryNodeId.isEmpty {
                    let validated = KnowledgeTree.validated(
                        database: database, primary: payload.primaryNodeId,
                        secondary: payload.secondaryNodeIds ?? [], candidates: explainCandidates)
                    updated.primaryNodeId = validated.primary
                    updated.secondaryNodeIds = validated.secondary
                    updated.classifyState = validated.primary.isEmpty ? "待归类" : "已归类"
                }
                if updated.verifyStatus != VerifyStatus.corrected.rawValue {
                    updated.verifyStatus = VerifyStatus.pending.rawValue
                }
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
    let questionType: String?
    let primaryNodeId: String?
    let secondaryNodeIds: [String]?
    let sourceKind: String?
    private enum CodingKeys: String, CodingKey {
        case questionText, unit, chapter, knowledgePoints, difficulty, pageIndex
        case questionType, primaryNodeId, secondaryNodeIds, sourceKind
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionText = try? c.decode(String.self, forKey: .questionText)
        unit = try? c.decode(String.self, forKey: .unit)
        chapter = try? c.decode(String.self, forKey: .chapter)
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values
        difficulty = (try? c.decode(FlexInt.self, forKey: .difficulty))?.value
        pageIndex = (try? c.decode(FlexInt.self, forKey: .pageIndex))?.value
        questionType = try? c.decode(String.self, forKey: .questionType)
        primaryNodeId = try? c.decode(String.self, forKey: .primaryNodeId)
        secondaryNodeIds = (try? c.decode(FlexStringArray.self, forKey: .secondaryNodeIds))?.values
        sourceKind = try? c.decode(String.self, forKey: .sourceKind)
    }
}

private struct ExtractedKnowledge: Decodable {
    let unit: String?
    let section: String?
    let title: String?
    let content: String?
    let knowledgePoints: [String]?
    let pageIndex: Int?
    let mappedNodeId: String?
    private enum CodingKeys: String, CodingKey { case unit, section, title, content, knowledgePoints, pageIndex, mappedNodeId }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unit = try? c.decode(String.self, forKey: .unit)
        section = try? c.decode(String.self, forKey: .section)
        title = try? c.decode(String.self, forKey: .title)
        content = try? c.decode(String.self, forKey: .content)
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values
        pageIndex = (try? c.decode(FlexInt.self, forKey: .pageIndex))?.value
        mappedNodeId = try? c.decode(String.self, forKey: .mappedNodeId)
    }
}

private struct ExplainPayload: Decodable {
    let correctAnswer: String?
    let explanation: String?
    let methods: String?
    let pitfalls: String?
    let questionType: String?
    let difficulty: Int?
    let primaryNodeId: String?
    let secondaryNodeIds: [String]?
    private enum CodingKeys: String, CodingKey {
        case correctAnswer, explanation, methods, pitfalls
        case questionType, difficulty, primaryNodeId, secondaryNodeIds
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        correctAnswer = try? c.decode(String.self, forKey: .correctAnswer)
        explanation = try? c.decode(String.self, forKey: .explanation)
        methods = try? c.decode(String.self, forKey: .methods)
        pitfalls = try? c.decode(String.self, forKey: .pitfalls)
        questionType = try? c.decode(String.self, forKey: .questionType)
        difficulty = (try? c.decode(FlexInt.self, forKey: .difficulty))?.value
        primaryNodeId = try? c.decode(String.self, forKey: .primaryNodeId)
        secondaryNodeIds = (try? c.decode(FlexStringArray.self, forKey: .secondaryNodeIds))?.values
    }
}

extension AppDatabase {
    /// S23 逐页知识地图（按页序）
    func fetchPageMap(materialId: String) -> [AgentPageIndex] {
        (try? agentRead { db in
            try AgentPageIndex.fetchAll(
                db,
                sql: "SELECT * FROM agent_page_index WHERE materialId = ? ORDER BY pageIndex ASC",
                arguments: [materialId])
        }) ?? []
    }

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
                clauses.append("(questionText LIKE ? ESCAPE '\\' OR sourceMaterialTitle LIKE ? ESCAPE '\\' OR correctAnswer LIKE ? ESCAPE '\\' OR explanationText LIKE ? ESCAPE '\\' OR methodsText LIKE ? ESCAPE '\\' OR knowledgePointsJSON LIKE ? ESCAPE '\\')")
                let like = BankBuildCore.likePattern(query)
                arguments.append(contentsOf: [like, like, like, like, like, like])
            }

            if !clauses.isEmpty {
                sql += " WHERE " + clauses.joined(separator: " AND ")
            }

            sql += " ORDER BY updatedAt DESC"
            return try BankQuestion.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }) ?? []
    }

    func fetchBankQuestions(subject: Subject?, searchText: String, verifyStatus: VerifyStatus?) -> [BankQuestion] {
        fetchBankQuestions(subject: subject, searchText: searchText).filter {
            verifyStatus == nil || $0.verifyStatus == verifyStatus?.rawValue
        }
    }

    func fetchKnowledgeBase(subject: Subject?, searchText: String, verifyStatus: VerifyStatus?) -> [KnowledgeBaseEntry] {
        fetchKnowledgeBase(subject: subject, searchText: searchText).filter {
            verifyStatus == nil || $0.verifyStatus == verifyStatus?.rawValue
        }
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
                clauses.append("(title LIKE ? ESCAPE '\\' OR content LIKE ? ESCAPE '\\' OR unit LIKE ? ESCAPE '\\' OR section LIKE ? ESCAPE '\\' OR knowledgePointsJSON LIKE ? ESCAPE '\\')")
                let like = BankBuildCore.likePattern(query)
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

            // 阶段2：组卷练习独立做对 → 待核验转已确认
            if result == .independent && question.verifyStatus == VerifyStatus.pending.rawValue {
                question.verifyStatus = VerifyStatus.confirmed.rawValue
            }
            question.intervalDays = interval
            question.reviewCount += 1
            question.nextReviewDate = Calendar.current.date(byAdding: .day, value: interval, to: Date()) ?? Date()
            question.updatedAt = Date()

            try question.update(db)
        }
    }
}


/// S20 逐页建库状态持久化（bank_page_states，v16）。派生状态不进备份。
enum BankPageStateStore {
    static func load(database: AppDatabase, materialId: String) -> [String: BankPageStateRecord] {
        let rows = (try? database.agentRead { db in
            try Row.fetchAll(db, sql: """
                SELECT pageId, pageIndex, status, fingerprint, questionsAdded,
                       knowledgeAdded, lastError, attemptCount
                FROM bank_page_states WHERE materialId = ?
                """, arguments: [materialId])
        }) ?? []
        var result: [String: BankPageStateRecord] = [:]
        for row in rows {
            let pageId: String = (row["pageId"] as String?) ?? ""
            result[pageId] = BankPageStateRecord(
                pageId: pageId,
                pageIndex: (row["pageIndex"] as Int?) ?? 0,
                status: BankPageStatus(rawValue: (row["status"] as String?) ?? "") ?? .pending,
                fingerprint: (row["fingerprint"] as String?) ?? "",
                questionsAdded: (row["questionsAdded"] as Int?) ?? 0,
                knowledgeAdded: (row["knowledgeAdded"] as Int?) ?? 0,
                lastError: (row["lastError"] as String?) ?? "",
                attemptCount: (row["attemptCount"] as Int?) ?? 0)
        }
        return result
    }

    static func upsert(database: AppDatabase, materialId: String, record: BankPageStateRecord) {
        try? database.agentWrite { db in
            try db.execute(sql: """
                INSERT INTO bank_page_states
                (materialId, pageId, pageIndex, status, fingerprint, questionsAdded,
                 knowledgeAdded, lastError, attemptCount, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(materialId, pageId) DO UPDATE SET
                    pageIndex = excluded.pageIndex, status = excluded.status,
                    fingerprint = excluded.fingerprint,
                    questionsAdded = excluded.questionsAdded,
                    knowledgeAdded = excluded.knowledgeAdded,
                    lastError = excluded.lastError,
                    attemptCount = excluded.attemptCount, updatedAt = excluded.updatedAt
                """, arguments: [materialId, record.pageId, record.pageIndex,
                                 record.status.rawValue, record.fingerprint,
                                 record.questionsAdded, record.knowledgeAdded,
                                 record.lastError, record.attemptCount, Date()])
        }
    }
}
