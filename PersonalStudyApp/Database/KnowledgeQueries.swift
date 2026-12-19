import Foundation
import GRDB

struct RetrievedChunk: Identifiable, Equatable {
    let id: String
    let pageId: String
    let materialId: String
    let materialTitle: String
    let pageNumber: Int
    let subjectRaw: String
    let imagePath: String
    let text: String
}

struct KnowledgePointStat: Identifiable, Equatable {
    var id: String { subjectRaw + "|" + name }
    let name: String
    let subjectRaw: String
    var subject: Subject { Subject(rawValue: subjectRaw) ?? .chinese }
    let mistakeCount: Int
    let notMasteredCount: Int
    let totalWrongCount: Int
    let cardCount: Int
    let lastWrongDate: Date?
    let topErrorReasonRaw: String?
    let weaknessScore: Double
    // 阶段2：待核验错题单列，不计入掌握度/薄弱分
    var pendingVerifyCount: Int = 0
    // S10/S12：确认口径计数（掌握率分母）、未验证变式单列、知识卡掌握/到期
    var confirmedCount: Int = 0
    var masteredCount: Int = 0
    var unverifiedVariantCount: Int = 0
    var cardMasteredCount: Int = 0
    var cardDueCount: Int = 0
    var masteryRate: Double { confirmedCount > 0 ? Double(masteredCount) / Double(confirmedCount) : 0 }
}

private enum KnowledgeSupport {
    static let stopwords: Set<String> = [
        "的", "了", "是", "什么", "怎么", "为什么", "请", "帮我", "一下",
        "这个", "那个", "吗", "呢", "吧", "在", "和", "与", "或", "把",
        "被", "给", "对", "从", "到", "有", "没有", "可以", "应该",
        "需要", "如何", "哪些", "哪个"
    ]

    static func extractKeywords(from query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let separators = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        let parts = trimmed.components(separatedBy: separators)

        var baseWords: [String] = []
        for p in parts {
            let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            if stopwords.contains(t) { continue }
            guard t.count >= 1 else { continue }
            if !baseWords.contains(t) {
                baseWords.append(t)
            }
        }
        guard !baseWords.isEmpty else { return [] }

        var result: [String] = baseWords
        if result.count >= 24 {
            return Array(result.prefix(24))
        }

        for w in baseWords where w.count >= 5 {
            let chars = Array(w)
            let n = chars.count
            if n < 3 { continue }
            var i = 0
            while i + 3 <= n {
                let sub = String(chars[i..<(i + 3)])
                if !result.contains(sub) {
                    result.append(sub)
                    if result.count >= 24 {
                        return Array(result.prefix(24))
                    }
                }
                i += 1
            }
        }
        return Array(result.prefix(24))
    }

