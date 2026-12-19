import Foundation
import GRDB
import Combine

struct TodayStats {
    var dueCount = 0
    var mistakeTotal = 0
    var notMasteredCount = 0
    var materialTotal = 0
    var reviewedTodayCount = 0
}

enum MistakeFilter: Equatable {
    case all
    case subject(Subject)
    case notMastered
    case due
}

final class AppDatabase: ObservableObject {
    @Published private(set) var dataVersion = 0
    @Published private(set) var setupError: String?
    private(set) var dbWriter: DatabaseWriter?
    static let schemaVersion = 17

    init() {
        do {
            try setup()
        } catch {
            setupError = "数据库打开失败：\(chineseErrorMessage(error))"
        }
    }

    func bumpDataVersion() {
        DispatchQueue.main.async {
            self.dataVersion += 1
        }
    }

    func write<T>(_ block: (Database) throws -> T) throws -> T {
        guard let w = dbWriter else {
            throw NSError(domain: "AppDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: setupError ?? "数据库不可用"])
        }
        return try w.write(block)
    }

    private func setup() throws {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw NSError(domain: "AppDatabase", code: 2, userInfo: [NSLocalizedDescriptionKey: "Application Support 不可用"])
        }

        let baseURL = appSupport.appendingPathComponent("PersonalStudyApp", isDirectory: true)
        let backupsURL = baseURL.appendingPathComponent("backups", isDirectory: true)
        try fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupsURL, withIntermediateDirectories: true)

        let dbURL = baseURL.appendingPathComponent("study.sqlite")
        let markerURL = baseURL.appendingPathComponent("schema-version.txt")
        let marker = (try? String(contentsOf: markerURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)

        if fm.fileExists(atPath: dbURL.path) && marker != "\(Self.schemaVersion)" {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone.current
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let backupURL = backupsURL.appendingPathComponent("study-\(stamp).sqlite")
            if fm.fileExists(atPath: backupURL.path) {
                try fm.removeItem(at: backupURL)
            }
            try fm.copyItem(at: dbURL, to: backupURL)
            // WAL 模式下最近写入可能还在 -wal 文件里，一并备份
            let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
            if fm.fileExists(atPath: walURL.path) {
                try? fm.copyItem(at: walURL, to: URL(fileURLWithPath: backupURL.path + "-wal"))
            }
            try pruneBackups(in: backupsURL, fileManager: fm)
        }

        var config = Configuration()
        config.foreignKeysEnabled = true
        // S02 强退持久化：WAL + synchronous=FULL，每次提交落盘，强退/断电不丢已存题
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = FULL")
        }
        // DatabasePool 本身即 WAL 模式，无需再设 journal_mode pragma

