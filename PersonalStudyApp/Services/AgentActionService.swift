import Foundation
import GRDB
import UserNotifications

extension UserDefaults {
    var agentBriefing: Bool {
        get {
            if object(forKey: AgentSettingsKeys.briefing) == nil { return true }
            return bool(forKey: AgentSettingsKeys.briefing)
        }
        set { set(newValue, forKey: AgentSettingsKeys.briefing) }
    }

    var agentProactiveReminder: Bool {
        get {
            if object(forKey: AgentSettingsKeys.proactiveReminder) == nil { return true }
            return bool(forKey: AgentSettingsKeys.proactiveReminder)
        }
        set { set(newValue, forKey: AgentSettingsKeys.proactiveReminder) }
    }

    var reviewDailyLimit: Int {
        get {
            let v = integer(forKey: ReviewSettingsKeys.dailyLimit)
            return v > 0 ? v : 10
        }
        set { set(newValue, forKey: ReviewSettingsKeys.dailyLimit) }
    }
}

struct AgentPlannedAction: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var type: String
    var subject: String
    var title: String
    var front: String
    var back: String
    var days: Int
    var count: Int
    var detail: String

    init(id: String = UUID().uuidString,
         type: String,
         subject: String = "",
         title: String = "",
         front: String = "",
         back: String = "",
         days: Int = 7,
         count: Int = 10,
         detail: String = "") {
        self.id = id
        self.type = type
        self.subject = subject
        self.title = title
        self.front = front
        self.back = back
        self.days = days
        self.count = count
        self.detail = detail
    }

    var describe: String {
        switch type {
        case "organize_subject":
            let s = subject.isEmpty ? "各科" : subject
            return "整理 \(s) 错题（最多 5 道）"
        case "special_practice":
            let s = subject.isEmpty ? "薄弱" : subject
            let c = count > 0 ? count : 10
            return "安排 \(c) 道 \(s) 专项练习"
        case "create_card":
            let t = title.isEmpty ? front : title
            return "生成知识卡片：\(t.isEmpty ? "新卡片" : t)"
        case "exam_plan":
            let t = title.isEmpty ? "考试" : title
            return "创建考试计划：\(t)（\(max(days, 1)) 天后）"
        case "set_daily_limit":
            let c = min(50, max(1, count > 0 ? count : 10))
            return "把每日复习量设为 \(c) 道"
        case "summarize":
            return "总结学习情况"
        default:
            return detail.isEmpty ? type : detail
        }
    }
}

enum AgentActionService {

