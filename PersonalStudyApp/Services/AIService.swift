import Foundation
import CryptoKit
import GRDB


// MARK: - 阶段3：多接口地址（主+备用）与模型目录

/// 一条接口线路。地址列表按优先级排序（第一个是主线路），
/// 密钥按线路分别存钥匙串（ai_endpoint_key_<id>），不进 UserDefaults/备份。
struct AIEndpoint: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var baseURL: String

    var hostLabel: String {
        URLComponents(string: baseURL)?.host ?? baseURL
    }
    var displayLabel: String {
        name.isEmpty ? hostLabel : "\(name) · \(hostLabel)"
    }
}

enum AIEndpointStore {
    static func keychainKey(for endpoint: AIEndpoint) -> String {
        "ai_endpoint_key_\(endpoint.id)"
    }

    static func key(for endpoint: AIEndpoint) -> String {
        KeychainHelper.read(for: keychainKey(for: endpoint)) ?? ""
    }

    @discardableResult
    static func saveKey(_ key: String, for endpoint: AIEndpoint) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainHelper.delete(for: keychainKey(for: endpoint))
            return true
        }
        return KeychainHelper.save(trimmed, for: keychainKey(for: endpoint))
    }

    static func deleteKey(for endpoint: AIEndpoint) {
        KeychainHelper.delete(for: keychainKey(for: endpoint))
    }

    /// 读取地址列表；首次（旧版单地址）自动迁移：旧地址变主线路，
    /// 旧单密钥复制到主线路钥匙串（旧键保留不删，覆盖安装不丢）。
    static func loadEndpoints() -> [AIEndpoint] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: AISettingsKeys.endpoints),
           let decoded = try? JSONDecoder().decode([AIEndpoint].self, from: data),
           !decoded.isEmpty {
            // 迁移兜底：主线路没密钥但旧单密钥还在且地址一致时补复制
            if let first = decoded.first,
               key(for: first).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let legacy = KeychainHelper.read(for: AISettingsKeys.apiKey),
               !legacy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               normalizedBase(first.baseURL) == normalizedBase(defaults.string(forKey: AISettingsKeys.baseURL) ?? "") {
                _ = saveKey(legacy, for: first)
            }
            return decoded
        }
        var legacyBase = (defaults.string(forKey: AISettingsKeys.baseURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if legacyBase.isEmpty { legacyBase = AIService.defaultBaseURL }
        let primary = AIEndpoint(id: "primary", name: "主线路", baseURL: legacyBase)
        if let legacyKey = KeychainHelper.read(for: AISettingsKeys.apiKey),
           !legacyKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveKey(legacyKey, for: primary)
        }
        saveEndpoints([primary])
        return [primary]
    }

    static func saveEndpoints(_ endpoints: [AIEndpoint]) {
        let defaults = UserDefaults.standard
        let list = endpoints.isEmpty
            ? [AIEndpoint(id: "primary", name: "主线路", baseURL: AIService.defaultBaseURL)]
            : endpoints
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: AISettingsKeys.endpoints)
        }
        // 同步旧单地址键，保持旧代码/旧备份语义一致
        defaults.set(list[0].baseURL, forKey: AISettingsKeys.baseURL)
    }

    static func normalizedBase(_ base: String) -> String {
        var s = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") {
            s = String(s.dropLast("/chat/completions".count))
            while s.hasSuffix("/") { s.removeLast() }
        }
        return s
    }

    /// https 强制（本机调试地址除外，与 endpointURL 同规则）。
    static func isValidBaseURL(_ base: String) -> Bool {
        let s = normalizedBase(base)
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty else { return false }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        return scheme == "https" || (scheme == "http" && isLocal)
    }
}

/// 模型选择项：拉取列表 + 内置预设合并去重，收藏置顶，
/// 价格只标价格表里有的（未知模型不瞎标价）。
struct AIModelOption: Identifiable, Equatable {
    var name: String
    var priceLabel: String?
    var isFavorite: Bool
    var isFetched: Bool
    var id: String { name }
}

