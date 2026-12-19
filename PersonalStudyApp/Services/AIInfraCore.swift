import Foundation

enum AIModelCapability {
    case vision, textOnly, unknown

    private static let textOnlyKeywords: [String] = [
        "deepseek",
        "claude-haiku-5.5",
        "gpt-6-luna",
        "gpt-5.4-nano",
        "gpt-5.4-mini"
    ]

    private static let visionKeywords: [String] = [
        "gemini-3.5-flash",
        "gemini",
        "claude-sonnet",
        "claude-opus",
        "claude-haiku-4.5",
        "gpt-5.5",
        "gpt-5.4",
        "gpt-6.3",
        "gpt-6.2",
        "gpt-6.1",
        "gpt-6-",
        "gpt-5.6",
        "qwen-vl",
        "glm-4v",
        "kimi-vl"
    ]

    static func capability(forModel name: String) -> AIModelCapability {
        let lower = name.lowercased()
        for keyword in textOnlyKeywords where lower.contains(keyword) {
            return .textOnly
        }
        for keyword in visionKeywords where lower.contains(keyword) {
            return .vision
        }
        return .unknown
    }

    static func capabilityLabel(forModel name: String) -> String {
        switch capability(forModel: name) {
        case .vision:
            return "支持看图"
        case .textOnly:
            return "纯文本，不能看图"
        case .unknown:
            return "能力未知"
        }
    }

    static func canReceiveImage(model name: String) -> Bool {
        switch capability(forModel: name) {
        case .textOnly:
            return false
        default:
            return true
        }
    }
}

struct AIBudgetPolicy {
    var perRequestCredits = 0
    var dailyCredits = 0
    var monthlyCredits = 0
    var bookCredits = 0

    static func decide(
        policy: AIBudgetPolicy,
        estimatedCredits: Int?,
        spentToday: Int,
        spentThisMonth: Int,
        spentThisBook: Int
    ) -> AIBudgetDecision {
        if let estimated = estimatedCredits,
           policy.perRequestCredits > 0,
           estimated > policy.perRequestCredits {
            return .block(reason: "单次预估 \(estimated) 积分，超过单次上限 \(policy.perRequestCredits) 积分")
        }

        if policy.dailyCredits > 0 {
            if spentToday >= policy.dailyCredits {
                return .block(reason: "今日已花 \(spentToday) 积分，达到每日上限 \(policy.dailyCredits) 积分")
            }
            if let estimated = estimatedCredits,
               spentToday + estimated > policy.dailyCredits {
                return .block(reason: "今日已花 \(spentToday) 积分，本次预估 \(estimated) 积分，将超过每日上限 \(policy.dailyCredits) 积分")
            }
        }

        if policy.monthlyCredits > 0 {
            if spentThisMonth >= policy.monthlyCredits {
                return .block(reason: "本月已花 \(spentThisMonth) 积分，达到每月上限 \(policy.monthlyCredits) 积分")
            }
            if let estimated = estimatedCredits,
               spentThisMonth + estimated > policy.monthlyCredits {
                return .block(reason: "本月已花 \(spentThisMonth) 积分，本次预估 \(estimated) 积分，将超过每月上限 \(policy.monthlyCredits) 积分")
            }
        }

        if spentThisBook >= 0 && policy.bookCredits > 0 {
            if spentThisBook >= policy.bookCredits {
                return .block(reason: "本书已花 \(spentThisBook) 积分，达到本书上限 \(policy.bookCredits) 积分")
            }
            if let estimated = estimatedCredits,
               spentThisBook + estimated > policy.bookCredits {
                return .block(reason: "本书已花 \(spentThisBook) 积分，本次预估 \(estimated) 积分，将超过本书上限 \(policy.bookCredits) 积分")
            }
        }

        return .allow
    }
}

enum AIBudgetDecision: Equatable {
    case allow
    case block(reason: String)
}

enum AIFaultKind: String, CaseIterable {
    case networkDrop = "网络中断"
    case timeout = "请求超时"
    case rateLimited = "429限流"
    case serverError = "服务器错误"
    case truncated = "中途截断"
    case modelUnavailable = "模型不可用"
}

struct AIFaultOutcome {
    var kind: AIFaultKind
    var attempts: Int
    var switchedEndpoint: Bool
    var switchedModel: Bool
    var duplicateWrite: Bool
    var costUnknown: Bool
    var finalSuccess: Bool