    enum PlanError: LocalizedError {
        case notConfigured
        case emptyResponse

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "还没有配置 AI，请先在设置里填写 API Key。"
            case .emptyResponse:
                return "Sage 没有给出可用的回复，请稍后再试。"
            }
        }
    }

    // MARK: - Plan

    @MainActor
    static func plan(database: AppDatabase, userText: String) async throws -> (reply: String, actions: [AgentPlannedAction]) {
        let config = AIConfig.load()
        guard config.isConfigured else {
            throw PlanError.notConfigured
        }

        let systemPrompt = """
        你是 Sage，一个贴身的 iOS 学习助手。你要把用户的学习需求拆成可执行的结构化动作。

        只输出一个 JSON 对象，不要多余文字、不要 markdown 代码块。格式：
        {"reply":"给用户的中文回复","actions":[{"type":"organize_subject|special_practice|create_card|exam_plan|set_daily_limit|summarize","subject":"","title":"","front":"","back":"","days":7,"count":10,"detail":""}]}

        字段规则：
        - type 必须是上面 6 种之一。
        - subject 用中文科目名：语文、数学、英语、物理、化学、生物。不确定时留空。
        - organize_subject：整理某科未分析错题（最多 5 道）。
        - special_practice：把某科未掌握错题调到今天专项练习，count 默认 10。
        - create_card：生成知识卡片，需要 title、front、back、subject。
        - exam_plan：创建考试计划，title 为考试名，days 为几天后，subject 可空。
        - set_daily_limit：把每日复习量设为 count（1-50）。
        - summarize：总结学习情况，只读。
        - 如果用户需求超出能力，actions 留空数组，在 reply 里解释。
        - reply 要简短、口语化、有 Sage 的口吻。
        """

        let profileContext = AgentCenter.shared.profileContext(database: database)
        let overview = buildOverview(database: database)

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: "我的学习画像：\(profileContext)\n本地概况：\(overview)\n\n用户需求：\(userText)")
        ]

        let stream = AIService.streamChat(
            config: config,
            messages: messages,
            purpose: "agent-action-plan",
            contextId: "agent-action-plan",
            useCache: false,
            database: database,
            maxTokens: 1500,
            forceStrongModel: false
        )

        var buffer = ""
        for try await event in stream {
            switch event {
            case .delta(let text):
                buffer += text
            case .finished:
                break
            }
        }

        guard !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlanError.emptyResponse
        }

        let startedAt = Date()
        let result = parsePlan(buffer)
        if result.1.isEmpty && AgentJSON.dictionary(from: buffer) == nil {
            DiagnosticLog.record(database: database, taskId: "agent-action-plan",
                                 stage: "对话动作解析失败", startedAt: startedAt,
                                 model: config.model, errorType: "parseFailed",
                                 snippet: buffer)
        }
        return result
    }

    private static func buildOverview(database: AppDatabase) -> String {
        let stats = database.todayStats()
        let subjectOverview = Subject.allCases.map { s -> String in
            let list = database.knowledgePointStats(subject: s)
            let nm = list.reduce(0) { $0 + $1.notMasteredCount }
            return "\(s.rawValue)未掌握 \(nm)"
        }.joined(separator: "，")

        let now = Date()
        let plans = database.fetchExamPlans()
            .filter { $0.examDate > now }
            .sorted { $0.examDate < $1.examDate }
        let examText: String
        if let p = plans.first {
            let days = Calendar.current.dateComponents(
                [.day],
                from: Calendar.current.startOfDay(for: now),
                to: Calendar.current.startOfDay(for: p.examDate)
            ).day ?? 0
            examText = "最近考试「\(p.title)」还有 \(max(days, 0)) 天"
        } else {
            examText = "暂无考试计划"
        }

        return "到期复习 \(stats.dueCount) 道，未掌握 \(stats.notMasteredCount) 道，素材 \(stats.materialTotal) 份。\(subjectOverview)。\(examText)。"
    }

    private struct RawPlan: Decodable {
        var reply: String?
        var actions: [RawAction]?
    }

    private struct RawAction: Decodable {
        var type: String?
        var subject: String?
        var title: String?
        var front: String?
        var back: String?
        var days: Int?
        var count: Int?
        var detail: String?
    }

    private static func parsePlan(_ buffer: String) -> (String, [AgentPlannedAction]) {
        // 统一走 AgentJSON 健壮解析（剥代码块/配平提取/尾逗号修复）
        guard let raw = AgentJSON.decode(RawPlan.self, from: buffer) else {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text.isEmpty ? "我没读懂这次回复，换个说法再试一次。" : text, [])
        }

        var reply = raw.reply ?? ""
        let knownTypes: Set<String> = [
            "organize_subject", "special_practice", "create_card",
            "exam_plan", "set_daily_limit", "summarize"
        ]
        let knownSubjects = Set(Subject.allCases.map { $0.rawValue })
        var actions: [AgentPlannedAction] = []
        var unknownCount = 0
        var invalidCount = 0

        for a in raw.actions ?? [] {
            let t = (a.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            guard knownTypes.contains(t) else {
                unknownCount += 1
                continue
            }
            // 业务校验：科目必须是六科之一或留空；建卡必须有标题/正面/背面
            var subject = (a.subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !subject.isEmpty && !knownSubjects.contains(subject) {
                subject = ""
            }
            if t == "create_card" && (!AgentJSON.isNonEmpty(a.title)
                || !AgentJSON.isNonEmpty(a.front) || !AgentJSON.isNonEmpty(a.back)) {
                invalidCount += 1
                continue
            }
            actions.append(AgentPlannedAction(
                type: t,
                subject: subject,
                title: a.title ?? "",
                front: a.front ?? "",
                back: a.back ?? "",
                days: min(365, max(0, a.days ?? 7)),
                count: min(50, max(1, a.count ?? 10)),
                detail: a.detail ?? ""
            ))
        }

        let guarded = AgentActionGuard.sanitize(actions)
        actions = guarded.kept
        if guarded.dropped > 0 {
            if !reply.isEmpty { reply += "\n" }
            reply += "（动作有点多，重复或超出的 \(guarded.dropped) 个先跳过了，一次最多做 5 个。）"
        }
        if unknownCount > 0 {
            if !reply.isEmpty { reply += "\n" }
            reply += "（有 \(unknownCount) 个动作我还不会，先跳过了。）"
        }
        if invalidCount > 0 {
            if !reply.isEmpty { reply += "\n" }
            reply += "（有 \(invalidCount) 个动作信息不全，先跳过了，补全后再试。）"
        }
        if reply.isEmpty && !actions.isEmpty {
            reply = "我准备做这些事，确认一下？"
        }
        if reply.isEmpty {
            reply = "我没读懂这次回复，换个说法再试一次。"
        }
        return (reply, actions)
    }

    // MARK: - Execute

    @MainActor
    static func execute(database: AppDatabase, action: AgentPlannedAction) -> String {
        switch action.type {
        case "organize_subject":
            return executeOrganize(database: database, action: action)
        case "special_practice":
            return executeSpecialPractice(database: database, action: action)
        case "create_card":
            return executeCreateCard(database: database, action: action)
        case "exam_plan":
            return executeExamPlan(database: database, action: action)
        case "set_daily_limit":
            return executeSetDailyLimit(database: database, action: action)
        case "summarize":
            return executeSummarize(database: database, action: action)
        default:
            return "还不支持这个动作：\(action.type)"
        }
    }

    @MainActor
    private static func executeOrganize(database: AppDatabase, action: AgentPlannedAction) -> String {
        let subject = resolveSubject(action.subject)
        let ids: [String] = (try? database.agentRead { db in
            try String.fetchAll(
                db,
                sql: "SELECT id FROM mistakes WHERE subjectRaw = ? AND agentAnalyzedAt IS NULL LIMIT 5",
                arguments: [subject.rawValue]
            )
        }) ?? []

        guard !ids.isEmpty else {
            return "\(subject.rawValue)暂时没有待整理的错题。"
        }

        for id in ids {
            AgentCenter.shared.enqueueMistakeAnalysis(
                database: database,
                mistakeId: id,
                userNote: "由 Sage 计划整理"
            )
        }

        let undoJSON = encodeJSON(["mistakeIds": ids])
        logAction(database: database, kind: "organize_subject",
                  detail: "整理\(subject.rawValue)错题 \(ids.count) 道", undoJSON: undoJSON)
        return "已把\(subject.rawValue)的 \(ids.count) 道错题排进整理队列。"
    }

    @MainActor
    private static func executeSpecialPractice(database: AppDatabase, action: AgentPlannedAction) -> String {
        let subject = resolveSubject(action.subject)
        let count = min(50, max(1, action.count > 0 ? action.count : 10))
        let today = Calendar.current.startOfDay(for: Date())

        let mistakes: [Mistake] = (try? database.agentRead { db in
            try Mistake
                .filter(Column("subjectRaw") == subject.rawValue)
                .filter(Column("masteryRaw") != MasteryStatus.mastered.rawValue)
                .order(Column("nextReviewDate").asc)
                .limit(count)
                .fetchAll(db)
        }) ?? []

        guard !mistakes.isEmpty else {
            return "\(subject.rawValue)没有待练的错题。"
        }

        var restore: [[String: Any]] = []
        _ = try? database.agentWrite { db in
            for m in mistakes {
                restore.append([
                    "id": m.id,
                    "date": m.nextReviewDate.timeIntervalSince1970
                ])
                try db.execute(
                    sql: "UPDATE mistakes SET nextReviewDate = ? WHERE id = ?",
                    arguments: [today, m.id]
                )
            }
        }

        let undoJSON = encodeJSON(["restore": restore])
        logAction(database: database, kind: "special_practice",
                  detail: "\(subject.rawValue)专项 \(mistakes.count) 道", undoJSON: undoJSON)
        return "已把\(subject.rawValue)的 \(mistakes.count) 道未掌握错题调到今天复习。"
    }

    @MainActor
    private static func executeCreateCard(database: AppDatabase, action: AgentPlannedAction) -> String {
        let subject = resolveSubject(action.subject)
        let title = action.title.isEmpty ? action.front : action.title
        let card = KnowledgeCard(
            id: UUID().uuidString,
            subjectRaw: subject.rawValue,
            title: title,
            front: action.front,
            back: action.back,
            knowledgePointsJSON: "[]"
        )
        do {
            try database.saveKnowledgeCard(card)
        } catch {
            return "创建卡片失败：\(chineseErrorMessage(error))"
        }
        let undoJSON = encodeJSON(["cardId": card.id])
        logAction(database: database, kind: "create_card",
                  detail: "创建卡片：\(title)", undoJSON: undoJSON)
        return "已创建知识卡片「\(title)」。"
    }

    @MainActor
    private static func executeExamPlan(database: AppDatabase, action: AgentPlannedAction) -> String {
        let days = max(1, action.days)
        let examDate = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
        let subjectPart = action.subject.isEmpty ? "" : resolveSubject(action.subject).rawValue
        let title = action.title.isEmpty ? "考试" : action.title

        let plan = ExamPlan(
            id: UUID().uuidString,
            title: title,
            examDate: examDate,
            subjectRaw: subjectPart,
            note: action.detail,
            scopeChaptersJSON: "[]",
            dailyCount: 10,
            sprintMode: false,
            createdAt: Date(),
            updatedAt: Date()
        )

        do {
            try database.saveExamPlan(plan)
        } catch {
            return "创建考试计划失败：\(chineseErrorMessage(error))"
        }

        let undoJSON = encodeJSON(["examPlanId": plan.id])
        logAction(database: database, kind: "exam_plan",
                  detail: "考试计划：\(title)", undoJSON: undoJSON)
        return "已创建考试计划「\(title)」，\(days) 天后考试。"
    }

    @MainActor
    private static func executeSetDailyLimit(database: AppDatabase, action: AgentPlannedAction) -> String {
        let old = UserDefaults.standard.reviewDailyLimit
        let count = min(50, max(1, action.count > 0 ? action.count : 10))
        UserDefaults.standard.reviewDailyLimit = count
        let undoJSON = encodeJSON(["oldLimit": old])
        logAction(database: database, kind: "set_daily_limit",
                  detail: "每日复习改为 \(count) 道", undoJSON: undoJSON)
        return "已把每日复习量设为 \(count) 道。"
    }

    @MainActor
    private static func executeSummarize(database: AppDatabase, action: AgentPlannedAction) -> String {
        let profile = AgentCenter.shared.refreshProfile(database: database)
        let text = profile.summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "目前还没有足够的数据来总结，先积累一点错题吧。" : text
    }

    // MARK: - Undo

    static func undoLast(database: AppDatabase) -> String {
        let row: Row? = (try? database.agentRead { db in
            try Row.fetchOne(
                db,
                sql: "SELECT * FROM agent_actions WHERE undoneAt IS NULL ORDER BY createdAt DESC LIMIT 1"
            )
        }) ?? nil

        guard let row,
              let id: String = row["id"],
              let kind: String = row["kind"],
              let undoJSON: String = row["undoJSON"] else {
            return "没有可以撤销的操作。"
        }

        let result = performUndo(database: database, kind: kind, undoJSON: undoJSON)
        _ = try? database.agentWrite { db in
            try db.execute(
                sql: "UPDATE agent_actions SET undoneAt = ? WHERE id = ?",
                arguments: [Date(), id]
            )
        }
        return result
    }

    private static func performUndo(database: AppDatabase, kind: String, undoJSON: String) -> String {
        switch kind {
        case "organize_subject":
            return undoOrganize(database: database, undoJSON: undoJSON)
        case "special_practice":
            return undoSpecialPractice(database: database, undoJSON: undoJSON)
        case "create_card":
            return undoCreateCard(database: database, undoJSON: undoJSON)
        case "exam_plan":
            return undoExamPlan(database: database, undoJSON: undoJSON)
        case "set_daily_limit":
            return undoSetDailyLimit(database: database, undoJSON: undoJSON)
        default:
            return "这个操作暂不支持撤销。"
        }
    }

    private static func undoOrganize(database: AppDatabase, undoJSON: String) -> String {
        let dict = decodeJSON(undoJSON)
        guard let ids = dict["mistakeIds"] as? [String], !ids.isEmpty else {
            return "没有可撤销的错题。"
        }
        _ = try? database.agentWrite { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE mistakes SET agentAnalyzedAt = NULL WHERE id = ?",
                    arguments: [id]
                )
            }
        }
        return "已撤销整理，\(ids.count) 道错题回到待整理。"
    }

    private static func undoSpecialPractice(database: AppDatabase, undoJSON: String) -> String {
        let dict = decodeJSON(undoJSON)
        guard let list = dict["restore"] as? [[String: Any]], !list.isEmpty else {
            return "没有可撤销的练习安排。"
        }
        _ = try? database.agentWrite { db in
            for item in list {
                guard let id = item["id"] as? String else { continue }
                let ts: Double
                if let d = item["date"] as? Double {
                    ts = d
                } else if let n = item["date"] as? NSNumber {
                    ts = n.doubleValue
                } else {
                    continue
                }
                let date = Date(timeIntervalSince1970: ts)
                try db.execute(
                    sql: "UPDATE mistakes SET nextReviewDate = ? WHERE id = ?",
                    arguments: [date, id]
                )
            }
        }
        return "已恢复 \(list.count) 道错题的复习日期。"
    }

    private static func undoCreateCard(database: AppDatabase, undoJSON: String) -> String {
        let dict = decodeJSON(undoJSON)
        guard let cardId = dict["cardId"] as? String else {
            return "没有可撤销的卡片。"
        }
        _ = try? database.agentWrite { db in
            try db.execute(sql: "DELETE FROM knowledge_cards WHERE id = ?", arguments: [cardId])
        }
        return "已删除刚创建的知识卡片。"
    }

    private static func undoExamPlan(database: AppDatabase, undoJSON: String) -> String {
        let dict = decodeJSON(undoJSON)
        guard let planId = dict["examPlanId"] as? String else {
            return "没有可撤销的考试计划。"
        }
        _ = try? database.agentWrite { db in
            try db.execute(sql: "DELETE FROM exam_plans WHERE id = ?", arguments: [planId])
        }
        return "已删除刚创建的考试计划。"
    }

    private static func undoSetDailyLimit(database: AppDatabase, undoJSON: String) -> String {
        let dict = decodeJSON(undoJSON)
        if let old = dict["oldLimit"] as? Int {
            UserDefaults.standard.reviewDailyLimit = old
            return "已把每日复习量恢复为 \(old) 道。"
        }
        if let n = dict["oldLimit"] as? NSNumber {
            UserDefaults.standard.reviewDailyLimit = n.intValue
            return "已把每日复习量恢复为 \(n.intValue) 道。"
        }
        return "没有记录旧的每日复习量。"
    }

    // MARK: - Helpers

    static func resolveSubject(_ raw: String) -> Subject {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = Subject(rawValue: t) { return s }
        for s in Subject.allCases {
            if t.contains(s.rawValue) { return s }
        }
        return .math
    }

    private static func logAction(database: AppDatabase, kind: String, detail: String, undoJSON: String) {
        _ = try? database.agentWrite { db in
            try db.execute(
                sql: "INSERT INTO agent_actions (id, kind, detail, undoJSON, createdAt, undoneAt) VALUES (?, ?, ?, ?, ?, NULL)",
                arguments: [UUID().uuidString, kind, detail, undoJSON, Date()]
            )
        }
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    private static func decodeJSON(_ s: String) -> [String: Any] {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }
}

