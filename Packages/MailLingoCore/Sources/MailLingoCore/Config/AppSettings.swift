import Foundation

public enum AppGroupConfig {
    /// Reads `MLAppGroupID` injected at build time from `Config/Base.xcconfig` (or local `Config/Local.xcconfig`),
    /// keeping `MailLingo` and `MailLingoExtension` aligned with their entitlements.
    /// Falls back to `"group.com.yourname.maillingo"` during headless `swift test` runs.
    public static let appGroupID: String = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "MLAppGroupID") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("$(") {
                return trimmed
            }
        }
        return "group.com.yourname.maillingo"
    }()
}

public enum TranslationTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic = "automatic"
    case manual = "manual"
    case disabled = "disabled"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic:
            return "自动翻译（打开外语邮件自动原位翻译）"
        case .manual:
            return "手动翻译（邮件顶部显示「翻译此邮件」按钮）"
        case .disabled:
            return "完全关闭（暂停检测与横幅）"
        }
    }
}

public enum DisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case replaceWithToggle = "replace_with_toggle"
    case bilingualParagraph = "bilingual_paragraph"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .replaceWithToggle:
            return "原位替换（顶部可一键切换原文）"
        case .bilingualParagraph:
            return "段落双语对照（顶部可切纯原文）"
        }
    }
}

public struct LanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let name: String

    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }

    public static let commonTargets: [LanguageOption] = [
        LanguageOption(code: "zh-Hans", name: "简体中文"),
        LanguageOption(code: "zh-Hant", name: "繁體中文"),
        LanguageOption(code: "en", name: "English"),
        LanguageOption(code: "ja", name: "日本語"),
        LanguageOption(code: "ko", name: "한국어"),
        LanguageOption(code: "fr", name: "Français"),
        LanguageOption(code: "de", name: "Deutsch"),
        LanguageOption(code: "es", name: "Español")
    ]

    public static func displayName(for code: String) -> String {
        commonTargets.first(where: { $0.code.lowercased() == code.lowercased() })?.name ?? code
    }
}

