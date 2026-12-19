import Foundation
import GRDB
import Combine

// MARK: - 设置键

enum AgentSettingsKeys {
    static let enabled = "agent.enabled"
    static let autoOrganize = "agent.autoOrganize"
    static let autoBank = "agent.autoBank"
    static let briefing = "agent.briefing"
    static let proactiveReminder = "agent.proactiveReminder"
}

extension UserDefaults {
    var agentEnabled: Bool {
        object(forKey: AgentSettingsKeys.enabled) == nil ? true : bool(forKey: AgentSettingsKeys.enabled)
    }

    var agentAutoOrganize: Bool {
        object(forKey: AgentSettingsKeys.autoOrganize) == nil ? true : bool(forKey: AgentSettingsKeys.autoOrganize)
    }

    var agentAutoBank: Bool {
        object(forKey: AgentSettingsKeys.autoBank) == nil ? true : bool(forKey: AgentSettingsKeys.autoBank)
    }
}

// MARK: - 数据模型

struct AgentProfile: Codable {
    var weakPoints: [String] = []
    var errorReasonTop: [String] = []
    var weakSubjects: [String] = []
    var dueCount: Int = 0
    var reviewedToday: Int = 0
    var streak: Int = 0
    var reviewCompletionText: String = ""
    var rhythmText: String = ""
    var summaryText: String = ""
    var updatedAt: Date = Date()
}

struct AgentJob: Identifiable, Equatable {
    var id: String
    var kind: String
    var targetId: String
    var title: String
    var statusText: String
    var isRunning: Bool
    var isFailed: Bool
}


enum AgentError: LocalizedError {
    case noDatabase
    case missingMaterial
    case missingMistake
    case noText
    case parseFailed
    case custom(String)

    var errorDescription: String? {
        switch self {
        case .noDatabase: return "数据库未就绪，稍后再试"
        case .missingMaterial: return "没找到这份资料，可能已经被删了"
        case .missingMistake: return "没找到这道错题，可能已经被删了"
        case .noText: return "这份资料还没识别出文字，先识别或手动补充一下再整理"
        case .parseFailed: return "AI 返回的内容我没读懂，稍后可以再试一次"
        case .custom(let msg): return msg
        }
    }
}

// MARK: - 通用工具

/// 统一中文错误提示：绝不把英文系统错误原样展示给用户
func chineseErrorMessage(_ error: Error) -> String {
    if let e = error as? LocalizedError, let d = e.errorDescription,
       d.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) { return d }
    if error is CancellationError { return "已取消" }
    if error is DecodingError { return "AI 返回的内容格式不对，我没读懂，点重试再试一次" }
    if let u = error as? URLError {
        switch u.code {
        case .notConnectedToInternet, .networkConnectionLost: return "网络断了，检查一下网络再重试"
        case .timedOut: return "请求超时了，稍后再试一次"
        default: return "网络请求失败，稍后再试一次"
        }
    }
    return "出了点问题，稍后再试一次"
}

enum AgentJSON {
    /// 剥离 markdown 代码块，提取首个配平的 JSON 对象（容忍前后多余文字）
    static func extractObject(from text: String) -> String? {
        extractBalanced(from: text, open: "{", close: "}")
    }

    /// 提取首个配平的 JSON 数组（网课推荐/检索扩展等数组型返回统一走这里）
    static func extractArray(from text: String) -> String? {
        extractBalanced(from: text, open: "[", close: "]")
    }

    private static func extractBalanced(from text: String, open: Character, close: Character) -> String? {
        var t = text.replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```JSON", with: "")
            .replacingOccurrences(of: "```", with: "")
        guard let start = t.firstIndex(of: open) else { return nil }
        t = String(t[start...])
        var depth = 0; var inString = false; var escaped = false
        for idx in t.indices {
            let ch = t[idx]
            if escaped { escaped = false; continue }
            if ch == "\\" && inString { escaped = true; continue }
            if ch == "\"" { inString.toggle(); continue }
            if inString { continue }
            if ch == open { depth += 1 }
            if ch == close { depth -= 1; if depth == 0 { return String(t[...idx]) } }
        }
        return nil // 截断未配平
    }

    /// 修复常见尾逗号（含空白变体），不改变字符串内容语义的保守修复
    static func repairTrailingCommas(_ json: String) -> String {
        var out = json
        for pair in [(",}", "}"), (",]", "]"), (", }", "}"), (", ]", "]"),
                     (",\n}", "}"), (",\n]", "]")] {
            out = out.replacingOccurrences(of: pair.0, with: pair.1)
        }
        return out
    }

    /// 健壮解码对象：提取 + 修复；截断未配平时逐题救回已完整条目再解码（S17），
    /// 不再因尾部截断整批丢弃。失败返回 nil 不抛英文错误。
    static func decode<T: Decodable>(_ type: T.Type, from text: String) -> T? {
        decodeSalvaged(type, from: text).value
    }

    /// 同 decode，并报告救回情况：truncated 表示返回被截断（可能还有没提取完的条目，
    /// 调用方必须明示部分完成并给重试入口，禁止静默当完整成功）。
    static func decodeSalvaged<T: Decodable>(_ type: T.Type, from text: String)
        -> (value: T?, salvage: SalvageResult) {
        if let json = extractObject(from: text),
           let data = repairTrailingCommas(json).data(using: .utf8),
           let value = try? JSONDecoder().decode(type, from: data) {
            return (value, SalvageResult(rebuiltJSON: nil, salvagedByKey: [:],
                                          truncated: false, incompleteTail: false))
        }
        let salvage = ExtractSalvageCore.salvage(from: text)
        guard let rebuilt = salvage.rebuiltJSON,
              let data = repairTrailingCommas(rebuilt).data(using: .utf8),
              let value = try? JSONDecoder().decode(type, from: data) else {
            return (nil, salvage)
        }
        return (value, salvage)
    }

    /// 健壮解码数组：提取 + 修复，失败返回 nil
    static func decodeArray<T: Decodable>(_ type: [T].Type, from text: String) -> [T]? {
        guard let json = extractArray(from: text) else { return nil }
        guard let data = repairTrailingCommas(json).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// 健壮解码为字典（切题/变式题等动态字段场景统一走这里，不再各写一套）
    static func dictionary(from text: String) -> [String: Any]? {
        guard let json = extractObject(from: text),
              let data = repairTrailingCommas(json).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    /// 业务校验小工具：字符串去空白后非空
    static func isNonEmpty(_ value: String?) -> Bool {
        !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 业务校验：过滤空字符串并去重（保序）
    static func cleanedStrings(_ values: [String], limit: Int = 20) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in values {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty, seen.insert(v.lowercased()).inserted else { continue }
            out.append(v)
            if out.count >= limit { break }
        }
        return out
    }
}

/// 宽容字符串数组：兼容 ["a"] / "a" / [{"name":"a"}] / [1,2]
struct FlexStringArray: Decodable {
    let values: [String]
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let arr = try? c.decode([String].self) { values = arr; return }
        if let s = try? c.decode(String.self) { values = s.isEmpty ? [] : [s]; return }
        if let dicts = try? c.decode([[String: String]].self) {
            values = dicts.compactMap { $0["name"] ?? $0["title"] ?? $0.values.first }; return
        }
        if let nums = try? c.decode([Double].self) { values = nums.map { String(Int($0)) }; return }
        values = []
    }
}

struct FlexInt: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i; return }
        if let d = try? c.decode(Double.self) { value = Int(d); return }
        if let s = try? c.decode(String.self), let i = Int(s.trimmingCharacters(in: .whitespaces)) { value = i; return }
        value = nil
    }
}

