// S23 逐页知识地图 / S24 统一题库详解 / S25 分科单元小结知识库 纯逻辑核心
// deepseek-v4-pro 写，协调者审查接线。无 UI/DB，可独立模拟验证。
import Foundation
import CryptoKit


enum PageMapStatus: String, Equatable { case done, empty, missing }

struct PageMapDraftInput: Equatable {
    var pageIndex: Int?
    var knowledgePoints: [String]
    var summary: String
    var examples: String
}

struct PageMapKept: Equatable {
    var pageIndex: Int
    var knowledgePoints: [String]
    var summary: String
    var examples: String
    var status: PageMapStatus
}

struct PageMapValidation: Equatable {
    var kept: [PageMapKept]
    var droppedReasons: [String]
}

enum PageMapCore {
    private struct Accumulated {
        var knowledgePoints: [String] = []
        var seenKnowledgePoints = Set<String>()
        var summary: String?
        var examples: String?
    }

    static func validate(drafts: [PageMapDraftInput], validIndexes: Set<Int>) -> PageMapValidation {
        var accumulators: [Int: Accumulated] = [:]
        var droppedReasons: [String] = []
        let trimSet = CharacterSet.whitespacesAndNewlines

        for draft in drafts {
            guard let pageIndex = draft.pageIndex else {
                droppedReasons.append("页码缺失，已丢弃")
                continue
            }

            guard validIndexes.contains(pageIndex) else {
                droppedReasons.append("第\(pageIndex)页不存在，已丢弃")
                continue
            }

            var accumulator = accumulators[pageIndex] ?? Accumulated()

            for raw in draft.knowledgePoints {
                let value = raw.trimmingCharacters(in: trimSet)
                if !value.isEmpty && !accumulator.seenKnowledgePoints.contains(value) {
                    accumulator.seenKnowledgePoints.insert(value)
                    accumulator.knowledgePoints.append(value)
                }
            }

            let summary = draft.summary.trimmingCharacters(in: trimSet)
            if !summary.isEmpty && accumulator.summary == nil {
                accumulator.summary = summary
            }

            let examples = draft.examples.trimmingCharacters(in: trimSet)
            if !examples.isEmpty && accumulator.examples == nil {
                accumulator.examples = examples
            }

            accumulators[pageIndex] = accumulator
        }

        let kept = accumulators.keys.sorted().map { pageIndex -> PageMapKept in
            let accumulator = accumulators[pageIndex]!
            return PageMapKept(
                pageIndex: pageIndex,
                knowledgePoints: accumulator.knowledgePoints,
                summary: accumulator.summary ?? "",
                examples: accumulator.examples ?? "",
                status: accumulator.knowledgePoints.isEmpty ? .empty : .done
            )
        }

        return PageMapValidation(kept: kept, droppedReasons: droppedReasons)
    }

    static func statuses(validIndexes: [Int], kept: [PageMapKept]) -> [(pageIndex: Int, status: PageMapStatus)] {
        let uniqueIndexes = Array(Set(validIndexes)).sorted()
        var statusByPage: [Int: PageMapStatus] = [:]

        for item in kept {
            statusByPage[item.pageIndex] = item.status
        }

        return uniqueIndexes.map { pageIndex in
            (pageIndex: pageIndex, status: statusByPage[pageIndex] ?? .missing)
        }
    }

    static func coverageText(validIndexes: [Int], kept: [PageMapKept]) -> String {
        let allStatuses = statuses(validIndexes: validIndexes, kept: kept)
        let doneCount = allStatuses.filter { $0.status == .done }.count
        let emptyCount = allStatuses.filter { $0.status == .empty }.count
        let missingCount = allStatuses.filter { $0.status == .missing }.count

        return "共\(allStatuses.count)页：有知识点\(doneCount)页 · 无知识点\(emptyCount)页 · 未处理\(missingCount)页"
    }
}

enum QuestionSourceKind: String, CaseIterable, Equatable {
    case mistake
    case materialExample = "material_example"
    case materialExercise = "material_exercise"
    case exam
    case material

    var label: String {
        switch self {
        case .mistake:
            return "错题干净版"
        case .materialExample:
            return "教辅例题"
        case .materialExercise:
            return "教辅习题"
        case .exam:
            return "试卷题"
        case .material:
            return "教辅题"
        }
    }

    static func normalized(_ raw: String?) -> QuestionSourceKind {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if value == "mistake" {
            return .mistake
        }

        if value.contains("example") || value.contains("例题") {
            return .materialExample
        }

        if value.contains("exercise") || value.contains("习题") || value.contains("练习") {
            return .materialExercise
        }

        if value.contains("exam") || value.contains("试卷") || value.contains("卷子") {
            return .exam
        }

        return .material
    }
}


