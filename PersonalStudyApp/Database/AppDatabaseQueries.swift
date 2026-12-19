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
            let dueMistakes = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE nextReviewDate < ? AND variantState != '未验证'", arguments: [tomorrowStart])) ?? 0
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

    /// S12 掌握度统计：与原始记录同源对账（待核验/未验证变式单列，不进掌握率分母）。
    func masteryOverview() -> MasteryOverview {
        guard let dbWriter else { return MasteryAggregator.overview(mistakes: [], cards: [], reviewResultRaws7d: []) }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        return (try? dbWriter.read { db -> MasteryOverview in
            let mistakes = try Mistake.fetchAll(db)
            let cards = try KnowledgeCard.fetchAll(db)
            let raws = try String.fetchAll(db, sql: "SELECT resultRaw FROM review_logs WHERE reviewedAt >= ? UNION ALL SELECT resultRaw FROM knowledge_card_review_logs WHERE reviewedAt >= ?",
                                           arguments: [weekStart, weekStart])
            return MasteryAggregator.overview(mistakes: mistakes, cards: cards, reviewResultRaws7d: raws)
        }) ?? MasteryAggregator.overview(mistakes: [], cards: [], reviewResultRaws7d: [])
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
            let like = BankBuildCore.likePattern(q) // S22 %/_ 按字面搜，不当通配符
            if q.count >= 3 {
                let escaped = q.replacingOccurrences(of: "\"", with: "\"\"")
                let pattern = "\"\(escaped)\""
                sql += " AND (title LIKE ? ESCAPE '\\' OR chapter LIKE ? ESCAPE '\\' OR grade LIKE ? ESCAPE '\\' OR sourceType LIKE ? ESCAPE '\\' OR tagsJSON LIKE ? ESCAPE '\\' OR id IN (SELECT materialId FROM material_pages WHERE id IN (SELECT pageId FROM material_pages_fts WHERE material_pages_fts MATCH ?)))"
                args.append(like); args.append(like); args.append(like); args.append(like); args.append(like)
                args.append(pattern)
            } else {
                sql += " AND (title LIKE ? ESCAPE '\\' OR chapter LIKE ? ESCAPE '\\' OR grade LIKE ? ESCAPE '\\' OR sourceType LIKE ? ESCAPE '\\' OR tagsJSON LIKE ? ESCAPE '\\' OR id IN (SELECT materialId FROM material_pages WHERE ocrText LIKE ? ESCAPE '\\' OR correctedText LIKE ? ESCAPE '\\' OR latexText LIKE ? ESCAPE '\\'))"
                for _ in 0..<8 { args.append(like) }
            }
        }

        sql += " ORDER BY updatedAt DESC"
        return (try? dbWriter.read { db in
            try Material.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
    }

    /// S22 页级搜索命中：定位到具体资料+页码，片段与原文对账（高亮段=原文子串）。
    struct PageSearchHit: Identifiable {
        var id: String { "\(material.id)-\(pageIndex)" }
        let material: Material
        let pageIndex: Int
        let bodyText: String
    }

    func searchPageHits(subject: Subject?, query rawQuery: String, limit: Int = 50) -> [PageSearchHit] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let dbWriter else { return [] }
        let like = BankBuildCore.likePattern(q)
        var sql = """
            SELECT p.materialId AS mid, p.pageIndex AS idx, p.ocrText AS ocr,
                   p.correctedText AS corrected, p.latexText AS latex
            FROM material_pages p JOIN materials m ON m.id = p.materialId
            WHERE (p.ocrText LIKE ? ESCAPE '\\' OR p.correctedText LIKE ? ESCAPE '\\'
                   OR p.latexText LIKE ? ESCAPE '\\' OR m.title LIKE ? ESCAPE '\\'
                   OR m.chapter LIKE ? ESCAPE '\\' OR m.sourceType LIKE ? ESCAPE '\\')
            """
        var args: [DatabaseValueConvertible] = [like, like, like, like, like, like]
        if let subject {
            sql += " AND m.subjectRaw = ?"
            args.append(subject.rawValue)
        }
        sql += " ORDER BY m.updatedAt DESC, p.pageIndex ASC LIMIT ?"
        args.append(max(1, limit))
        let rows = (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
        let materialsById = Dictionary(uniqueKeysWithValues:
            fetchMaterials(subject: subject, searchText: "").map { ($0.id, $0) })
        return rows.compactMap { row in
            let mid: String = (row["mid"] as String?) ?? ""
            guard let material = materialsById[mid] else { return nil }
            let corrected: String = (row["corrected"] as String?) ?? ""
            let ocr: String = (row["ocr"] as String?) ?? ""
            let latex: String = (row["latex"] as String?) ?? ""
            // 片段取真正含关键词的那份文本，保证高亮与原文对得上
            let body = [corrected, ocr, latex].first {
                $0.range(of: q, options: .caseInsensitive) != nil
            } ?? [corrected, ocr, latex].first { !$0.isEmpty } ?? material.title
            return PageSearchHit(material: material,
                                 pageIndex: (row["idx"] as Int?) ?? 0,
                                 bodyText: body)
        }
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
            sql += " AND nextReviewDate < ? AND variantState != '未验证'"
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

    /// S05 新错题自动入复习计划：从未复习过的新题到期日对齐今天零点，
    /// 保存后今天页立刻可见、可开始复习（各录入入口统一走这里，不再各设明天）。
    /// 已复习过的记录（如恢复/迁移路径）不改到期日。
    private func enrolledForToday(_ mistake: Mistake) -> Mistake {
        var m = mistake
        // S08：未验证变式题不进正式复习（待审核），确认后由 confirmMistake 放行入队
        if m.reviewCount == 0 && m.lastReviewDate == nil && m.variantState != "未验证" {
            m.nextReviewDate = Calendar.current.startOfDay(for: Date())
        }
        return m
    }

    func saveMistake(_ mistake: Mistake) throws {
        let enrolled = enrolledForToday(mistake)
        try write { db in try enrolled.insert(db) }
    }

    /// S02 幂等保存：同一草稿 id 重复点保存/失败重试只入库一次。
    /// 单事务内按主键查存（主键唯一键兜底），已存在返回 false 不覆盖、不重复。
    func saveMistakeIdempotent(_ mistake: Mistake) throws -> Bool {
        let enrolled = enrolledForToday(mistake)
        return try write { db in
            if try Mistake.fetchOne(db, key: enrolled.id) != nil {
                return false
            }
            try enrolled.insert(db)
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
    func applyReview(mistakeId: String, result: ReviewResult, timeSeconds: Int, reviewToken: String? = nil) throws -> Mistake {
        try write { db in
            guard var mistake = try Mistake.fetchOne(db, key: mistakeId) else {
                throw NSError(domain: "AppDatabase", code: 3, userInfo: [NSLocalizedDescriptionKey: "错题不存在，可能已被删除"])
            }
            // S05 幂等：同一评分 token 已落库（快速连点/重试）直接返回现状，
            // 不重复插历史、不重复推进 FSRS/reviewCount。token 即日志主键。
            var logId = UUID().uuidString
            if let reviewToken, !reviewToken.isEmpty {
                if let existing = try ReviewLog.fetchOne(db, key: reviewToken) {
                    if existing.mistakeId == mistakeId {
                        return mistake
                    }
                    // token 被别的题占用（视图复用等异常）：换新日志 id，不让主键冲突吞掉本次评分
                } else {
                    logId = reviewToken
                }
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
            log.id = logId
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
    func applyCardReview(cardId: String, result: ReviewResult, reviewToken: String? = nil) throws -> KnowledgeCard {
        try write { db in
            guard var card = try KnowledgeCard.fetchOne(db, key: cardId) else {
                throw NSError(domain: "AppDatabase", code: 4, userInfo: [NSLocalizedDescriptionKey: "知识卡不存在，可能已被删除"])
            }
            // S05 幂等：同 applyReview，token 已落库不重复评分
            var logId = UUID().uuidString
            if let reviewToken, !reviewToken.isEmpty {
                if let existing = try KnowledgeCardReviewLog.fetchOne(db, key: reviewToken) {
                    if existing.cardId == cardId {
                        return card
                    }
                    // token 被别的卡占用：换新日志 id，不让主键冲突吞掉本次评分
                } else {
                    logId = reviewToken
                }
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
            log.id = logId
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
            try Mistake.fetchAll(db, sql: "SELECT * FROM mistakes WHERE nextReviewDate < ? AND variantState != '未验证' ORDER BY nextReviewDate ASC, subjectRaw ASC, createdAt ASC",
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
            let rows = try Row.fetchAll(db, sql: "SELECT subjectRaw, COUNT(*) AS c FROM (SELECT subjectRaw FROM mistakes WHERE nextReviewDate < ? AND variantState != '未验证' UNION ALL SELECT subjectRaw FROM knowledge_cards WHERE nextReviewDate < ?) GROUP BY subjectRaw",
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
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (SELECT nextReviewDate FROM mistakes WHERE nextReviewDate >= ? AND nextReviewDate < ? AND variantState != '未验证' UNION ALL SELECT nextReviewDate FROM knowledge_cards WHERE nextReviewDate >= ? AND nextReviewDate < ?)",
                              arguments: [tomorrowStart, dayAfterStart, tomorrowStart, dayAfterStart])) ?? 0
        }) ?? 0
    }

    /// S05 今天已评分结果（key "m:<id>"/"c:<id>"，取今天最新一次）。
    /// 会话恢复时用它识别「强退前已落库但会话进度没存上」的项，跳过不重评，
    /// 保证重启状态不回退、历史不重复。
    func todayReviewResults() -> [String: ReviewResult] {
        guard let dbWriter else { return [:] }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return (try? dbWriter.read { db -> [String: ReviewResult] in
            var results: [String: ReviewResult] = [:]
            let mistakeRows = try Row.fetchAll(db, sql: "SELECT mistakeId, resultRaw FROM review_logs WHERE reviewedAt >= ? AND reviewedAt < ? ORDER BY reviewedAt ASC",
                                               arguments: [todayStart, tomorrowStart])
            for row in mistakeRows {
                guard let mistakeId = row["mistakeId"] as String?,
                      let raw = row["resultRaw"] as String?,
                      let result = ReviewResult(rawValue: raw) else { continue }
                results["m:" + mistakeId] = result
            }
            let cardRows = try Row.fetchAll(db, sql: "SELECT cardId, resultRaw FROM knowledge_card_review_logs WHERE reviewedAt >= ? AND reviewedAt < ? ORDER BY reviewedAt ASC",
                                            arguments: [todayStart, tomorrowStart])
            for row in cardRows {
                guard let cardId = row["cardId"] as String?,
                      let raw = row["resultRaw"] as String?,
                      let result = ReviewResult(rawValue: raw) else { continue }
                results["c:" + cardId] = result
            }
            return results
        }) ?? [:]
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
