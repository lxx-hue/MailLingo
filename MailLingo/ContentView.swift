import MailLingoCore
import SwiftUI

struct ContentView: View {
    @State private var settings: TranslationSettings = SettingsStore.shared.load()
    @State private var newIgnoredLanguage: String = ""
    @State private var cacheStats: CacheStats = TranslationCache.shared.stats()

    @State private var isTestingConnection: Bool = false
    @State private var connectionResult: ConnectionTestResult?

    private let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("基础设置", systemImage: "slider.horizontal.3")
                }

            apiTab
                .tabItem {
                    Label("模型 API", systemImage: "cpu")
                }

            cacheAndGuideTab
                .tabItem {
                    Label("缓存与状态", systemImage: "externaldrive")
                }
        }
        .padding(16)
        .frame(width: 560, height: 530)
        .onChange(of: settings) { updated in
            SettingsStore.shared.save(updated)
        }
        .onAppear {
            cacheStats = TranslationCache.shared.stats()
        }
    }

    // MARK: - Tab 1: 基础设置

    private var generalTab: some View {
        Form {
            Section("翻译模式") {
                Picker("翻译触发方式", selection: $settings.triggerMode) {
                    ForEach(TranslationTriggerMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Picker("目标语言", selection: $settings.targetLanguage) {
                    ForEach(LanguageOption.commonTargets) { lang in
                        Text("\(lang.name) (\(lang.code))").tag(lang.code)
                    }
                }

                Picker("显示模式", selection: $settings.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("忽略语言列表（命中时不消耗 Token）") {
                if settings.ignoredLanguages.isEmpty {
                    Text("暂无忽略语言")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(settings.ignoredLanguages, id: \.self) { code in
                                HStack(spacing: 4) {
                                    Text("\(LanguageOption.displayName(for: code)) (\(code))")
                                        .font(.caption)
                                    Button {
                                        settings.ignoredLanguages.removeAll { $0 == code }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }

                HStack {
                    TextField("输入语言代码（如 en, ja, zh-Hant）", text: $newIgnoredLanguage)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        let code = LanguageDetector.normalizeLanguageCode(newIgnoredLanguage)
                        guard !code.isEmpty, !settings.ignoredLanguages.contains(code) else { return }
                        settings.ignoredLanguages.append(code)
                        newIgnoredLanguage = ""
                    }
                    .disabled(newIgnoredLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: 大模型 API 配置

    private var apiTab: some View {
        Form {
            Section("服务商预设") {
                Menu("快速填入常见兼容接口...") {
                    ForEach(ProviderPreset.presets) { preset in
                        Button(preset.name) {
                            settings.baseURL = preset.baseURL
                            settings.model = preset.defaultModel
                        }
                    }
                }
            }

            Section("OpenAI 兼容接口") {
                TextField("Base URL", text: $settings.baseURL, prompt: Text("https://api.openai.com/v1"))
                    .textFieldStyle(.roundedBorder)

                if let resolved = settings.resolvedChatCompletionsURL {
                    Text("实际请求地址：\(resolved.absoluteString)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }

                SecureField("API Key", text: $settings.apiKey, prompt: Text("sk-...（本地 Ollama 可留空）"))
                    .textFieldStyle(.roundedBorder)

                TextField("Model 名称", text: $settings.model, prompt: Text("gpt-4.1-mini / deepseek-flash / gemini-2.5-flash"))
                    .textFieldStyle(.roundedBorder)

                TextField(
                    "自定义翻译风格 / 附加 Prompt（可选）",
                    text: $settings.customPrompt,
                    prompt: Text("例如：金融与科技专业风格，保留英文缩写"),
                    axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)

                HStack {
                    Text("请求超时：\(Int(settings.timeoutSeconds)) 秒")
                    Slider(value: $settings.timeoutSeconds, in: 5...60, step: 1)
                }
            }

            Section("连通性测试") {
                HStack(spacing: 12) {
                    Button {
                        runConnectionTest()
                    } label: {
                        if isTestingConnection {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("测试连接")
                        }
                    }
                    .disabled(isTestingConnection)

                    if let result = connectionResult {
                        Label(
                            result.message,
                            systemImage: result.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(result.success ? .green : .red)
                        .lineLimit(2)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: 缓存与启用引导

    private var cacheAndGuideTab: some View {
        Form {
            Section("本地译文缓存（SHA-256 · LRU）") {
                LabeledContent("已缓存邮件数", value: "\(cacheStats.entryCount) 封")
                LabeledContent("当前占用空间", value: byteFormatter.string(fromByteCount: Int64(cacheStats.totalBytes)))
                LabeledContent("App Group", value: AppGroupConfig.appGroupID)

                HStack {
                    Button("刷新统计") {
                        cacheStats = TranslationCache.shared.stats()
                    }
                    Button("清空缓存", role: .destructive) {
                        TranslationCache.shared.clearAll()
                        cacheStats = TranslationCache.shared.stats()
                    }
                    .disabled(cacheStats.entryCount == 0)
                }
            }

            Section("在 Apple Mail 中启用插件") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 首次运行完成配置后，按 ⌘W 关闭本窗口即可退出，无需在程序坞常驻。")
                    Text("2. 打开 macOS 自带的「邮件 (Mail)」应用。")
                    Text("3. 点击菜单栏「邮件 -> 设置 -> 扩展」。")
                    Text("4. 勾选「MailLingo」即可按所选模式在邮件中翻译。")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func runConnectionTest() {
        isTestingConnection = true
        connectionResult = nil
        let current = settings
        Task {
            let result = await OpenAIClient.shared.testConnection(settings: current)
            await MainActor.run {
                self.connectionResult = result
                self.isTestingConnection = false
            }
        }
    }
}
