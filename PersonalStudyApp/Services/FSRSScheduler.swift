// FSRSScheduler.swift
// FSRS-6 智能复习调度（swift-fsrs 6.0.0，MIT，open-spaced-repetition 官方组织）。
// 替换固定 1/3/7/14/30 间隔：难题自动加密、易题间隔拉长，目标保持率可调。
//
// 三档自评映射 FSRS 四档（保留用户已习惯的三按钮，改动小、不增加决策负担）：
//   做错       -> again（忘了，重学）
//   提示后做对 -> hard （想起来了但吃力）
//   独立做对   -> good （正常记住）
// easy 档不用：错题/知识卡是理解型内容，自评“太简单”容易高估，good 已能拉长间隔。
//
// 学习步设为 1 天（而非默认 1m/10m）：本 App 是每日复习节奏，没有日内队列；
// 1 天步让“做错/还不熟”明天再来，与每日队列、提醒、打卡完全对齐。
import Foundation
import FSRS

enum FSRSScheduler {
    /// 目标保持率：设置页可调 85%/90%/95%，默认 90%。考前调 95% 加密，平时 85% 减负。
    static var retention: Double {
        let value = UserDefaults.standard.double(forKey: ReviewSettingsKeys.fsrsRetention)
        guard value > 0 else { return 0.90 }
        return min(max(value, 0.80), 0.97)
    }

    private static func makeFSRS() -> FSRS {
        FSRS(parameters: FSRSParameters(
            requestRetention: retention,
            maximumInterval: 365,          // 高中阶段超过一年无意义，封顶 365 天
            w: FSRSDefaults.defaultWv6,    // FSRS-6 官方默认参数，零数据可用
            enableFuzz: false,             // 关随机抖动：按钮预览间隔与实际排期一致
            enableShortTerm: true,
            learningSteps: ["1d"],
            relearningSteps: ["1d"]
        ))
    }

    static func rating(for result: ReviewResult) -> Rating {
        switch result {
        case .wrong: return .again
        case .hinted: return .hard
        case .independent: return .good
        }
    }

    // MARK: - 卡片状态互转

    struct State {
        var stability: Double = 0
        var difficulty: Double = 0
        var cardState: Int = 0          // 0 new / 1 learning / 2 review / 3 relearning
        var reps: Int = 0
        var lapses: Int = 0
        var scheduledDays: Double = 0
        var elapsedDays: Double = 0
        var learningSteps: Int = 0
        var due: Date = Date()
        var lastReview: Date?
    }

    private static func card(from state: State) -> Card {
        // 从未复习过（或旧数据无 FSRS 状态）：新卡，首次自评时初始化记忆状态
        guard state.stability > 0, state.cardState != CardState.new.rawValue else {
            return FSRSDefaults().createEmptyCard(now: state.due)
        }
        return Card(
            due: state.due,
            stability: state.stability,
            difficulty: min(max(state.difficulty, 1), 10),
            elapsedDays: state.elapsedDays,
            scheduledDays: state.scheduledDays,
            learningSteps: state.learningSteps,
            reps: state.reps,
            lapses: state.lapses,
            state: CardState(rawValue: state.cardState) ?? .review,
            lastReview: state.lastReview
        )
    }

    private static func state(from card: Card, now: Date) -> State {
        // 到期日对齐到当天零点，与每日队列/提醒的“按天到期”口径一致
        let calendar = Calendar.current
        var due = calendar.startOfDay(for: card.due)
        let today = calendar.startOfDay(for: now)
        if due <= today {
            due = calendar.date(byAdding: .day, value: 1, to: today) ?? card.due
        }
        return State(
            stability: card.stability,
            difficulty: card.difficulty,
            cardState: card.state.rawValue,
            reps: card.reps,
            lapses: card.lapses,
            scheduledDays: card.scheduledDays,
            elapsedDays: card.elapsedDays,
            learningSteps: card.learningSteps,
            due: due,
            lastReview: now
        )
    }

