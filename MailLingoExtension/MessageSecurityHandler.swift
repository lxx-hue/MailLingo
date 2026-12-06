import Foundation
import MailKit
import MailLingoCore
import OSLog

final class MessageSecurityHandler: NSObject, MEMessageSecurityHandler {
    static let shared = MessageSecurityHandler()

    private let logger = Logger(subsystem: "com.yourname.maillingo", category: "SecurityHandler")
    private let pipeline: TranslationPipeline
    private let coordinator: TranslationCoordinator
    private let manualState = ManualStateStore()

    override init() {
        let sharedPipeline = TranslationPipeline(
            provider: OpenAIClient.shared,
            cache: TranslationCache.shared
        )
        self.pipeline = sharedPipeline
        self.coordinator = TranslationCoordinator(pipeline: sharedPipeline)
        super.init()
    }

    // MARK: - MEMessageEncoder（发件不干预）

    func getEncodingStatus(
        for message: MEMessage,
        composeContext: MEComposeContext,
        completionHandler: @escaping (MEOutgoingMessageEncodingStatus) -> Void
    ) {
        let status = MEOutgoingMessageEncodingStatus(
            canSign: false,
            canEncrypt: false,
            securityError: nil,
            addressesFailingEncryption: []
        )
        completionHandler(status)
    }

    func encode(
        _ message: MEMessage,
        composeContext: MEComposeContext,
        completionHandler: @escaping (MEMessageEncodingResult) -> Void
    ) {
        let result = MEMessageEncodingResult(
            encodedMessage: nil,
            signingError: nil,
            encryptionError: nil
        )
        completionHandler(result)
    }

    // MARK: - MEMessageDecoder（核心拦截：自动 / 手动原位渲染）

    func decodedMessage(forMessageData data: Data) -> MEDecodedMessage? {
        let settings = SettingsStore.shared.load()
        switch settings.triggerMode {
        case .disabled:
            logger.debug("MailLingo disabled; passthrough.")
            return nil

        case .manual:
            switch pipeline.inspectForManualMode(rawMessageData: data, settings: settings) {
            case let .passthrough(reason):
                logger.debug("Manual mode passthrough: \(reason, privacy: .public)")
                return nil

            case let .cachedInline(modifiedData):
                logger.info("Manual mode hit cache; rendering translated inline message.")
                return makeDecodedMessage(data: modifiedData)

            case let .needsManualTranslation(payload):
                if manualState.isInFlight(payload.cacheKey) {
                    if let loadingData = pipeline.renderManualTranslatingDocument(rawMessageData: data, modelName: settings.model) {
                        return makeDecodedMessage(data: loadingData, context: nil, banner: nil)
                    }
                    return nil
                }

                guard let contextData = try? JSONEncoder().encode(payload) else {
                    return nil
                }

                if let errorReason = manualState.error(for: payload.cacheKey) {
                    let banner = MEDecodedMessageBanner(
                        title: "MailLingo · 翻译失败",
                        primaryActionTitle: "重试翻译",
                        dismissable: true
                    )
                    let errData = pipeline.renderManualErrorDocument(rawMessageData: data, reason: errorReason) ?? data
                    return makeDecodedMessage(data: errData, context: contextData, banner: banner)
                }

                let langName = LanguageOption.displayName(for: payload.detectedLanguage)
                let banner = MEDecodedMessageBanner(
                    title: "MailLingo · 检测到 \(langName) 邮件",
                    primaryActionTitle: "翻译此邮件",
                    dismissable: true
                )
                return makeDecodedMessage(data: data, context: contextData, banner: banner)
            }

        case .automatic:
            let hardTimeout = max(5.0, settings.timeoutSeconds + 2.5)
            guard let outcome = coordinator.processSync(
                rawMessageData: data,
                settings: settings,
                timeout: hardTimeout
            ) else {
                logger.error("MailLingo hard timeout reached (\(hardTimeout, privacy: .public)s); passthrough original while background task warms cache.")
                return nil
            }

            switch outcome {
            case let .passthrough(reason):
                logger.debug("Passthrough: \(reason, privacy: .public)")
                return nil

            case let .translated(modifiedData, fromCache):
                logger.info("Translated message successfully (cache: \(fromCache, privacy: .public)).")
                return makeDecodedMessage(data: modifiedData)

            case let .fallbackWithBanner(fallbackData, reason):
                logger.warning("Fallback with error banner: \(reason, privacy: .public)")
                return makeDecodedMessage(data: fallbackData)
            }
        }
    }

