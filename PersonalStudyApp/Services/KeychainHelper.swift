import Foundation
import Security

enum KeychainHelper {
    private static let service = "com.qixi.personalstudyapp"

    static func save(_ value: String, for key: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let existsStatus = SecItemCopyMatching(baseQuery as CFDictionary, nil)
        if existsStatus == errSecSuccess {
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            return updateStatus == errSecSuccess
        } else {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return addStatus == errSecSuccess
        }
    }

    static func read(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func delete(for key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum AISettingsKeys {
    // 主模型槽位（看图讲解）；沿用旧键名，覆盖安装不丢已填配置
    static let apiKey = "ai_api_key"
    static let baseURL = "ai_base_url"
    static let modelName = "ai_model_name"
    // 轻量模型槽位（打标签），与主模型共用接口地址
    static let lightAPIKey = "ai_light_api_key"
    static let lightModelName = "ai_light_model_name"
    static let streaming = "ai_streaming_enabled"
    // 语音讲题：快速模型与朗读语速
    static let voiceModelName = "ai_voice_model_name"
    static let voiceRate = "ai_voice_rate"
    // 语音讲题声音：所选系统声音 identifier（空=自动选最好的高级中文声）与音调
    static let voiceIdentifier = "ai_voice_identifier"
    static let voicePitch = "ai_voice_pitch"
    // 语音讲题声音预设 id（青年女声/温柔女声等十款，空=未选预设）
    static let voicePresetId = "ai_voice_preset_id"
    // Kokoro 真人语音包：所选音色 sid（-1=用系统声音）、下载源、自填地址
    static let kokoroVoiceSid = "ai_kokoro_voice_sid"
    static let kokoroDownloadSource = "ai_kokoro_download_source"
    static let kokoroCustomBaseURL = "ai_kokoro_custom_base_url"
    // API 层改进：自动模型路由开关、月预算（积分，0=不限）
    static let autoRouting = "ai_auto_routing_enabled"
    static let monthlyBudgetCredits = "ai_monthly_budget_credits"
    // 阶段3·多接口与模型目录：地址列表/收藏/拉取缓存/当前线路（密钥仍只存钥匙串）
    static let endpoints = "ai_endpoints_v1"
    static let favoriteModels = "ai_favorite_models_v1"
    static let cachedModelsByBase = "ai_cached_models_by_base_v1"
    static let cachedModelsAtByBase = "ai_cached_models_at_by_base_v1"
    static let lastUsedEndpointId = "ai_last_used_endpoint_id"
    // S14-S16：视觉模型槽/手动指定线路/四级预算/余额记录
    static let visionModelName = "ai_vision_model_name"
    static let preferredEndpointId = "ai_preferred_endpoint_id"
    static let perRequestBudgetCredits = "ai_per_request_budget_credits"
    static let dailyBudgetCredits = "ai_daily_budget_credits"
    static let bookBudgetCredits = "ai_book_budget_credits"
    static let balanceRecordCredits = "ai_balance_record_credits"
    static let balanceRecordAt = "ai_balance_record_at"
}