    /// 按一次自评计算新状态；失败时返回 nil，调用方走兜底间隔，绝不丢复习记录。
    static func apply(result: ReviewResult, to current: State, now: Date = Date()) -> State? {
        let currentCard = card(from: current)
        guard let item = try? makeFSRS().next(card: currentCard, now: now, grade: rating(for: result)) else {
            return nil
        }
        var chosen = state(from: item.card, now: now)
        // S05 单调性硬保证：不会 <= 模糊 <= 会（下次到期日）。
        // FSRS 本应单调，这里做钳制兜底，防参数/库版本变化时排反；
        // 上限计算失败忽略之，不让本次评分失败。
        func boundDue(for bound: ReviewResult) -> Date? {
            guard let boundItem = try? makeFSRS().next(card: currentCard, now: now, grade: rating(for: bound)) else {
                return nil
            }
            return state(from: boundItem.card, now: now).due
        }
        var upperBound: Date?
        if result != .independent {
            upperBound = boundDue(for: .independent)
        }
        if result == .wrong, let hintedDue = boundDue(for: .hinted) {
            upperBound = upperBound.map { min($0, hintedDue) } ?? hintedDue
        }
        if let upperBound, chosen.due > upperBound {
            chosen.due = upperBound
        }
        return chosen
    }

    /// 三档按钮各自的下次间隔预览文案，如「明天」「约 3 天后」「约 2 周后」。
    static func previewLabels(for current: State, now: Date = Date()) -> [ReviewResult: String] {
        guard let preview = try? makeFSRS().repeat(card: card(from: current), now: now) else {
            return [:]
        }
        var days: [ReviewResult: Int] = [:]
        for result in ReviewResult.allCases {
            guard let item = preview[rating(for: result)] else { continue }
            let next = state(from: item.card, now: now)
            days[result] = daysUntil(next.due, from: now)
        }
        // S05 预览与实际排期同钳制：不会 <= 模糊 <= 会，按钮文案不骗人
        if let independent = days[.independent], let hinted = days[.hinted] {
            days[.hinted] = min(hinted, independent)
        }
        if let hinted = days[.hinted], let wrong = days[.wrong] {
            days[.wrong] = min(wrong, hinted)
        }
        var labels: [ReviewResult: String] = [:]
        for (result, dayCount) in days {
            labels[result] = intervalLabel(days: dayCount)
        }
        return labels
    }

    static func daysUntil(_ due: Date, from now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day],
                                           from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: due)).day ?? 1
        return max(1, days)
    }

    static func intervalLabel(days: Int) -> String {
        switch days {
        case ...1: return "明天"
        case 2...6: return "约 \(days) 天后"
        case 7...13: return "约 1 周后"
        case 14...29: return "约 \(Int((Double(days) / 7).rounded())) 周后"
        case 30...59: return "约 1 个月后"
        default: return "约 \(Int((Double(days) / 30).rounded())) 个月后"
        }
    }

    /// 难度感知文案：让用户看懂为什么这道题排得密/疏。
    static func difficultyHint(difficulty: Double) -> String? {
        guard difficulty > 0 else { return nil }
        if difficulty >= 7 {
            return "这道偏难，系统会排得密一点，多见几次就稳了。"
        }
        if difficulty <= 4 {
            return "这道比较容易，间隔会拉长，省时间给难题。"
        }
        return nil
    }

    /// 掌握判定：记忆稳定度达到约一个月且本次独立做对，标已掌握。
    /// 已掌握不再退出队列——到期仍会回来做长间隔巩固，只是间隔很长。
    static func mastery(stability: Double, result: ReviewResult) -> MasteryStatus {
        if result == .independent && stability >= 30 {
            return .mastered
        }
        return .reviewing
    }

    // MARK: - 老数据初始估算（迁移/旧备份导入共用）

    /// 按旧固定间隔与复习次数估算 FSRS 初始状态；从未复习的保持新卡。
    /// nextReviewDate 不动，用户看到的到期日平滑过渡。
    static func estimate(intervalDays: Int,
                         reviewCount: Int,
                         consecutiveCorrect: Int,
                         wrongCount: Int,
                         mastered: Bool,
                         lastReview: Date?,
                         due: Date) -> State {
        guard reviewCount > 0 || lastReview != nil else {
            return State(due: due)
        }
        let stability = min(max(Double(max(intervalDays, 1)) * (mastered ? 1.5 : 1.0), 0.5), 120)
        let difficulty = min(max(5.0 + Double(min(wrongCount, 5)) * 0.6
                                 - Double(min(consecutiveCorrect, 4)) * 0.5, 1), 10)
        return State(
            stability: stability,
            difficulty: difficulty,
            cardState: CardState.review.rawValue,
            reps: max(reviewCount, 1),
            lapses: max(0, wrongCount - 1),
            scheduledDays: Double(max(intervalDays, 1)),
            elapsedDays: 0,
            learningSteps: 0,
            due: due,
            lastReview: lastReview
        )
    }
}

