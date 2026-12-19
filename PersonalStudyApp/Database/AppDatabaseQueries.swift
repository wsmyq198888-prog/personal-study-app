import Foundation
import GRDB

extension AppDatabase {
    func todayStats() -> TodayStats {
        guard let dbWriter else { return TodayStats() }
        return (try? dbWriter.read { db -> TodayStats in
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: Date())
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)

            var stats = TodayStats()
            // 阶段3：今日任务 = 到期错题 + 到期知识点卡
            let dueMistakes = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE nextReviewDate < ?", arguments: [tomorrowStart])) ?? 0
            let dueCards = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_cards WHERE nextReviewDate < ?", arguments: [tomorrowStart])) ?? 0
            stats.dueCount = dueMistakes + dueCards
            stats.mistakeTotal = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes")) ?? 0
            stats.notMasteredCount = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE masteryRaw = ?", arguments: ["未掌握"])) ?? 0
            stats.materialTotal = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM materials")) ?? 0
            let reviewedMistakes = (try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT mistakeId) FROM review_logs WHERE reviewedAt >= ? AND reviewedAt < ?", arguments: [todayStart, tomorrowStart])) ?? 0
            let reviewedCards = (try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT cardId) FROM knowledge_card_review_logs WHERE reviewedAt >= ? AND reviewedAt < ?", arguments: [todayStart, tomorrowStart])) ?? 0
            stats.reviewedTodayCount = reviewedMistakes + reviewedCards
            return stats
        }) ?? TodayStats()
    }

    func subjectMaterialCounts() -> [String: Int] {
        guard let dbWriter else { return [:] }
        return (try? dbWriter.read { db -> [String: Int] in
            let rows = try Row.fetchAll(db, sql: "SELECT subjectRaw, COUNT(*) AS c FROM materials GROUP BY subjectRaw")
            var result: [String: Int] = [:]
            for row in rows {
                if let subject = row["subjectRaw"] as String? {
                    result[subject] = (row["c"] as Int?) ?? 0
                }
            }
            return result
        }) ?? [:]
    }

    func subjectMistakeCounts() -> [String: Int] {
        guard let dbWriter else { return [:] }
        return (try? dbWriter.read { db -> [String: Int] in
            let rows = try Row.fetchAll(db, sql: "SELECT subjectRaw, COUNT(*) AS c FROM mistakes GROUP BY subjectRaw")
            var result: [String: Int] = [:]
            for row in rows {
                if let subject = row["subjectRaw"] as String? {
                    result[subject] = (row["c"] as Int?) ?? 0
                }
            }
            return result
        }) ?? [:]
    }

    func fetchMaterials(subject: Subject?, searchText: String) -> [Material] {
        guard let dbWriter else { return [] }
        var sql = "SELECT * FROM materials WHERE 1=1"
        var args: [DatabaseValueConvertible] = []

        if let subject {
            sql += " AND subjectRaw = ?"
            args.append(subject.rawValue)
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            let like = "%\(q)%"
            if q.count >= 3 {
                let escaped = q.replacingOccurrences(of: "\"", with: "\"\"")
                let pattern = "\"\(escaped)\""
                sql += " AND (title LIKE ? OR chapter LIKE ? OR grade LIKE ? OR tagsJSON LIKE ? OR id IN (SELECT materialId FROM material_pages WHERE id IN (SELECT pageId FROM material_pages_fts WHERE material_pages_fts MATCH ?)))"
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(pattern)
            } else {
                sql += " AND (title LIKE ? OR chapter LIKE ? OR grade LIKE ? OR tagsJSON LIKE ? OR id IN (SELECT materialId FROM material_pages WHERE ocrText LIKE ? OR correctedText LIKE ? OR latexText LIKE ?))"
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(like)
                args.append(like)
            }
        }

        sql += " ORDER BY updatedAt DESC"
        return (try? dbWriter.read { db in
            try Material.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
    }

    func pageCount(materialId: String) -> Int {
        guard let dbWriter else { return 0 }
        return (try? dbWriter.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM material_pages WHERE materialId = ?", arguments: [materialId])) ?? 0
        }) ?? 0
    }

    func fetchMistakes(filter: MistakeFilter) -> [Mistake] {
        fetchMistakes(filter: filter, searchText: "", errorReason: nil, mastery: nil)
    }

    func fetchMistakes(filter: MistakeFilter, searchText: String, errorReason: ErrorReason?, mastery: MasteryStatus?) -> [Mistake] {
        guard let dbWriter else { return [] }
        var sql = "SELECT * FROM mistakes WHERE 1=1"
        var args: [DatabaseValueConvertible] = []

        switch filter {
        case .all:
            break
        case .subject(let subject):
            sql += " AND subjectRaw = ?"
            args.append(subject.rawValue)
        case .notMastered:
            sql += " AND masteryRaw = ?"
            args.append(MasteryStatus.notMastered.rawValue)
        case .due:
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: Date())
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            sql += " AND nextReviewDate < ?"
            args.append(tomorrowStart)
        }

        if let errorReason {
            sql += " AND errorReasonRaw = ?"
            args.append(errorReason.rawValue)
        }
        if let mastery {
            sql += " AND masteryRaw = ?"
            args.append(mastery.rawValue)
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            let like = "%\(q)%"
            if q.count >= 3 {
                let escaped = q.replacingOccurrences(of: "\"", with: "\"\"")
                let pattern = "\"\(escaped)\""
                sql += " AND (questionText LIKE ? OR chapter LIKE ? OR tagsJSON LIKE ? OR knowledgePointsJSON LIKE ? OR correctAnswer LIKE ? OR explanationText LIKE ? OR id IN (SELECT mistakeId FROM mistakes_fts WHERE mistakes_fts MATCH ?))"
                for _ in 0..<6 { args.append(like) }
                args.append(pattern)
            } else {
                sql += " AND (questionText LIKE ? OR chapter LIKE ? OR tagsJSON LIKE ? OR knowledgePointsJSON LIKE ? OR correctAnswer LIKE ? OR explanationText LIKE ?)"
                for _ in 0..<6 { args.append(like) }
            }
        }

        sql += " ORDER BY nextReviewDate ASC, createdAt DESC"
        return (try? dbWriter.read { db in
            try Mistake.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
    }

    // MARK: - 错题本（第3步）

    func saveMistake(_ mistake: Mistake) throws {
        try write { db in try mistake.insert(db) }
    }

    /// S02 幂等保存：同一草稿 id 重复点保存/失败重试只入库一次。
    /// 单事务内按主键查存（主键唯一键兜底），已存在返回 false 不覆盖、不重复。
    func saveMistakeIdempotent(_ mistake: Mistake) throws -> Bool {
        try write { db in
            if try Mistake.fetchOne(db, key: mistake.id) != nil {
                return false
            }
            try mistake.insert(db)
            return true
        }
    }

    func updateMistake(_ mistake: Mistake) throws {
        try write { db in try mistake.update(db) }
    }

    func fetchMistake(id: String) -> Mistake? {
        guard let dbWriter else { return nil }
        return try? dbWriter.read { db in try Mistake.fetchOne(db, key: id) }
    }

    /// 删除错题（复习日志级联删除），返回需删除的图片文件名
    func deleteMistake(id: String) throws -> [String] {
        try write { db in
            var files: [String] = []
            if let mistake = try Mistake.fetchOne(db, key: id) {
                if !mistake.imagePath.isEmpty { files.append(mistake.imagePath) }
                if !mistake.cleanImagePath.isEmpty { files.append(mistake.cleanImagePath) }
            }
            try db.execute(sql: "DELETE FROM mistakes WHERE id = ?", arguments: [id])
            return files
        }
    }

    func fetchReviewLogs(mistakeId: String) -> [ReviewLog] {
        guard let dbWriter else { return [] }
        return (try? dbWriter.read { db in
            try ReviewLog.fetchAll(db, sql: "SELECT * FROM review_logs WHERE mistakeId = ? ORDER BY reviewedAt DESC", arguments: [mistakeId])
        }) ?? []
    }

    /// 记录一次重做自评，FSRS-6 按记忆状态排下次复习（难题加密、易题拉长）。
    /// 三档映射：做错=again / 提示后做对=hard / 独立做对=good。
    /// FSRS 计算失败时兜底明天再复习，复习记录照常落库，绝不丢。
    func applyReview(mistakeId: String, result: ReviewResult, timeSeconds: Int) throws -> Mistake {
        try write { db in
            guard var mistake = try Mistake.fetchOne(db, key: mistakeId) else {
                throw NSError(domain: "AppDatabase", code: 3, userInfo: [NSLocalizedDescriptionKey: "错题不存在，可能已被删除"])
            }
            let now = Date()
            let calendar = Calendar.current
            mistake.estimateFSRSIfNeeded()

            let scheduled = FSRSScheduler.apply(result: result, to: mistake.fsrsState, now: now)
            if let scheduled {
                mistake.fsrsState = scheduled
            } else {
                mistake.intervalDays = 1
                mistake.nextReviewDate = calendar.date(byAdding: .day, value: 1,
                                                       to: calendar.startOfDay(for: now)) ?? now
            }
            mistake.masteryRaw = FSRSScheduler.mastery(stability: mistake.fsrsStability,
                                                       result: result).rawValue

            var log = ReviewLog()
            log.mistakeId = mistakeId
            log.reviewedAt = now
            log.resultRaw = result.rawValue
            log.timeSeconds = max(0, timeSeconds)
            // 记下 FSRS 状态，为将来离线优化参数攒数据
            log.note = String(format: "FSRS %@ S=%.2f D=%.2f due=%dd",
                              FSRSScheduler.rating(for: result).stringValue,
                              mistake.fsrsStability, mistake.fsrsDifficulty, mistake.intervalDays)
            try log.insert(db)

            // 接通打卡表：当天有复习就记一行，分钟数累加
            let todayStart = calendar.startOfDay(for: now)
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            let minutes = max(1, Int((Double(max(0, timeSeconds)) / 60.0).rounded()))
            if var checkIn = try CheckIn.fetchOne(db, sql: "SELECT * FROM check_ins WHERE date >= ? AND date < ? ORDER BY date ASC LIMIT 1",
                                                  arguments: [todayStart, tomorrowStart]) {
                checkIn.minutes += minutes
                try checkIn.update(db)
            } else {
                var checkIn = CheckIn()
                checkIn.date = todayStart
                checkIn.minutes = minutes
                try checkIn.insert(db)
            }

            // 阶段2：复习独立做对 → AI 解析转已确认（已纠错不降级）
            if result == .independent && mistake.verifyStatus == VerifyStatus.pending.rawValue {
                mistake.verifyStatus = VerifyStatus.confirmed.rawValue
            }
            mistake.reviewCount += 1
            mistake.totalTimeSeconds += max(0, timeSeconds)
            mistake.lastReviewDate = now
            mistake.updatedAt = now
            switch result {
            case .independent:
                mistake.consecutiveCorrect += 1
            case .hinted:
                mistake.consecutiveCorrect = 0
            case .wrong:
                mistake.consecutiveCorrect = 0
                mistake.wrongCount += 1
            }
            try mistake.update(db)
            return mistake
        }
    }

    /// 知识卡自评，同样走 FSRS-6 调度并记复习日志。
    func applyCardReview(cardId: String, result: ReviewResult) throws -> KnowledgeCard {
        try write { db in
            guard var card = try KnowledgeCard.fetchOne(db, key: cardId) else {
                throw NSError(domain: "AppDatabase", code: 4, userInfo: [NSLocalizedDescriptionKey: "知识卡不存在，可能已被删除"])
            }
            let now = Date()
            let calendar = Calendar.current
            card.estimateFSRSIfNeeded()

            if let scheduled = FSRSScheduler.apply(result: result, to: card.fsrsState, now: now) {
                card.fsrsState = scheduled
            } else {
                card.intervalDays = 1
                card.nextReviewDate = calendar.date(byAdding: .day, value: 1,
                                                    to: calendar.startOfDay(for: now)) ?? now
            }
            card.masteryRaw = FSRSScheduler.mastery(stability: card.fsrsStability,
                                                    result: result).rawValue
            card.consecutiveCorrect = result == .independent ? card.consecutiveCorrect + 1 : 0
            card.lastReviewDate = now
            card.updatedAt = now
            try card.update(db)

            var log = KnowledgeCardReviewLog()
            log.cardId = cardId
            log.reviewedAt = now
            log.resultRaw = result.rawValue
            log.note = String(format: "FSRS %@ S=%.2f D=%.2f due=%dd",
                              FSRSScheduler.rating(for: result).stringValue,
                              card.fsrsStability, card.fsrsDifficulty, card.intervalDays)
            try log.insert(db)
            return card
        }
    }

    func counts() -> (materials: Int, mistakes: Int, pages: Int, cards: Int) {
        guard let dbWriter else { return (0, 0, 0, 0) }
        return (try? dbWriter.read { db -> (materials: Int, mistakes: Int, pages: Int, cards: Int) in
            let materials = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM materials")) ?? 0
            let mistakes = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes")) ?? 0
            let pages = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM material_pages")) ?? 0
            let cards = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_cards")) ?? 0
            return (materials: materials, mistakes: mistakes, pages: pages, cards: cards)
        }) ?? (0, 0, 0, 0)
    }

    func aiUsageThisMonth() -> (total: Int, failures: Int, cacheHits: Int, byModel: [(model: String, count: Int)]) {
        guard let dbWriter else { return (0, 0, 0, []) }
        return (try? dbWriter.read { db -> (total: Int, failures: Int, cacheHits: Int, byModel: [(model: String, count: Int)]) in
            let monthStart = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()

            let total = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ai_usage_logs WHERE usedAt >= ?", arguments: [monthStart])) ?? 0
            let failures = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ai_usage_logs WHERE usedAt >= ? AND success = 0", arguments: [monthStart])) ?? 0
            let cacheHits = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ai_usage_logs WHERE usedAt >= ? AND cacheHit = 1", arguments: [monthStart])) ?? 0

            let rows = try Row.fetchAll(db, sql: "SELECT modelName AS model, COUNT(*) AS c FROM ai_usage_logs WHERE usedAt >= ? GROUP BY modelName ORDER BY c DESC", arguments: [monthStart])
            var byModel: [(model: String, count: Int)] = []
            for row in rows {
                if let model = row["model"] as String? {
                    byModel.append((model: model, count: (row["c"] as Int?) ?? 0))
                }
            }

            return (total: total, failures: failures, cacheHits: cacheHits, byModel: byModel)
        }) ?? (0, 0, 0, [])
    }

    // MARK: - 资料库（第2步）

    func saveMaterial(_ material: Material, pages: [MaterialPage]) throws {
        try write { db in
            try material.insert(db)
            for page in pages { try page.insert(db) }
        }
    }

    func fetchPages(materialId: String) -> [MaterialPage] {
        guard let dbWriter else { return [] }
        return (try? dbWriter.read { db in
            try MaterialPage.fetchAll(db, sql: "SELECT * FROM material_pages WHERE materialId = ? ORDER BY pageIndex ASC", arguments: [materialId])
        }) ?? []
    }

    func updatePageText(pageId: String, corrected: String, latex: String) throws {
        try write { db in
            try db.execute(sql: "UPDATE material_pages SET correctedText = ?, latexText = ?, updatedAt = ? WHERE id = ?",
                           arguments: [corrected, latex, Date(), pageId])
            if let mid = try String.fetchOne(db, sql: "SELECT materialId FROM material_pages WHERE id = ?", arguments: [pageId]) {
                try db.execute(sql: "UPDATE materials SET updatedAt = ? WHERE id = ?", arguments: [Date(), mid])
            }
        }
    }

    func updateMaterial(_ material: Material) throws {
        try write { db in try material.update(db) }
    }

    /// 删除资料（页面级联删除），返回需删除的图片文件名
    func deleteMaterial(id: String) throws -> [String] {
        try write { db in
            let files = try String.fetchAll(db, sql: "SELECT imagePath FROM material_pages WHERE materialId = ? AND imagePath <> ''", arguments: [id])
            try db.execute(sql: "DELETE FROM materials WHERE id = ?", arguments: [id])
            return files
        }
    }

    // MARK: - 每日复习（第5步）

    /// 全部到期错题（含已掌握的长间隔巩固），按到期日、科目排序
    func dueMistakes() -> [Mistake] {
        guard let dbWriter else { return [] }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return (try? dbWriter.read { db in
            try Mistake.fetchAll(db, sql: "SELECT * FROM mistakes WHERE nextReviewDate < ? ORDER BY nextReviewDate ASC, subjectRaw ASC, createdAt ASC",
                                 arguments: [tomorrowStart])
        }) ?? []
    }

    /// 全部到期知识点卡，按到期日、科目排序
    func dueKnowledgeCards() -> [KnowledgeCard] {
        guard let dbWriter else { return [] }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return (try? dbWriter.read { db in
            try KnowledgeCard.fetchAll(db, sql: "SELECT * FROM knowledge_cards WHERE nextReviewDate < ? ORDER BY nextReviewDate ASC, subjectRaw ASC, createdAt ASC",
                                       arguments: [tomorrowStart])
        }) ?? []
    }

    /// 六科待复习分布（subjectRaw -> 数量）
    func dueCountsBySubject() -> [String: Int] {
        guard let dbWriter else { return [:] }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return (try? dbWriter.read { db -> [String: Int] in
            let rows = try Row.fetchAll(db, sql: "SELECT subjectRaw, COUNT(*) AS c FROM (SELECT subjectRaw FROM mistakes WHERE nextReviewDate < ? UNION ALL SELECT subjectRaw FROM knowledge_cards WHERE nextReviewDate < ?) GROUP BY subjectRaw",
                                        arguments: [tomorrowStart, tomorrowStart])
            var result: [String: Int] = [:]
            for row in rows {
                if let subject = row["subjectRaw"] as String? {
                    result[subject] = (row["c"] as Int?) ?? 0
                }
            }
            return result
        }) ?? [:]
    }

    /// 下一次复习日期（明天及以后最近的错题到期日），无则 nil
    func nextUpcomingReviewDate() -> Date? {
        guard let dbWriter else { return nil }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return try? dbWriter.read { db in
            try Date.fetchOne(db, sql: "SELECT MIN(nextReviewDate) FROM (SELECT nextReviewDate FROM mistakes WHERE nextReviewDate >= ? UNION ALL SELECT nextReviewDate FROM knowledge_cards WHERE nextReviewDate >= ?)",
                              arguments: [tomorrowStart, tomorrowStart])
        } ?? nil
    }

    /// 明天到期数量
    func tomorrowDueCount() -> Int {
        guard let dbWriter else { return 0 }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        let dayAfterStart = calendar.date(byAdding: .day, value: 2, to: todayStart) ?? todayStart.addingTimeInterval(172_800)
        return (try? dbWriter.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (SELECT nextReviewDate FROM mistakes WHERE nextReviewDate >= ? AND nextReviewDate < ? UNION ALL SELECT nextReviewDate FROM knowledge_cards WHERE nextReviewDate >= ? AND nextReviewDate < ?)",
                              arguments: [tomorrowStart, dayAfterStart, tomorrowStart, dayAfterStart])) ?? 0
        }) ?? 0
    }

    /// 连续复习天数：复习日志与打卡表取并集，今天没复习则从昨天往前数
    func streakDays() -> Int {
        guard let dbWriter else { return 0 }
        let calendar = Calendar.current
        let days: Set<Date> = (try? dbWriter.read { db -> Set<Date> in
            var result = Set<Date>()
            let logDates = try Date.fetchAll(db, sql: "SELECT reviewedAt FROM review_logs UNION ALL SELECT reviewedAt FROM knowledge_card_review_logs")
            for date in logDates { result.insert(calendar.startOfDay(for: date)) }
            let checkInDates = try Date.fetchAll(db, sql: "SELECT date FROM check_ins")
            for date in checkInDates { result.insert(calendar.startOfDay(for: date)) }
            return result
        }) ?? []
        guard !days.isEmpty else { return 0 }
        var cursor = calendar.startOfDay(for: Date())
        if !days.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor), days.contains(yesterday) else { return 0 }
            cursor = yesterday
        }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }

    /// 最近录入的错题
    func recentMistakes(limit: Int) -> [Mistake] {
        guard let dbWriter else { return [] }
        return (try? dbWriter.read { db in
            try Mistake.fetchAll(db, sql: "SELECT * FROM mistakes ORDER BY createdAt DESC LIMIT ?", arguments: [max(1, limit)])
        }) ?? []
    }
}
