import Foundation

// S20/S21/S22 纯核心（deepseek-v4-pro 写，协调者修正负页数与离线词表）：
// 逐页建库状态机、整本覆盖率汇总、离线判定、LIKE 转义、搜索片段高亮。
// 无数据库/UI 依赖，可离线模拟断言；状态持久化在 AgentBankService 的 bank_page_states 表。
enum BankPageStatus: String { case pending, done, partial, failed, empty }
struct BankPageStateRecord: Equatable { var pageId:String; var pageIndex:Int; var status:BankPageStatus; var fingerprint:String; var questionsAdded:Int; var knowledgeAdded:Int; var lastError:String; var attemptCount:Int }
enum BankBuildCore {
    static func shouldSkip(status: BankPageStatus?, storedFingerprint: String, currentFingerprint: String) -> Bool { guard let status = status, status == .done || status == .empty else { return false }; return !storedFingerprint.isEmpty && storedFingerprint == currentFingerprint }
    static func isRetryable(_ status: BankPageStatus?) -> Bool { guard let status = status else { return true }; return status != .done }
    struct Coverage: Equatable {
        var total: Int
        var done: Int
        var partial: Int
        var failed: Int
        var empty: Int
        var pending: Int
        var questions: Int
        var knowledge: Int
        var remaining: Int
        var coveragePercent: Int
    }
    static func coverage(totalPages rawTotal: Int, states: [BankPageStateRecord]) -> Coverage {
        let totalPages = max(0, rawTotal)
        var byIndex: [Int: BankPageStateRecord] = [:]
        for s in states where s.pageIndex >= 0 && s.pageIndex < totalPages { byIndex[s.pageIndex] = s }
        var done = 0, partial = 0, failed = 0, empty = 0, pending = 0
        var questions = 0, knowledge = 0
        for i in 0..<totalPages {
            if let s = byIndex[i] {
                switch s.status {
                case .done: done += 1
                case .partial: partial += 1
                case .failed: failed += 1
                case .empty: empty += 1
                case .pending: pending += 1
                }
                questions += s.questionsAdded
                knowledge += s.knowledgeAdded
            } else { pending += 1 }
        }
        let remaining = partial + failed + empty + pending
        let percent = totalPages == 0 ? 100 : done * 100 / totalPages
        return Coverage(total: totalPages, done: done, partial: partial, failed: failed, empty: empty, pending: pending, questions: questions, knowledge: knowledge, remaining: remaining, coveragePercent: percent)
    }
    static func summaryText(_ c: Coverage) -> String {
        var text = "共\(c.total)页，已提取\(c.done)页"
        if c.partial > 0 { text += "，待确认\(c.partial)页" }
        if c.failed > 0 { text += "，失败\(c.failed)页" }
        if c.empty > 0 { text += "，无内容需重导\(c.empty)页" }
        if c.pending > 0 { text += "，待处理\(c.pending)页" }
        text += "；已入库题\(c.questions)道、知识\(c.knowledge)条"
        return text
    }
    static func remainingPageIndexes(totalPages rawTotal: Int, states: [BankPageStateRecord], fingerprints: [Int: String]) -> [Int] {
        let totalPages = max(0, rawTotal)
        var byIndex: [Int: BankPageStateRecord] = [:]
        for s in states where s.pageIndex >= 0 && s.pageIndex < totalPages { byIndex[s.pageIndex] = s }
        var result: [Int] = []
        for i in 0..<totalPages {
            let s = byIndex[i]
            let status = s?.status
            let stored = s?.fingerprint ?? ""
            let current = fingerprints[i] ?? ""
            if !shouldSkip(status: status, storedFingerprint: stored, currentFingerprint: current) { result.append(i) }
        }
        return result
    }
}


extension BankBuildCore {
    static func isOfflineErrorText(_ text: String) -> Bool {
        let lower = text.lowercased()
        let needles = ["网络断", "网络未连接", "网络连接中断", "断网", "离线", "无法连接服务器", "连接已断开", "not connected", "offline", "-1009", "-1005", "network connection was lost"]
        return needles.contains { lower.contains($0) }
    }

    static func likePattern(_ query: String) -> String {
        var escaped = query.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "%", with: "\\%")
        escaped = escaped.replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    static func snippetSegments(text: String, query: String, radius: Int = 28) -> [(text: String, highlighted: Bool)] {
        guard !text.isEmpty else { return [] }
        let r = max(1, radius)
        let fallbackLimit = r * 2

        if query.isEmpty {
            let prefix = String(text.prefix(fallbackLimit))
            return [(prefix + (text.count > fallbackLimit ? "…" : ""), false)]
        }

        guard let range = text.range(of: query, options: .caseInsensitive) else {
            let prefix = String(text.prefix(fallbackLimit))
            return [(prefix + (text.count > fallbackLimit ? "…" : ""), false)]
        }

        let start = text.distance(from: text.startIndex, to: range.lowerBound)
        let end = text.distance(from: text.startIndex, to: range.upperBound)
        let beforeStart = max(0, start - r)
        let afterEnd = min(text.count, end + r)

        let beforeStartIndex = text.index(text.startIndex, offsetBy: beforeStart)
        let afterEndIndex = text.index(text.startIndex, offsetBy: afterEnd)
        let before = String(text[beforeStartIndex..<range.lowerBound])
        let match = String(text[range])
        let after = String(text[range.upperBound..<afterEndIndex])

        var result: [(text: String, highlighted: Bool)] = []
        if beforeStart > 0 {
            result.append(("…" + before, false))
        } else if !before.isEmpty {
            result.append((before, false))
        }
        result.append((match, true))
        if afterEnd < text.count {
            result.append((after + "…", false))
        } else if !after.isEmpty {
            result.append((after, false))
        }
        return result
    }
}