enum AIModelCatalog {
    static func favorites() -> [String] {
        UserDefaults.standard.stringArray(forKey: AISettingsKeys.favoriteModels) ?? []
    }

    static func toggleFavorite(_ name: String) {
        var list = favorites()
        if let idx = list.firstIndex(of: name) {
            list.remove(at: idx)
        } else {
            list.insert(name, at: 0)
        }
        UserDefaults.standard.set(list, forKey: AISettingsKeys.favoriteModels)
    }

    static func cachedModels(forBase base: String) -> [String] {
        let key = AIEndpointStore.normalizedBase(base)
        guard let data = UserDefaults.standard.data(forKey: AISettingsKeys.cachedModelsByBase),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return []
        }
        return dict[key] ?? []
    }

    static func cachedAt(forBase base: String) -> Date? {
        let key = AIEndpointStore.normalizedBase(base)
        guard let data = UserDefaults.standard.data(forKey: AISettingsKeys.cachedModelsAtByBase),
              let dict = try? JSONDecoder().decode([String: Double].self, from: data),
              let ts = dict[key] else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    static func saveCachedModels(_ models: [String], forBase base: String) {
        let defaults = UserDefaults.standard
        let key = AIEndpointStore.normalizedBase(base)
        var dict: [String: [String]] = [:]
        if let data = defaults.data(forKey: AISettingsKeys.cachedModelsByBase),
           let old = try? JSONDecoder().decode([String: [String]].self, from: data) {
            dict = old
        }
        dict[key] = models
        if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: AISettingsKeys.cachedModelsByBase)
        }
        var atDict: [String: Double] = [:]
        if let data = defaults.data(forKey: AISettingsKeys.cachedModelsAtByBase),
           let old = try? JSONDecoder().decode([String: Double].self, from: data) {
            atDict = old
        }
        atDict[key] = Date().timeIntervalSince1970
        if let data = try? JSONEncoder().encode(atDict) {
            defaults.set(data, forKey: AISettingsKeys.cachedModelsAtByBase)
        }
    }

    /// 合并：收藏（按收藏顺序）→ 内置预设（原顺序）→ 拉取到的其余模型（字母序）。
    static func options(presets: [AIModelPreset], fetched: [String]) -> [AIModelOption] {
        let favs = favorites()
        let fetchedSet = Set(fetched)
        var seen = Set<String>()
        var result: [AIModelOption] = []
        func append(_ name: String) {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, !seen.contains(n) else { return }
            seen.insert(n)
            result.append(AIModelOption(
                name: n,
                priceLabel: AIService.preset(forModel: n)?.priceLabel,
                isFavorite: favs.contains(n),
                isFetched: fetchedSet.contains(n)
            ))
        }
        for name in favs { append(name) }
        for preset in presets { append(preset.name) }
        for name in fetched.sorted() { append(name) }
        return result
    }
}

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
    // S14-S16：视觉模型槽（空=用主模型）与单次/每日/整本书预算（0=不限）
    var visionModel: String = ""
    var perRequestBudgetCredits: Int = 0
    var dailyBudgetCredits: Int = 0
    var bookBudgetCredits: Int = 0
    // 阶段3：当前线路（多接口地址按优先级，熔断自动切备用）
    var endpointId: String = ""
    var endpointName: String = ""

    static func load() -> AIConfig {
        let defaults = UserDefaults.standard
        // 多线路：优先第一条健康且有密钥的线路；主线路熔断时自动用备用，
        // 熔断恢复后下一次 load 自动切回主线路。旧单地址/单密钥在此迁移。
        let endpoints = AIEndpointStore.loadEndpoints()
        // S14 手动切换：指定线路健康且有密钥时优先用它，熔断时仍自动切备用
        let preferredId = defaults.string(forKey: AISettingsKeys.preferredEndpointId) ?? ""
        let preferred = endpoints.first(where: {
            $0.id == preferredId && AIService.isEndpointHealthy(id: $0.id) &&
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
        let active = preferred ?? endpoints.first(where: {
            AIService.isEndpointHealthy(id: $0.id) &&
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) ?? endpoints.first(where: {
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) ?? endpoints.first
        let baseURL = active?.baseURL ?? AIService.defaultBaseURL
        var model = (defaults.string(forKey: AISettingsKeys.modelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty { model = "gemini-3.5-flash" }
        let lightModel = (defaults.string(forKey: AISettingsKeys.lightModelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = active.map { AIEndpointStore.key(for: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lightAPIKey = (KeychainHelper.read(for: AISettingsKeys.lightAPIKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let streaming = defaults.object(forKey: AISettingsKeys.streaming) as? Bool ?? true
        let autoRouting = defaults.object(forKey: AISettingsKeys.autoRouting) as? Bool ?? true
        let monthlyBudget = defaults.integer(forKey: AISettingsKeys.monthlyBudgetCredits)
        let visionModel = (defaults.string(forKey: AISettingsKeys.visionModelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AIConfig(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            lightModel: lightModel,
            lightAPIKey: lightAPIKey,
            streaming: streaming,
            autoRouting: autoRouting,
            monthlyBudgetCredits: monthlyBudget,
            visionModel: visionModel,
            perRequestBudgetCredits: defaults.integer(forKey: AISettingsKeys.perRequestBudgetCredits),
            dailyBudgetCredits: defaults.integer(forKey: AISettingsKeys.dailyBudgetCredits),
            bookBudgetCredits: defaults.integer(forKey: AISettingsKeys.bookBudgetCredits),
            endpointId: active?.id ?? "",
            endpointName: active?.name ?? ""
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
    /// 供应商是否返回了缓存用量字段（false 时界面显示无法确认，不伪造节省）
    var cachedKnown: Bool = false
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
    case budgetBlocked(reason: String)
    case visionUnsupported(model: String)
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
        case .budgetBlocked(let reason):
            return "预算拦截：\(reason)。可在设置里调整预算上限。"
        case .visionUnsupported(let model):
            return "模型 \(model) 不能看图，已拦下图片任务。请在设置里把视觉模型或主模型换成支持看图的模型。"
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
        config.timeoutIntervalForRequest = 240
        config.timeoutIntervalForResource = 600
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
        AIModelPreset(name: "gpt-6.3-astra", inputPrice: 8.00, outputPrice: 40.00, note: "参考价 2026-12-19"),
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
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: true) }
            return String(trimmed.prefix(50))
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let urlError as URLError {
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: false) }
            throw AIError.network(networkMessage(for: urlError))
        } catch {
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: false) }
            throw error
        }
    }

    /// 拉取账号可用模型：GET {base}/models（OpenAI 兼容格式 data[].id）。
    /// 成功写入本地缓存；失败抛中文错误，调用方用缓存/内置预设兜底。
    static func fetchModels(config: AIConfig) async throws -> [String] {
        var base = AIEndpointStore.normalizedBase(config.baseURL)
        // 地址只填到域名时与 endpointURL 一致补 /v1
        if let comps = URLComponents(string: base), comps.path.isEmpty || comps.path == "/" {
            base += "/v1"
        }
        guard AIEndpointStore.isValidBaseURL(base), let url = URL(string: base + "/models") else {
            throw AIError.invalidBaseURL
        }
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.notConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        do {
            let (data, response) = try await session.data(for: request)
            try validateHTTP(response: response, data: data)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["data"] as? [[String: Any]] else {
                throw AIError.emptyResponse
            }
            var seen = Set<String>()
            var models: [String] = []
            for item in items {
                guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty, !seen.contains(id) else { continue }
                seen.insert(id)
                models.append(id)
            }
            guard !models.isEmpty else { throw AIError.emptyResponse }
            AIModelCatalog.saveCachedModels(models, forBase: base)
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: true) }
            return models
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let urlError as URLError {
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: false) }
            throw AIError.network(networkMessage(for: urlError))
        } catch {
            if !config.endpointId.isEmpty { recordEndpointOutcome(id: config.endpointId, success: false) }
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
        if messages.contains(where: { $0.imageData != nil }) {
            // S14：带图任务走视觉模型槽（设了才用），纯文本模型不接图片
            let vision = config.visionModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !vision.isEmpty && AIModelCapability.canReceiveImage(model: vision) {
                var c = config
                c.model = vision
                return c
            }
            return config
        }
        guard config.autoRouting, !forceStrong else { return config }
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

    /// 价格表查询（主+轻量预设）；表外模型返回 nil，界面不瞎标价。
    static func preset(forModel model: String) -> AIModelPreset? {
        (mainModelPresets + lightModelPresets).first(where: { $0.name == model })
    }

    /// 按价格表估算一次调用花费（积分）。缓存命中输入按一折估算；
    /// 价格表外的模型返回 nil（不瞎估）。
    static func estimatedCostCredits(model: String, usage: AIUsageInfo) -> Int? {
        guard let preset = preset(forModel: model) else {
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

    /// S16 单次费用预估：输入按字符粗估 token（图片按 1200 token/张），
    /// 输出按 maxTokens 上限。价格表外模型返回 nil（不瞎估，预算闸只看已花）。
    static func estimatedRequestCredits(model: String, messages: [AIChatMessage], maxTokens: Int) -> Int? {
        var prompt = 0
        for message in messages {
            prompt += max(1, message.text.count * 2 / 3)
            if message.imageData != nil { prompt += 1200 }
        }
        let usage = AIUsageInfo(promptTokens: prompt, completionTokens: maxTokens, estimated: true)
        return estimatedCostCredits(model: model, usage: usage)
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

    // 熔断（阶段3 按线路）：每条线路连续最终失败 3 次后暂停 60 秒，
    // 防连环重试烧额度；主线路熔断自动切备用，恢复后切回。
    private static var endpointFailures: [String: Int] = [:]
    private static var endpointOpenUntil: [String: Date] = [:]
    private static let circuitLock = NSLock()

    static func isEndpointHealthy(id: String) -> Bool {
        circuitLock.lock()
        defer { circuitLock.unlock() }
        if let until = endpointOpenUntil[id], Date() < until { return false }
        return true
    }

    static func endpointStatusText(id: String) -> String {
        circuitLock.lock()
        defer { circuitLock.unlock() }
        if let until = endpointOpenUntil[id], Date() < until {
            let secs = max(1, Int(until.timeIntervalSinceNow.rounded()))
            return "熔断中，约 \(secs) 秒后恢复"
        }
        let failures = endpointFailures[id] ?? 0
        return failures > 0 ? "连续失败 \(failures) 次" : "正常"
    }

    /// 界面明示当前线路：第一条健康且有密钥的线路；全熔断时明说。
    static func currentRouteLabel() -> String {
        let endpoints = AIEndpointStore.loadEndpoints()
        let preferredId = UserDefaults.standard.string(forKey: AISettingsKeys.preferredEndpointId) ?? ""
        if let preferred = endpoints.first(where: {
            $0.id == preferredId && isEndpointHealthy(id: $0.id) &&
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return "当前线路：\(preferred.displayLabel)（手动指定）"
        }
        if let active = endpoints.first(where: {
            isEndpointHealthy(id: $0.id) &&
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let isPrimary = endpoints.first?.id == active.id
            return "当前线路：\(active.displayLabel)\(isPrimary ? "" : "（备用）")"
        }
        if endpoints.contains(where: {
            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return "当前线路：全部线路熔断中，稍后自动恢复"
        }
        return "当前线路：还没填密钥"
    }

    static func recordEndpointOutcome(id: String, success: Bool) {
        guard !id.isEmpty else { return }
        circuitLock.lock()
        defer { circuitLock.unlock() }
        if success {
            endpointFailures[id] = 0
            endpointOpenUntil[id] = nil
            UserDefaults.standard.set(id, forKey: AISettingsKeys.lastUsedEndpointId)
        } else {
            let failures = (endpointFailures[id] ?? 0) + 1
            if failures >= 3 {
                endpointOpenUntil[id] = Date().addingTimeInterval(60)
                endpointFailures[id] = 0
            } else {
                endpointFailures[id] = failures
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
        allowModelFallback: Bool = true,
        bypassCircuit: Bool = false
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let dbBox = AISendableBox(database)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let database = dbBox.value
                var slotHeld = false
                var inFlightKey: String?
                var attemptedEndpointIds: [String] = []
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
                            errorMessage: nil,
                            contextId: contextId,
                            costState: "缓存命中",
                            endpointName: config.endpointName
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

                    // ③ 熔断检查（按线路）：候选线路全熔断才停；
                    // 配置与地址列表对不上时只用配置本身一条（不擅自切线路）
                    let allEndpoints = AIEndpointStore.loadEndpoints()
                    let configMatchesList = allEndpoints.contains(where: { $0.id == config.endpointId })
                        || allEndpoints.contains(where: {
                            AIEndpointStore.normalizedBase($0.baseURL) == AIEndpointStore.normalizedBase(config.baseURL)
                        })
                    let candidateEndpoints: [AIEndpoint] = configMatchesList
                        ? allEndpoints.filter {
                            (bypassCircuit || isEndpointHealthy(id: $0.id)) &&
                            !AIEndpointStore.key(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          }
                        : []
                    if configMatchesList && candidateEndpoints.isEmpty {
                        throw AIError.circuitOpen
                    }
                    if !bypassCircuit && !configMatchesList && !config.endpointId.isEmpty
                        && !isEndpointHealthy(id: config.endpointId) {
                        throw AIError.circuitOpen
                    }

                    // S14 视觉守卫：已知纯文本模型不收到图片任务
                    if messages.contains(where: { $0.imageData != nil })
                        && !AIModelCapability.canReceiveImage(model: routed.model) {
                        throw AIError.visionUnsupported(model: routed.model)
                    }

                    // ④ S16 四级预算闸：单次预估/每日/每月/整本书（contextId 分组）
                    let policy = AIBudgetPolicy(
                        perRequestCredits: config.perRequestBudgetCredits,
                        dailyCredits: config.dailyBudgetCredits,
                        monthlyCredits: config.monthlyBudgetCredits,
                        bookCredits: config.bookBudgetCredits
                    )
                    if policy.perRequestCredits > 0 || policy.dailyCredits > 0
                        || policy.monthlyCredits > 0 || policy.bookCredits > 0 {
                        let estimate = AIService.estimatedRequestCredits(
                            model: routed.model, messages: messages, maxTokens: maxTokens)
                        let bookSpent = contextId.isEmpty ? -1 : database.aiCostForContext(contextId)
                        let decision = AIBudgetPolicy.decide(
                            policy: policy,
                            estimatedCredits: estimate,
                            spentToday: database.aiCostTodayCredits(),
                            spentThisMonth: database.aiCostThisMonthCredits(),
                            spentThisBook: bookSpent
                        )
                        if case .block(let reason) = decision {
                            throw AIError.budgetBlocked(reason: reason)
                        }
                    }

                    // ⑤ 限并发
                    let exempt = purpose == "voice_tutor"
                    try await acquireSlot(exempt: exempt)
                    slotHeld = !exempt

                    // ③ 重试退避 + 失败降级换模型 + 线路切换
                    // （已出字不重试，防重复计费/重复内容；原有顺序不变，
                    //  当前线路试完再按优先级试备用线路，密钥用备用线路自己的）
                    let fallback = routed.model != config.model ? config : lightConfig(from: config)
                    var attempts: [(cfg: AIConfig, delay: Double, endpointId: String)] = []
                    if candidateEndpoints.isEmpty {
                        attempts = [(routed, 0, config.endpointId), (routed, 0.8, config.endpointId)]
                        if allowModelFallback && fallback.model != routed.model {
                            attempts.append((fallback, 2.0, config.endpointId))
                        }
                    } else {
                        for (endpointIndex, endpoint) in candidateEndpoints.enumerated() {
                            let isCurrent = endpoint.id == config.endpointId
                                || AIEndpointStore.normalizedBase(endpoint.baseURL)
                                    == AIEndpointStore.normalizedBase(config.baseURL)
                            func onEndpoint(_ base: AIConfig) -> AIConfig {
                                if isCurrent && endpointIndex == 0 { return base }
                                var c = base
                                c.baseURL = endpoint.baseURL
                                c.apiKey = AIEndpointStore.key(for: endpoint)
                                c.endpointId = endpoint.id
                                c.endpointName = endpoint.name
                                return c
                            }
                            if endpointIndex == 0 {
                                attempts.append((onEndpoint(routed), 0, endpoint.id))
                                attempts.append((onEndpoint(routed), 0.8, endpoint.id))
                            } else {
                                attempts.append((onEndpoint(routed), 2.0, endpoint.id))
                            }
                            if allowModelFallback && fallback.model != routed.model {
                                attempts.append((onEndpoint(fallback), 2.0, endpoint.id))
                            }
                        }
                    }

                    var fullText = ""
                    var usage: AIUsageInfo?
                    var usedModel = routed.model
                    var usedEndpointId = ""
                    var lastError: Error?

                    for (index, attempt) in attempts.enumerated() {
                        if attempt.delay > 0 {
                            try await Task.sleep(nanoseconds: UInt64(attempt.delay * 1_000_000_000))
                        }
                        var yieldedAny = false
                        if !attempt.endpointId.isEmpty && !attemptedEndpointIds.contains(attempt.endpointId) {
                            attemptedEndpointIds.append(attempt.endpointId)
                        }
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
                            usedEndpointId = attempt.endpointId
                            lastError = nil
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch let urlError as URLError where urlError.code == .cancelled {
                            throw CancellationError()
                        } catch {
                            lastError = error
                            let isLast = index == attempts.count - 1
                            // 下一试是备用线路时，密钥无效/地址不对这类
                            // 本线路专属错误也切线路试（不只重试类错误）
                            let laterHasOtherEndpoint = !isLast
                                && attempts[(index + 1)...].contains(where: { $0.endpointId != attempt.endpointId })
                            if yieldedAny || isLast || (!isRetryable(error) && !laterHasOtherEndpoint) {
                                throw error
                            }
                            // 否则退避后重试/降级/切备用线路
                        }
                    }
                    if let lastError { throw lastError }
                    if fullText.isEmpty { throw AIError.emptyResponse }

                    // 线路健康记账：成功的线路清零，前面失败的线路各记一次
                    for endpointId in attemptedEndpointIds where endpointId != usedEndpointId {
                        recordEndpointOutcome(id: endpointId, success: false)
                    }
                    recordEndpointOutcome(id: usedEndpointId, success: true)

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
                        errorMessage: nil,
                        contextId: contextId,
                        costState: finalUsage.estimated ? "估算" : "已确认",
                        endpointName: config.endpointName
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
                    // 预算/熔断/未配置不计入线路熔断失败数；
                    // 其余失败给试过的每条线路各记一次（连续 3 次熔断切备用）
                    var countsTowardCircuit = !bypassCircuit
                    if let aiError = finalError as? AIError {
                        switch aiError {
                        case .budgetExceeded, .budgetBlocked, .visionUnsupported, .circuitOpen, .notConfigured, .invalidBaseURL:
                            countsTowardCircuit = false
                        default:
                            break
                        }
                    }
                    if countsTowardCircuit {
                        if attemptedEndpointIds.isEmpty {
                            recordEndpointOutcome(id: config.endpointId, success: false)
                        } else {
                            for endpointId in attemptedEndpointIds {
                                recordEndpointOutcome(id: endpointId, success: false)
                            }
                        }
                    }
                    let errorMessage = chineseErrorMessage(finalError)
                    database.aiLogUsage(
                        model: config.model,
                        purpose: purpose,
                        success: false,
                        cacheHit: false,
                        usage: nil,
                        errorMessage: errorMessage,
                        contextId: contextId,
                        costState: countsTowardCircuit ? "待核实" : "未收费",
                        endpointName: config.endpointName
                    )
                    // S00：AI 请求最终失败进诊断日志（断网/熔断/预算等），强退后仍可查
                    DiagnosticLog.record(database: database,
                                         taskId: DiagnosticLog.newTaskId(kind: "ai"),
                                         stage: "AI请求失败（\(purpose)）",
                                         model: config.model, error: finalError)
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
        var cached = intValue(dict["cached_tokens"])
        if cached == nil, let details = dict["prompt_tokens_details"] as? [String: Any] {
            cached = intValue(details["cached_tokens"])
        }
        // S16：字段缺失=无法确认（cachedKnown=false），不伪造节省金额
        return AIUsageInfo(promptTokens: prompt, completionTokens: completion, estimated: false,
                           cachedTokens: cached ?? 0, cachedKnown: cached != nil)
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
        errorMessage: String?,
        contextId: String = "",
        costState: String = "",
        endpointName: String = ""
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
            cachedTokens: usage?.cachedTokens ?? 0,
            contextId: contextId,
            costState: costState,
            endpointName: endpointName,
            cachedKnown: usage?.cachedKnown ?? false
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

    /// S16 按任意起始时间/上下文分组汇总估算花费（价格表换算，表外模型不计）。
    private func aiCostCredits(since: Date?, contextId: String?) -> Int {
        guard let dbWriter = dbWriter else { return 0 }
        var sql = "SELECT modelName, COALESCE(SUM(promptTokens),0) AS prompt, COALESCE(SUM(completionTokens),0) AS completion, COALESCE(SUM(cachedTokens),0) AS cached FROM \(AIUsageLog.databaseTableName) WHERE cacheHit = 0"
        var args: [DatabaseValueConvertible] = []
        if let since { sql += " AND usedAt >= ?"; args.append(since) }
        if let contextId { sql += " AND contextId = ?"; args.append(contextId) }
        sql += " GROUP BY modelName"
        let rows: [Row] = (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }) ?? []
        var cost = 0
        for row in rows {
            let model: String = row["modelName"] ?? ""
            let usage = AIUsageInfo(
                promptTokens: Int(row["prompt"] as? Int64 ?? 0),
                completionTokens: Int(row["completion"] as? Int64 ?? 0),
                estimated: true,
                cachedTokens: Int(row["cached"] as? Int64 ?? 0))
            cost += AIService.estimatedCostCredits(model: model, usage: usage) ?? 0
        }
        return cost
    }

    func aiCostTodayCredits() -> Int {
        aiCostCredits(since: Calendar.current.startOfDay(for: Date()), contextId: nil)
    }

    /// 整本书累计（同一 contextId 的全部收费请求）
    func aiCostForContext(_ contextId: String) -> Int {
        aiCostCredits(since: nil, contextId: contextId)
    }

    /// S16 费用账本明细：最近 N 条（模型/用途/时间/输入输出/状态在界面展示）
    func aiLedgerLogs(limit: Int = 100) -> [AIUsageLog] {
        guard let dbWriter = dbWriter else { return [] }
        return (try? dbWriter.read { db in
            try AIUsageLog.order(Column("usedAt").desc).limit(limit).fetchAll(db)
        }) ?? []
    }
}