    static func countOccurrences(_ needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let r = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = r.upperBound
        }
        return count
    }

    static func preferredText(latex: String, corrected: String, ocr: String) -> String {
        let l = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !l.isEmpty { return l }
        let c = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { return c }
        return ocr.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func makeSnippet(fullText: String, keywords: [String]) -> String {
        let maxLen = 600
        let total = fullText.count
        guard total > 0 else { return "" }
        if total <= maxLen { return fullText }

        var firstHit: Int?
        for kw in keywords {
            if let r = fullText.range(of: kw) {
                let idx = fullText.distance(from: fullText.startIndex, to: r.lowerBound)
                if firstHit == nil || idx < firstHit! {
                    firstHit = idx
                }
            }
        }

        let chars = Array(fullText)
        var start = 0
        if let p = firstHit {
            start = max(0, p - 150)
            if start + maxLen > total {
                start = max(0, total - maxLen)
            }
        }
        let end = min(total, start + maxLen)
        var snippet = String(chars[start..<end])
        if start > 0 { snippet = "…" + snippet }
        if end < total { snippet = snippet + "…" }
        return snippet
    }

    static func escapeLike(_ s: String) -> String {
        var r = s.replacingOccurrences(of: "!", with: "!!")
        r = r.replacingOccurrences(of: "%", with: "!%")
        r = r.replacingOccurrences(of: "_", with: "!_")
        return r
    }

    static func aggregate(mistakes: [Mistake], cards: [KnowledgeCard], lastWrongByMistake: [String: Date] = [:]) -> [KnowledgePointStat] {
        var mistakeMap: [String: [Mistake]] = [:]
        var cardMap: [String: [KnowledgeCard]] = [:]

        for m in mistakes {
            var seen = Set<String>()
            for kp in m.knowledgePoints {
                let trimmed = kp.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
                seen.insert(trimmed)
                let key = m.subjectRaw + "|" + trimmed
                mistakeMap[key, default: []].append(m)
            }
        }

        for c in cards {
            var seen = Set<String>()
            for kp in c.knowledgePoints {
                let trimmed = kp.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
                seen.insert(trimmed)
                let key = c.subjectRaw + "|" + trimmed
                cardMap[key, default: []].append(c)
            }
        }

        let now = Date()
        let sevenDaysAgo = now.addingTimeInterval(-7 * 24 * 3600)
        let allKeys = Set(mistakeMap.keys).union(Set(cardMap.keys))
        var stats: [KnowledgePointStat] = []

        for key in allKeys {
            guard let sep = key.firstIndex(of: "|") else { continue }
            let subjectRaw = String(key[key.startIndex..<sep])
            let name = String(key[key.index(after: sep)...])
            let ms = mistakeMap[key] ?? []
            let cs = cardMap[key] ?? []

            // 阶段2/S08：待核验与未验证变式不污染掌握度与薄弱分，只单列计数
            let unverifiedVariantCount = ms.filter { $0.variantState == "未验证" }.count
            let confirmedMs = ms.filter { $0.verifyStatus != VerifyStatus.pending.rawValue && $0.variantState != "未验证" }
            let pendingCount = ms.count - confirmedMs.count - unverifiedVariantCount
            let notMastered = confirmedMs.filter { $0.masteryRaw != MasteryStatus.mastered.rawValue }.count
            let totalWrong = confirmedMs.reduce(0) { $0 + $1.wrongCount }
            let cardCount = cs.count

            var lastWrong: Date?
            for m in confirmedMs {
                let d = lastWrongByMistake[m.id] ?? m.createdAt
                if lastWrong == nil || d > lastWrong! {
                    lastWrong = d
                }
            }

            let hasRecent = confirmedMs.contains { m in
                let d = lastWrongByMistake[m.id] ?? m.createdAt
                return d >= sevenDaysAgo
            }

            var reasonCounts: [String: Int] = [:]
            for m in confirmedMs {
                // S07 自定义错因按展示名计数，不被九类枚举吞掉
                reasonCounts[m.errorReasonDisplay, default: 0] += 1
            }
            let topReason = reasonCounts.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key

            // S12：只有已掌握知识卡抵扣薄弱分；薄弱分不为负
            let cardMastered = cs.filter { $0.masteryRaw == MasteryStatus.mastered.rawValue }.count
            let tomorrowStart = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now
            let cardDue = cs.filter { $0.nextReviewDate < tomorrowStart }.count
            let score = max(0.0, Double(notMastered) * 3.0
                + Double(totalWrong) * 0.5
                + (hasRecent ? 2.0 : 0.0)
                - Double(cardMastered) * 0.3)

            stats.append(KnowledgePointStat(
                name: name,
                subjectRaw: subjectRaw,
                mistakeCount: ms.count,
                notMasteredCount: notMastered,
                totalWrongCount: totalWrong,
                cardCount: cardCount,
                lastWrongDate: lastWrong,
                topErrorReasonRaw: topReason,
                weaknessScore: score,
                pendingVerifyCount: pendingCount,
                confirmedCount: confirmedMs.count,
                masteredCount: confirmedMs.filter { $0.masteryRaw == MasteryStatus.mastered.rawValue }.count,
                unverifiedVariantCount: unverifiedVariantCount,
                cardMasteredCount: cardMastered,
                cardDueCount: cardDue
            ))
        }

        stats.sort { a, b in
            if a.weaknessScore != b.weaknessScore {
                return a.weaknessScore > b.weaknessScore
            }
            if a.mistakeCount != b.mistakeCount {
                return a.mistakeCount > b.mistakeCount
            }
            if a.subjectRaw != b.subjectRaw {
                return a.subjectRaw < b.subjectRaw
            }
            return a.name < b.name
        }
        return stats
    }
}

extension AppDatabase {

