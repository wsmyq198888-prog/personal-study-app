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
            stats.dueCount = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE nextReviewDate < ?", arguments: [tomorrowStart])) ?? 0
            stats.mistakeTotal = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes")) ?? 0
            stats.notMasteredCount = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes WHERE masteryRaw = ?", arguments: ["未掌握"])) ?? 0
            stats.materialTotal = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM materials")) ?? 0
            stats.reviewedTodayCount = (try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT mistakeId) FROM review_logs WHERE reviewedAt >= ? AND reviewedAt < ?", arguments: [todayStart, tomorrowStart])) ?? 0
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
            sql += " AND masteryRaw = '未掌握'"
        case .due:
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: Date())
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            sql += " AND nextReviewDate < ?"
            args.append(tomorrowStart)
        }

        sql += " ORDER BY createdAt DESC"
        return (try? dbWriter.read { db in
            try Mistake.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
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
}
