import Foundation
import GRDB
import CryptoKit

// MARK: - 本地诊断日志（阶段1·稳定性 + S00 失败可见）
// 只记录任务 id / 阶段 / 耗时 / 模型 / 错误类型 / 返回片段截断。
// 绝不记录密钥、完整图片、完整题目；片段统一截断并做密钥样式脱敏。

struct DiagnosticEntry: Identifiable, Equatable {
    var id: String
    var taskId: String
    var stage: String
    var durationMs: Int
    var model: String
    var errorType: String
    var message: String
    var snippet: String
    var createdAt: Date
}

enum DiagnosticLog {
    static let maxRows = 500
    static let snippetLimit = 300

    /// S00 统一任务 ID：实体任务沿用 material-/mistake-/bank-material- 前缀，
    /// 无实体的一次性操作用 kind-8位短码，全部记录可按任务串联追踪。
    static func newTaskId(kind: String = "task") -> String {
        "\(kind)-\(UUID().uuidString.prefix(8).lowercased())"
    }

    /// 失败行判定：有错误类型，或阶段名含「失败」。
    static func isFailure(_ entry: DiagnosticEntry) -> Bool {
        !entry.errorType.isEmpty || entry.stage.contains("失败")
    }

    static func sanitize(_ text: String) -> String {
        var t = text
        // 脱敏：Bearer xxx / sk-xxx 样式一律抹掉（全部出现处，不只第一个）
        for marker in ["Bearer ", "bearer ", "sk-"] {
            while let range = t.range(of: marker) {
                let tail = t[range.upperBound...]
                let tokenEnd = tail.firstIndex(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) ?? tail.endIndex
                t.replaceSubrange(range.lowerBound..<tokenEnd, with: "[已脱敏]")
            }
        }
        t = t.replacingOccurrences(of: "\n", with: " ")
        if t.count > snippetLimit {
            t = String(t.prefix(snippetLimit)) + "…(已截断)"
        }
        return t
    }