struct FlexDouble: Decodable {
    let value: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { value = d; return }
        if let s = try? c.decode(String.self),
           let d = Double(s.trimmingCharacters(in: .whitespaces)) { value = d; return }
        value = nil
    }
}

private struct CardDraft: Decodable {
    var title: String?
    var front: String?
    var back: String?

    private enum CodingKeys: String, CodingKey { case title, front, back }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try? c.decode(String.self, forKey: .title)
        front = try? c.decode(String.self, forKey: .front)
        back = try? c.decode(String.self, forKey: .back)
    }
}

private struct PageDraft: Decodable {
    var pageIndex: Int?
    var knowledgePoints: [String]
    var summary: String?
    var examples: String?
    var mappedNodeIds: [String]

    private enum CodingKeys: String, CodingKey { case pageIndex, knowledgePoints, summary, examples, mappedNodeIds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let flex = try? c.decode(FlexInt.self, forKey: .pageIndex) {
            pageIndex = flex.value
        } else {
            pageIndex = nil
        }
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values ?? []
        mappedNodeIds = (try? c.decode(FlexStringArray.self, forKey: .mappedNodeIds))?.values ?? []
        summary = try? c.decode(String.self, forKey: .summary)
        if let s = try? c.decode(String.self, forKey: .examples) {
            examples = s
        } else if let arr = try? c.decode([String].self, forKey: .examples) {
            examples = arr.joined(separator: "\n")
        } else {
            examples = nil
        }
    }
}

private struct MaterialOrganizeDraft: Decodable {
    var chapter: String?
    var grade: String?
    var tags: [String]
    var knowledgePoints: [String]
    var summary: String?
    var cards: [CardDraft]
    var pages: [PageDraft]
    var mappedNodeIds: [String]

    private enum CodingKeys: String, CodingKey {
        case chapter, grade, tags, knowledgePoints, summary, cards, pages, mappedNodeIds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chapter = try? c.decode(String.self, forKey: .chapter)
        grade = try? c.decode(String.self, forKey: .grade)
        tags = (try? c.decode(FlexStringArray.self, forKey: .tags))?.values ?? []
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values ?? []
        summary = try? c.decode(String.self, forKey: .summary)
        cards = (try? c.decode([CardDraft].self, forKey: .cards)) ?? []
        pages = (try? c.decode([PageDraft].self, forKey: .pages)) ?? []
        mappedNodeIds = (try? c.decode(FlexStringArray.self, forKey: .mappedNodeIds))?.values ?? []
    }
}

private struct MethodDraft: Decodable {
    var name: String?
    var steps: String?

    private enum CodingKeys: String, CodingKey { case name, steps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try? c.decode(String.self, forKey: .name)
        if let s = try? c.decode(String.self, forKey: .steps) {
            steps = s
        } else if let arr = try? c.decode([String].self, forKey: .steps) {
            steps = arr.joined(separator: "\n")
        } else {
            steps = nil
        }
    }
}

private struct SourceRefDraft: Decodable {
    var chunkId: String?
    var knowledgePoint: String?

    private enum CodingKeys: String, CodingKey { case chunkId, knowledgePoint }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chunkId = try? c.decode(String.self, forKey: .chunkId)
        knowledgePoint = try? c.decode(String.self, forKey: .knowledgePoint)
    }
}

private struct MistakeAnalysisDraft: Decodable {
    var questionText: String?
    var myProcess: String?
    var errorReason: String?
    var knowledgePoints: [String]
    var correctAnswer: String?
    var explanation: String?
    var methods: [MethodDraft]
    var reflection: String?
    var unclear: Bool
    var sourceRefs: [SourceRefDraft]
    // 阶段2·内容可信：科目/题型/难度/主次考点ID/易错点/错因待问
    var subject: String?
    var questionType: String?
    var difficulty: Int?
    var primaryNodeId: String?
    var secondaryNodeIds: [String]
    var pitfalls: String?
    var classifyConfidence: Double?
    var needAskErrorReason: Bool
    var askQuestion: String?

    private enum CodingKeys: String, CodingKey {
        case questionText, myProcess, errorReason, knowledgePoints, correctAnswer
        case explanation, methods, reflection, unclear, sourceRefs
        case subject, questionType, difficulty, primaryNodeId, secondaryNodeIds
        case pitfalls, classifyConfidence, needAskErrorReason, askQuestion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionText = try? c.decode(String.self, forKey: .questionText)
        myProcess = try? c.decode(String.self, forKey: .myProcess)
        errorReason = try? c.decode(String.self, forKey: .errorReason)
        knowledgePoints = (try? c.decode(FlexStringArray.self, forKey: .knowledgePoints))?.values ?? []
        correctAnswer = try? c.decode(String.self, forKey: .correctAnswer)
        explanation = try? c.decode(String.self, forKey: .explanation)
        methods = (try? c.decode([MethodDraft].self, forKey: .methods)) ?? []
        reflection = try? c.decode(String.self, forKey: .reflection)
        sourceRefs = (try? c.decode([SourceRefDraft].self, forKey: .sourceRefs)) ?? []
        subject = try? c.decode(String.self, forKey: .subject)
        questionType = try? c.decode(String.self, forKey: .questionType)
        difficulty = (try? c.decode(FlexInt.self, forKey: .difficulty))?.value
        primaryNodeId = try? c.decode(String.self, forKey: .primaryNodeId)
        secondaryNodeIds = (try? c.decode(FlexStringArray.self, forKey: .secondaryNodeIds))?.values ?? []
        pitfalls = try? c.decode(String.self, forKey: .pitfalls)
        classifyConfidence = (try? c.decode(FlexDouble.self, forKey: .classifyConfidence))?.value
        askQuestion = try? c.decode(String.self, forKey: .askQuestion)
        if let b = try? c.decode(Bool.self, forKey: .needAskErrorReason) {
            needAskErrorReason = b
        } else if let str = try? c.decode(String.self, forKey: .needAskErrorReason) {
            needAskErrorReason = (str.lowercased() == "true")
        } else {
            needAskErrorReason = false
        }

        if let b = try? c.decode(Bool.self, forKey: .unclear) {
            unclear = b
        } else if let s = try? c.decode(String.self, forKey: .unclear) {
            unclear = (s.lowercased() == "true")
        } else {
            unclear = false
        }
    }
}

// MARK: - AgentCenter

@MainActor
final class AgentCenter: ObservableObject {

    static let shared = AgentCenter()

    @Published var jobs: [AgentJob] = []
    @Published var lastMessage: String = ""

    private var tasks: [String: Task<Void, Never>] = [:]
    private var didResumeOnce = false

    private init() {}

    // MARK: 排队