    // MARK: - MEMessageSecurityHandler UI（全程零弹窗）

    func extensionViewController(signers messageSigners: [MEMessageSigner]) -> MEExtensionViewController? {
        return nil
    }

    func extensionViewController(messageContext context: Data) -> MEExtensionViewController? {
        return nil
    }

    func primaryActionClicked(
        forMessageContext context: Data,
        completionHandler: @escaping (MEExtensionViewController?) -> Void
    ) {
        // 绝不弹出任何窗口
        completionHandler(nil)

        guard let payload = try? JSONDecoder().decode(ManualTranslationPayload.self, from: context),
              manualState.begin(payload.cacheKey) else {
            return
        }

        Task.detached(priority: .userInitiated) { [pipeline, manualState, logger] in
            // 1. 立即原地刷新邮件，展示纯 CSS 胶囊收缩为圆环点阵的加载条
            try? await MEExtensionManager.reloadVisibleMessages()

            // 2. 异步调用大模型 API 并写入缓存
            let currentSettings = SettingsStore.shared.load()
            do {
                _ = try await pipeline.translateManualPayload(payload, settings: currentSettings)
                manualState.finishSuccess(payload.cacheKey)
                logger.info("Manual translation succeeded; reloading visible messages in-place.")
            } catch {
                manualState.finishError(payload.cacheKey, message: error.localizedDescription)
                logger.error("Manual translation failed: \(error.localizedDescription, privacy: .public)")
            }

            // 3. 再次刷新邮件，直接将正文替换为译文（或错误横幅）；若 Mail 刚限流则短暂等待后重试一次
            await Self.reloadWithSingleRetry(logger: logger)
        }
    }

    private static func reloadWithSingleRetry(logger: Logger) async {
        do {
            try await MEExtensionManager.reloadVisibleMessages()
        } catch {
            logger.debug("reloadVisibleMessages throttled (\(error.localizedDescription, privacy: .public)); retrying once after 1.2s.")
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            try? await MEExtensionManager.reloadVisibleMessages()
        }
    }

    private func makeDecodedMessage(
        data: Data,
        context: Data? = nil,
        banner: MEDecodedMessageBanner? = nil
    ) -> MEDecodedMessage {
        let securityInfo = MEMessageSecurityInformation(
            signers: [],
            isEncrypted: false,
            signingError: nil,
            encryptionError: nil
        )
        return MEDecodedMessage(
            data: data,
            securityInformation: securityInfo,
            context: context,
            banner: banner
        )
    }
}

private final class ManualStateStore: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlightKeys: Set<String> = []
    private var recentErrors: [String: String] = [:]

    func begin(_ key: String) -> Bool {
        lock.withLock {
            guard !inFlightKeys.contains(key) else { return false }
            inFlightKeys.insert(key)
            recentErrors.removeValue(forKey: key)
            return true
        }
    }

    func finishSuccess(_ key: String) {
        lock.withLock {
            inFlightKeys.remove(key)
            recentErrors.removeValue(forKey: key)
        }
    }

    func finishError(_ key: String, message: String) {
        lock.withLock {
            inFlightKeys.remove(key)
            recentErrors[key] = message
        }
    }

    func isInFlight(_ key: String) -> Bool {
        lock.withLock { inFlightKeys.contains(key) }
    }

    func error(for key: String) -> String? {
        lock.withLock { recentErrors[key] }
    }
}