private func sha256Hex(_ string: String) -> String {
    let digest = SHA256.hash(data: Data(string.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

enum BankDedupCore {
    static func normalizedQuestionText(_ text: String) -> String {
        var converted = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0x3000 {
                converted.append(UnicodeScalar(0x20)!)
            } else if scalar.value == 0x2212 { // − 数学减号
                converted.append(UnicodeScalar(0x2D)!)
            } else if scalar.value == 0x00D7 { // ×
                converted.append(UnicodeScalar(0x2A)!)
            } else if scalar.value == 0x00F7 { // ÷
                converted.append(UnicodeScalar(0x2F)!)
            } else if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E {
                if let mapped = UnicodeScalar(scalar.value - 0xFEE0) {
                    converted.append(mapped)
                }
            } else {
                converted.append(scalar)
            }
        }

        let lowered = String(converted).lowercased()
        var result = String.UnicodeScalarView()
        result.reserveCapacity(lowered.unicodeScalars.count)

        for scalar in lowered.unicodeScalars {
            let value = scalar.value
            let isHan = value >= 0x4E00 && value <= 0x9FFF
            // 数学运算符有语义（x+1 与 x-1 不同题），必须保留；只去空白与装饰性标点
            let isMathOperator = "+-*/=<>()[]{}^_.".unicodeScalars.contains(scalar) // 含小数点：3.14 与 314 是不同题
            if isHan || isMathOperator || CharacterSet.alphanumerics.contains(scalar) {
                result.append(scalar)
            }
        }

        return String(result)
    }

    static func questionHash(subjectRaw: String, text: String) -> String {
        sha256Hex(subjectRaw + "|" + normalizedQuestionText(text))
    }

    static func legacyQuestionHash(_ text: String) -> String {
        let withoutWhitespace = text.filter { !$0.isWhitespace }
        let prefix = String(withoutWhitespace.prefix(200))
        return sha256Hex(prefix.lowercased())
    }

    static func knowledgeHash(subjectRaw: String, unit: String, section: String, title: String) -> String {
        let payload = subjectRaw + "|" + normalizedQuestionText(unit) + "|" + normalizedQuestionText(section) + "|" + normalizedQuestionText(title)
        return sha256Hex(payload)
    }
}

enum ExplanationState: String, Equatable {
    case pending
    case done
}

enum ExplanationCore {
    static func state(explanation: String, answer: String) -> ExplanationState {
        let trimmedExplanation = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!trimmedExplanation.isEmpty && !trimmedAnswer.isEmpty) ? .done : .pending
    }

    static func counts(items: [(explanation: String, answer: String)]) -> (done: Int, pending: Int) {
        var done = 0
        for item in items {
            if state(explanation: item.explanation, answer: item.answer) == .done {
                done += 1
            }
        }
        return (done: done, pending: items.count - done)
    }

    static func appendingHistory(oldHistoryJSON: String, oldExplanation: String) -> String {
        let existing: [String]
        if let data = oldHistoryJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data),
           let array = parsed as? [String] {
            existing = array
        } else {
            existing = []
        }

        if oldExplanation.isEmpty {
            if let data = oldHistoryJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data),
               parsed is [String] {
                return oldHistoryJSON
            }
            return "[]"
        }

        var updated = existing
        updated.append(oldExplanation)
        if updated.count > 5 {
            updated = Array(updated.suffix(5))
        }

        if let data = try? JSONEncoder().encode(updated),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "[]"
    }

    static func historyList(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let array = parsed as? [String] else {
            return []
        }
        return array
    }
}

struct KnowledgeHierarchy: Equatable {
    var unit: String
    var section: String
    var isComplete: Bool
}

enum KnowledgeHierarchyCore {
    static func normalized(unit: String?, section: String?, fallbackUnit: String) -> KnowledgeHierarchy {
        let trimmedUnit = unit?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSection = section?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFallback = fallbackUnit.trimmingCharacters(in: .whitespacesAndNewlines)

        let finalUnit: String
        if let trimmedUnit = trimmedUnit, !trimmedUnit.isEmpty {
            finalUnit = trimmedUnit
        } else if !trimmedFallback.isEmpty {
            finalUnit = trimmedFallback
        } else {
            finalUnit = "未分单元"
        }

        let finalSection: String
        if let trimmedSection = trimmedSection, !trimmedSection.isEmpty {
            finalSection = trimmedSection
        } else {
            finalSection = "未分小结"
        }

        let isComplete = (trimmedUnit?.isEmpty == false) && (trimmedSection?.isEmpty == false)
        return KnowledgeHierarchy(unit: finalUnit, section: finalSection, isComplete: isComplete)
    }

    static func isValidSubject(_ subjectRaw: String) -> Bool {
        let subject = subjectRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["语文", "数学", "英语", "物理", "化学", "生物"].contains(subject)
    }
}