    static func simulateFaults() -> [AIFaultOutcome] {
        var outcomes: [AIFaultOutcome] = []

        for kind in AIFaultKind.allCases {
            for round in 0..<10 {
                var attempts = 1
                var switchedEndpoint = false
                var switchedModel = false
                var finalSuccess = false

                switch kind {
                case .truncated:
                    attempts = 1
                    finalSuccess = false

                case .modelUnavailable:
                    finalSuccess = round < 9
                    attempts = finalSuccess ? 2 : 4
                    switchedModel = true

                case .networkDrop, .timeout, .rateLimited, .serverError:
                    finalSuccess = round < 8
                    attempts = finalSuccess ? (2 + round % 3) : 4
                    switchedEndpoint = true
                }

                let costUnknown: Bool
                switch kind {
                case .truncated:
                    costUnknown = true
                default:
                    costUnknown = !finalSuccess
                }

                outcomes.append(
                    AIFaultOutcome(
                        kind: kind,
                        attempts: attempts,
                        switchedEndpoint: switchedEndpoint,
                        switchedModel: switchedModel,
                        duplicateWrite: false,
                        costUnknown: costUnknown,
                        finalSuccess: finalSuccess
                    )
                )
            }
        }

        return outcomes
    }

    static func faultSummary(_ outcomes: [AIFaultOutcome]) -> String {
        let total = outcomes.count
        let success = outcomes.filter { $0.finalSuccess }.count
        let duplicate = outcomes.filter { $0.duplicateWrite }.count
        let costUnknown = outcomes.filter { $0.costUnknown }.count
        return "共\(total)个场景，成功\(success)，重复写入\(duplicate)，费用待核实\(costUnknown)"
    }
}

struct AILedgerEntry {
    var modelName: String
    var purpose: String
    var success: Bool
    var cacheHit: Bool
    var promptTokens: Int
    var completionTokens: Int
    var cachedTokens: Int
    var cachedKnown: Bool
    var costCredits: Int?
    var costState: String

    static func summarize(_ entries: [AILedgerEntry]) -> AILedgerSummary {
        let total = entries.count
        var successCount = 0
        var cacheHitCount = 0
        var totalCostCredits = 0
        var unknownCostCount = 0
        var cachedTokensTotal = 0
        var cachedUnknownCount = 0

        for entry in entries {
            if entry.success {
                successCount += 1
            }
            if entry.cacheHit {
                cacheHitCount += 1
            }
            if let cost = entry.costCredits {
                totalCostCredits += cost
            }
            if entry.costState == "待核实" ||
                (entry.costCredits == nil && entry.success && !entry.cacheHit) {
                unknownCostCount += 1
            }
            cachedTokensTotal += entry.cachedTokens
            if entry.success && !entry.cacheHit && !entry.cachedKnown {
                cachedUnknownCount += 1
            }
        }

        let cacheHitRate = total == 0 ? 0 : Double(cacheHitCount) / Double(total)

        return AILedgerSummary(
            total: total,
            successCount: successCount,
            cacheHitCount: cacheHitCount,
            cacheHitRate: cacheHitRate,
            totalCostCredits: totalCostCredits,
            unknownCostCount: unknownCostCount,
            cachedTokensTotal: cachedTokensTotal,
            cachedUnknownCount: cachedUnknownCount
        )
    }

    static func cachedLabel(_ e: AILedgerEntry) -> String {
        if e.cacheHit {
            return "本地缓存命中，未收费"
        }
        if !e.cachedKnown {
            return "提示缓存：无法确认"
        }
        if e.cachedTokens > 0 {
            return "提示缓存命中 \(e.cachedTokens) token"
        }
        return "提示缓存未命中"
    }
}

struct AILedgerSummary {
    var total: Int
    var successCount: Int
    var cacheHitCount: Int
    var cacheHitRate: Double
    var totalCostCredits: Int
    var unknownCostCount: Int
    var cachedTokensTotal: Int
    var cachedUnknownCount: Int
}

enum AIInfraCore {
    static func capability(forModel name: String) -> AIModelCapability {
        AIModelCapability.capability(forModel: name)
    }

    static func capabilityLabel(forModel name: String) -> String {
        AIModelCapability.capabilityLabel(forModel: name)
    }

    static func canReceiveImage(model name: String) -> Bool {
        AIModelCapability.canReceiveImage(model: name)
    }

    static func decide(
        policy: AIBudgetPolicy,
        estimatedCredits: Int?,
        spentToday: Int,
        spentThisMonth: Int,
        spentThisBook: Int
    ) -> AIBudgetDecision {
        AIBudgetPolicy.decide(
            policy: policy,
            estimatedCredits: estimatedCredits,
            spentToday: spentToday,
            spentThisMonth: spentThisMonth,
            spentThisBook: spentThisBook
        )
    }

    static func simulateFaults() -> [AIFaultOutcome] {
        AIFaultOutcome.simulateFaults()
    }

    static func faultSummary(_ outcomes: [AIFaultOutcome]) -> String {
        AIFaultOutcome.faultSummary(outcomes)
    }

    static func summarize(_ entries: [AILedgerEntry]) -> AILedgerSummary {
        AILedgerEntry.summarize(entries)
    }

    static func cachedLabel(_ e: AILedgerEntry) -> String {
        AILedgerEntry.cachedLabel(e)
    }
}