        let pool = try DatabasePool(path: dbURL.path, configuration: config)

        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "materials") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text)
                t.column("subjectRaw", .text)
                t.column("grade", .text)
                t.column("chapter", .text)
                t.column("sourceType", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "material_pages") { t in
                t.column("id", .text).primaryKey()
                t.column("materialId", .text).notNull().references("materials", onDelete: .cascade)
                t.column("pageIndex", .integer).notNull().defaults(to: 0)
                t.column("imagePath", .text)
                t.column("ocrText", .text)
                t.column("correctedText", .text)
                t.column("latexText", .text)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }

            try db.create(table: "mistakes") { t in
                t.column("id", .text).primaryKey()
                t.column("subjectRaw", .text)
                t.column("grade", .text)
                t.column("chapter", .text)
                t.column("questionText", .text)
                t.column("questionLatex", .text)
                t.column("myWrongAnswer", .text)
                t.column("correctAnswer", .text)
                t.column("errorReasonRaw", .text)
                t.column("knowledgePointsJSON", .text)
                t.column("masteryRaw", .text)
                t.column("reflection", .text)
                t.column("imagePath", .text)
                t.column("cleanImagePath", .text)
                t.column("sourceMaterialId", .text)
                t.column("sourcePageId", .text)
                t.column("consecutiveCorrect", .integer)
                t.column("wrongCount", .integer)
                t.column("reviewCount", .integer)
                t.column("intervalDays", .integer)
                t.column("totalTimeSeconds", .integer)
                t.column("nextReviewDate", .datetime).notNull()
                t.column("lastReviewDate", .datetime)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }

            try db.create(table: "review_logs") { t in
                t.column("id", .text).primaryKey()
                t.column("mistakeId", .text).references("mistakes", onDelete: .cascade)
                t.column("reviewedAt", .datetime)
                t.column("resultRaw", .text)
                t.column("timeSeconds", .integer)
                t.column("note", .text)
            }

            try db.create(table: "knowledge_cards") { t in
                t.column("id", .text).primaryKey()
                t.column("subjectRaw", .text)
                t.column("title", .text)
                t.column("front", .text)
                t.column("back", .text)
                t.column("knowledgePointsJSON", .text)
                t.column("masteryRaw", .text)
                t.column("sourceMaterialId", .text)
                t.column("sourcePageId", .text)
                t.column("intervalDays", .integer)
                t.column("consecutiveCorrect", .integer)
                t.column("nextReviewDate", .datetime)
                t.column("lastReviewDate", .datetime)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }

            try db.create(table: "ai_cache_entries") { t in
                t.column("id", .text).primaryKey()
                t.column("cacheKey", .text).notNull().unique()
                t.column("taskType", .text)
                t.column("inputHash", .text)
                t.column("imageHash", .text)
                t.column("modelName", .text)
                t.column("promptVersion", .text)
                t.column("contextId", .text)
                t.column("responseText", .text)
                t.column("createdAt", .datetime)
                t.column("lastUsedAt", .datetime)
            }

            try db.create(table: "ai_usage_logs") { t in
                t.column("id", .text).primaryKey()
                t.column("usedAt", .datetime)
                t.column("modelName", .text)
                t.column("purpose", .text)
                t.column("errorMessage", .text)
                t.column("success", .boolean).notNull().defaults(to: false)
                t.column("cacheHit", .boolean).notNull().defaults(to: false)
                t.column("promptTokens", .integer)
                t.column("completionTokens", .integer)
            }

            try db.create(table: "course_links") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text)
                t.column("urlString", .text)
                t.column("subjectRaw", .text)
                t.column("knowledgePointsJSON", .text)
                t.column("note", .text)
                t.column("watched", .boolean)
                t.column("createdAt", .datetime)
            }

            try db.create(table: "exam_plans") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text)
                t.column("subjectRaw", .text)
                t.column("note", .text)
                t.column("examDate", .datetime)
                t.column("createdAt", .datetime)
            }

            try db.create(table: "check_ins") { t in
                t.column("id", .text).primaryKey()
                t.column("date", .datetime)
                t.column("minutes", .integer)
                t.column("note", .text)
            }

            try db.create(index: "idx_mistakes_subjectRaw", on: "mistakes", columns: ["subjectRaw"])
            try db.create(index: "idx_mistakes_nextReviewDate", on: "mistakes", columns: ["nextReviewDate"])
            try db.create(index: "idx_material_pages_materialId", on: "material_pages", columns: ["materialId"])
            try db.create(index: "idx_ai_usage_logs_usedAt", on: "ai_usage_logs", columns: ["usedAt"])

            try db.execute(sql: """
                CREATE VIRTUAL TABLE material_pages_fts USING fts5(pageId UNINDEXED, ocrText, correctedText, latexText, tokenize='trigram');
                CREATE VIRTUAL TABLE mistakes_fts USING fts5(mistakeId UNINDEXED, questionText, knowledgeText, tokenize='trigram');

                CREATE TRIGGER material_pages_ai AFTER INSERT ON material_pages BEGIN
                    INSERT INTO material_pages_fts(pageId, ocrText, correctedText, latexText)
                    VALUES (new.id, COALESCE(new.ocrText, ''), COALESCE(new.correctedText, ''), COALESCE(new.latexText, ''));
                END;

                CREATE TRIGGER material_pages_au AFTER UPDATE ON material_pages BEGIN
                    DELETE FROM material_pages_fts WHERE pageId = old.id;
                    INSERT INTO material_pages_fts(pageId, ocrText, correctedText, latexText)
                    VALUES (new.id, COALESCE(new.ocrText, ''), COALESCE(new.correctedText, ''), COALESCE(new.latexText, ''));
                END;

                CREATE TRIGGER material_pages_ad AFTER DELETE ON material_pages BEGIN
                    DELETE FROM material_pages_fts WHERE pageId = old.id;
                END;

                CREATE TRIGGER mistakes_ai AFTER INSERT ON mistakes BEGIN
                    INSERT INTO mistakes_fts(mistakeId, questionText, knowledgeText)
                    VALUES (new.id, COALESCE(new.questionText, ''), COALESCE(new.knowledgePointsJSON, ''));
                END;

                CREATE TRIGGER mistakes_au AFTER UPDATE ON mistakes BEGIN
                    DELETE FROM mistakes_fts WHERE mistakeId = old.id;
                    INSERT INTO mistakes_fts(mistakeId, questionText, knowledgeText)
                    VALUES (new.id, COALESCE(new.questionText, ''), COALESCE(new.knowledgePointsJSON, ''));
                END;

                CREATE TRIGGER mistakes_ad AFTER DELETE ON mistakes BEGIN
                    DELETE FROM mistakes_fts WHERE mistakeId = old.id;
                END;
                """)
        }

        migrator.registerMigration("v2") { db in
            // 资料标签与网课链接（第2步资料库）
            try db.alter(table: "materials") { t in
                t.add(column: "tagsJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "urlString", .text).notNull().defaults(to: "")
            }
        }

        migrator.registerMigration("v3") { db in
            // 错题标签与解析（第3步错题本）
            try db.alter(table: "mistakes") { t in
                t.add(column: "explanationText", .text).notNull().defaults(to: "")
                t.add(column: "tagsJSON", .text).notNull().defaults(to: "[]")
            }
        }

        migrator.registerMigration("v4") { db in
            // AI 用量 token 是否估算（第4步问AI）
            try db.alter(table: "ai_usage_logs") { t in
                t.add(column: "tokenEstimated", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v5") { db in
            // 知识卡关联错题（第二阶段上）
            try db.alter(table: "knowledge_cards") { t in
                t.add(column: "sourceMistakeId", .text)
            }
        }

        migrator.registerMigration("v6") { db in
            // 第三阶段（上）：学习目标/每日会话/考前清单/网课推荐
            try db.create(table: "study_goals") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text)
                t.column("subjectRaw", .text)
                t.column("chapter", .text)
                t.column("knowledgePointsJSON", .text)
                t.column("targetDate", .datetime)
                t.column("dailyCount", .integer)
                t.column("statusRaw", .text)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }
            try db.create(table: "goal_tasks") { t in
                t.column("id", .text).primaryKey()
                t.column("goalId", .text).notNull().references("study_goals", onDelete: .cascade)
                t.column("date", .datetime)
                t.column("kind", .text)
                t.column("refId", .text)
                t.column("title", .text)
                t.column("subtitle", .text)
                t.column("done", .boolean).notNull().defaults(to: false)
                t.column("sortOrder", .integer)
                t.column("completedAt", .datetime)
                t.column("createdAt", .datetime)
            }
            try db.alter(table: "exam_plans") { t in
                t.add(column: "scopeChaptersJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "dailyCount", .integer).notNull().defaults(to: 15)
                t.add(column: "sprintMode", .boolean).notNull().defaults(to: false)
                t.add(column: "updatedAt", .datetime)
            }
            try db.execute(sql: "UPDATE exam_plans SET updatedAt = createdAt WHERE updatedAt IS NULL")
            try db.create(table: "exam_checklist_items") { t in
                t.column("id", .text).primaryKey()
                t.column("examId", .text).notNull().references("exam_plans", onDelete: .cascade)
                t.column("date", .datetime)
                t.column("kind", .text)
                t.column("refId", .text)
                t.column("title", .text)
                t.column("subtitle", .text)
                t.column("done", .boolean).notNull().defaults(to: false)
                t.column("sortOrder", .integer)
                t.column("completedAt", .datetime)
                t.column("createdAt", .datetime)
            }
            try db.create(table: "course_recommendations") { t in
                t.column("id", .text).primaryKey()
                t.column("subjectRaw", .text)
                t.column("knowledgePoint", .text)
                t.column("topic", .text)
                t.column("keywordsJSON", .text)
                t.column("reason", .text)
                t.column("orderIndex", .integer)
                t.column("done", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime)
            }
            try db.create(index: "idx_goal_tasks_goal_date", on: "goal_tasks", columns: ["goalId", "date"])
            try db.create(index: "idx_exam_items_exam_date", on: "exam_checklist_items", columns: ["examId", "date"])
        }

        migrator.registerMigration("v7") { db in
            // API 层改进：提示缓存命中 token（用量统计/花费估算）
            try db.alter(table: "ai_usage_logs") { t in
                t.add(column: "cachedTokens", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v8") { db in
            // FSRS-6 智能复习：错题/知识卡加记忆状态字段 + 知识卡复习日志表。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份 study.sqlite（含 WAL）。
            for table in ["mistakes", "knowledge_cards"] {
                try db.alter(table: table) { t in
                    t.add(column: "fsrsStability", .double).notNull().defaults(to: 0.0)
                    t.add(column: "fsrsDifficulty", .double).notNull().defaults(to: 0.0)
                    t.add(column: "fsrsCardState", .integer).notNull().defaults(to: 0)
                    t.add(column: "fsrsReps", .integer).notNull().defaults(to: 0)
                    t.add(column: "fsrsLapses", .integer).notNull().defaults(to: 0)
                    t.add(column: "fsrsScheduledDays", .double).notNull().defaults(to: 0.0)
                    t.add(column: "fsrsElapsedDays", .double).notNull().defaults(to: 0.0)
                    t.add(column: "fsrsLearningSteps", .integer).notNull().defaults(to: 0)
                }
            }
            try db.create(table: "knowledge_card_review_logs") { t in
                t.column("id", .text).primaryKey()
                t.column("cardId", .text).references("knowledge_cards", onDelete: .cascade)
                t.column("reviewedAt", .datetime)
                t.column("resultRaw", .text)
                t.column("note", .text)
            }
            // 老数据平滑迁移：按旧间隔/复习次数估算初始记忆状态，
            // nextReviewDate 不动，用户看到的到期日不跳变；没复习过的保持新卡。
            let mistakeRows = try Row.fetchAll(db, sql: """
                SELECT id, intervalDays, reviewCount, consecutiveCorrect, wrongCount,
                       masteryRaw, lastReviewDate, nextReviewDate FROM mistakes
                """)
            for row in mistakeRows {
                let estimated = FSRSScheduler.estimate(
                    intervalDays: row["intervalDays"] ?? 1,
                    reviewCount: row["reviewCount"] ?? 0,
                    consecutiveCorrect: row["consecutiveCorrect"] ?? 0,
                    wrongCount: row["wrongCount"] ?? 1,
                    mastered: (row["masteryRaw"] as String?) == MasteryStatus.mastered.rawValue,
                    lastReview: row["lastReviewDate"],
                    due: row["nextReviewDate"] ?? Date())
                guard estimated.stability > 0 else { continue }
                try db.execute(sql: """
                    UPDATE mistakes SET fsrsStability = ?, fsrsDifficulty = ?, fsrsCardState = ?,
                    fsrsReps = ?, fsrsLapses = ?, fsrsScheduledDays = ? WHERE id = ?
                    """, arguments: [estimated.stability, estimated.difficulty, estimated.cardState,
                                     estimated.reps, estimated.lapses, estimated.scheduledDays,
                                     row["id"] as String? ?? ""])
            }
            let cardRows = try Row.fetchAll(db, sql: """
                SELECT id, intervalDays, consecutiveCorrect, masteryRaw,
                       lastReviewDate, nextReviewDate FROM knowledge_cards
                """)
            for row in cardRows {
                let lastReview: Date? = row["lastReviewDate"]
                let consecutive: Int = row["consecutiveCorrect"] ?? 0
                let estimated = FSRSScheduler.estimate(
                    intervalDays: row["intervalDays"] ?? 1,
                    reviewCount: lastReview == nil ? 0 : max(consecutive, 1),
                    consecutiveCorrect: consecutive,
                    wrongCount: 1,
                    mastered: (row["masteryRaw"] as String?) == MasteryStatus.mastered.rawValue,
                    lastReview: lastReview,
                    due: row["nextReviewDate"] ?? Date())
                guard estimated.stability > 0 else { continue }
                try db.execute(sql: """
                    UPDATE knowledge_cards SET fsrsStability = ?, fsrsDifficulty = ?, fsrsCardState = ?,
                    fsrsReps = ?, fsrsLapses = ?, fsrsScheduledDays = ? WHERE id = ?
                    """, arguments: [estimated.stability, estimated.difficulty, estimated.cardState,
                                     estimated.reps, estimated.lapses, estimated.scheduledDays,
                                     row["id"] as String? ?? ""])
            }
        }

        migrator.registerMigration("v9") { db in
            // 端侧语义检索：资料页/错题分块向量（BLOB Float 数组，L2 归一化）。
            // 纯派生数据，不进备份；旧备份导入后清空并后台重建。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份 study.sqlite（含 WAL）。
            try db.create(table: "embedding_chunks") { t in
                t.column("id", .text).primaryKey()
                t.column("sourceKind", .text).notNull()
                t.column("sourceId", .text).notNull()
                t.column("chunkIndex", .integer).notNull().defaults(to: 0)
                t.column("chunkText", .text).notNull().defaults(to: "")
                t.column("textHash", .text).notNull().defaults(to: "")
                t.column("modelId", .text).notNull().defaults(to: "")
                t.column("dimension", .integer).notNull().defaults(to: 0)
                t.column("vector", .blob).notNull()
                t.column("updatedAt", .datetime)
            }
            try db.create(index: "idx_embedding_chunks_source",
                          on: "embedding_chunks", columns: ["sourceKind", "sourceId"])
            try db.create(index: "idx_embedding_chunks_model",
                          on: "embedding_chunks", columns: ["modelId"])
        }


        migrator.registerMigration("v10") { db in
            // Agent 智能学习助手：自动整理/分析字段 + 任务/档案/逐页知识地图/动作日志
            // 迁移前 setup() 已按 schemaVersion 变化自动备份 study.sqlite（含 WAL）。
            try db.alter(table: "materials") { t in
                t.add(column: "agentSummary", .text).notNull().defaults(to: "")
                t.add(column: "agentOrganizedAt", .datetime)
            }
            try db.alter(table: "mistakes") { t in
                t.add(column: "myProcessText", .text).notNull().defaults(to: "")
                t.add(column: "solutionMethodsText", .text).notNull().defaults(to: "")
                t.add(column: "agentSourceRefsJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "agentAnalyzedAt", .datetime)
            }
            try db.create(table: "agent_tasks") { t in
                t.column("id", .text).primaryKey()
                t.column("kind", .text).notNull().defaults(to: "")
                t.column("targetId", .text).notNull().defaults(to: "")
                t.column("status", .text).notNull().defaults(to: "pending")
                t.column("userNote", .text).notNull().defaults(to: "")
                t.column("resultText", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }
            try db.create(table: "agent_profile") { t in
                t.column("id", .text).primaryKey()
                t.column("profileJSON", .text).notNull().defaults(to: "{}")
                t.column("summaryText", .text).notNull().defaults(to: "")
                t.column("updatedAt", .datetime)
            }
            try db.create(table: "agent_page_index") { t in
                t.column("id", .text).primaryKey()
                t.column("materialId", .text).notNull().defaults(to: "")
                t.column("pageId", .text).notNull().defaults(to: "")
                t.column("pageIndex", .integer).notNull().defaults(to: 0)
                t.column("knowledgePointsJSON", .text).notNull().defaults(to: "[]")
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("examplesText", .text).notNull().defaults(to: "")
                t.column("updatedAt", .datetime)
            }
            try db.create(index: "idx_agent_page_index_material",
                          on: "agent_page_index", columns: ["materialId", "pageIndex"])
            try db.create(table: "agent_actions") { t in
                t.column("id", .text).primaryKey()
                t.column("kind", .text).notNull().defaults(to: "")
                t.column("detail", .text).notNull().defaults(to: "")
                t.column("undoJSON", .text).notNull().defaults(to: "{}")
                t.column("createdAt", .datetime)
                t.column("undoneAt", .datetime)
            }
        }


        migrator.registerMigration("v11") { db in
            // Agent 题库 + 知识库（派生自错题/教辅/卷子，可重建，不进备份）
            try db.create(table: "question_bank") { t in
                t.column("id", .text).primaryKey()
                t.column("subjectRaw", .text).notNull().defaults(to: "数学")
                t.column("unit", .text).notNull().defaults(to: "")
                t.column("chapter", .text).notNull().defaults(to: "")
                t.column("knowledgePointsJSON", .text).notNull().defaults(to: "[]")
                t.column("difficulty", .integer).notNull().defaults(to: 3)
                t.column("questionText", .text).notNull().defaults(to: "")
                t.column("correctAnswer", .text).notNull().defaults(to: "")
                t.column("explanationText", .text).notNull().defaults(to: "")
                t.column("methodsText", .text).notNull().defaults(to: "")
                t.column("errorReasonRaw", .text).notNull().defaults(to: "")
                t.column("sourceKind", .text).notNull().defaults(to: "")
                t.column("sourceMaterialId", .text).notNull().defaults(to: "")
                t.column("sourceMaterialTitle", .text).notNull().defaults(to: "")
                t.column("sourcePageId", .text).notNull().defaults(to: "")
                t.column("sourcePageIndex", .integer).notNull().defaults(to: 0)
                t.column("sourceMistakeId", .text).notNull().defaults(to: "")
                t.column("contentHash", .text).notNull().defaults(to: "")
                t.column("masteryRaw", .text).notNull().defaults(to: "未掌握")
                t.column("intervalDays", .integer).notNull().defaults(to: 1)
                t.column("nextReviewDate", .datetime)
                t.column("reviewCount", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }
            try db.create(index: "idx_question_bank_hash", on: "question_bank", columns: ["contentHash"])
            try db.create(index: "idx_question_bank_subject", on: "question_bank", columns: ["subjectRaw", "nextReviewDate"])
            try db.create(table: "knowledge_base") { t in
                t.column("id", .text).primaryKey()
                t.column("subjectRaw", .text).notNull().defaults(to: "数学")
                t.column("unit", .text).notNull().defaults(to: "")
                t.column("section", .text).notNull().defaults(to: "")
                t.column("title", .text).notNull().defaults(to: "")
                t.column("content", .text).notNull().defaults(to: "")
                t.column("knowledgePointsJSON", .text).notNull().defaults(to: "[]")
                t.column("sourceMaterialId", .text).notNull().defaults(to: "")
                t.column("sourceMaterialTitle", .text).notNull().defaults(to: "")
                t.column("sourcePageId", .text).notNull().defaults(to: "")
                t.column("sourcePageIndex", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }
            try db.create(index: "idx_knowledge_base_subject", on: "knowledge_base", columns: ["subjectRaw", "unit", "section"])
        }


        migrator.registerMigration("v12") { db in
            // 阶段1·稳定性：任务队列幂等/状态机字段 + 本地诊断日志表。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份 study.sqlite（含 WAL）。
            // 诊断日志与任务状态均为本地派生数据，不进备份，旧备份导入不受影响。
            try db.alter(table: "agent_tasks") { t in
                t.add(column: "idempotencyKey", .text).notNull().defaults(to: "")
                t.add(column: "attemptCount", .integer).notNull().defaults(to: 0)
                t.add(column: "lastError", .text).notNull().defaults(to: "")
                t.add(column: "heartbeatAt", .datetime)
            }
            try db.execute(sql: "UPDATE agent_tasks SET idempotencyKey = id WHERE idempotencyKey = ''")
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_agent_tasks_idempotency
                ON agent_tasks(idempotencyKey) WHERE idempotencyKey <> ''
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_agent_tasks_status
                ON agent_tasks(status, updatedAt)
                """)
            try db.create(table: "diagnostic_logs") { t in
                t.column("id", .text).primaryKey()
                t.column("taskId", .text).notNull().defaults(to: "")
                t.column("stage", .text).notNull().defaults(to: "")
                t.column("durationMs", .integer).notNull().defaults(to: 0)
                t.column("model", .text).notNull().defaults(to: "")
                t.column("errorType", .text).notNull().defaults(to: "")
                t.column("message", .text).notNull().defaults(to: "")
                t.column("snippet", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime)
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_diagnostic_logs_created
                ON diagnostic_logs(createdAt DESC)
                """)
        }

        migrator.registerMigration("v13") { db in
            // 阶段2·内容可信：五级知识点树 + 纠偏记录 + 主次考点/题型/难度/核验状态字段。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份 study.sqlite（含 WAL）。
            // 旧数据兼容：错题默认已确认（不追溯改状态），题库/知识库 AI 内容默认待核验。
            try db.create(table: "knowledge_nodes") { t in
                t.column("id", .text).primaryKey()
                t.column("parentId", .text).notNull().defaults(to: "")
                t.column("subjectRaw", .text).notNull().defaults(to: "")
                t.column("level", .integer).notNull().defaults(to: 1)
                t.column("name", .text).notNull().defaults(to: "")
                t.column("keywords", .text).notNull().defaults(to: "")
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
                t.column("isPreset", .integer).notNull().defaults(to: 1)
                t.column("createdAt", .datetime)
                t.column("updatedAt", .datetime)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_knowledge_nodes_subject ON knowledge_nodes(subjectRaw, level, sortOrder)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_knowledge_nodes_parent ON knowledge_nodes(parentId, sortOrder)")
            try db.create(table: "correction_records") { t in
                t.column("id", .text).primaryKey()
                t.column("entityKind", .text).notNull().defaults(to: "")
                t.column("entityId", .text).notNull().defaults(to: "")
                t.column("field", .text).notNull().defaults(to: "")
                t.column("oldValue", .text).notNull().defaults(to: "")
                t.column("newValue", .text).notNull().defaults(to: "")
                t.column("questionSummary", .text).notNull().defaults(to: "")
                t.column("subjectRaw", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_correction_records_subject ON correction_records(subjectRaw, createdAt DESC)")
            try db.alter(table: "mistakes") { t in
                t.add(column: "questionType", .text).notNull().defaults(to: "")
                t.add(column: "difficulty", .integer).notNull().defaults(to: 0)
                t.add(column: "primaryNodeId", .text).notNull().defaults(to: "")
                t.add(column: "secondaryNodeIdsJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "verifyStatus", .text).notNull().defaults(to: "已确认")
                t.add(column: "pitfallsText", .text).notNull().defaults(to: "")
                t.add(column: "classifyState", .text).notNull().defaults(to: "")
            }
            try db.alter(table: "question_bank") { t in
                t.add(column: "questionType", .text).notNull().defaults(to: "")
                t.add(column: "primaryNodeId", .text).notNull().defaults(to: "")
                t.add(column: "secondaryNodeIdsJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "verifyStatus", .text).notNull().defaults(to: "待核验")
                t.add(column: "pitfallsText", .text).notNull().defaults(to: "")
                t.add(column: "classifyState", .text).notNull().defaults(to: "")
            }
            try db.alter(table: "knowledge_base") { t in
                t.add(column: "mappedNodeId", .text).notNull().defaults(to: "")
                t.add(column: "verifyStatus", .text).notNull().defaults(to: "待核验")
            }
            try db.alter(table: "materials") { t in
                t.add(column: "mappedNodeIdsJSON", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "agent_page_index") { t in
                t.add(column: "mappedNodeIdsJSON", .text).notNull().defaults(to: "[]")
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_mistakes_verify ON mistakes(verifyStatus, primaryNodeId)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_bank_verify ON question_bank(verifyStatus, primaryNodeId)")
        }

        migrator.registerMigration("v14") { db in
            // S06/S07/S08：分类置信度、自定义错因、错因确认状态、变式母题关联与验证状态。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份；旧数据默认值兼容。
            try db.alter(table: "mistakes") { t in
                t.add(column: "classifyConfidence", .double).notNull().defaults(to: 0)
                t.add(column: "customErrorReason", .text).notNull().defaults(to: "")
                t.add(column: "errorReasonState", .text).notNull().defaults(to: "")
                t.add(column: "parentMistakeId", .text).notNull().defaults(to: "")
                t.add(column: "variantState", .text).notNull().defaults(to: "")
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_mistakes_parent ON mistakes(parentMistakeId)")
        }

        migrator.registerMigration("v15") { db in
            // S14-S16：费用账本字段（上下文分组/费用状态/线路/缓存可确认）。
            // 迁移前 setup() 已按 schemaVersion 变化自动备份；旧数据默认值兼容。
            try db.alter(table: "ai_usage_logs") { t in
                t.add(column: "contextId", .text).notNull().defaults(to: "")
                t.add(column: "costState", .text).notNull().defaults(to: "")
                t.add(column: "endpointName", .text).notNull().defaults(to: "")
                t.add(column: "cachedKnown", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_ai_usage_context ON ai_usage_logs(contextId)")
        }

        migrator.registerMigration("v16") { db in
            // S20/S21：逐页建库状态持久化（断点续跑/失败页清单/整本覆盖率）。
            // 派生状态不进备份；备份导入时清空，避免与恢复后数据对不上而误跳页。
            try db.create(table: "bank_page_states") { t in
                t.column("materialId", .text).notNull()
                t.column("pageId", .text).notNull()
                t.column("pageIndex", .integer).notNull().defaults(to: 0)
                t.column("status", .text).notNull().defaults(to: "pending")
                t.column("fingerprint", .text).notNull().defaults(to: "")
                t.column("questionsAdded", .integer).notNull().defaults(to: 0)
                t.column("knowledgeAdded", .integer).notNull().defaults(to: 0)
                t.column("lastError", .text).notNull().defaults(to: "")
                t.column("attemptCount", .integer).notNull().defaults(to: 0)
                t.column("updatedAt", .datetime)
                t.primaryKey(["materialId", "pageId"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_bank_page_states_material ON bank_page_states(materialId, pageIndex)")
        }

        migrator.registerMigration("v17") { db in
            // S23/S24/S25：逐页地图状态、详解历史、知识库去重哈希。旧数据默认值兼容。
            try db.alter(table: "agent_page_index") { t in
                t.add(column: "mapStatus", .text).notNull().defaults(to: "")
            }
            try db.alter(table: "question_bank") { t in
                t.add(column: "explanationHistoryJSON", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "knowledge_base") { t in
                t.add(column: "contentHash", .text).notNull().defaults(to: "")
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_knowledge_base_hash ON knowledge_base(contentHash)")
        }

        try migrator.migrate(pool)
        // 阶段2：课标主树种子幂等写入（每次启动刷新预置节点，ID 稳定，不动用户数据）
        KnowledgeTree.ensureSeeded(writer: pool)
        dbWriter = pool
        try "\(Self.schemaVersion)".write(to: markerURL, atomically: true, encoding: .utf8)
    }

    private func pruneBackups(in directory: URL, fileManager: FileManager) throws {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        let backups = files.filter { $0.lastPathComponent.hasPrefix("study-") && $0.pathExtension == "sqlite" }
        let sorted = backups.sorted {
            let d1 = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let d2 = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            return d1 > d2
        }
        for url in sorted.dropFirst(3) {
            try fileManager.removeItem(at: url)
        }
    }
}