    static func record(database: AppDatabase,
                       taskId: String = "",
                       stage: String,
                       startedAt: Date? = nil,
                       model: String = "",
                       error: Error? = nil,
                       errorType: String = "",
                       message: String = "",
                       snippet: String = "") {
        guard let writer = database.dbWriter else { return }
        // S00：无任务 ID 的记录自动补统一任务 ID，不再有无主记录
        let finalTaskId = taskId.isEmpty ? newTaskId() : taskId
        let duration = startedAt.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        let typeText: String
        if !errorType.isEmpty {
            typeText = errorType
        } else if let error {
            typeText = String(describing: type(of: error))
        } else {
            typeText = ""
        }
        let msg = message.isEmpty ? (error.map { chineseErrorMessage($0) } ?? "") : message
        try? writer.write { db in
            try db.execute(sql: """
                INSERT INTO diagnostic_logs
                (id, taskId, stage, durationMs, model, errorType, message, snippet, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [UUID().uuidString, finalTaskId, stage, duration, model,
                                 typeText, sanitize(msg), sanitize(snippet), Date()])
            // S00：淘汰时失败行优先保留，首次失败原因不被普通日志冲掉；仍封顶 maxRows
            try db.execute(sql: """
                DELETE FROM diagnostic_logs WHERE id NOT IN
                (SELECT id FROM diagnostic_logs
                 ORDER BY (CASE WHEN errorType <> '' OR stage LIKE '%失败%' THEN 0 ELSE 1 END),
                          createdAt DESC
                 LIMIT ?)
                """, arguments: [maxRows])
        }
    }

    static func fetchAll(database: AppDatabase, limit: Int = 200) -> [DiagnosticEntry] {
        guard let writer = database.dbWriter else { return [] }
        let rows = (try? writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, taskId, stage, durationMs, model, errorType, message, snippet, createdAt
                FROM diagnostic_logs ORDER BY createdAt DESC LIMIT ?
                """, arguments: [limit])
        }) ?? []
        return rows.map { row in
            DiagnosticEntry(
                id: (row["id"] as String?) ?? "",
                taskId: (row["taskId"] as String?) ?? "",
                stage: (row["stage"] as String?) ?? "",
                durationMs: (row["durationMs"] as Int?) ?? 0,
                model: (row["model"] as String?) ?? "",
                errorType: (row["errorType"] as String?) ?? "",
                message: (row["message"] as String?) ?? "",
                snippet: (row["snippet"] as String?) ?? "",
                createdAt: (row["createdAt"] as Date?) ?? Date()
            )
        }
    }

    static func clear(database: AppDatabase) {
        guard let writer = database.dbWriter else { return }
        try? writer.write { db in
            try db.execute(sql: "DELETE FROM diagnostic_logs")
        }
    }

    /// S00 一键导出诊断报告：版本/环境 + 失败摘要（每任务首次失败）+ 全量时间线。
    /// 纯本地生成，不含密钥与完整资料；是否分享由用户手动决定，不默认上传。
    static func exportText(database: AppDatabase) -> String {
        let entries: [DiagnosticEntry] = fetchAll(database: database, limit: maxRows).reversed()
        let failures = entries.filter { isFailure($0) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
        var lines: [String] = ["Sage 诊断报告（本地导出，不含密钥与完整资料）",
                               "App 版本：\(appVersion)",
                               "数据库版本：v\(AppDatabase.schemaVersion)",
                               "导出时间：\(formatter.string(from: Date()))",
                               "共 \(entries.count) 条，失败 \(failures.count) 条",
                               "",
                               "【失败摘要（每个任务的首次失败）】"]
        if failures.isEmpty {
            lines.append("无失败记录")
        } else {
            var seenTasks = Set<String>()
            for e in failures where seenTasks.insert(e.taskId).inserted {
                let reason = e.message.isEmpty ? e.errorType : e.message
                lines.append("[\(formatter.string(from: e.createdAt))] 任务=\(e.taskId) 步骤=\(e.stage) 原因=\(reason)")
            }
        }
        lines.append("")
        lines.append("【全部记录（时间正序）】")
        for e in entries {
            var line = "[\(formatter.string(from: e.createdAt))] 阶段=\(e.stage)"
            if !e.taskId.isEmpty { line += " 任务=\(e.taskId)" }
            if e.durationMs > 0 { line += " 耗时=\(e.durationMs)ms" }
            if !e.model.isEmpty { line += " 模型=\(e.model)" }
            if !e.errorType.isEmpty { line += " 错误类型=\(e.errorType)" }
            if !e.message.isEmpty { line += " 说明=\(e.message)" }
            if !e.snippet.isEmpty { line += " 片段=\(e.snippet)" }
            lines.append((isFailure(e) ? "✗ " : "") + line)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 任务队列状态机（agent_tasks 强化）
// 状态：pending 待跑 / running 跑中 / asking 等用户 / done 完成 / failed 失败 / skipped 取消
// 幂等键 kind-targetId 唯一；杀进程后 pending/running 在下次打开自动续跑。

struct QueuedTask: Equatable {
    var id: String
    var kind: String
    var targetId: String
    var status: String
    var userNote: String
    var resultText: String
    var attemptCount: Int
}

enum TaskQueueStore {
    static func idempotencyKey(kind: String, targetId: String) -> String {
        "\(kind)-\(targetId)"
    }

    /// 写入/更新任务状态。attemptDelta=1 表示新一轮尝试（续跑/重试计数）。
    static func upsert(database: AppDatabase, kind: String, targetId: String,
                       status: String, resultText: String = "", userNote: String = "",
                       attemptDelta: Int = 0) {
        let key = idempotencyKey(kind: kind, targetId: targetId)
        let now = Date()
        try? database.agentWrite { db in
            let existingCreated = try Date.fetchOne(
                db, sql: "SELECT createdAt FROM agent_tasks WHERE id = ?", arguments: [key])
            let existingAttempts = try Int.fetchOne(
                db, sql: "SELECT attemptCount FROM agent_tasks WHERE id = ?", arguments: [key]) ?? 0
            try db.execute(sql: """
                INSERT OR REPLACE INTO agent_tasks
                (id, kind, targetId, status, userNote, resultText, createdAt, updatedAt,
                 idempotencyKey, attemptCount, lastError, heartbeatAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [key, kind, targetId, status, userNote, resultText,
                                 existingCreated ?? now, now, key,
                                 existingAttempts + attemptDelta,
                                 status == "failed" ? resultText : "", now])
        }
    }

    /// 待续跑任务：pending / running（上次被杀进程打断）。asking 等用户确认，不自动跑。
    static func resumableTasks(database: AppDatabase) -> [QueuedTask] {
        let rows = (try? database.agentRead { db in
            try Row.fetchAll(db, sql: """
                SELECT id, kind, targetId, status, userNote, resultText, attemptCount
                FROM agent_tasks WHERE status IN ('pending', 'running')
                ORDER BY updatedAt ASC LIMIT 20
                """)
        }) ?? []
        return rows.map { row in
            QueuedTask(id: (row["id"] as String?) ?? "", kind: (row["kind"] as String?) ?? "",
                       targetId: (row["targetId"] as String?) ?? "", status: (row["status"] as String?) ?? "",
                       userNote: (row["userNote"] as String?) ?? "", resultText: (row["resultText"] as String?) ?? "",
                       attemptCount: (row["attemptCount"] as Int?) ?? 0)
        }
    }
}

// MARK: - 内容指纹去重（资料/错题重复导入提示，防重复入库与重复扣费）

enum ContentFingerprint {
    static func normalize(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace }.prefix(4000)).lowercased()
    }

    static func hash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(normalize(text).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 已有资料中是否存在正文指纹相同的，返回其标题。文本太短不判重（避免误伤）。
    static func duplicateMaterialTitle(database: AppDatabase, pageTexts: [String]) -> String? {
        let joined = pageTexts.joined(separator: "\n")
        guard normalize(joined).count >= 40 else { return nil }
        let target = hash(joined)
        let rows = (try? database.agentRead { db in
            try Row.fetchAll(db, sql: """
                SELECT m.title AS title, p.correctedText AS corrected, p.ocrText AS ocr
                FROM materials m JOIN material_pages p ON p.materialId = m.id
                ORDER BY m.createdAt DESC, p.pageIndex ASC LIMIT 2000
                """)
        }) ?? []
        var byTitle: [String: [String]] = [:]
        var order: [String] = []
        for row in rows {
            let title: String = (row["title"] as String?) ?? ""
            let corrected: String = (row["corrected"] as String?) ?? ""
            let ocr: String = (row["ocr"] as String?) ?? ""
            let body = corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ocr : corrected
            if byTitle[title] == nil { order.append(title) }
            byTitle[title, default: []].append(body)
        }
        for title in order {
            let existing = (byTitle[title] ?? []).joined(separator: "\n")
            if normalize(existing).count >= 40 && hash(existing) == target {
                return title
            }
        }
        return nil
    }

    /// 已有错题中是否存在同科同题干的，返回 true。题干太短不判重。
    static func duplicateMistakeExists(database: AppDatabase, subjectRaw: String, questionText: String) -> Bool {
        guard normalize(questionText).count >= 12 else { return false }
        let target = hash(questionText)
        let rows = (try? database.agentRead { db in
            try String.fetchAll(db, sql: """
                SELECT questionText FROM mistakes WHERE subjectRaw = ? AND questionText <> ''
                ORDER BY createdAt DESC LIMIT 2000
                """, arguments: [subjectRaw])
        }) ?? []
        return rows.contains { normalize($0).count >= 12 && hash($0) == target }
    }
}

// MARK: - 备份提醒

enum BackupReminder {
    static let lastBackupKey = "backup.lastExportedAt"
    static let staleDays = 7

    static var lastBackupDate: Date? {
        let t = UserDefaults.standard.double(forKey: lastBackupKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    static func markBackedUp() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastBackupKey)
    }

    /// 有数据且从未备份、或距上次备份超过 staleDays 天时提醒
    static func needsReminder(hasData: Bool) -> Bool {
        guard hasData else { return false }
        guard let last = lastBackupDate else { return true }
        return Date().timeIntervalSince(last) > Double(staleDays) * 86_400
    }

    static var reminderText: String {
        if let last = lastBackupDate {
            let days = Int(Date().timeIntervalSince(last) / 86_400)
            return "已经 \(days) 天没导出备份了。重签或换机前先备份，数据才不会丢。"
        }
        return "还没导出过备份。自签 App 重签/误删可能丢数据，先导出一份备份存好。"
    }

    static var lastBackupText: String {
        guard let last = lastBackupDate else { return "从未导出备份" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return "上次备份：\(formatter.string(from: last))"
    }
}

// MARK: - 打开 App 补算（通知兜底）

struct OverdueSummary: Equatable {
    var dueToday: Int = 0
    var overdue: Int = 0
    var cardsDue: Int = 0

    var briefingText: String {
        if overdue > 0 {
            return "有 \(overdue) 道是之前到期没复习的（已逾期），加上今天到期的共 \(dueToday + overdue) 道待复习。"
        }
        if dueToday > 0 {
            return "今天有 \(dueToday) 道复习到期。"
        }
        return "今天没有到期复习，状态不错。"
    }
}

enum CatchUpService {
    /// 打开 App / 回到前台时补算：逾期数、到期角标、提醒刷新、诊断留痕。
    @MainActor
    static func run(database: AppDatabase) -> OverdueSummary {
        let summary = overdueSummary(database: database)
        ReminderService.refreshIfEnabled(dueCount: summary.dueToday + summary.overdue)
        DiagnosticLog.record(database: database, stage: "打开补算",
                             message: "今日到期 \(summary.dueToday)，逾期 \(summary.overdue)，知识卡到期 \(summary.cardsDue)")
        return summary
    }

    static func overdueSummary(database: AppDatabase) -> OverdueSummary {
        guard let writer = database.dbWriter else { return OverdueSummary() }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return (try? writer.read { db -> OverdueSummary in
            var s = OverdueSummary()
            s.overdue = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE nextReviewDate < ?",
                                          arguments: [todayStart])) ?? 0
            s.dueToday = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE nextReviewDate >= ? AND nextReviewDate < ?",
                                           arguments: [todayStart, tomorrowStart])) ?? 0
            s.cardsDue = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_cards WHERE nextReviewDate IS NOT NULL AND nextReviewDate < ?",
                                           arguments: [tomorrowStart])) ?? 0
            return s
        }) ?? OverdueSummary()
    }
}
