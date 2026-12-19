// PersonalStudyApp/Database/SemanticSearch.swift
import Foundation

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
            return [trimmed]
        }

        return parseTerms(buffer, fallback: trimmed)
    }

    private static func parseTerms(_ raw: String, fallback: String) -> [String] {
        let cleaned = raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```JSON", with: "")
            .replacingOccurrences(of: "```", with: "")

        var parsed: [String] = []
        if let start = cleaned.firstIndex(of: "["),
           let end = cleaned.lastIndex(of: "]"),
           start < end {
            let jsonText = String(cleaned[start...end])
            if let data = jsonText.data(using: .utf8),
               let array = try? JSONDecoder().decode([String].self, from: data) {
                parsed = array
            } else {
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
}