enum AgentReminderService {

    static func refresh(database: AppDatabase) {
        let center = UNUserNotificationCenter.current()
        // S13：刷新不弹权限请求；未授权/已拒绝直接清掉待发提醒，授权只在用户主动开启时请求
        center.getNotificationSettings { settings in
            DispatchQueue.main.async {
                let ok = settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
                guard UserDefaults.standard.agentProactiveReminder, ok else {
                    removeAgentNotifications(center: center)
                    return
                }
                schedule(database: database, center: center)
            }
        }
    }

    private static func removeAgentNotifications(center: UNUserNotificationCenter) {
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("agent-") }
            guard !ids.isEmpty else { return }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    private static func schedule(database: AppDatabase, center: UNUserNotificationCenter) {
        center.getPendingNotificationRequests { pending in
            let oldIds = pending.map(\.identifier).filter { $0.hasPrefix("agent-") }
            if !oldIds.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIds)
            }

            var requests: [UNNotificationRequest] = []
            let cal = Calendar.current
            let now = Date()

            let stats = database.todayStats()
            let due = stats.dueCount
            let allStats = database.knowledgePointStats(subject: nil)
            let weakest = allStats.max(by: { $0.weaknessScore < $1.weaknessScore })

            if due > 0 || weakest != nil {
                let content = UNMutableNotificationContent()
                content.title = "Sage · 晨间简报"
                let weakName = weakest?.name ?? "薄弱知识点"
                content.body = "今天有 \(due) 道复习到期。\(weakName) 还没拿下，先啃它。"
                content.sound = .default
                content.userInfo = ["target": "today"]
                var comps = DateComponents()
                comps.hour = 7
                comps.minute = 30
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                requests.append(UNNotificationRequest(identifier: "agent-briefing", content: content, trigger: trigger))
            }

