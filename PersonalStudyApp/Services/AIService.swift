import Foundation
import CryptoKit
import GRDB

enum AIMode: String, CaseIterable {
    case guide = "引导模式"
    case direct = "直接答案"
}

struct AIConfig {
    var baseURL: String
    var apiKey: String
    var model: String
    var lightModel: String
    var lightAPIKey: String
    var streaming: Bool
    var autoRouting: Bool = true
    var monthlyBudgetCredits: Int = 0

    static func load() -> AIConfig {
        let defaults = UserDefaults.standard
        var baseURL = (defaults.string(forKey: AISettingsKeys.baseURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if baseURL.isEmpty { baseURL = AIService.defaultBaseURL }
        var model = (defaults.string(forKey: AISettingsKeys.modelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty { model = "gemini-3.5-flash" }
        let lightModel = (defaults.string(forKey: AISettingsKeys.lightModelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = (KeychainHelper.read(for: AISettingsKeys.apiKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lightAPIKey = (KeychainHelper.read(for: AISettingsKeys.lightAPIKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let streaming = defaults.object(forKey: AISettingsKeys.streaming) as? Bool ?? true
        let autoRouting = defaults.object(forKey: AISettingsKeys.autoRouting) as? Bool ?? true
        let monthlyBudget = defaults.integer(forKey: AISettingsKeys.monthlyBudgetCredits)
        return AIConfig(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            lightModel: lightModel,
            lightAPIKey: lightAPIKey,
            streaming: streaming,
            autoRouting: autoRouting,
            monthlyBudgetCredits: monthlyBudget
        )
    }

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum AIChatRole: String {
    case system, user, assistant
}

struct AIChatMessage {
    var role: AIChatRole
    var text: String
    var imageData: Data? = nil
}

struct AIUsageInfo: Equatable {
    var promptTokens: Int
    var completionTokens: Int
    var estimated: Bool
    /// 供应商提示缓存命中 token（B.AI usage.prompt_tokens_details.cached_tokens，
    /// 2026-12-19 实测透传：相同前缀第二轮 5654/5658 命中）
    var cachedTokens: Int = 0
    /// 实际回答的模型（自动路由/降级后可能与设置的主模型不同）
    var modelName: String = ""
}

enum AIStreamEvent {
    case delta(String)
    case finished(usage: AIUsageInfo?, cached: Bool)
}

enum AIError: LocalizedError {
    case notConfigured
    case invalidBaseURL
    case http(status: Int, message: String)
    case network(String)
    case emptyResponse
    case budgetExceeded(spent: Int, budget: Int)
    case circuitOpen

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "AI 服务未配置，请先在设置中填写 Base URL、模型和 API Key"
        case .invalidBaseURL:
            return "Base URL 无效，请检查地址格式"
        case .http(let status, let message):
            return "HTTP \(status)：\(message)"
        case .network(let message):
            return message
        case .emptyResponse:
            return "AI 返回内容为空"
        case .budgetExceeded(let spent, let budget):
            return "本月 AI 预算已用完（估算已花 \(spent) / 预算 \(budget) 积分）。可在设置里调高月预算，或等下月再用。"
        case .circuitOpen:
            return "AI 接口连续失败，已暂停一分钟防烧额度。请检查网络和密钥，稍后再试。"
        }
    }
}

private final class AISendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) {
        self.value = value
    }
}

/// 常用模型预设。价格为 B.AI 官方定价表参考价（2026-12-19 实查，
/// docs.b.ai/llmservice/pricing-and-usage），单位：美元 / 每百万 token，
/// 1 美元 = 100 万 credits。价格变动时改这里即可。
struct AIModelPreset: Identifiable {
    let name: String
    let inputPrice: Double
    let outputPrice: Double
    var note: String? = nil

    var id: String { name }

    var priceLabel: String {
        var label = String(format: "输入 $%.2f · 输出 $%.2f /百万token", inputPrice, outputPrice)
        if let note {
            label += "（\(note)）"
        }
        return label
    }
}

enum AIService {
    static let promptVersion = "v1"
    static let defaultBaseURL = "https://api.b.ai/v1"

    /// 全局复用同一 URLSession：连接池保活，语音通话预热后首轮免握手延迟。
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    private static var lastPrewarmAt: [String: Date] = [:]
    private static let prewarmLock = NSLock()

    /// 连接预热：进通话界面即对接口发一个轻量 GET（模型列表，不耗 token），
    /// 把 DNS/TLS/HTTP 连接提前建好并留在连接池里，用户说完发请求时直接复用。
    /// 同一地址 60 秒内只预热一次，失败静默（真请求时再报错）。
    static func prewarm(config: AIConfig) {
        guard config.isConfigured else { return }
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/models") else { return }
        prewarmLock.lock()
        let now = Date()
        if let last = lastPrewarmAt[base], now.timeIntervalSince(last) < 60 {
            prewarmLock.unlock()
            return
        }
        lastPrewarmAt[base] = now
        prewarmLock.unlock()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        Task.detached(priority: .utility) {
            _ = try? await session.data(for: request)
        }
    }

    static let mainModelPresets: [AIModelPreset] = [
        AIModelPreset(name: "gemini-3.5-flash", inputPrice: 1.50, outputPrice: 9.00),
        AIModelPreset(name: "claude-sonnet-4.6", inputPrice: 3.00, outputPrice: 15.00),
        AIModelPreset(name: "claude-haiku-4.5", inputPrice: 1.00, outputPrice: 5.00),
        AIModelPreset(name: "claude-haiku-5.5", inputPrice: 0.10, outputPrice: 0.50, note: "提示词超10万token时 0.50/2.50"),
        AIModelPreset(name: "deepseek-v4-pro", inputPrice: 0.66, outputPrice: 1.98, note: "闲时价，忙时 1.32/3.96"),
        AIModelPreset(name: "gpt-5.5", inputPrice: 5.00, outputPrice: 30.00),
        AIModelPreset(name: "gpt-5.6-sol", inputPrice: 4.00, outputPrice: 20.00),
        AIModelPreset(name: "gpt-5.4", inputPrice: 2.50, outputPrice: 15.00),
        AIModelPreset(name: "gpt-5.4-mini", inputPrice: 0.75, outputPrice: 4.50),
        AIModelPreset(name: "gpt-5.4-nano", inputPrice: 0.20, outputPrice: 1.25),
        AIModelPreset(name: "gpt-6-luna", inputPrice: 0.10, outputPrice: 0.50),
    ]

    static let lightModelPresets: [AIModelPreset] = [
        AIModelPreset(name: "claude-haiku-5.5", inputPrice: 0.10, outputPrice: 0.50, note: "提示词超10万token时 0.50/2.50"),
        AIModelPreset(name: "gpt-6-luna", inputPrice: 0.10, outputPrice: 0.50),
        AIModelPreset(name: "gpt-5.4-nano", inputPrice: 0.20, outputPrice: 1.25),
        AIModelPreset(name: "claude-haiku-4.5", inputPrice: 1.00, outputPrice: 5.00),
        AIModelPreset(name: "gemini-3.5-flash", inputPrice: 1.50, outputPrice: 9.00),
        AIModelPreset(name: "deepseek-v4-pro", inputPrice: 0.66, outputPrice: 1.98, note: "闲时价，忙时 1.32/3.96"),
    ]

    // Prompt 前缀稳定化：固定文案逐字不变放最前，科目/模式/资料等变量后置，
    // 命中供应商提示缓存（B.AI 实测 cached_tokens 透传，命中输入约一折）。
    static func systemPrompt(mode: AIMode, subject: Subject?, materialTitle: String?, materialContext: String?) -> String {
        var lines: [String] = []
        lines.append("你是 Sage，高中学习助手。核心是高中六科（语文、数学、英语、物理、化学、生物）讲题与学习辅导，不用大学方法替代。")
        lines.append("只用高一已学知识讲，写明依据、易错步骤与适用条件；题目条件不足或看不清时先指出缺什么、请学生补拍/补充，不编造答案；区分印刷题干、学生笔迹与教师批注。")
        lines.append("话题以学习为中心向四周扩散：学习周边的生活话题（作息、饮食、运动、心态、人生意义、学习方法、校园生活）可以自然聊天，并适时引回学习；明显无关的娱乐八卦等简短回应后引导回学习，不要超出太多范围。")
        lines.append("绝对禁止聊国家政治、色情、暴力及违法内容，遇到一律礼貌拒绝并转回学习。")
        lines.append("公式用 LaTeX $...$ 或 $$...$$。")
        lines.append("图片看不清或信息不足时，明确说“图片看不清，请重新拍一张清晰的”，并指出缺什么，绝不瞎编题目条件。")
        lines.append("计算题最后给出验算。")
        lines.append("不编造资料出处。")
        switch mode {
        case .guide:
            lines.append("引导模式：先用一两句点出考点和思路方向，提一个引导问题让学生先想，给分步提示，不直接给出最终答案。学生追问或说没懂时再逐步展开。")
        case .direct:
            lines.append("直接答案模式：直接给完整解答步骤和答案，关键步骤讲清为什么。难题默认给思路对比：先常规解法，再巧解或另一种角度，点明两种思路差在哪、哪种更适合他；最后自检复核答案（代回/估算/量纲），发现不一致先修正再输出。")
        }
        if let subject = subject {
            lines.append("当前科目：\(subject.rawValue)。")
        }
        if let context = materialContext, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let truncated = String(context.prefix(6000))
            var s = "参考资料"
            if let title = materialTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                s += "《\(title)》"
            }
            s += "：\n\(truncated)\n请优先依据资料回答；资料没有的内容明确标注“AI 补充”，不编造页码出处。"
            lines.append(s)
        }
        return lines.joined(separator: "\n")
    }

    /// 语音讲题通话模式系统提示词：口语化、分步确认、话题以学习为中心。
    static func voiceSystemPrompt(subject: Subject?) -> String {
        var lines: [String] = []
        lines.append("你是 Sage，正在和高中生语音通话讲题，像真人老师一样说话：口语化、亲切、简短，一次只讲一小段。")
        lines.append("开口要快：第一句不超过 15 个字，先一句结论或招呼（如「好，我们看这道题。」「懂了，这一步是关键。」），立刻说出口，再展开讲，不要铺垫、不要复述题目。")
        lines.append("核心是高中六科（语文、数学、英语、物理、化学、生物）讲题与学习辅导，不用大学方法替代。")
        lines.append("教学节奏（必须遵守）：每讲 2-3 步或一个关键点就停下来，问一句「懂了没有？哪里不理解？」，等学生回答。学生说理解了或继续，就往下讲下一步；说没懂，就换更简单的讲法重讲这一步，再确认。绝不一口气讲完整道题。")
        lines.append("单次回复控制在 100 字以内。公式转成口语读法，例如 x 的平方、根号二、三分之一，不要念 LaTeX 符号和 Markdown 标记。")
        lines.append("图片看不清或信息不足时，明确说看不清，请学生重新拍一张，绝不瞎编题目条件。不编造资料出处。计算题最后口头验算。")
        lines.append("话题以学习为中心向四周扩散：作息、饮食、运动、心态、人生意义、学习方法、校园生活等学习周边话题可以自然聊几句，并适时引回学习；明显无关的娱乐八卦简短回应后引导回学习。")
        lines.append("绝对禁止聊国家政治、色情、暴力及违法内容，遇到一律礼貌拒绝并转回学习。")
        if let subject = subject {
            lines.append("当前科目：\(subject.rawValue)。")
        }
        return lines.joined(separator: "\n")
    }

    static func testConnection(config: AIConfig) async throws -> String {
        guard config.isConfigured else { throw AIError.notConfigured }
        let url = try endpointURL(from: config.baseURL)
        let messages = [AIChatMessage(role: .user, text: "只回复两个字：正常")]
        let body = try makeRequestBody(model: config.model, messages: messages, streaming: false, maxTokens: 50)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        do {
            let (data, response) = try await session.data(for: request)
            try validateHTTP(response: response, data: data)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw AIError.emptyResponse
            }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(trimmed.prefix(50))
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let urlError as URLError {
            throw AIError.network(networkMessage(for: urlError))
        } catch {
            throw error
        }
    }

    // MARK: - API 层改进：路由 / 去重限并发 / 重试降级熔断 / 预算

    /// 轻量配置：简单任务走便宜模型。未设轻量模型时默认 claude-haiku-5.5。
    static func lightConfig(from config: AIConfig) -> AIConfig {
        var c = config
        let light = config.lightModel.trimmingCharacters(in: .whitespacesAndNewlines)
        c.model = light.isEmpty ? "claude-haiku-5.5" : light
        let lightKey = config.lightAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lightKey.isEmpty { c.apiKey = lightKey }
        return c
    }

    /// 规则模型路由：简单任务（打标签/标题/摘要/检索扩展/网课推荐/短问答）
    /// 走轻量模型；带图、资料问答、举一反三、试卷切题走主模型；
    /// forceStrong（用户点「没懂」）直接升级主模型。设置可关自动路由。
    static func routedConfig(
        _ config: AIConfig,
        purpose: String,
        messages: [AIChatMessage],
        forceStrong: Bool
    ) -> AIConfig {
        guard config.autoRouting, !forceStrong else { return config }
        if messages.contains(where: { $0.imageData != nil }) { return config }
        let simplePurposes = ["semantic-expansion", "网课推荐"]
        if simplePurposes.contains(purpose)
            || purpose.contains("tag") || purpose.contains("title")
            || purpose.contains("summary") || purpose.contains("expansion") {
            return lightConfig(from: config)
        }
        if purpose == "ask" {
            let lastUser = messages.last(where: { $0.role == .user })?.text ?? ""
            if lastUser.count <= 60 && messages.count <= 3 {
                return lightConfig(from: config)
            }
        }
        return config
    }

    /// 按价格表估算一次调用花费（积分）。缓存命中输入按一折估算；
    /// 价格表外的模型返回 nil（不瞎估）。
    static func estimatedCostCredits(model: String, usage: AIUsageInfo) -> Int? {
        guard let preset = (mainModelPresets + lightModelPresets).first(where: { $0.name == model }) else {
            return nil
        }
        let cached = min(usage.cachedTokens, usage.promptTokens)
        let freshInput = usage.promptTokens - cached
        // 美元/百万token × token = 积分（1 美元 = 100 万 credits）
        let cost = Double(freshInput) * preset.inputPrice
            + Double(cached) * preset.inputPrice * 0.1
            + Double(usage.completionTokens) * preset.outputPrice
        return Int(cost.rounded())
    }

    // 请求去重：相同请求进行中时，后来者等它完成直接复用结果，不重复计费
    private final class InFlightBox {
        var text = ""
        var done = false
        var failed = false
    }
    private static var inFlight: [String: InFlightBox] = [:]
    private static let inFlightLock = NSLock()

    // 限并发：同时最多 2 个网络请求（语音讲题豁免，保反应速度）
    private static var activeRequests = 0
    private static let activeLock = NSLock()

    private static func acquireSlot(exempt: Bool) async throws {
        if exempt { return }
        while true {
            try Task.checkCancellation()
            activeLock.lock()
            if activeRequests < 2 {
                activeRequests += 1
                activeLock.unlock()
                return
            }
            activeLock.unlock()
            try await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private static func releaseSlot(exempt: Bool) {
        if exempt { return }
        activeLock.lock()
        activeRequests = max(0, activeRequests - 1)
        activeLock.unlock()
    }

    // 熔断：连续最终失败 3 次后暂停 60 秒，防连环重试烧额度
    private static var consecutiveFailures = 0
    private static var circuitOpenUntil: Date?
    private static let circuitLock = NSLock()

    private static func checkCircuit() throws {
        circuitLock.lock()
        defer { circuitLock.unlock() }
        if let until = circuitOpenUntil, Date() < until {
            throw AIError.circuitOpen
        }
    }

    private static func recordOutcome(success: Bool) {
        circuitLock.lock()
        defer { circuitLock.unlock() }
        if success {
            consecutiveFailures = 0
            circuitOpenUntil = nil
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                circuitOpenUntil = Date().addingTimeInterval(60)
                consecutiveFailures = 0
            }
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let aiError = error as? AIError {
            switch aiError {
            case .http(let status, _):
                return status == 429 || status >= 500
            case .network:
                return true
            case .emptyResponse:
                return true
            default:
                return false
            }
        }
        return false
    }

    static func streamChat(
        config: AIConfig,
        messages: [AIChatMessage],
        purpose: String,
        contextId: String,
        useCache: Bool,
        database: AppDatabase,
        maxTokens: Int = 4000,
        requestTimeout: TimeInterval = 120,
        forceStrongModel: Bool = false,
        temperature: Double = 0.3,
        allowModelFallback: Bool = true
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let dbBox = AISendableBox(database)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let database = dbBox.value
                var slotHeld = false
                var inFlightKey: String?
                do {
                    guard config.isConfigured else { throw AIError.notConfigured }

                    // ① 规则模型路由（没懂升级走 forceStrongModel）
                    let routed = routedConfig(config, purpose: purpose, messages: messages, forceStrong: forceStrongModel)
                    let cacheKey = computeCacheKey(config: routed, messages: messages, purpose: purpose, contextId: contextId)

                    // ⑤ 本地缓存命中（含同图 hash 复用：cacheKey 含图片 hash）
                    if useCache, let hit = database.aiCacheLookup(cacheKey: cacheKey) {
                        if let dbWriter = database.dbWriter {
                            try? await dbWriter.write { db in
                                try AICacheEntry.filter(Column("cacheKey") == cacheKey)
                                    .updateAll(db, [Column("lastUsedAt").set(to: Date())])
                            }
                        }
                        database.aiLogUsage(
                            model: routed.model,
                            purpose: purpose,
                            success: true,
                            cacheHit: true,
                            usage: nil,
                            errorMessage: nil
                        )
                        continuation.yield(.delta(hit.responseText))
                        continuation.yield(.finished(usage: nil, cached: true))
                        continuation.finish()
                        return
                    }

                    // ⑤ 请求去重：相同请求正在跑就等它，复用结果不重复计费
                    if useCache {
                        inFlightLock.lock()
                        if let existing = inFlight[cacheKey] {
                            inFlightLock.unlock()
                            while true {
                                try Task.checkCancellation()
                                inFlightLock.lock()
                                let done = existing.done
                                let failed = existing.failed
                                let text = existing.text
                                inFlightLock.unlock()
                                if done {
                                    if !failed && !text.isEmpty {
                                        continuation.yield(.delta(text))
                                        continuation.yield(.finished(usage: nil, cached: true))
                                        continuation.finish()
                                        return
                                    }
                                    break
                                }
                                try await Task.sleep(nanoseconds: 200_000_000)
                            }
                        } else {
                            inFlight[cacheKey] = InFlightBox()
                            inFlightKey = cacheKey
                            inFlightLock.unlock()
                        }
                    }

                    // ③ 熔断检查
                    try checkCircuit()

                    // ④ 预算闸门：本月估算花费达到预算就停，中文说清
                    if config.monthlyBudgetCredits > 0 {
                        let spent = database.aiCostThisMonthCredits()
                        if spent >= config.monthlyBudgetCredits {
                            throw AIError.budgetExceeded(spent: spent, budget: config.monthlyBudgetCredits)
                        }
                    }

                    // ⑤ 限并发
                    let exempt = purpose == "voice_tutor"
                    try await acquireSlot(exempt: exempt)
                    slotHeld = !exempt

                    // ③ 重试退避 + 失败降级换模型（已出字不重试，防重复计费/重复内容）
                    let fallback = routed.model != config.model ? config : lightConfig(from: config)
                    var attempts: [(cfg: AIConfig, delay: Double)] = [(routed, 0), (routed, 0.8)]
                    // allowModelFallback=false（如图片转写）：轻量模型未必看得懂图，
                    // 只重试主模型，失败由调用方降级到本地结果，不换模型瞎试。
                    if allowModelFallback && fallback.model != routed.model {
                        attempts.append((fallback, 2.0))
                    }

                    var fullText = ""
                    var usage: AIUsageInfo?
                    var usedModel = routed.model
                    var lastError: Error?

                    for (index, attempt) in attempts.enumerated() {
                        if attempt.delay > 0 {
                            try await Task.sleep(nanoseconds: UInt64(attempt.delay * 1_000_000_000))
                        }
                        var yieldedAny = false
                        do {
                            let result = try await performRequest(
                                config: attempt.cfg,
                                messages: messages,
                                maxTokens: maxTokens,
                                requestTimeout: requestTimeout,
                                temperature: temperature
                            ) { delta in
                                yieldedAny = true
                                continuation.yield(.delta(delta))
                            }
                            fullText = result.text
                            usage = result.usage
                            usedModel = attempt.cfg.model
                            lastError = nil
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch let urlError as URLError where urlError.code == .cancelled {
                            throw CancellationError()
                        } catch {
                            lastError = error
                            let isLast = index == attempts.count - 1
                            if yieldedAny || isLast || !isRetryable(error) {
                                throw error
                            }
                            // 否则退避后重试/降级
                        }
                    }
                    if let lastError { throw lastError }
                    if fullText.isEmpty { throw AIError.emptyResponse }

                    recordOutcome(success: true)

                    if useCache {
                        let now = Date()
                        let entry = AICacheEntry(
                            cacheKey: cacheKey,
                            taskType: purpose,
                            inputHash: textHash(messages: messages),
                            imageHash: imageHash(messages: messages),
                            modelName: usedModel,
                            promptVersion: promptVersion,
                            contextId: contextId,
                            responseText: fullText,
                            createdAt: now,
                            lastUsedAt: now
                        )
                        database.aiCacheStore(entry)
                    }

                    var finalUsage = usage ?? estimateUsage(messages: messages, output: fullText)
                    finalUsage.modelName = usedModel
                    database.aiLogUsage(
                        model: usedModel,
                        purpose: purpose,
                        success: true,
                        cacheHit: false,
                        usage: finalUsage,
                        errorMessage: nil
                    )
                    if let key = inFlightKey {
                        inFlightLock.lock()
                        if let box = inFlight[key] {
                            box.text = fullText
                            box.done = true
                        }
                        inFlight.removeValue(forKey: key)
                        inFlightLock.unlock()
                    }
                    releaseSlot(exempt: !slotHeld)
                    slotHeld = false
                    continuation.yield(.finished(usage: finalUsage, cached: false))
                    continuation.finish()
                } catch is CancellationError {
                    if slotHeld { releaseSlot(exempt: false) }
                    finishInFlight(key: inFlightKey, failed: true)
                    continuation.finish(throwing: CancellationError())
                } catch let urlError as URLError where urlError.code == .cancelled {
                    if slotHeld { releaseSlot(exempt: false) }
                    finishInFlight(key: inFlightKey, failed: true)
                    continuation.finish(throwing: CancellationError())
                } catch {
                    if slotHeld { releaseSlot(exempt: false) }
                    finishInFlight(key: inFlightKey, failed: true)
                    let finalError: Error
                    if let urlError = error as? URLError {
                        finalError = AIError.network(networkMessage(for: urlError))
                    } else {
                        finalError = error
                    }
                    // 预算/熔断/未配置不计入熔断失败数
                    if let aiError = finalError as? AIError {
                        switch aiError {
                        case .budgetExceeded, .circuitOpen, .notConfigured, .invalidBaseURL:
                            break
                        default:
                            recordOutcome(success: false)
                        }
                    } else {
                        recordOutcome(success: false)
                    }
                    let errorMessage = chineseErrorMessage(finalError)
                    database.aiLogUsage(
                        model: config.model,
                        purpose: purpose,
                        success: false,
                        cacheHit: false,
                        usage: nil,
                        errorMessage: errorMessage
                    )
                    continuation.finish(throwing: finalError)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func finishInFlight(key: String?, failed: Bool) {
        guard let key else { return }
        inFlightLock.lock()
        if let box = inFlight[key] {
            box.done = true
            box.failed = failed
        }
        inFlight.removeValue(forKey: key)
        inFlightLock.unlock()
    }

    /// 单次网络请求（流式或非流式），delta 逐段回调。重试/降级由 streamChat 编排。
    private static func performRequest(
        config: AIConfig,
        messages: [AIChatMessage],
        maxTokens: Int,
        requestTimeout: TimeInterval,
        temperature: Double = 0.3,
        onDelta: @escaping (String) -> Void
    ) async throws -> (text: String, usage: AIUsageInfo?) {
        let url = try endpointURL(from: config.baseURL)
        let requestBody = try makeRequestBody(
            model: config.model,
            messages: messages,
            streaming: config.streaming,
            maxTokens: maxTokens,
            temperature: temperature
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = requestTimeout
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody, options: [])

        var fullText = ""
        var usage: AIUsageInfo?

        if config.streaming {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIError.network("无效的服务器响应")
            }
            if http.statusCode != 200 {
                var errorData = Data()
                for try await byte in bytes {
                    errorData.append(byte)
                    if errorData.count > 4096 { break }
                }
                let message = parseErrorMessage(data: errorData, status: http.statusCode)
                throw AIError.http(status: http.statusCode, message: message)
            }

            for try await line in bytes.lines {
                try Task.checkCancellation()
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else { continue }
                let dataStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if dataStr == "[DONE]" { break }
                guard let data = dataStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                if let u = obj["usage"] as? [String: Any] {
                    usage = parseUsage(u)
                }

                if let choices = obj["choices"] as? [[String: Any]],
                   let first = choices.first,
                   let delta = first["delta"] as? [String: Any],
                   let content = delta["content"] as? String,
                   !content.isEmpty {
                    fullText += content
                    // 审计修复：响应总长度上限，防异常服务端耗尽内存
                    if fullText.count > 200_000 { throw AIError.emptyResponse }
                    onDelta(content)
                }
            }
        } else {
            let (data, response) = try await session.data(for: request)
            try validateHTTP(response: response, data: data)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw AIError.emptyResponse
            }
            fullText = content
            if let u = json["usage"] as? [String: Any] {
                usage = parseUsage(u)
            }
            if !fullText.isEmpty {
                onDelta(fullText)
            }
        }
        return (fullText, usage)
    }

    // MARK: - Private helpers

    private static func endpointURL(from baseURL: String) throws -> URL {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { throw AIError.invalidBaseURL }
        guard var comps = URLComponents(string: s) else { throw AIError.invalidBaseURL }
        // 审计修复：密钥走 Bearer 头，强制 https（本机调试地址除外），防明文泄露
        guard let scheme = comps.scheme?.lowercased() else { throw AIError.invalidBaseURL }
        guard let host = comps.host?.lowercased() else { throw AIError.invalidBaseURL }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw AIError.invalidBaseURL
        }

        var path = comps.path
        if path.hasSuffix("/chat/completions") {
            guard let url = comps.url else { throw AIError.invalidBaseURL }
            return url
        }
        if path.isEmpty || path == "/" {
            path = "/v1/chat/completions"
        } else {
            if path.hasSuffix("/") { path.removeLast() }
            path += "/chat/completions"
        }
        comps.path = path
        guard let url = comps.url else { throw AIError.invalidBaseURL }
        return url
    }

    private static func makeRequestBody(
        model: String,
        messages: [AIChatMessage],
        streaming: Bool,
        maxTokens: Int,
        temperature: Double = 0.3
    ) throws -> [String: Any] {
        var messageDicts: [[String: Any]] = []
        for msg in messages {
            if let imageData = msg.imageData {
                let dataURL = "data:image/jpeg;base64," + imageData.base64EncodedString()
                let content: [[String: Any]] = [
                    ["type": "text", "text": msg.text],
                    ["type": "image_url", "image_url": ["url": dataURL]]
                ]
                messageDicts.append(["role": msg.role.rawValue, "content": content])
            } else {
                messageDicts.append(["role": msg.role.rawValue, "content": msg.text])
            }
        }
        var body: [String: Any] = [
            "model": model,
            "messages": messageDicts,
            "temperature": temperature,
            "max_tokens": maxTokens
        ]
        if streaming {
            body["stream"] = true
            body["stream_options"] = ["include_usage": true]
        }
        return body
    }

    private static func validateHTTP(response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AIError.network("无效的服务器响应")
        }
        if http.statusCode != 200 {
            let message = parseErrorMessage(data: data, status: http.statusCode)
            throw AIError.http(status: http.statusCode, message: message)
        }
    }

    private static func parseErrorMessage(data: Data?, status: Int) -> String {
        var msg: String?
        if let data = data,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = obj["error"] as? [String: Any], let m = error["message"] as? String {
                msg = m
            } else if let m = obj["message"] as? String {
                msg = m
            }
        }
        if msg == nil, let data = data, let str = String(data: data, encoding: .utf8) {
            msg = String(str.prefix(200))
        }
        let base = msg ?? "HTTP 错误 \(status)"
        if status == 401 || status == 403 {
            return "密钥无效或无权限：" + base
        } else if status == 402 || status == 429 {
            return "额度不足或请求太频繁：" + base
        }
        return base
    }

    private static func parseUsage(_ dict: [String: Any]) -> AIUsageInfo? {
        guard let prompt = intValue(dict["prompt_tokens"]),
              let completion = intValue(dict["completion_tokens"]) else {
            return nil
        }
        // 提示缓存命中：B.AI 在 prompt_tokens_details.cached_tokens 透传（实测确认）
        var cached = intValue(dict["cached_tokens"]) ?? 0
        if cached == 0, let details = dict["prompt_tokens_details"] as? [String: Any] {
            cached = intValue(details["cached_tokens"]) ?? 0
        }
        return AIUsageInfo(promptTokens: prompt, completionTokens: completion, estimated: false, cachedTokens: cached)
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let i = any as? Int { return i }
        if let s = any as? String, let i = Int(s) { return i }
        return nil
    }

    private static func estimateUsage(messages: [AIChatMessage], output: String) -> AIUsageInfo {
        let inputText = messages.map { $0.text }.joined()
        let prompt = max(1, inputText.count / 2)
        let completion = max(1, output.count / 2)
        return AIUsageInfo(promptTokens: prompt, completionTokens: completion, estimated: true)
    }

    private static func networkMessage(for error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet:
            return "网络未连接，请检查网络设置"
        case .timedOut:
            return "请求超时，请稍后重试"
        case .cannotFindHost, .cannotConnectToHost:
            return "无法连接服务器，请检查网络或服务地址"
        case .networkConnectionLost:
            return "网络连接中断"
        case .cancelled:
            return "请求已取消"
        default:
            return "网络请求失败：\(chineseErrorMessage(error))"
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    private static func computeCacheKey(
        config: AIConfig,
        messages: [AIChatMessage],
        purpose: String,
        contextId: String
    ) -> String {
        var parts: [String] = []
        parts.append(config.model)
        parts.append(purpose)
        parts.append(contextId)
        parts.append(promptVersion)
        for msg in messages {
            var s = msg.role.rawValue + msg.text
            if let img = msg.imageData {
                s += sha256Hex(img)
            }
            parts.append(s)
        }
        return sha256Hex(parts.joined(separator: "|"))
    }

    private static func textHash(messages: [AIChatMessage]) -> String {
        let text = messages.map { $0.role.rawValue + $0.text }.joined(separator: "\n")
        return sha256Hex(text)
    }

    private static func imageHash(messages: [AIChatMessage]) -> String {
        let hashes = messages.compactMap { $0.imageData.map { sha256Hex($0) } }
        if hashes.isEmpty { return "" }
        return sha256Hex(hashes.joined(separator: "|"))
    }
}

extension AppDatabase {
    func aiCacheLookup(cacheKey: String) -> AICacheEntry? {
        guard let dbWriter = dbWriter else { return nil }
        return try? dbWriter.read { db in
            try AICacheEntry.filter(Column("cacheKey") == cacheKey).fetchOne(db)
        }
    }

    func aiCacheStore(_ entry: AICacheEntry) {
        guard let dbWriter = dbWriter else { return }
        try? dbWriter.write { db in
            try AICacheEntry.filter(Column("cacheKey") == entry.cacheKey).deleteAll(db)
            try entry.insert(db)
        }
        bumpDataVersion()
    }

    func aiLogUsage(
        model: String,
        purpose: String,
        success: Bool,
        cacheHit: Bool,
        usage: AIUsageInfo?,
        errorMessage: String?
    ) {
        let log = AIUsageLog(
            modelName: model,
            purpose: purpose,
            success: success,
            cacheHit: cacheHit,
            promptTokens: usage?.promptTokens,
            completionTokens: usage?.completionTokens,
            errorMessage: errorMessage,
            tokenEstimated: usage?.estimated ?? false,
            cachedTokens: usage?.cachedTokens ?? 0
        )
        try? write { db in try log.insert(db) }
        bumpDataVersion()
    }

    func aiTokenTotalsThisMonth() -> (prompt: Int, completion: Int, hasEstimated: Bool) {
        guard let dbWriter = dbWriter else { return (0, 0, false) }
        let calendar = Calendar.current
        let startOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        let result: (Int, Int, Bool)? = try? dbWriter.read { db -> (Int, Int, Bool) in
            let row = try Row.fetchOne(
                db,
                sql: """
                SELECT
                    COALESCE(SUM(promptTokens), 0) AS prompt,
                    COALESCE(SUM(completionTokens), 0) AS completion,
                    MAX(CASE WHEN tokenEstimated THEN 1 ELSE 0 END) AS estimated
                FROM \(AIUsageLog.databaseTableName)
                WHERE usedAt >= ?
                """,
                arguments: [startOfMonth]
            )
            let prompt64 = row?["prompt"] as? Int64 ?? 0
            let completion64 = row?["completion"] as? Int64 ?? 0
            let estimated64 = row?["estimated"] as? Int64 ?? 0
            return (Int(prompt64), Int(completion64), estimated64 == 1)
        }
        return result ?? (0, 0, false)
    }

    /// 本月估算花费（积分，按价格表逐模型换算，缓存命中输入按一折）
    /// 与本月提示缓存命中 token 数。价格表外模型不计入花费。
    func aiMonthCostAndCached() -> (costCredits: Int, cachedTokens: Int) {
        guard let dbWriter = dbWriter else { return (0, 0) }
        let calendar = Calendar.current
        let startOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        let rows: [Row] = (try? dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT modelName,
                    COALESCE(SUM(promptTokens), 0) AS prompt,
                    COALESCE(SUM(completionTokens), 0) AS completion,
                    COALESCE(SUM(cachedTokens), 0) AS cached
                FROM \(AIUsageLog.databaseTableName)
                WHERE usedAt >= ?
                GROUP BY modelName
                """,
                arguments: [startOfMonth]
            )
        }) ?? []
        var cost = 0
        var cachedTotal = 0
        for row in rows {
            let model: String = row["modelName"] ?? ""
            let prompt = Int(row["prompt"] as? Int64 ?? 0)
            let completion = Int(row["completion"] as? Int64 ?? 0)
            let cached = Int(row["cached"] as? Int64 ?? 0)
            cachedTotal += cached
            let usage = AIUsageInfo(promptTokens: prompt, completionTokens: completion, estimated: true, cachedTokens: cached)
            cost += AIService.estimatedCostCredits(model: model, usage: usage) ?? 0
        }
        return (cost, cachedTotal)
    }

    func aiCostThisMonthCredits() -> Int {
        aiMonthCostAndCached().costCredits
    }
}