    private func notifyDataChanged() {
        if Thread.isMainThread {
            bumpDataVersion()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.bumpDataVersion()
            }
        }
    }

    // MARK: - Material Page

    func fetchMaterialPage(id: String) -> MaterialPage? {
        guard let dbWriter = dbWriter else { return nil }
        do {
            return try dbWriter.read { db in
                try MaterialPage.fetchOne(db, key: id)
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] fetchMaterialPage 失败: \(error)")
            #endif
            return nil
        }
    }

    // MARK: - Retrieval

    func retrieveMaterialChunks(query: String, subject: Subject?, materialId: String?, limit: Int = 6) -> [RetrievedChunk] {
        guard limit > 0 else { return [] }
        let keywords = KnowledgeSupport.extractKeywords(from: query)
        guard !keywords.isEmpty else { return [] }
        guard let dbWriter = dbWriter else { return [] }

        struct Candidate {
            let pageId: String
            let materialId: String
            let materialTitle: String
            let pageIndex: Int
            let subjectRaw: String
            let imagePath: String
            let fullText: String
            let hitCount: Int
        }

        var candidates: [Candidate] = []
        var seenPageIds = Set<String>()
        let ftsKeywords = keywords.filter { $0.count >= 3 }

        if !ftsKeywords.isEmpty {
            do {
                try dbWriter.read { db in
                    let matchExpr = ftsKeywords
                        .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                        .joined(separator: " OR ")

                    var sql = """
                    SELECT p.id AS pageId, p.materialId AS materialId, p.pageIndex AS pageIndex,
                           p.imagePath AS imagePath, p.ocrText AS ocrText,
                           p.correctedText AS correctedText, p.latexText AS latexText,
                           m.title AS materialTitle, m.subjectRaw AS subjectRaw
                    FROM material_pages_fts
                    JOIN material_pages p ON p.id = material_pages_fts.pageId
                    JOIN materials m ON m.id = p.materialId
                    WHERE material_pages_fts MATCH ?
                    """
                    var args: [any DatabaseValueConvertible] = [matchExpr]
                    if let s = subject {
                        sql += " AND m.subjectRaw = ?"
                        args.append(s.rawValue)
                    }
                    if let mid = materialId, !mid.isEmpty {
                        sql += " AND p.materialId = ?"
                        args.append(mid)
                    }
                    sql += " ORDER BY bm25(material_pages_fts) ASC LIMIT ?"
                    args.append(limit * 2)

                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                    for row in rows {
                        let pid: String = row["pageId"] ?? ""
                        if pid.isEmpty || seenPageIds.contains(pid) { continue }

                        let lat: String = row["latexText"] ?? ""
                        let cor: String = row["correctedText"] ?? ""
                        let ocr: String = row["ocrText"] ?? ""
                        let fullText = KnowledgeSupport.preferredText(latex: lat, corrected: cor, ocr: ocr)
                        if fullText.isEmpty {
                            seenPageIds.insert(pid)
                            continue
                        }
                        seenPageIds.insert(pid)

                        let hit = keywords.reduce(0) { partial, kw in
                            partial + KnowledgeSupport.countOccurrences(kw, in: fullText)
                        }
                        let mid: String = row["materialId"] ?? ""
                        let title: String = row["materialTitle"] ?? ""
                        let pageIndex: Int = row["pageIndex"] ?? 0
                        let sRaw: String = row["subjectRaw"] ?? ""
                        let img: String = row["imagePath"] ?? ""

                        candidates.append(Candidate(
                            pageId: pid,
                            materialId: mid,
                            materialTitle: title,
                            pageIndex: pageIndex,
                            subjectRaw: sRaw,
                            imagePath: img,
                            fullText: fullText,
                            hitCount: hit
                        ))
                    }
                }
            } catch {
                #if DEBUG
                print("[KnowledgeQueries] FTS 检索失败: \(error)")
                #endif
            }
        }

        if candidates.count < limit {
            do {
                try dbWriter.read { db in
                    var sql = """
                    SELECT p.id AS pageId, p.materialId AS materialId, p.pageIndex AS pageIndex,
                           p.imagePath AS imagePath, p.ocrText AS ocrText,
                           p.correctedText AS correctedText, p.latexText AS latexText,
                           m.title AS materialTitle, m.subjectRaw AS subjectRaw
                    FROM material_pages p
                    JOIN materials m ON m.id = p.materialId
                    WHERE (
                    """
                    var args: [any DatabaseValueConvertible] = []
                    var likeClauses: [String] = []
                    for kw in keywords {
                        let p = "%" + KnowledgeSupport.escapeLike(kw) + "%"
                        likeClauses.append("(p.ocrText LIKE ? ESCAPE '!' OR p.correctedText LIKE ? ESCAPE '!' OR p.latexText LIKE ? ESCAPE '!')")
                        args.append(p)
                        args.append(p)
                        args.append(p)
                    }
                    sql += likeClauses.joined(separator: " OR ")
                    sql += ")"

                    if let s = subject {
                        sql += " AND m.subjectRaw = ?"
                        args.append(s.rawValue)
                    }
                    if let mid = materialId, !mid.isEmpty {
                        sql += " AND p.materialId = ?"
                        args.append(mid)
                    }
                    if !seenPageIds.isEmpty {
                        let seenArr = Array(seenPageIds)
                        let placeholders = Array(repeating: "?", count: seenArr.count).joined(separator: ",")
                        sql += " AND p.id NOT IN (\(placeholders))"
                        args.append(contentsOf: seenArr.map { $0 as any DatabaseValueConvertible })
                    }
                    sql += " ORDER BY p.updatedAt DESC LIMIT ?"
                    args.append(max(limit - candidates.count, 1) + 4)

                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                    for row in rows {
                        let pid: String = row["pageId"] ?? ""
                        if pid.isEmpty || seenPageIds.contains(pid) { continue }

                        let lat: String = row["latexText"] ?? ""
                        let cor: String = row["correctedText"] ?? ""
                        let ocr: String = row["ocrText"] ?? ""
                        let fullText = KnowledgeSupport.preferredText(latex: lat, corrected: cor, ocr: ocr)
                        if fullText.isEmpty {
                            seenPageIds.insert(pid)
                            continue
                        }
                        seenPageIds.insert(pid)

                        let hit = keywords.reduce(0) { partial, kw in
                            partial + KnowledgeSupport.countOccurrences(kw, in: fullText)
                        }
                        let mid: String = row["materialId"] ?? ""
                        let title: String = row["materialTitle"] ?? ""
                        let pageIndex: Int = row["pageIndex"] ?? 0
                        let sRaw: String = row["subjectRaw"] ?? ""
                        let img: String = row["imagePath"] ?? ""

                        candidates.append(Candidate(
                            pageId: pid,
                            materialId: mid,
                            materialTitle: title,
                            pageIndex: pageIndex,
                            subjectRaw: sRaw,
                            imagePath: img,
                            fullText: fullText,
                            hitCount: hit
                        ))
                    }
                }
            } catch {
                #if DEBUG
                print("[KnowledgeQueries] LIKE 补充检索失败: \(error)")
                #endif
            }
        }

        var unique: [Candidate] = []
        var finalSeen = Set<String>()
        for c in candidates {
            if finalSeen.contains(c.pageId) { continue }
            finalSeen.insert(c.pageId)
            unique.append(c)
        }

        let ranked = unique.sorted { a, b in
            if a.hitCount != b.hitCount { return a.hitCount > b.hitCount }
            return a.pageIndex < b.pageIndex
        }

        return ranked.prefix(limit).enumerated().map { idx, c in
            RetrievedChunk(
                id: "S\(idx + 1)",
                pageId: c.pageId,
                materialId: c.materialId,
                materialTitle: c.materialTitle,
                pageNumber: c.pageIndex + 1,
                subjectRaw: c.subjectRaw,
                imagePath: c.imagePath,
                text: KnowledgeSupport.makeSnippet(fullText: c.fullText, keywords: keywords)
            )
        }
    }

    // MARK: - Knowledge Cards

    func fetchKnowledgeCards(subject: Subject?, searchText: String) -> [KnowledgeCard] {
        guard let dbWriter = dbWriter else { return [] }
        do {
            return try dbWriter.read { db -> [KnowledgeCard] in
                var sql = "SELECT * FROM knowledge_cards WHERE 1=1"
                var args: [any DatabaseValueConvertible] = []
                if let s = subject {
                    sql += " AND subjectRaw = ?"
                    args.append(s.rawValue)
                }
                let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let p = "%" + KnowledgeSupport.escapeLike(trimmed) + "%"
                    sql += " AND (title LIKE ? ESCAPE '!' OR front LIKE ? ESCAPE '!' OR back LIKE ? ESCAPE '!' OR knowledgePointsJSON LIKE ? ESCAPE '!')"
                    args.append(p)
                    args.append(p)
                    args.append(p)
                    args.append(p)
                }
                sql += " ORDER BY updatedAt DESC"
                return try KnowledgeCard.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] fetchKnowledgeCards 失败: \(error)")
            #endif
            return []
        }
    }

    func fetchKnowledgeCard(id: String) -> KnowledgeCard? {
        guard let dbWriter = dbWriter else { return nil }
        do {
            return try dbWriter.read { db in
                try KnowledgeCard.fetchOne(db, key: id)
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] fetchKnowledgeCard 失败: \(error)")
            #endif
            return nil
        }
    }

    func saveKnowledgeCard(_ card: KnowledgeCard) throws {
        guard let dbWriter = dbWriter else {
            throw NSError(domain: "KnowledgeQueries", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "数据库尚未就绪，请稍后重试"])
        }
        do {
            try dbWriter.write { db in
                try card.save(db)
            }
            notifyDataChanged()
        } catch {
            throw NSError(domain: "KnowledgeQueries",
                          code: (error as NSError).code,
                          userInfo: [NSLocalizedDescriptionKey: "保存知识卡失败：\(chineseErrorMessage(error))"])
        }
    }

    func updateKnowledgeCard(_ card: KnowledgeCard) throws {
        guard let dbWriter = dbWriter else {
            throw NSError(domain: "KnowledgeQueries", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "数据库尚未就绪，请稍后重试"])
        }
        do {
            try dbWriter.write { db in
                try card.update(db)
            }
            notifyDataChanged()
        } catch {
            throw NSError(domain: "KnowledgeQueries",
                          code: (error as NSError).code,
                          userInfo: [NSLocalizedDescriptionKey: "更新知识卡失败：\(chineseErrorMessage(error))"])
        }
    }

    func deleteKnowledgeCard(id: String) throws {
        guard let dbWriter = dbWriter else {
            throw NSError(domain: "KnowledgeQueries", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "数据库尚未就绪，请稍后重试"])
        }
        do {
            try dbWriter.write { db in
                try db.execute(sql: "DELETE FROM knowledge_cards WHERE id = ?", arguments: [id])
            }
            notifyDataChanged()
        } catch {
            throw NSError(domain: "KnowledgeQueries",
                          code: (error as NSError).code,
                          userInfo: [NSLocalizedDescriptionKey: "删除知识卡失败：\(chineseErrorMessage(error))"])
        }
    }

    // MARK: - Knowledge Point Stats

    func knowledgePointStats(subject: Subject?) -> [KnowledgePointStat] {
        guard let dbWriter = dbWriter else { return [] }
        do {
            return try dbWriter.read { db -> [KnowledgePointStat] in
                let mistakes: [Mistake]
                let cards: [KnowledgeCard]
                if let s = subject {
                    mistakes = try Mistake.fetchAll(db,
                        sql: "SELECT * FROM mistakes WHERE subjectRaw = ?",
                        arguments: [s.rawValue])
                    cards = try KnowledgeCard.fetchAll(db,
                        sql: "SELECT * FROM knowledge_cards WHERE subjectRaw = ?",
                        arguments: [s.rawValue])
                } else {
                    mistakes = try Mistake.fetchAll(db)
                    cards = try KnowledgeCard.fetchAll(db)
                }
                let wrongRows = try Row.fetchAll(db,
                    sql: "SELECT mistakeId, MAX(reviewedAt) AS lastWrong FROM review_logs WHERE resultRaw = ? GROUP BY mistakeId",
                    arguments: [ReviewResult.wrong.rawValue])
                var lastWrongByMistake: [String: Date] = [:]
                for row in wrongRows {
                    if let mid = row["mistakeId"] as String?,
                       let d = row["lastWrong"] as Date? {
                        lastWrongByMistake[mid] = d
                    }
                }
                return KnowledgeSupport.aggregate(mistakes: mistakes, cards: cards, lastWrongByMistake: lastWrongByMistake)
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] knowledgePointStats 失败: \(error)")
            #endif
            return []
        }
    }

    func mistakesForKnowledgePoint(name: String, subject: Subject) -> [Mistake] {
        guard let dbWriter = dbWriter else { return [] }
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return [] }
        do {
            let rows = try dbWriter.read { db -> [Mistake] in
                try Mistake.fetchAll(db,
                    sql: "SELECT * FROM mistakes WHERE subjectRaw = ? ORDER BY nextReviewDate ASC",
                    arguments: [subject.rawValue])
            }
            return rows.filter { m in
                m.knowledgePoints.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == target }
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] mistakesForKnowledgePoint 失败: \(error)")
            #endif
            return []
        }
    }

    func cardsForKnowledgePoint(name: String, subject: Subject) -> [KnowledgeCard] {
        guard let dbWriter = dbWriter else { return [] }
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return [] }
        do {
            let rows = try dbWriter.read { db -> [KnowledgeCard] in
                try KnowledgeCard.fetchAll(db,
                    sql: "SELECT * FROM knowledge_cards WHERE subjectRaw = ? ORDER BY updatedAt DESC",
                    arguments: [subject.rawValue])
            }
            return rows.filter { c in
                c.knowledgePoints.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == target }
            }
        } catch {
            #if DEBUG
            print("[KnowledgeQueries] cardsForKnowledgePoint 失败: \(error)")
            #endif
            return []
        }
    }
}