            if let w = weakest, !w.name.isEmpty {
                let content = UNMutableNotificationContent()
                content.title = "Sage · 薄弱提醒"
                content.body = "「\(w.name)」已经有一阵没练了，今晚抽 10 分钟？"
                content.sound = .default
                content.userInfo = ["target": "today"]
                var comps = DateComponents()
                comps.hour = 20
                comps.minute = 30
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                requests.append(UNNotificationRequest(identifier: "agent-weak", content: content, trigger: trigger))
            }

            let plans = database.fetchExamPlans()
                .filter { $0.examDate > now }
                .sorted { $0.examDate < $1.examDate }

            if let next = plans.first,
               let dayBefore = cal.date(byAdding: .day, value: -1, to: next.examDate),
               dayBefore > now {
                let days = cal.dateComponents(
                    [.day],
                    from: cal.startOfDay(for: now),
                    to: cal.startOfDay(for: next.examDate)
                ).day ?? 1
                let content = UNMutableNotificationContent()
                content.title = "Sage · 考试倒计时"
                content.body = "「\(next.title)」还有 \(max(days, 1)) 天，别忘了今天的计划。"
                content.sound = .default

                let ymd = cal.dateComponents([.year, .month, .day], from: dayBefore)
                var comps = DateComponents()
                comps.year = ymd.year
                comps.month = ymd.month
                comps.day = ymd.day
                comps.hour = 9
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                requests.append(UNNotificationRequest(identifier: "agent-exam", content: content, trigger: trigger))
            }

            for req in requests.prefix(3) {
                center.add(req)
            }
        }
    }
}
