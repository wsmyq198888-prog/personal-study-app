import Foundation

/// S26–S30 预研级纯逻辑：Agent 动作护栏 / 简报文案 / 语音事件判定。
/// 只做协议与模拟可测逻辑，不宣称真实 Agent/语音链路已真机通过。

enum AgentActionGuard {
    static func sanitize(_ actions: [AgentPlannedAction], limit: Int = 5) -> (kept: [AgentPlannedAction], dropped: Int) {
        let clampedLimit = min(max(limit, 1), 10)
        var kept: [AgentPlannedAction] = []
        var seen = Set<String>()
        for action in actions {
            if kept.count >= clampedLimit { break }
            let key = "\(action.type)\u{1}\(action.subject)\u{1}\(action.title)\u{1}\(action.front)\u{1}\(action.count)\u{1}\(action.days)"
            if seen.insert(key).inserted {
                kept.append(action)
            }
        }
        return (kept, actions.count - kept.count)
    }
}

enum AgentBriefingCore {
    static func reviewedLine(reviewedToday: Int, dueCount: Int) -> String {
        let reviewed = max(0, reviewedToday)
        let due = max(0, dueCount)
        if reviewed > 0 {
            return due > 0
                ? "今天已复习 \(reviewed) 道，还有 \(due) 道等着，继续。"
                : "今天已复习 \(reviewed) 道，今天已经清空。"
        }
        return due > 0
            ? "今天还没复习，有 \(due) 道堆着要还。"
            : "今天还没复习，先从一道热身吧。"
    }
}

enum VoiceEventCore {
    enum Decision: Equatable {
        case ignore
        case interrupt
        case listen
    }

    static func normalized(_ text: String) -> String {
        let punctuation = CharacterSet(charactersIn: "，。！？；：、,.!?;:\"“”‘’()（）'")
        var result = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if punctuation.contains(scalar) { continue }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    static func decide(
        isSpeakingOrThinking: Bool,
        isListening: Bool,
        heardRaw: String,
        spokenNormalizedAll: String,
        lastFinalizedNormalized: String,
        secondsSinceFinalized: Double
    ) -> Decision {
        let heard = normalized(heardRaw)
        if heard.isEmpty { return .ignore }
        let stopWords = ["等一下", "等一等", "停一下", "没懂", "听不懂", "不理解", "先停"]
        let isStop = stopWords.contains { heardRaw.contains($0) }
        if isSpeakingOrThinking {
            // 残留判定三条件必须同时满足（旧写法 || 优先级会误判）
            let isResidual = !isStop && secondsSinceFinalized < 3
                && !lastFinalizedNormalized.isEmpty
                && (lastFinalizedNormalized.contains(heard) || heard == lastFinalizedNormalized)
            if isResidual { return .ignore }
            if !isStop && heard.count >= 2 && spokenNormalizedAll.contains(heard) {
                return .ignore
            }
            if isStop || heard.count >= 3 {
                return .interrupt
            }
            return .ignore
        }
        return isListening ? .listen : .ignore
    }
}