    func enqueueMaterial(database: AppDatabase, materialId: String) {
        if jobs.contains(where: { $0.kind == "material" && $0.targetId == materialId && $0.isRunning }) {
            return
        }

        let jobId = UUID().uuidString
        jobs.append(AgentJob(id: jobId, kind: "material", targetId: materialId,
                             title: "资料整理", statusText: "排队中…", isRunning: true, isFailed: false))
        // 先落库 pending：杀进程/锁屏被回收后，下次打开自动续跑，不丢任务
        upsertTask(database: database, kind: "material", targetId: materialId,
                   status: "pending", resultText: "", userNote: "")

        guard UserDefaults.standard.agentEnabled else {
            updateJob(jobId, statusText: "Agent 已关闭", running: false, failed: false)
            upsertTask(database: database, kind: "material", targetId: materialId,
                       status: "skipped", resultText: "Agent 已关闭", userNote: "")
            lastMessage = "Agent 现在是关着的，资料先替你存好了，开了 Agent 再整理。"
            return
        }
        guard UserDefaults.standard.agentAutoOrganize else {
            updateJob(jobId, statusText: "自动整理已关闭", running: false, failed: false)
            upsertTask(database: database, kind: "material", targetId: materialId,
                       status: "skipped", resultText: "自动整理已关闭", userNote: "")
            lastMessage = "自动整理关着呢，资料已保存，需要时在资料页手动点一下整理。"
            return
        }

        let config = AIConfig.load()
        guard config.isConfigured else {
            let msg = "还没配置 AI 密钥，资料已保存，配置后可在资料页重新整理"
            updateJob(jobId, statusText: msg, running: false, failed: true)
            upsertTask(database: database, kind: "material", targetId: materialId,
                       status: "failed", resultText: msg, userNote: "")
            lastMessage = msg
            return
        }

        upsertTask(database: database, kind: "material", targetId: materialId,
                   status: "running", resultText: "", userNote: "", attemptDelta: 1)
        let startedAt = Date()
        DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                             stage: "资料整理开始", model: config.model)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runMaterialJob(jobId: jobId, database: database, materialId: materialId, config: config)
                DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                     stage: "资料整理完成", startedAt: startedAt, model: config.model)
                // 整理完成后自动串联题库+知识库提取，用户不用再手动点建库
                if UserDefaults.standard.agentEnabled && UserDefaults.standard.agentAutoBank {
                    AgentBankCenter.shared.enqueueBuildMaterial(database: database, materialId: materialId)
                }
            } catch is CancellationError {
                self.updateJob(jobId, statusText: "已取消", running: false, failed: false)
                self.upsertTask(database: database, kind: "material", targetId: materialId,
                                status: "skipped", resultText: "已取消", userNote: "")
                DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                     stage: "资料整理取消", startedAt: startedAt, model: config.model)
            } catch {
                let msg = chineseErrorMessage(error)
                self.updateJob(jobId, statusText: msg, running: false, failed: true)
                self.upsertTask(database: database, kind: "material", targetId: materialId,
                                status: "failed", resultText: msg, userNote: "")
                self.lastMessage = msg
                DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                     stage: "资料整理失败", startedAt: startedAt,
                                     model: config.model, error: error)
            }
            self.tasks[jobId] = nil
        }
        tasks[jobId] = task
    }

    func enqueueMistakeAnalysis(database: AppDatabase, mistakeId: String, userNote: String) {
        if jobs.contains(where: { $0.kind == "mistake" && $0.targetId == mistakeId && $0.isRunning }) {
            return
        }

        let jobId = UUID().uuidString
        jobs.append(AgentJob(id: jobId, kind: "mistake", targetId: mistakeId,
                             title: "错题分析", statusText: "排队中…", isRunning: true, isFailed: false))
        upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                   status: "pending", resultText: "", userNote: userNote)

        guard UserDefaults.standard.agentEnabled else {
            updateJob(jobId, statusText: "Agent 已关闭", running: false, failed: false)
            upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                       status: "skipped", resultText: "Agent 已关闭", userNote: userNote)
            lastMessage = "Agent 现在是关着的，错题先存着，开了再分析。"
            return
        }

        let config = AIConfig.load()
        guard config.isConfigured else {
            let msg = "还没配置 AI 密钥，错题已保存，配置后可在错题页重新分析"
            updateJob(jobId, statusText: msg, running: false, failed: true)
            upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                       status: "failed", resultText: msg, userNote: userNote)
            lastMessage = msg
            return
        }

        upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                   status: "running", resultText: "", userNote: userNote, attemptDelta: 1)
        let startedAt = Date()
        DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                             stage: "错题分析开始", model: config.model)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runMistakeJob(jobId: jobId, database: database, mistakeId: mistakeId,
                                             userNote: userNote, config: config)
                DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                     stage: "错题分析完成", startedAt: startedAt, model: config.model)
            } catch is CancellationError {
                self.updateJob(jobId, statusText: "已取消", running: false, failed: false)
                self.upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                                status: "skipped", resultText: "已取消", userNote: userNote)
                DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                     stage: "错题分析取消", startedAt: startedAt, model: config.model)
            } catch {
                let msg = chineseErrorMessage(error)
                self.updateJob(jobId, statusText: msg, running: false, failed: true)
                self.upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                                status: "failed", resultText: msg, userNote: userNote)
                self.lastMessage = msg
                DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                     stage: "错题分析失败", startedAt: startedAt,
                                     model: config.model, error: error)
            }
            self.tasks[jobId] = nil
        }
        tasks[jobId] = task
    }

    func retryJob(database: AppDatabase, job: AgentJob) {
        jobs.removeAll { $0.id == job.id }
        if job.kind == "material" {
            enqueueMaterial(database: database, materialId: job.targetId)
        } else if job.kind == "mistake" {
            // 重试保留学生当时口述的卡点，不丢上下文
            let savedNote: String? = try? database.agentRead { db in
                try String.fetchOne(db, sql: "SELECT userNote FROM agent_tasks WHERE id = ?",
                                    arguments: ["mistake-\(job.targetId)"])
            }
            enqueueMistakeAnalysis(database: database, mistakeId: job.targetId,
                                   userNote: savedNote ?? "")
        }
    }

    /// 打开 App 时续跑上次被杀进程/锁屏打断的任务（pending/running）。
    /// 幂等：整理/分析写入均不覆盖用户已改内容，题库 contentHash 去重，
    /// AI 相同请求走缓存键，不重复入库、不重复扣费。asking 等用户确认，不自动跑。
    func resumePendingTasks(database: AppDatabase) {
        guard !didResumeOnce else { return }
        didResumeOnce = true
        let pending = TaskQueueStore.resumableTasks(database: database)
        guard !pending.isEmpty else { return }
        DiagnosticLog.record(database: database, stage: "任务续跑",
                             message: "发现 \(pending.count) 个未完成任务，自动续跑")
        lastMessage = "上次有 \(pending.count) 个任务没跑完，正在自动续上，不用重复导入。"
        for task in pending {
            switch task.kind {
            case "material":
                enqueueMaterial(database: database, materialId: task.targetId)
            case "mistake":
                enqueueMistakeAnalysis(database: database, mistakeId: task.targetId,
                                       userNote: task.userNote)
            case "bank-material":
                AgentBankCenter.shared.enqueueBuildMaterial(database: database, materialId: task.targetId)
            case "bank":
                AgentBankCenter.shared.enqueueBuildAll(database: database)
            default:
                upsertTask(database: database, kind: task.kind, targetId: task.targetId,
                           status: "skipped", resultText: "未知任务类型，已跳过", userNote: task.userNote)
            }
        }
    }

    func cancelJob(_ id: String, database: AppDatabase? = nil) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        tasks[id]?.cancel()
        tasks[id] = nil
        updateJob(id, statusText: "已取消", running: false, failed: false)
        if let database, job.kind == "material" || job.kind == "mistake" {
            upsertTask(database: database, kind: job.kind, targetId: job.targetId,
                       status: "skipped", resultText: "已取消", userNote: "")
        }
    }

    // MARK: - 资料整理实现

    private func runMaterialJob(jobId: String, database: AppDatabase, materialId: String, config: AIConfig) async throws {
        guard database.dbWriter != nil else { throw AgentError.noDatabase }

        updateJob(jobId, statusText: "读取资料…")
        let fetched: Material? = try database.agentRead { db in try Material.fetchOne(db, key: materialId) }
        guard let material = fetched else { throw AgentError.missingMaterial }
        if Task.isCancelled { throw CancellationError() }

        let pages = database.fetchPages(materialId: materialId)
        var pageBodies: [(page: MaterialPage, text: String)] = []
        for page in pages {
            let corrected = page.correctedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let ocr = page.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = corrected.isEmpty ? ocr : corrected
            if !body.isEmpty {
                pageBodies.append((page, body))
            }
        }
        guard !pageBodies.isEmpty else { throw AgentError.noText }

        var combined = ""
        for item in pageBodies {
            combined += "\n【第\(item.page.pageIndex + 1)页】\n\(item.text)\n"
        }
        if combined.count > 6000 {
            combined = String(combined.prefix(6000))
        }

        updateJob(jobId, statusText: "AI 正在整理 \(pageBodies.count) 页内容…")

        // 阶段2：本地召回候选考点，教辅章节只能映射到候选 ID
        let materialCandidates = KnowledgeTree.candidates(
            database: database, subject: material.subject,
            text: material.title + " " + material.chapter + " " + String(combined.prefix(1500)))
        let materialCandidateText = KnowledgeTree.candidatePromptText(
            database: database, candidates: materialCandidates)

        let systemPrompt = """
        你是一位细致的学习资料整理助手。请只输出一个 JSON 对象，不要输出任何解释，不要使用 markdown 代码块。
        \(FourStagePrompt.recognition)
        \(FourStagePrompt.classification(candidatesText: materialCandidateText, correctionsText: KnowledgeTree.correctionsPrompt(database: database, subject: material.subject)))
        JSON 结构：
        {"chapter":"","grade":"","tags":[],"knowledgePoints":[],"summary":"","mappedNodeIds":[],"cards":[{"title":"","front":"","back":""}],"pages":[{"pageIndex":0,"knowledgePoints":[],"summary":"","examples":"","mappedNodeIds":[]}]}
        要求：
        1. chapter 填教辅自己的章节名，判断不出就留空；grade 填年级，判断不出就留空。
        2. tags 给 3-6 个主题标签；knowledgePoints 给学科知识点。
        3. summary 是 200 字以内的摘要，说清这份资料讲了什么。
        4. cards 最多 3 张复习卡片，front 是问题，back 是答案。
        5. pages 按输入里的【第N页】逐页给出该页知识点、10-40 字小结和典型例题；pageIndex 从 0 开始，第 1 页对应 0。
        6. mappedNodeIds 是这份教辅章节映射到课标主树的节点 ID，只能从候选 ID 里选（最多 5 个），无合适填 []；每页 mappedNodeIds 同理（最多 3 个）。
        \(FourStagePrompt.validation)
        """

        let userPrompt = """
        资料标题：\(material.title)
        科目：\(material.subject.rawValue)
        年级：\(material.grade)
        现有章节：\(material.chapter)
        页数：\(pages.count)

        【逐页文本】
        \(combined)
        """

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: userPrompt)
        ]

        var buffer = ""
        let stream = AIService.streamChat(config: config,
                                         messages: messages,
                                         purpose: "agent-tag-summary",
                                         contextId: materialId,
                                         useCache: true,
                                         database: database,
                                         maxTokens: 3000)
        for try await event in stream {
            if Task.isCancelled { throw CancellationError() }
            switch event {
            case .delta(let delta):
                buffer += delta
            case .finished:
                break
            }
        }
        if Task.isCancelled { throw CancellationError() }

        updateJob(jobId, statusText: "写入章节、标签与页面索引…")

        var draft = AgentJSON.decode(MaterialOrganizeDraft.self, from: buffer)
        if draft == nil {
            // S00：首次解析失败先落记录再重试，首次原因不被重试结果覆盖
            DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                 stage: "资料整理首次解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: buffer)
            // 降级重试一次：明确要求只输出 JSON，不走缓存
            updateJob(jobId, statusText: "AI 返回格式不对，正在重试…")
            var retryBuffer = ""
            let retryStream = AIService.streamChat(config: config,
                messages: messages + [AIChatMessage(role: .user, text: "上次输出不是合法 JSON。请重新输出，只输出一个合法 JSON 对象，不要代码块，不要任何解释，字段缺失就留空。")],
                purpose: "agent-tag-summary", contextId: materialId, useCache: false,
                database: database, maxTokens: 3000)
            for try await event in retryStream {
                if Task.isCancelled { throw CancellationError() }
                if case .delta(let d) = event { retryBuffer += d }
            }
            draft = AgentJSON.decode(MaterialOrganizeDraft.self, from: retryBuffer)
        }
        guard let draft else {
            DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                 stage: "资料整理解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: buffer)
            throw AgentError.parseFailed
        }
        // 业务校验：字段全空说明 AI 没真正整理，按失败处理可重试，不静默写空结果
        let hasContent = AgentJSON.isNonEmpty(draft.summary) || AgentJSON.isNonEmpty(draft.chapter)
            || !AgentJSON.cleanedStrings(draft.tags + draft.knowledgePoints).isEmpty
            || !draft.pages.isEmpty || !draft.cards.isEmpty
        guard hasContent else {
            DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                 stage: "资料整理校验失败", model: config.model,
                                 errorType: "emptyDraft", snippet: buffer)
            throw AgentError.parseFailed
        }

        // 1. 更新资料
        var updated = material
        if updated.chapter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let chapter = draft.chapter?.trimmingCharacters(in: .whitespacesAndNewlines),
           !chapter.isEmpty {
            updated.chapter = chapter
        }
        if updated.grade.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let grade = draft.grade?.trimmingCharacters(in: .whitespacesAndNewlines),
           !grade.isEmpty {
            updated.grade = grade
        }

        var mergedTags = updated.tags
        var seenTags = Set(mergedTags.map { $0.lowercased() })
        for raw in draft.tags + draft.knowledgePoints {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            let key = tag.lowercased()
            if seenTags.contains(key) { continue }
            seenTags.insert(key)
            mergedTags.append(tag)
        }
        updated.tagsJSON = Self.encodeStringArray(mergedTags)

        if updated.agentSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let summary = draft.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            updated.agentSummary = summary
        }
        // 阶段2：映射 ID 业务校验（必须在候选内且真实存在），本地匹配兜底
        let candidateIdSet = Set(materialCandidates.map { $0.id })
        var mappedIds = draft.mappedNodeIds.filter {
            candidateIdSet.contains($0) && KnowledgeTree.nodeExists(database: database, id: $0)
        }
        if mappedIds.isEmpty {
            let local = KnowledgeTree.localMapNode(
                database: database, subject: material.subject,
                text: material.title + " " + (draft.chapter ?? "") + " " + (draft.summary ?? ""),
                knowledgePoints: draft.knowledgePoints)
            if !local.isEmpty { mappedIds = [local] }
        }
        var mergedMapped = updated.mappedNodeIds
        for id in mappedIds.prefix(5) where !mergedMapped.contains(id) {
            mergedMapped.append(id)
        }
        updated.mappedNodeIds = mergedMapped
        updated.agentOrganizedAt = Date()
        try database.updateMaterial(updated)

        // 2. 逐页索引
        var pageByIndex: [Int: MaterialPage] = [:]
        for page in pages where pageByIndex[page.pageIndex] == nil {
            pageByIndex[page.pageIndex] = page
        }

        // S23：页码引用校验——不存在的页丢弃并记录；同页合并；每页都有明确状态
        // （done 有知识点 / empty 无学习知识点如目录版权页 / missing 未处理），50/50 全覆盖。
        let validation = PageMapCore.validate(
            drafts: draft.pages.map {
                PageMapDraftInput(pageIndex: $0.pageIndex, knowledgePoints: $0.knowledgePoints,
                                  summary: $0.summary ?? "", examples: $0.examples ?? "")
            },
            validIndexes: Set(pageByIndex.keys))
        if !validation.droppedReasons.isEmpty {
            DiagnosticLog.record(database: database, taskId: "material-\(materialId)",
                                 stage: "逐页地图丢弃不存在页码", model: config.model,
                                 errorType: "invalidPageRef",
                                 message: validation.droppedReasons.joined(separator: "；"))
        }
        var mappedByPage: [Int: [String]] = [:]
        for pageDraft in draft.pages {
            guard let index = pageDraft.pageIndex, pageByIndex[index] != nil else { continue }
            let valid = pageDraft.mappedNodeIds.filter {
                candidateIdSet.contains($0) && KnowledgeTree.nodeExists(database: database, id: $0)
            }
            for id in valid where !(mappedByPage[index] ?? []).contains(id) {
                mappedByPage[index, default: []].append(id)
            }
        }
        let keptByIndex = Dictionary(uniqueKeysWithValues: validation.kept.map { ($0.pageIndex, $0) })
        // 重跑保护：本次未覆盖到的页保留旧地图，不把已完成的页降级成未处理
        let existingByIndex: [Int: AgentPageIndex] = Dictionary(
            ((try? database.agentRead { db in
                try AgentPageIndex.fetchAll(db, sql: "SELECT * FROM agent_page_index WHERE materialId = ?",
                                            arguments: [materialId])
            }) ?? []).map { ($0.pageIndex, $0) },
            uniquingKeysWith: { first, _ in first })
        var indexRecords: [AgentPageIndex] = []
        for realPage in pageByIndex.values.sorted(by: { $0.pageIndex < $1.pageIndex }) {
            if keptByIndex[realPage.pageIndex] == nil,
               let existing = existingByIndex[realPage.pageIndex],
               existing.pageId == realPage.id,
               existing.mapStatus == PageMapStatus.done.rawValue
                || existing.mapStatus == PageMapStatus.empty.rawValue {
                indexRecords.append(existing)
                continue
            }
            let kept = keptByIndex[realPage.pageIndex]
            var record = AgentPageIndex(
                id: "\(materialId)-\(realPage.id)",
                materialId: materialId,
                pageId: realPage.id,
                pageIndex: realPage.pageIndex,
                knowledgePointsJSON: Self.encodeStringArray(kept?.knowledgePoints ?? []),
                summary: kept?.summary ?? "",
                examplesText: kept?.examples ?? "",
                updatedAt: Date()
            )
            record.mappedNodeIdsJSON = KnowledgeTree.encodeIds(Array((mappedByPage[realPage.pageIndex] ?? []).prefix(3)))
            record.mapStatus = (kept?.status ?? .missing).rawValue
            indexRecords.append(record)
        }

        try database.agentWrite { db in
            try db.execute(sql: "DELETE FROM agent_page_index WHERE materialId = ?", arguments: [materialId])
            for record in indexRecords {
                try record.insert(db)
            }
        }

        if Task.isCancelled { throw CancellationError() }

        // 3. 知识卡
        updateJob(jobId, statusText: "生成知识卡…")
        let existingCards: [KnowledgeCard] = (try? database.agentRead { db -> [KnowledgeCard] in try KnowledgeCard.fetchAll(db) }) ?? []
        var existingTitles = Set(existingCards.filter { $0.sourceMaterialId == materialId }.map { $0.title })

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        var createdCount = 0

        for cardDraft in draft.cards.prefix(3) {
            if Task.isCancelled { throw CancellationError() }
            let title = cardDraft.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let front = (cardDraft.front ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let back = (cardDraft.back ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !front.isEmpty, !back.isEmpty else { continue }
            if existingTitles.contains(title) { continue }

            var card = KnowledgeCard(
                id: UUID().uuidString,
                subjectRaw: material.subjectRaw,
                title: title,
                front: front,
                back: back + "\n\n— Agent 自动整理草稿，可改可删",
                knowledgePointsJSON: Self.encodeStringArray(draft.knowledgePoints),
                sourceMaterialId: materialId,
                sourcePageId: nil,
                sourceMistakeId: nil
            )
            card.nextReviewDate = tomorrow
            do {
                try database.saveKnowledgeCard(card)
                existingTitles.insert(title)
                createdCount += 1
            } catch {
                continue
            }
        }

        let summaryText = draft.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        upsertTask(database: database, kind: "material", targetId: materialId,
                   status: "done", resultText: summaryText, userNote: "")
        updateJob(jobId, statusText: "已整理完成", running: false, failed: false)
        database.bumpDataVersion()

        var parts: [String] = ["《\(material.title)》整理好了"]
        if !draft.knowledgePoints.isEmpty {
            parts.append("知识点：\(draft.knowledgePoints.prefix(3).joined(separator: "、"))")
        }
        if createdCount > 0 {
            parts.append("顺手出了 \(createdCount) 张卡片，明天开始复习")
        }
        lastMessage = parts.joined(separator: "，")
    }

    // MARK: - 错题分析实现

    private func runMistakeJob(jobId: String, database: AppDatabase, mistakeId: String,
                               userNote: String, config: AIConfig) async throws {
        guard database.dbWriter != nil else { throw AgentError.noDatabase }

        updateJob(jobId, statusText: "读取错题…")
        guard let mistake = database.fetchMistake(id: mistakeId) else { throw AgentError.missingMistake }
        if Task.isCancelled { throw CancellationError() }

        var fileName = mistake.imagePath
        if fileName.isEmpty { fileName = mistake.cleanImagePath }
        var imageData: Data?
        if !fileName.isEmpty {
            imageData = ImageStore.loadData(fileName: fileName)
        }

        updateJob(jobId, statusText: "翻你的资料找对应页…")

        var queryParts: [String] = []
        let questionText = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !questionText.isEmpty { queryParts.append(questionText) }
        queryParts.append(contentsOf: mistake.knowledgePoints)
        if mistake.knowledgePoints.isEmpty {
            queryParts.append(mistake.subject.rawValue)
        }
        let query = queryParts.joined(separator: " ")
        let chunks = database.retrieveMaterialChunks(query: query,
                                                     subject: mistake.subject,
                                                     materialId: nil,
                                                     limit: 4)

        var chunkSection = ""
        if chunks.isEmpty {
            chunkSection = "（本次没有在你的资料里检索到相关页面，讲解时不要编造出处，可以直说资料里没找到对应页。）"
        } else {
            var lines: [String] = []
            for chunk in chunks {
                lines.append("[\(chunk.id)]《\(chunk.materialTitle)》第\(chunk.pageNumber)页\n\(chunk.text)")
            }
            chunkSection = lines.joined(separator: "\n\n")
        }

        // 阶段2：分类前本地召回候选考点 top20，AI 只能从候选 ID 选主/次考点
        let mistakeCandidates = KnowledgeTree.candidates(
            database: database, subject: mistake.subject,
            text: questionText + " " + mistake.chapter,
            knowledgePoints: mistake.knowledgePoints)
        let mistakeCandidateText = KnowledgeTree.candidatePromptText(
            database: database, candidates: mistakeCandidates)

        let systemPrompt = """
        你是一位耐心的中学老师，正在帮学生复盘一道错题。请只输出一个 JSON 对象，不要输出任何解释，不要使用 markdown 代码块。
        \(FourStagePrompt.recognition)
        \(FourStagePrompt.classification(candidatesText: mistakeCandidateText, correctionsText: KnowledgeTree.correctionsPrompt(database: database, subject: mistake.subject, queryText: questionText + " " + mistake.knowledgePoints.joined(separator: " "))))
        \(FourStagePrompt.explanation)
        \(FourStagePrompt.validation)
        \(FourStagePrompt.errorReasonRule)
        JSON 结构：
        {"questionText":"","myProcess":"","subject":"六科之一","questionType":"题型枚举之一","difficulty":3,"primaryNodeId":"候选ID或unmatched","secondaryNodeIds":[],"errorReason":"错因枚举之一","classifyConfidence":0.8,"needAskErrorReason":false,"askQuestion":"","knowledgePoints":[],"correctAnswer":"","explanation":"","pitfalls":"易错点提示","methods":[{"name":"常规解法","steps":""},{"name":"巧解/另一种角度","steps":""}],"reflection":"","unclear":false,"sourceRefs":[{"chunkId":"S1","knowledgePoint":""}]}
        要求：
        1. 先读图片里的题干、选项、学生的笔迹和解题过程，提取到 questionText 和 myProcess。看不清的地方直接标 unknown 并把 unclear 设为 true，绝对不要编造题目内容；印刷题干、学生笔迹、教师批注分开标注。
        2. subject 只能是语文/数学/英语/物理/化学/生物之一；questionType 只能是：\(QuestionTypeOptions.all.joined(separator: "、"))；difficulty 填 1-5 整数（1最易5最难）。
        3. errorReason 只能是这些之一：\(ErrorReason.allCases.map { $0.rawValue }.joined(separator: "、"))。无作答过程不武断，先提问（见错因规则）。classifyConfidence 填 0-1 小数，表示科目/题型/主考点分类的把握；拿不准就填低分（<0.6 会标未确定让用户改），不要硬装确定。
        4. knowledgePoints 给 1-4 个知识点，并与主考点路径保持一致。
        5. explanation 是标准解析，讲清正确思路并包含验算步骤；pitfalls 单独写易错点提示；公式用 LaTeX（$...$ 或 $$...$$）。
        6. methods 至少给两种解法，steps 换行分步写清楚。
        7. reflection 写一句针对这次的具体提醒，不要空泛。
        8. 如果提供了资料片段，讲解时结合对应页内容，并在相关句子末尾用 [S1] 这样的标记注明出处；sourceRefs 里只填真正用到的 chunkId 和对应知识点。资料片段和本题无关就不要硬扯，也不要编造出处。
        """

        var userPrompt = """
        【学生背景】
        - 科目：\(mistake.subject.rawValue)
        - 年级：\(mistake.grade)
        - 章节：\(mistake.chapter)
        - 学生口述当时的想法 / 卡住的地方：\(userNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（没写）" : userNote)
        - 当前错因标记：\(mistake.errorReason.rawValue)
        - 已有知识点：\(mistake.knowledgePoints.isEmpty ? "（暂无）" : mistake.knowledgePoints.joined(separator: "、"))

        【资料片段】
        \(chunkSection)

        【当前题目文本（可能为空）】
        \(questionText.isEmpty ? "（暂无，请看图片）" : questionText)
        """

        if userNote.count > 2000 {
            userPrompt = String(userPrompt.prefix(20000))
        }

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: userPrompt, imageData: imageData)
        ]

        updateJob(jobId, statusText: "AI 正在分析这道题…")

        var buffer = ""
        let stream = AIService.streamChat(config: config,
                                         messages: messages,
                                         purpose: "agent-mistake-analysis",
                                         contextId: mistakeId,
                                         useCache: true,
                                         database: database,
                                         maxTokens: 3000,
                                         forceStrongModel: true)
        for try await event in stream {
            if Task.isCancelled { throw CancellationError() }
            switch event {
            case .delta(let delta):
                buffer += delta
            case .finished:
                break
            }
        }
        if Task.isCancelled { throw CancellationError() }

        var draft = AgentJSON.decode(MistakeAnalysisDraft.self, from: buffer)
        if draft == nil {
            // S00：首次解析失败先落记录再重试，首次原因不被重试结果覆盖
            DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                 stage: "错题分析首次解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: buffer)
            updateJob(jobId, statusText: "AI 返回格式不对，正在重试…")
            var retryBuffer = ""
            let retryStream = AIService.streamChat(config: config,
                messages: messages + [AIChatMessage(role: .user, text: "上次输出不是合法 JSON。请重新输出，只输出一个合法 JSON 对象，不要代码块，不要任何解释。")],
                purpose: "agent-mistake-analysis", contextId: mistakeId, useCache: false,
                database: database, maxTokens: 3000, forceStrongModel: true)
            for try await event in retryStream {
                if Task.isCancelled { throw CancellationError() }
                if case .delta(let d) = event { retryBuffer += d }
            }
            draft = AgentJSON.decode(MistakeAnalysisDraft.self, from: retryBuffer)
        }
        guard let draft else {
            DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                 stage: "错题分析解析失败", model: config.model,
                                 errorType: "parseFailed", snippet: buffer)
            throw AgentError.parseFailed
        }
        // 业务校验：非 unclear 时必须有讲解/答案/解法之一，否则按失败可重试，不写空分析
        if !draft.unclear {
            let hasAnalysis = AgentJSON.isNonEmpty(draft.explanation)
                || AgentJSON.isNonEmpty(draft.correctAnswer)
                || draft.methods.contains { AgentJSON.isNonEmpty($0.steps) }
            guard hasAnalysis else {
                DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                     stage: "错题分析校验失败", model: config.model,
                                     errorType: "emptyDraft", snippet: buffer)
                throw AgentError.parseFailed
            }
            if let raw = draft.errorReason, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               ErrorReason(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) == nil {
                DiagnosticLog.record(database: database, taskId: "mistake-\(mistakeId)",
                                     stage: "错题分析错因不合法已忽略", model: config.model,
                                     errorType: "invalidErrorReason", snippet: raw)
            }
        }

        updateJob(jobId, statusText: "写回错题本…")

        var updated = mistake
        let isUnclear = draft.unclear
        // S07：用户纠正过的字段，重新分析不得擅自覆盖
        let corrected = KnowledgeTree.correctedFields(database: database, entityKind: "mistake", entityId: mistakeId)

        if !corrected.contains("题干"),
           updated.questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let q = draft.questionText?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            updated.questionText = q
        }
        if updated.myProcessText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let p = draft.myProcess?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            updated.myProcessText = p
        }
        if !isUnclear, !corrected.contains("答案"),
           updated.correctAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let c = draft.correctAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            updated.correctAnswer = c
        }

        // S07：无过程不武断错因——无证据标「待确认」不直接认定；用户已确认/纠正过的错因不覆盖
        let hasProcessEvidence = !userNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !updated.myProcessText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let reasonLocked = corrected.contains("错因") || updated.errorReasonState == "已确认"
        if let raw = draft.errorReason?.trimmingCharacters(in: .whitespacesAndNewlines),
           let reason = ErrorReason(rawValue: raw), !reasonLocked {
            if draft.needAskErrorReason && !hasProcessEvidence {
                updated.errorReasonState = "待确认"
            } else if updated.errorReason == .other || hasProcessEvidence {
                updated.errorReasonRaw = reason.rawValue
                // AI 提出的错因只是候选，等用户确认或修改
                updated.errorReasonState = "待确认"
            }
        } else if draft.needAskErrorReason && !hasProcessEvidence && !reasonLocked {
            updated.errorReasonState = "待确认"
        }
        if draft.needAskErrorReason && !hasProcessEvidence,
           let ask = draft.askQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !ask.isEmpty,
           updated.reflection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.reflection = "先问你一句：\(ask)"
        }

        // S06：科目/题型/难度/主次考点+置信度（候选 ID 校验，unmatched 进待归类，
        // 低置信标未确定）；S07：用户纠正过的字段不覆盖，未纠正的可随重分析更新
        if let rawSubject = draft.subject?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsedSubject = Subject(rawValue: rawSubject),
           parsedSubject != updated.subject, !corrected.contains("科目"),
           updated.knowledgePoints.isEmpty && updated.chapter.isEmpty {
            // 用户没填章节/知识点时才采纳 AI 科目判断，不覆盖用户明确选择
            updated.subjectRaw = parsedSubject.rawValue
        }
        // 手动录入/已确认的值不被重分析覆盖：仅空字段或 AI 待核验状态才允许更新
        let aiOwned = updated.verifyStatus == VerifyStatus.pending.rawValue
        let parsedType = QuestionTypeOptions.normalized(draft.questionType)
        if !parsedType.isEmpty && !corrected.contains("题型")
            && (updated.questionType.isEmpty || aiOwned) {
            updated.questionType = parsedType
        }
        if let difficulty = draft.difficulty, !corrected.contains("难度")
            && (updated.difficulty == 0 || aiOwned) {
            updated.difficulty = min(5, max(1, difficulty))
        }
        if !isUnclear && !corrected.contains("主考点") {
            let validated = KnowledgeTree.validated(
                database: database, primary: draft.primaryNodeId,
                secondary: draft.secondaryNodeIds, candidates: mistakeCandidates)
            var primaryFromAI = false
            if !validated.primary.isEmpty
                && (updated.primaryNodeId.isEmpty || aiOwned) {
                updated.primaryNodeId = validated.primary
                updated.secondaryNodeIds = validated.secondary
                primaryFromAI = true
            } else if updated.primaryNodeId.isEmpty {
                updated.secondaryNodeIds = []
            }
            // 手动/已确认主考点保留其状态与置信度，不被 AI 低置信重跑退回未确定
            if primaryFromAI || updated.primaryNodeId.isEmpty {
                let verdict = ClassifyCore.state(primaryId: updated.primaryNodeId,
                                                 confidence: draft.classifyConfidence)
                updated.classifyState = verdict.state
                updated.classifyConfidence = verdict.confidence
            }
        }
        if !isUnclear, let pitfalls = draft.pitfalls?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pitfalls.isEmpty, updated.pitfallsText.isEmpty {
            updated.pitfallsText = pitfalls
        }

        if !draft.knowledgePoints.isEmpty && !corrected.contains("知识点") {
            var current = (try? JSONDecoder().decode([String].self, from: Data(updated.knowledgePointsJSON.utf8))) ?? []
            var seen = Set(current.map { $0.lowercased() })
            for raw in draft.knowledgePoints {
                let point = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !point.isEmpty else { continue }
                let key = point.lowercased()
                if seen.contains(key) { continue }
                seen.insert(key)
                current.append(point)
            }
            updated.knowledgePointsJSON = Self.encodeStringArray(current)
        }

        if !isUnclear, !corrected.contains("解析"),
           let explanation = draft.explanation?.trimmingCharacters(in: .whitespacesAndNewlines), !explanation.isEmpty {
            let marker = "【Agent 分析 · AI 生成】"
            let existing = updated.explanationText.trimmingCharacters(in: .whitespacesAndNewlines)
            if existing.isEmpty {
                updated.explanationText = marker + "\n" + explanation
            } else if !updated.explanationText.contains(marker) {
                updated.explanationText += "\n\n———\n" + marker + "\n" + explanation
            }
        }

        if !isUnclear, !draft.methods.isEmpty {
            var block = "【多解法 · AI 生成】\n"
            for method in draft.methods {
                let name = method.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let steps = method.steps?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !name.isEmpty || !steps.isEmpty else { continue }
                block += "## \(name.isEmpty ? "解法" : name)\n\(steps)\n\n"
            }
            let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > "【多解法 · AI 生成】".count {
                updated.solutionMethodsText = trimmed
            }
        }

        if updated.reflection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let reflection = draft.reflection?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reflection.isEmpty, !isUnclear {
            updated.reflection = reflection
        }

        if !isUnclear, !draft.sourceRefs.isEmpty {
            var refs = (try? JSONDecoder().decode([AgentSourceRef].self, from: Data(updated.agentSourceRefsJSON.utf8))) ?? []
            var seenKeys = Set(refs.map { $0.id })
            for sourceRef in draft.sourceRefs {
                guard let chunkId = sourceRef.chunkId?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let chunk = chunks.first(where: { $0.id == chunkId }) else { continue }
                let ref = AgentSourceRef(materialId: chunk.materialId,
                                         materialTitle: chunk.materialTitle,
                                         pageId: chunk.pageId,
                                         pageIndex: max(0, chunk.pageNumber - 1),
                                         knowledgePoint: sourceRef.knowledgePoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                if seenKeys.contains(ref.id) { continue }
                seenKeys.insert(ref.id)
                refs.append(ref)
            }
            if let encoded = try? JSONEncoder().encode(refs),
               let json = String(data: encoded, encoding: .utf8) {
                updated.agentSourceRefsJSON = json
            }
        }

        // 阶段2：AI 解析默认待核验（用户已纠错的不降级）；看不清不改状态
        if !isUnclear && updated.verifyStatus != VerifyStatus.corrected.rawValue {
            updated.verifyStatus = VerifyStatus.pending.rawValue
        }
        updated.agentAnalyzedAt = Date()
        if updated.reviewCount == 0 {
            updated.intervalDays = 1
            updated.nextReviewDate = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        }

        try database.updateMistake(updated)
        _ = refreshProfile(database: database)
        database.bumpDataVersion()

        upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                   status: "done", resultText: isUnclear ? "unclear" : (draft.explanation ?? ""), userNote: userNote)
        updateJob(jobId, statusText: isUnclear ? "看不太清，需要重拍" : "分析完成",
                  running: false, failed: false)

        if isUnclear {
            lastMessage = "这道题图片有几处看不清，我不敢乱写。麻烦重拍一张清楚的，题目和你的解题过程都要拍到。"
        } else {
            var parts: [String] = ["这道题分析完了"]
            if let reason = draft.errorReason?.trimmingCharacters(in: .whitespacesAndNewlines),
               ErrorReason(rawValue: reason) != nil {
                parts.append("错因看起来是「\(reason)」")
            }
            if !draft.knowledgePoints.isEmpty {
                parts.append("知识点：\(draft.knowledgePoints.prefix(3).joined(separator: "、"))")
            }
            if updated.classifyState == "待归类" {
                parts.append("考点没对上课标树，已放进待归类，你可在详情里校正")
            } else if updated.classifyState == "未确定" {
                parts.append("分类把握不大，已标未确定，你可在详情里校正")
            }
            if updated.errorReasonState == "待确认" {
                parts.append("错因先标待确认，你确认或改一下")
            }
            if updated.verifyStatus == VerifyStatus.pending.rawValue {
                parts.append("解析标了待核验，确认无误后在详情点确认")
            }
            if !chunks.isEmpty && !draft.sourceRefs.isEmpty {
                parts.append("讲解里标了 [S1] 这类来源，对着资料看更直观")
            } else if chunks.isEmpty {
                parts.append("你资料里没找到对应页，我按通用思路讲的")
            }
            lastMessage = parts.joined(separator: "，")
        }
    }

    // MARK: - Profile

    @discardableResult
    func refreshProfile(database: AppDatabase) -> AgentProfile {
        var profile = AgentProfile()
        let stats = database.knowledgePointStats(subject: nil)

        let sortedWeak = stats.sorted {
            if $0.weaknessScore == $1.weaknessScore { return $0.mistakeCount > $1.mistakeCount }
            return $0.weaknessScore > $1.weaknessScore
        }
        profile.weakPoints = sortedWeak.prefix(5).map { $0.name }

        let mistakes: [Mistake] = (try? database.agentRead { db -> [Mistake] in try Mistake.fetchAll(db) }) ?? []

        var reasonCounts: [String: Int] = [:]
        for mistake in mistakes {
            let key = ErrorReason(rawValue: mistake.errorReasonRaw)?.rawValue ?? mistake.errorReasonRaw
            guard !key.isEmpty else { continue }
            reasonCounts[key, default: 0] += 1
        }
        profile.errorReasonTop = reasonCounts.sorted { $0.value > $1.value }.prefix(3).map { $0.key }

        var subjectNotMastered: [String: Int] = [:]
        for stat in stats {
            subjectNotMastered[stat.subjectRaw, default: 0] += stat.notMasteredCount
        }
        profile.weakSubjects = subjectNotMastered
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { $0.key }

        profile.dueCount = database.dueMistakes().count
        profile.streak = database.streakDays()

        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        profile.reviewedToday = mistakes.filter { mistake in
            guard let date = mistake.lastReviewDate else { return false }
            return date >= startOfToday
        }.count

        if profile.dueCount == 0 {
            profile.reviewCompletionText = "今天到期的都清完了"
        } else {
            profile.reviewCompletionText = "今天还有 \(profile.dueCount) 道到期没复习"
        }

        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let lastSeven = mistakes.filter { ($0.lastReviewDate ?? .distantPast) >= sevenDaysAgo }.count
        if lastSeven == 0 {
            profile.rhythmText = "最近七天一次都没复习，节奏有点断了"
        } else if lastSeven < 5 {
            profile.rhythmText = "最近七天复习了 \(lastSeven) 次，节奏偏松"
        } else {
            profile.rhythmText = "最近七天复习了 \(lastSeven) 次，节奏挺稳"
        }

        var sentences: [String] = []
        if let topReason = profile.errorReasonTop.first {
            sentences.append("错题里「\(topReason)」出现最多")
        }
        if !profile.weakPoints.isEmpty {
            sentences.append("最该盯的是 \(profile.weakPoints.prefix(3).joined(separator: "、"))")
        }
        if !profile.weakSubjects.isEmpty {
            sentences.append("\(profile.weakSubjects.joined(separator: "、"))还没吃透")
        }
        sentences.append(profile.reviewCompletionText)
        sentences.append(profile.rhythmText)
        // 阶段2：简报区分待核验/待归类，不混进掌握度判断
        let pending = KnowledgeTree.pendingCounts(database: database)
        let pendingTotal = pending.mistakes + pending.bank + pending.knowledge
        if pendingTotal > 0 {
            sentences.append("另有 \(pendingTotal) 条 AI 内容待你核验（错题 \(pending.mistakes)、题库 \(pending.bank)、知识库 \(pending.knowledge)），没确认前不算进掌握度")
        }
        if pending.unmatched > 0 {
            sentences.append("\(pending.unmatched) 道题还没归类到考点，可在错题页一键预览重分类")
        }
        profile.summaryText = "我扫了眼你最近的记录：" + sentences.joined(separator: "；") + "。别攒着，一天消化一点就够。"
        profile.updatedAt = Date()

        if database.dbWriter != nil,
           let encoded = try? JSONEncoder().encode(profile),
           let json = String(data: encoded, encoding: .utf8) {
            try? database.agentWrite { db in
                try db.execute(
                    sql: "INSERT OR REPLACE INTO agent_profile (id, profileJSON, summaryText, updatedAt) VALUES (?, ?, ?, ?)",
                    arguments: ["main", json, profile.summaryText, profile.updatedAt]
                )
            }
        }

        return profile
    }

    func profileContext(database: AppDatabase) -> String {
        var summary = ""
        if let row = try? database.agentRead({ db in
            try Row.fetchOne(db, sql: "SELECT summaryText FROM agent_profile WHERE id = 'main'")
        }) {
            summary = (row["summaryText"] as? String) ?? ""
        }
        if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            summary = refreshProfile(database: database).summaryText
        }

        var lines: [String] = []
        lines.append("【贴身学习助手掌握的情况】")
        lines.append(summary)
        lines.append("")
        lines.append("讲题时请照顾上面这些薄弱点：多回扣对应知识点，别用学生还没学过的方法，能举个他已经错过的例子更好；语气像坐在旁边帮他，不要居高临下地说教。")
        return lines.joined(separator: "\n")
    }

    // MARK: - agent_tasks

    func pendingAskCount(database: AppDatabase) -> Int {
        let count = try? database.agentRead { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM agent_tasks WHERE status = 'asking'")
        }
        return (count ?? 0) ?? 0
    }

    func markAsking(database: AppDatabase, mistakeId: String) {
        upsertTask(database: database, kind: "mistake", targetId: mistakeId,
                   status: "asking", resultText: "", userNote: "")
    }

    // MARK: - 内部工具

    private func updateJob(_ id: String, statusText: String? = nil, running: Bool? = nil, failed: Bool? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if let statusText { jobs[index].statusText = statusText }
        if let running { jobs[index].isRunning = running }
        if let failed { jobs[index].isFailed = failed }
    }

    private func upsertTask(database: AppDatabase, kind: String, targetId: String,
                            status: String, resultText: String, userNote: String,
                            attemptDelta: Int = 0) {
        TaskQueueStore.upsert(database: database, kind: kind, targetId: targetId,
                              status: status, resultText: resultText, userNote: userNote,
                              attemptDelta: attemptDelta)
    }

    private static func encodeStringArray(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
}
extension AppDatabase {
    /// 同步读（在同步函数内调用 GRDB，避免 async 上下文误选异步重载）
    func agentRead<T>(_ block: (Database) throws -> T) throws -> T {
        guard let dbWriter else { throw AgentError.noDatabase }
        return try dbWriter.read(block)
    }
    func agentWrite<T>(_ block: (Database) throws -> T) throws -> T {
        guard let dbWriter else { throw AgentError.noDatabase }
        return try dbWriter.write(block)
    }
}
