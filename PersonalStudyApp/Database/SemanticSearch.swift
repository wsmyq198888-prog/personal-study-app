// PersonalStudyApp/Database/SemanticSearch.swift
import Foundation
import GRDB

struct SemanticResult: Identifiable {
    enum Kind {
        case materialPage
        case mistake
    }

    let id: String
    let kind: Kind
    let material: Material?
    let page: MaterialPage?
    let mistake: Mistake?
    let title: String
    let snippet: String
    let score: Double
    let subject: Subject
    let matchedTerms: [String]
    /// 命中来源说明：关键词+语义 / 仅关键词 / 仅语义相近
    var relevanceNote: String = ""
}

enum SemanticSearchService {

    // MARK: - 查询扩展（轻量模型）

    @MainActor
    static func expandQuery(_ query: String, config: AIConfig, database: AppDatabase) async throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard config.isConfigured else { throw AIError.notConfigured }

        var effective = config
        let lightModel = config.lightModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let lightKey = config.lightAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lightModel.isEmpty {
            effective.model = lightModel
            if !lightKey.isEmpty { effective.apiKey = lightKey }
        }

        let system = """
        你是高中学习资料的检索扩展助手。请根据用户给出的检索词，输出用于全文检索的扩展词条。
        要求：只输出一个 JSON 字符串数组（形如 ["词1","词2"]），共 8~14 个词条，
        覆盖同义词、相关知识点、公式名、上下位概念。
        不要输出任何解释，不要输出 Markdown 代码块，不要输出数组以外的任何文字。
        """

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: system),
            AIChatMessage(role: .user, text: trimmed)
        ]

        let stream = AIService.streamChat(
            config: effective,
            messages: messages,
            purpose: "semantic-expansion",
            contextId: trimmed,
            useCache: true,
            database: database
        )

        var buffer = ""
        do {
            for try await event in stream {
                switch event {
                case .delta(let text):
                    buffer += text
                case .finished:
                    break
                }
            }
        } catch {
            DiagnosticLog.record(database: database, taskId: "semantic-expansion",
                                 stage: "检索扩展失败已降级关键词", model: effective.model,
                                 error: error)
            return [trimmed]
        }

        let terms = parseTerms(buffer, fallback: trimmed)
        if terms == [trimmed] && !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DiagnosticLog.record(database: database, taskId: "semantic-expansion",
                                 stage: "检索扩展解析失败已降级关键词", model: effective.model,
                                 errorType: "parseFailed", snippet: buffer)
        }
        return terms
    }

    private static func parseTerms(_ raw: String, fallback: String) -> [String] {
        let cleaned = raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```JSON", with: "")
            .replacingOccurrences(of: "```", with: "")

        var parsed: [String] = []
        // 统一走 AgentJSON 健壮解析；失败再走分隔符兜底拆分
        if let array = AgentJSON.decodeArray([String].self, from: cleaned) {
            parsed = array
        } else if let start = cleaned.firstIndex(of: "["),
           let end = cleaned.lastIndex(of: "]"),
           start < end {
            do {
                let afterStart = cleaned.index(after: start)
                if afterStart <= end {
                    let inner = String(cleaned[afterStart..<end])
                    let trimSet = CharacterSet(charactersIn: " \"'“”‘’\t\n[]")
                    parsed = inner
                        .components(separatedBy: CharacterSet(charactersIn: ",，、;；|\n"))
                        .map { $0.trimmingCharacters(in: trimSet) }
                }
            }
        }

        var seen = Set<String>()
        var result: [String] = []
        for item in parsed {
            let value = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 40 else { continue }
            guard seen.insert(value.lowercased()).inserted else { continue }
            result.append(value)
            if result.count >= 14 { break }
        }

        return result.isEmpty ? [fallback] : result
    }

    // MARK: - 本地检索

    @MainActor
    static func search(query: String, terms: [String], database: AppDatabase, limit: Int = 30) -> [SemanticResult] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        var allTerms: [String] = []
        var termSeen = Set<String>()
        for t in [trimmedQuery] + terms {
            let value = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if termSeen.insert(value.lowercased()).inserted {
                allTerms.append(value)
            }
        }
        guard !allTerms.isEmpty else { return [] }

        let queryLower = trimmedQuery.lowercased()
        let expansions = allTerms.filter { $0.lowercased() != queryLower }

        var scored: [(result: SemanticResult, raw: Double)] = []

        // 资料页
        let materials = database.fetchMaterials(subject: nil, searchText: "")
        for material in materials {
            let pages = database.fetchPages(materialId: material.id)
            for page in pages {
                let body = clamped(pageText(page), limit: 4000)
                let title = material.title
                let meta = clamped(pageMeta(material), limit: 1000)

                let evaluation = evaluate(
                    title: title,
                    meta: meta,
                    body: body,
                    subject: material.subject,
                    query: trimmedQuery,
                    expansions: expansions
                )
                guard evaluation.score > 0 else { continue }

                let pageNumber = page.pageIndex + 1
                let displayTitle = "《\(material.title)》第\(pageNumber)页"
                let fallback = "\(material.title) \(material.chapter)"
                let snippet = makeSnippet(body: body, fallback: fallback, matched: evaluation.matched)

                let result = SemanticResult(
                    id: "page-\(page.id)",
                    kind: .materialPage,
                    material: material,
                    page: page,
                    mistake: nil,
                    title: displayTitle,
                    snippet: snippet,
                    score: 0,
                    subject: material.subject,
                    matchedTerms: Array(evaluation.matched.prefix(5))
                )
                scored.append((result, evaluation.score))
            }
        }

        // 错题
        let mistakes = database.fetchMistakes(filter: .all, searchText: "", errorReason: nil, mastery: nil)
        for mistake in mistakes {
            let questionText = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
            let questionLatex = mistake.questionLatex.trimmingCharacters(in: .whitespacesAndNewlines)
            let explanation = mistake.explanationText.trimmingCharacters(in: .whitespacesAndNewlines)
            let reflection = mistake.reflection.trimmingCharacters(in: .whitespacesAndNewlines)
            let wrongAnswer = mistake.myWrongAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            let correctAnswer = mistake.correctAnswer.trimmingCharacters(in: .whitespacesAndNewlines)

            let primary = questionText.isEmpty ? questionLatex : questionText
            let title = clamped(primary, limit: 120)

            var bodyParts: [String] = []
            for part in [questionText, questionLatex, explanation, reflection, wrongAnswer, correctAnswer] where !part.isEmpty {
                bodyParts.append(part)
            }
            let body = clamped(bodyParts.joined(separator: "\n"), limit: 4000)

            var metaParts: [String] = ["\(mistake.grade)", mistake.chapter]
            metaParts.append(contentsOf: mistake.knowledgePoints)
            metaParts.append(contentsOf: mistake.tags)
            let meta = clamped(metaParts.joined(separator: " "), limit: 1000)

            let evaluation = evaluate(
                title: title,
                meta: meta,
                body: body,
                subject: mistake.subject,
                query: trimmedQuery,
                expansions: expansions
            )
            guard evaluation.score > 0 else { continue }

            let displayTitle = title.isEmpty ? "错题 · \(mistake.subject.rawValue)" : title
            let fallback = "\(mistake.subject.rawValue) · \(mistake.chapter)"
            let snippet = makeSnippet(body: body, fallback: fallback, matched: evaluation.matched)

            let result = SemanticResult(
                id: "mistake-\(mistake.id)",
                kind: .mistake,
                material: nil,
                page: nil,
                mistake: mistake,
                title: displayTitle,
                snippet: snippet,
                score: 0,
                subject: mistake.subject,
                matchedTerms: Array(evaluation.matched.prefix(5))
            )
            scored.append((result, evaluation.score))
        }

        guard !scored.isEmpty else { return [] }

        scored.sort { $0.raw > $1.raw }
        let maxScore = scored[0].raw
        let slice = scored.prefix(max(1, limit))

        return slice.map { item in
            let normalized = maxScore > 0 ? min(1.0, item.raw / maxScore) : 0
            return SemanticResult(
                id: item.result.id,
                kind: item.result.kind,
                material: item.result.material,
                page: item.result.page,
                mistake: item.result.mistake,
                title: item.result.title,
                snippet: item.result.snippet,
                score: normalized,
                subject: item.result.subject,
                matchedTerms: item.result.matchedTerms
            )
        }
    }

    @MainActor
    static func keywordSearch(query: String, database: AppDatabase) -> [SemanticResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var terms: [String] = [trimmed]
        let separators = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        let tokens = trimmed.components(separatedBy: separators).filter { !$0.isEmpty }
        let trimmedLower = trimmed.lowercased()
        for token in tokens where token.lowercased() != trimmedLower {
            terms.append(token)
        }

        return search(query: trimmed, terms: terms, database: database)
    }

    // MARK: - 打分

    private static func evaluate(
        title: String,
        meta: String,
        body: String,
        subject: Subject,
        query: String,
        expansions: [String]
    ) -> (score: Double, matched: [String]) {
        let titleLower = title.lowercased()
        let metaLower = meta.lowercased()
        let bodyLower = body.lowercased()
        let queryLower = query.lowercased()

        var score = 0.0
        var matched: [String] = []

        if !queryLower.isEmpty {
            let inTitle = titleLower.contains(queryLower)
            let inMeta = metaLower.contains(queryLower)
            let bodyHits = countOccurrences(bodyLower, queryLower)

            if inTitle || inMeta { score += 10 }
            if bodyHits > 0 { score += 6 }
            if inTitle || inMeta || bodyHits > 0 { matched.append(query) }
        }

        for term in expansions {
            let t = term.lowercased()
            guard !t.isEmpty else { continue }

            if titleLower.contains(t) || metaLower.contains(t) {
                score += 4
                matched.append(term)
            }

            let hits = countOccurrences(bodyLower, t)
            if hits > 0 {
                score += Double(min(hits, 3)) * 1.5
                matched.append(term)
            }
        }

        let subjectName = subject.rawValue.lowercased()
        let subjectHitInQuery = queryLower.contains(subjectName)
        let subjectHitInTerms = expansions.contains { $0.lowercased().contains(subjectName) }
        if subjectHitInQuery || subjectHitInTerms {
            score += 2
            matched.append(subject.rawValue)
        }

        var deduped: [String] = []
        var seen = Set<String>()
        for item in matched where seen.insert(item.lowercased()).inserted {
            deduped.append(item)
        }

        return (score, deduped)
    }

    private static func countOccurrences(_ haystack: String, _ needle: String) -> Int {
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            if count >= 3 { break }
            searchStart = range.upperBound
        }
        return count
    }

    // MARK: - 文本工具

    private static func clamped(_ text: String, limit: Int = 4000) -> String {
        text.count > limit ? String(text.prefix(limit)) : text
    }

    private static func pageText(_ page: MaterialPage) -> String {
        let corrected = page.correctedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ocr = page.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let latex = page.latexText.trimmingCharacters(in: .whitespacesAndNewlines)

        var text = corrected.isEmpty ? ocr : corrected
        if !latex.isEmpty {
            text += text.isEmpty ? latex : " " + latex
        }
        return text
    }

    private static func pageMeta(_ material: Material) -> String {
        var parts: [String] = []
        parts.append("\(material.grade)")
        parts.append(material.chapter)
        if !material.tags.isEmpty {
            parts.append(material.tags.joined(separator: " "))
        }
        return parts.joined(separator: " ")
    }

    private static func makeSnippet(body: String, fallback: String, matched: [String]) -> String {
        let text = body
        guard !text.isEmpty else { return fallback }

        for term in matched {
            let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            guard let range = text.range(of: t, options: [.caseInsensitive]) else { continue }

            let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex

            var slice = String(text[start..<end])
            slice = slice.replacingOccurrences(of: "\n", with: " ")
            slice = slice.trimmingCharacters(in: .whitespacesAndNewlines)

            let prefix = start > text.startIndex ? "…" : ""
            let suffix = end < text.endIndex ? "…" : ""
            return prefix + slice + suffix
        }

        var slice = String(text.prefix(100))
        slice = slice.replacingOccurrences(of: "\n", with: " ")
        slice = slice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slice.isEmpty else { return fallback }
        return slice + (text.count > 100 ? "…" : "")
    }

    // MARK: - 端侧语义 + FTS5 混合检索（v1.1.2）

    struct HybridOutcome {
        let results: [SemanticResult]
        /// 给界面如实展示的后端说明（端侧模型/降级原因）
        let backendNote: String
        let usedVector: Bool
    }

    /// 三路融合：FTS5 trigram bm25 + 本地关键词打分（短词/扩展词兜底）
    /// + 端侧向量余弦。向量不可用时自动降级前两路并在 backendNote 说明。
    /// terms 为云端扩展词时即「云端扩展 + 端侧融合」，为空/仅原词即纯端侧。
    static func hybridSearch(query: String, terms: [String], database: AppDatabase, limit: Int = 30) async -> HybridOutcome {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return HybridOutcome(results: [], backendNote: "", usedVector: false)
        }
        let allTerms = terms.isEmpty ? [trimmed] : terms

        // 关键词路（现有本地打分，含标题/元信息权重）
        let keywordResults = await MainActor.run {
            search(query: trimmed, terms: allTerms, database: database, limit: 60)
        }
        var keywordScore: [String: Double] = [:]
        var byId: [String: SemanticResult] = [:]
        for result in keywordResults {
            keywordScore[result.id] = result.score
            byId[result.id] = result
        }

        // FTS5 路（trigram 需 >=3 字；bm25 越小越相关）
        let ftsScore = ftsScores(terms: [trimmed] + allTerms, database: database)
        for (id, score) in ftsScore {
            keywordScore[id] = max(keywordScore[id] ?? 0, score)
        }

        // 向量路
        let engine = OnDeviceEmbeddingEngine.shared
        let backend = await engine.prepare(timeoutSeconds: 8)
        var vectorScore: [String: Double] = [:]   // 归一化 0...1
        var vectorChunk: [String: String] = [:]
        var backendNote = ""
        var usedVector = false

        if backend == .unavailable {
            backendNote = "本机语义模型不可用，本次已降级为全文关键词检索（FTS5），结果仍可正常打开。"
        } else if let queryVector = engine.embed(trimmed) {
            let hits = vectorHits(queryVector: queryVector, modelId: engine.modelId, database: database)
            if hits.isEmpty {
                backendNote = "端侧语义索引尚未建立或正在建立，本次先按全文关键词排序；索引完成后意思相近的内容也能找到。"
            } else {
                usedVector = true
                backendNote = "端侧语义（离线 · \(backend.displayName)）+ 全文关键词融合排序，不联网、不扣费。中文语义效果因资料而异，请以原文为准。"
                for hit in hits {
                    vectorScore[hit.id] = hit.normalized
                    vectorChunk[hit.id] = hit.chunkText
                }
            }
        } else {
            backendNote = "本机语义模型未能处理本次查询，已降级为全文关键词检索（FTS5）。"
        }

        // 向量独有命中补齐结果对象（资料页/错题详情跳转复用现有字段）
        for id in vectorScore.keys where byId[id] == nil {
            if let built = buildResult(id: id, chunkText: vectorChunk[id] ?? "", database: database) {
                byId[id] = built
            }
        }

        var fused: [(result: SemanticResult, final: Double)] = []
        for (id, result) in byId {
            let kw = keywordScore[id] ?? 0
            let vec = vectorScore[id] ?? 0
            guard kw > 0 || vec > 0 else { continue }
            let final = 0.55 * kw + 0.45 * vec
            var item = result
            if kw > 0 && vec > 0 {
                item.relevanceNote = "关键词+语义"
            } else if vec > 0 {
                item.relevanceNote = "仅语义相近"
                if let chunk = vectorChunk[id], !chunk.isEmpty {
                    item = SemanticResult(
                        id: item.id, kind: item.kind, material: item.material,
                        page: item.page, mistake: item.mistake, title: item.title,
                        snippet: snippetFromChunk(chunk), score: item.score,
                        subject: item.subject, matchedTerms: item.matchedTerms,
                        relevanceNote: item.relevanceNote)
                }
            } else {
                item.relevanceNote = usedVector ? "仅关键词" : "关键词"
            }
            fused.append((item, final))
        }

        fused.sort { $0.final > $1.final }
        let maxFinal = fused.first?.final ?? 0
        let results = fused.prefix(max(1, limit)).map { entry -> SemanticResult in
            var item = entry.result
            item = SemanticResult(
                id: item.id, kind: item.kind, material: item.material,
                page: item.page, mistake: item.mistake, title: item.title,
                snippet: item.snippet,
                score: maxFinal > 0 ? min(1, entry.final / maxFinal) : 0,
                subject: item.subject, matchedTerms: item.matchedTerms,
                relevanceNote: item.relevanceNote)
            return item
        }
        return HybridOutcome(results: results, backendNote: backendNote, usedVector: usedVector)
    }

    /// FTS5 bm25 分数归一化到 0...1（id 形如 page-<id> / mistake-<id>）
    private static func ftsScores(terms: [String], database: AppDatabase) -> [String: Double] {
        let usable = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }
        guard !usable.isEmpty, let writer = database.dbWriter else { return [:] }
        let matchExpr = usable
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            .joined(separator: " OR ")

        var raw: [String: Double] = [:]  // bm25 原始值（负数，越小越好）
        try? writer.read { db in
            let pageRows = try Row.fetchAll(db, sql: """
                SELECT pageId AS sid, bm25(material_pages_fts) AS rank
                FROM material_pages_fts WHERE material_pages_fts MATCH ?
                ORDER BY rank ASC LIMIT 60
                """, arguments: [matchExpr])
            for row in pageRows {
                let sid: String = row["sid"] ?? ""
                if !sid.isEmpty { raw["page-\(sid)"] = row["rank"] ?? 0 }
            }
            let mistakeRows = try Row.fetchAll(db, sql: """
                SELECT mistakeId AS sid, bm25(mistakes_fts) AS rank
                FROM mistakes_fts WHERE mistakes_fts MATCH ?
                ORDER BY rank ASC LIMIT 60
                """, arguments: [matchExpr])
            for row in mistakeRows {
                let sid: String = row["sid"] ?? ""
                if !sid.isEmpty { raw["mistake-\(sid)"] = row["rank"] ?? 0 }
            }
        }
        guard !raw.isEmpty else { return [:] }
        // sigmoid 变换：bm25=-6 -> 0.997，-2 -> 0.88，0 -> 0.5，再按最大值归一
        let transformed = raw.mapValues { 1.0 / (1.0 + exp($0)) }
        let maxValue = transformed.values.max() ?? 1
        guard maxValue > 0 else { return [:] }
        return transformed.mapValues { $0 / maxValue }
    }

    private struct VectorHit {
        let id: String
        let cosine: Double
        let normalized: Double
        let chunkText: String
    }

    /// 暴力余弦：单用户几千分块直接全扫，不引入向量数据库依赖。
    /// 只比当前 modelId 的向量，防不同模型混比。
    private static func vectorHits(queryVector: [Float], modelId: String, database: AppDatabase) -> [VectorHit] {
        guard let writer = database.dbWriter, !modelId.isEmpty else { return [] }
        var best: [String: (cosine: Double, chunk: String)] = [:]
        try? writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT sourceKind, sourceId, chunkText, vector
                FROM embedding_chunks WHERE modelId = ?
                """, arguments: [modelId])
            for row in rows {
                guard let blob: Data = row["vector"],
                      let vector = OnDeviceEmbeddingEngine.vector(from: blob),
                      let cosine = OnDeviceEmbeddingEngine.cosine(queryVector, vector)
                else { continue }
                let kind: String = row["sourceKind"] ?? ""
                let sourceId: String = row["sourceId"] ?? ""
                guard !sourceId.isEmpty else { continue }
                let id = (kind == "page" ? "page-" : "mistake-") + sourceId
                if cosine > (best[id]?.cosine ?? -1) {
                    best[id] = (cosine, row["chunkText"] ?? "")
                }
            }
        }
        guard let top = best.values.map(\.cosine).max() else { return [] }
        // 自适应门槛：BERT 均值池化余弦基线偏高，用相对门槛过滤噪声；
        // 绝对下限 0.35 防无关内容硬凑。阈值待真机用真实资料校准。
        let threshold = max(0.35, top - 0.30)
        return best
            .filter { $0.value.cosine >= threshold }
            .sorted { $0.value.cosine > $1.value.cosine }
            .prefix(40)
            .map { entry in
                VectorHit(
                    id: entry.key,
                    cosine: entry.value.cosine,
                    normalized: max(0, min(1, (entry.value.cosine - 0.25) / 0.65)),
                    chunkText: entry.value.chunk)
            }
    }

    private static func buildResult(id: String, chunkText: String, database: AppDatabase) -> SemanticResult? {
        guard let writer = database.dbWriter else { return nil }
        if id.hasPrefix("page-") {
            let pageId = String(id.dropFirst("page-".count))
            return try? writer.read { db -> SemanticResult? in
                guard let page = try MaterialPage.fetchOne(db, key: pageId),
                      let material = try Material.fetchOne(db, key: page.materialId)
                else { return nil }
                return SemanticResult(
                    id: id, kind: .materialPage, material: material, page: page,
                    mistake: nil,
                    title: "《\(material.title)》第\(page.pageIndex + 1)页",
                    snippet: snippetFromChunk(chunkText), score: 0,
                    subject: material.subject, matchedTerms: [])
            } ?? nil
        }
        if id.hasPrefix("mistake-") {
            let mistakeId = String(id.dropFirst("mistake-".count))
            return try? writer.read { db -> SemanticResult? in
                guard let mistake = try Mistake.fetchOne(db, key: mistakeId) else { return nil }
                let primary = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = clamped(primary.isEmpty ? mistake.questionLatex : primary, limit: 120)
                return SemanticResult(
                    id: id, kind: .mistake, material: nil, page: nil,
                    mistake: mistake,
                    title: title.isEmpty ? "错题 · \(mistake.subject.rawValue)" : title,
                    snippet: snippetFromChunk(chunkText), score: 0,
                    subject: mistake.subject, matchedTerms: [])
            } ?? nil
        }
        return nil
    }

    private static func snippetFromChunk(_ chunk: String) -> String {
        var text = chunk.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 110 {
            text = String(text.prefix(110)) + "…"
        }
        return text
    }

}