// MARK: - 记录 <-> FSRS 状态

extension Mistake {
    var fsrsState: FSRSScheduler.State {
        get {
            FSRSScheduler.State(stability: fsrsStability, difficulty: fsrsDifficulty,
                                cardState: fsrsCardState, reps: fsrsReps, lapses: fsrsLapses,
                                scheduledDays: fsrsScheduledDays, elapsedDays: fsrsElapsedDays,
                                learningSteps: fsrsLearningSteps,
                                due: nextReviewDate, lastReview: lastReviewDate)
        }
        set {
            fsrsStability = newValue.stability
            fsrsDifficulty = newValue.difficulty
            fsrsCardState = newValue.cardState
            fsrsReps = newValue.reps
            fsrsLapses = newValue.lapses
            fsrsScheduledDays = newValue.scheduledDays
            fsrsElapsedDays = newValue.elapsedDays
            fsrsLearningSteps = newValue.learningSteps
            nextReviewDate = newValue.due
            intervalDays = FSRSScheduler.daysUntil(newValue.due)
        }
    }

    /// 旧备份/老数据无 FSRS 状态时估算补齐（已复习过的才估，新题保持新卡）。
    mutating func estimateFSRSIfNeeded() {
        guard fsrsStability <= 0 else { return }
        let estimated = FSRSScheduler.estimate(
            intervalDays: intervalDays, reviewCount: reviewCount,
            consecutiveCorrect: consecutiveCorrect, wrongCount: wrongCount,
            mastered: mastery == .mastered, lastReview: lastReviewDate, due: nextReviewDate)
        if estimated.stability > 0 {
            let keepDue = nextReviewDate
            fsrsState = estimated
            nextReviewDate = keepDue
        }
    }
}

extension KnowledgeCard {
    var fsrsState: FSRSScheduler.State {
        get {
            FSRSScheduler.State(stability: fsrsStability, difficulty: fsrsDifficulty,
                                cardState: fsrsCardState, reps: fsrsReps, lapses: fsrsLapses,
                                scheduledDays: fsrsScheduledDays, elapsedDays: fsrsElapsedDays,
                                learningSteps: fsrsLearningSteps,
                                due: nextReviewDate, lastReview: lastReviewDate)
        }
        set {
            fsrsStability = newValue.stability
            fsrsDifficulty = newValue.difficulty
            fsrsCardState = newValue.cardState
            fsrsReps = newValue.reps
            fsrsLapses = newValue.lapses
            fsrsScheduledDays = newValue.scheduledDays
            fsrsElapsedDays = newValue.elapsedDays
            fsrsLearningSteps = newValue.learningSteps
            nextReviewDate = newValue.due
            intervalDays = FSRSScheduler.daysUntil(newValue.due)
        }
    }

    mutating func estimateFSRSIfNeeded() {
        guard fsrsStability <= 0 else { return }
        let estimated = FSRSScheduler.estimate(
            intervalDays: intervalDays,
            reviewCount: lastReviewDate == nil ? 0 : max(consecutiveCorrect, 1),
            consecutiveCorrect: consecutiveCorrect, wrongCount: 1,
            mastered: mastery == .mastered, lastReview: lastReviewDate, due: nextReviewDate)
        if estimated.stability > 0 {
            let keepDue = nextReviewDate
            fsrsState = estimated
            nextReviewDate = keepDue
        }
    }
}
