import Foundation

// MARK: - 阶段4：可选第三方服务预留（默认关、默认离线）
// 本版只预留协议层：配置保存、地址校验、测连接、失败回退说明。
// 不实际依赖任何第三方：云 TTS 未启用时用 Kokoro 真人包/系统声音，
// 向量检索未启用时用端侧语义（NaturalLanguage + FTS5），行为与以前完全一致。
// 不填、不开，不影响任何功能。密钥只存钥匙串，不进备份、不进日志。

enum OptionalServiceKind: String, CaseIterable, Codable {
    case cloudTTS = "cloudTTS"
    case cloudVector = "cloudVector"

    var title: String {
        switch self {
        case .cloudTTS: return "云端语音合成（云 TTS）"
        case .cloudVector: return "云端向量检索"
        }
    }

    var onDeviceFallbackText: String {
        switch self {
        case .cloudTTS: return "端侧声音（Kokoro 真人包 / 系统声音）"
        case .cloudVector: return "端侧语义检索（本机模型 + 关键词）"
        }
    }

    var dataSentText: String {
        switch self {
        case .cloudTTS: return "要朗读的讲解文字"
        case .cloudVector: return "要检索的文字片段"
        }
    }

    var defaultsKey: String { "optional.thirdparty.\(rawValue).v1" }
    var keychainKey: String { "optional_thirdparty_\(rawValue)_key" }
}

struct OptionalServiceConfig: Codable, Equatable {
    var enabled: Bool = false
    var baseURL: String = ""
    var modelName: String = ""   // TTS 填音色/模型名，向量填嵌入模型名，可空

    var trimmedBaseURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum OptionalThirdParty {
    static func load(_ kind: OptionalServiceKind) -> OptionalServiceConfig {
        guard let data = UserDefaults.standard.data(forKey: kind.defaultsKey),
              let config = try? JSONDecoder().decode(OptionalServiceConfig.self, from: data) else {
            return OptionalServiceConfig()
        }
        return config
    }

    static func save(_ config: OptionalServiceConfig, kind: OptionalServiceKind) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: kind.defaultsKey)
        }
    }

    static func apiKey(_ kind: OptionalServiceKind) -> String {
        KeychainHelper.read(for: kind.keychainKey) ?? ""
    }

    @discardableResult
    static func saveAPIKey(_ key: String, kind: OptionalServiceKind) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainHelper.delete(for: kind.keychainKey)
            return true
        }
        return KeychainHelper.save(trimmed, for: kind.keychainKey)
    }

    /// 配置校验：返回 nil 表示可用；否则返回中文原因。https 强制（本机地址除外）。
    static func validationError(_ config: OptionalServiceConfig) -> String? {
        let raw = config.trimmedBaseURL
        if raw.isEmpty { return "还没填服务地址" }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else {
            return "地址格式不对，应形如 https://example.com/v1"
        }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        if scheme != "https" && !isLocal {
            return "地址必须是 https 开头（保护密钥和数据），本机地址除外"
        }
        if scheme != "https" && scheme != "http" {
            return "地址必须是 https 开头"
        }
        return nil
    }

    /// 当前实际走哪条路，明说不含糊。本版预留层不真正调用第三方，
    /// 即使填了并打开，实际仍走端侧，界面如实标注，避免误以为已生效。
    static func statusText(_ kind: OptionalServiceKind) -> String {
        let config = load(kind)
        if !config.enabled {
            return "未启用，正在用\(kind.onDeviceFallbackText)，全程离线。"
        }
        if let error = validationError(config) {
            return "已打开但配置不可用（\(error)），已回退\(kind.onDeviceFallbackText)。"
        }
        return "配置已保存并通过校验。本版为预留接口，实际仍用\(kind.onDeviceFallbackText)；正式启用云端会在后续版本单独说明费用与隐私后再打开。"
    }

    /// 测连接：对配置地址发一个轻量 GET。任何 HTTP 响应都说明地址可达；
    /// 401/403 说明地址通但密钥可能不对。失败返回中文原因，不抛英文错误。
    static func testConnection(_ kind: OptionalServiceKind) async -> String {
        let config = load(kind)
        if let error = validationError(config) {
            return "测不了：\(error)。当前回退\(kind.onDeviceFallbackText)。"
        }
        guard let url = URL(string: config.trimmedBaseURL) else {
            return "测不了：地址格式不对。当前回退\(kind.onDeviceFallbackText)。"
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let key = apiKey(kind)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return "地址有响应但不是标准 HTTP 回复，建议核对地址。当前回退\(kind.onDeviceFallbackText)。"
            }
            switch http.statusCode {
            case 200...299:
                return "连接成功（HTTP \(http.statusCode)），地址可达。"
            case 401, 403:
                return "地址可达，但密钥被拒（HTTP \(http.statusCode)），请核对密钥。当前回退\(kind.onDeviceFallbackText)。"
            case 404, 405:
                return "地址可达（HTTP \(http.statusCode)），该路径不支持直接访问属常见情况，正式启用时按服务商文档填完整路径。"
            default:
                return "地址可达但返回 HTTP \(http.statusCode)，请核对地址与服务状态。当前回退\(kind.onDeviceFallbackText)。"
            }
        } catch {
            return "连接失败：\(chineseErrorMessage(error))。当前回退\(kind.onDeviceFallbackText)，不影响使用。"
        }
    }
}

// MARK: - 预留协议（后续正式启用时实现，调用方只认协议、失败必须回退端侧并明说）

protocol OptionalTTSProviding {
    /// 合成一段语音；失败抛错，调用方回退 Kokoro/系统声音并中文提示。
    func synthesize(text: String) async throws -> Data
}

protocol OptionalVectorProviding {
    /// 把文字转向量；失败抛错，调用方回退端侧语义检索并中文提示。
    func embed(texts: [String]) async throws -> [[Float]]
}