public struct ProviderPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let defaultModel: String

    public static let presets: [ProviderPreset] = [
        ProviderPreset(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4.1-mini"),
        ProviderPreset(id: "gemini", name: "Google Gemini (OpenAI 兼容)", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", defaultModel: "gemini-2.5-flash"),
        ProviderPreset(id: "deepseek", name: "DeepSeek", baseURL: "https://api.deepseek.com", defaultModel: "deepseek-flash"),
        ProviderPreset(id: "qwen-cn", name: "通义千问 (DashScope 中国大陆)", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus"),
        ProviderPreset(id: "qwen-intl", name: "通义千问 (DashScope 国际/新加坡)", baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus"),
        ProviderPreset(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", defaultModel: "openai/gpt-4.1-mini"),
        ProviderPreset(id: "ollama", name: "Ollama (本地)", baseURL: "http://127.0.0.1:11434/v1", defaultModel: "qwen3:8b")
    ]
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public var triggerMode: TranslationTriggerMode
    public var isEnabled: Bool {
        get { triggerMode != .disabled }
        set { triggerMode = newValue ? .automatic : .disabled }
    }
    public var targetLanguage: String
    public var ignoredLanguages: [String]
    public var displayMode: DisplayMode
    public var baseURL: String
    /// TODO (发布版安全升级):
    /// 为避免免费个人 Apple ID 本地调试时触发 Shared Keychain 签名报错，
    /// 当前将 API Key 存于 App Group UserDefaults。
    /// 上线前请迁移至 Keychain (kSecAttrAccessGroup = "$(AppIdentifierPrefix)com.yourname.maillingo")。
    public var apiKey: String
    public var model: String
    public var customPrompt: String
    public var timeoutSeconds: Double
    public var maxCacheBytes: Int

    private enum CodingKeys: String, CodingKey {
        case triggerMode
        case isEnabled
        case targetLanguage
        case ignoredLanguages
        case displayMode
        case baseURL
        case apiKey
        case model
        case customPrompt
        case timeoutSeconds
        case maxCacheBytes
    }

    public init(
        isEnabled: Bool = true,
        triggerMode: TranslationTriggerMode? = nil,
        targetLanguage: String = "zh-Hans",
        ignoredLanguages: [String] = ["zh-Hans", "zh-Hant"],
        displayMode: DisplayMode = .replaceWithToggle,
        baseURL: String = "https://api.openai.com/v1",
        apiKey: String = "",
        model: String = "gpt-4o-mini",
        customPrompt: String = "",
        timeoutSeconds: Double = 15.0,
        maxCacheBytes: Int = 50 * 1024 * 1024
    ) {
        self.triggerMode = triggerMode ?? (isEnabled ? .automatic : .disabled)
        self.targetLanguage = targetLanguage
        self.ignoredLanguages = ignoredLanguages
        self.displayMode = displayMode
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.customPrompt = customPrompt
        self.timeoutSeconds = timeoutSeconds
        self.maxCacheBytes = maxCacheBytes
    }

    public init(from decoder: Decoder) throws {
        let defaults = TranslationSettings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let mode = try container.decodeIfPresent(TranslationTriggerMode.self, forKey: .triggerMode) {
            self.triggerMode = mode
        } else if let legacyEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) {
            self.triggerMode = legacyEnabled ? .automatic : .disabled
        } else {
            self.triggerMode = defaults.triggerMode
        }
        self.targetLanguage = try container.decodeIfPresent(String.self, forKey: .targetLanguage) ?? defaults.targetLanguage
        self.ignoredLanguages = try container.decodeIfPresent([String].self, forKey: .ignoredLanguages) ?? defaults.ignoredLanguages
        self.displayMode = try container.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? defaults.displayMode
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        self.apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? defaults.apiKey
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        self.customPrompt = try container.decodeIfPresent(String.self, forKey: .customPrompt) ?? defaults.customPrompt
        self.timeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? defaults.timeoutSeconds
        self.maxCacheBytes = try container.decodeIfPresent(Int.self, forKey: .maxCacheBytes) ?? defaults.maxCacheBytes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(triggerMode, forKey: .triggerMode)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(targetLanguage, forKey: .targetLanguage)
        try container.encode(ignoredLanguages, forKey: .ignoredLanguages)
        try container.encode(displayMode, forKey: .displayMode)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(apiKey, forKey: .apiKey)
        try container.encode(model, forKey: .model)
        try container.encode(customPrompt, forKey: .customPrompt)
        try container.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try container.encode(maxCacheBytes, forKey: .maxCacheBytes)
    }

    public var resolvedChatCompletionsURL: URL? {
        Self.normalizeChatCompletionsURL(baseURL)
    }

    /// 兼容用户输入的 Base URL：自动处理末尾 `/`、是否已含 `/v1` 或 `/chat/completions`
    public static func normalizeChatCompletionsURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.lowercased().hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }

        if let url = URL(string: trimmed) {
            let host = url.host?.lowercased()
            let path = url.path.lowercased()
            if host == "api.deepseek.com" && (path.isEmpty || path == "/") {
                return URL(string: trimmed + "/chat/completions")
            }
            if !path.isEmpty && (path.hasSuffix("/v1") || path.contains("/openai") || path.hasSuffix("/compatible-mode/v1")) {
                return URL(string: trimmed + "/chat/completions")
            }
        }

        // 若未包含版本号路径，默认补全 /v1/chat/completions
        return URL(string: trimmed + "/v1/chat/completions")
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore()

    private let defaults: UserDefaults
    private let storageKey = "maillingo.translation.settings.v1"

    public init(suiteName: String = AppGroupConfig.appGroupID) {
        self.defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    public init(userDefaults: UserDefaults) {
        self.defaults = userDefaults
    }

    public func load() -> TranslationSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(TranslationSettings.self, from: data) else {
            return TranslationSettings()
        }
        return decoded
    }

    public func save(_ settings: TranslationSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
