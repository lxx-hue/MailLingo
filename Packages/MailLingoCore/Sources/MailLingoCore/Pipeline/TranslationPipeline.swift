import Foundation

public enum PipelineOutcome: Sendable {
    /// 无需修改（关闭开关、加密邮件、已是目标语言、纯附件等），应直接透传原始邮件
    case passthrough(reason: String)
    /// 翻译成功（或命中缓存），返回重组后的完整 RFC 822 Data
    case translated(data: Data, fromCache: Bool)
    /// 翻译失败/超时，已优雅降级在原文顶部注入轻量提示横幅
    case fallbackWithBanner(data: Data, reason: String)
}

public struct ManualTranslationPayload: Codable, Sendable, Equatable {
    public let cacheKey: String
    public let contentKind: String
    public let detectedLanguage: String
    public let segments: [String]

    public init(
        cacheKey: String,
        contentKind: String,
        detectedLanguage: String,
        segments: [String]
    ) {
        self.cacheKey = cacheKey
        self.contentKind = contentKind
        self.detectedLanguage = detectedLanguage
        self.segments = segments
    }
}

public enum ManualCheckOutcome: Sendable {
    case passthrough(reason: String)
    case cachedInline(data: Data)
    case needsManualTranslation(payload: ManualTranslationPayload)
}

public final class TranslationPipeline: @unchecked Sendable {
    private let provider: TranslationProvider
    private let cache: TranslationCache

    public init(
        provider: TranslationProvider = OpenAIClient.shared,
        cache: TranslationCache = TranslationCache.shared
    ) {
        self.provider = provider
        self.cache = cache
    }

    public func process(
        rawMessageData: Data,
        settings: TranslationSettings
    ) async -> PipelineOutcome {
        guard settings.triggerMode != .disabled else {
            return .passthrough(reason: "翻译插件已关闭")
        }

        guard let rootPart = MIMEParser.parse(rawMessageData) else {
            return .passthrough(reason: "MIME 解析失败，原样透传")
        }

        // 1. S/MIME 与 PGP 加密/签名邮件保护
        if MIMEParser.isProtectedEncryptedOrSigned(rootPart) {
            return .passthrough(reason: "检测到加密/签名邮件，原样透传")
        }

        // 2. 优先处理 HTML 邮件正文；没有 HTML 时处理纯文本
        if let htmlPart = MIMEParser.findPrimaryHTMLPart(in: rootPart) {
            return await processHTMLPart(htmlPart, rootPart: rootPart, settings: settings)
        }

        if let plainPart = MIMEParser.findPrimaryPlainTextPart(in: rootPart) {
            return await processPlainTextPart(plainPart, rootPart: rootPart, settings: settings)
        }

        return .passthrough(reason: "未找到可翻译的 HTML 或纯文本正文")
    }

    // MARK: - Translation + Cache

    private enum TranslationResult {
        case success(translations: [String: String], fromCache: Bool)
        case failure(Error)
    }

    /// 先查缓存，未命中再调用模型；只有完整成功的结果才写入缓存
    private func translate(
        nodes: [String: String],
        orderedSegments: [String],
        kind: TranslationCache.ContentKind,
        settings: TranslationSettings
    ) async -> TranslationResult {
        let cacheKey = TranslationCache.cacheKey(
            segments: orderedSegments,
            kind: kind,
            targetLanguage: settings.targetLanguage,
            model: settings.model,
            customPrompt: settings.customPrompt
        )

        if let cached = cache.translations(forKey: cacheKey),
           nodes.keys.allSatisfy({ cached[$0] != nil }) {
            return .success(translations: cached, fromCache: true)
        }

        do {
            let translations = try await provider.translateNodes(nodes, settings: settings)
            cache.setTranslations(translations, forKey: cacheKey, maxBytes: settings.maxCacheBytes)
            return .success(translations: translations, fromCache: false)
        } catch let TranslationClientError.partialFailure(partial, _, _, _) {
            // 部分成功：展示已翻译部分，但不写缓存，下次打开会重新尝试完整翻译
            return .success(translations: partial, fromCache: false)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - HTML Part Flow

    private func processHTMLPart(
        _ htmlPart: MIMEPart,
        rootPart: MIMEPart,
        settings: TranslationSettings
    ) async -> PipelineOutcome {
        let originalHTML = htmlPart.decodedText()
        guard !originalHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .passthrough(reason: "HTML 正文为空")
        }

        let extracted: ExtractedHTMLDocument
        do {
            extracted = try HTMLProcessor.extract(from: originalHTML)
        } catch {
            return .passthrough(reason: "HTML DOM 解析失败，原样透传")
        }

        guard !extracted.textMap.isEmpty else {
            return .passthrough(reason: "无可见可翻译文本节点")
        }

        let orderedSegments = extracted.entries.map(\.coreText)
        let plainText = orderedSegments.joined(separator: "\n")
        let langResult = LanguageDetector.evaluate(
            plainText: plainText,
            targetLanguage: settings.targetLanguage,
            ignoredLanguages: settings.ignoredLanguages
        )
        guard langResult.shouldTranslate else {
            return .passthrough(reason: langResult.reason)
        }

        if Task.isCancelled {
            return .passthrough(reason: "任务已取消")
        }

        switch await translate(nodes: extracted.textMap, orderedSegments: orderedSegments, kind: .html, settings: settings) {
        case let .success(translations, fromCache):
            do {
                // 无论是否命中缓存，都把译文回填到「当前这封邮件」自己的 DOM，链接/图片/cid 始终来自本邮件
                let translatedBodyHTML = try HTMLProcessor.applyTranslations(
                    translations,
                    to: extracted,
                    mode: settings.displayMode
                )
                let finalHTML = BannerRenderer.renderTranslatedDocument(
                    originalHTML: originalHTML,
                    translatedBodyHTML: translatedBodyHTML,
                    modelName: settings.model,
                    displayMode: settings.displayMode,
                    fromCache: fromCache
                )
                htmlPart.replaceTextBody(finalHTML, mediaType: "text/html")
                return .translated(data: MIMEParser.serialize(rootPart), fromCache: fromCache)
            } catch {
                return .passthrough(reason: "译文回填失败，原样透传：\(error.localizedDescription)")
            }

        case let .failure(error):
            if error is CancellationError || Task.isCancelled {
                return .passthrough(reason: "任务已取消")
            }
            let reason = error.localizedDescription
            let fallbackHTML = BannerRenderer.renderErrorFallbackDocument(
                originalHTML: originalHTML,
                reason: reason
            )
            htmlPart.replaceTextBody(fallbackHTML, mediaType: "text/html")
            return .fallbackWithBanner(data: MIMEParser.serialize(rootPart), reason: reason)
        }
    }

    // MARK: - Plain Text Flow

    private func processPlainTextPart(
        _ plainPart: MIMEPart,
        rootPart: MIMEPart,
        settings: TranslationSettings
    ) async -> PipelineOutcome {
        let originalText = plainPart.decodedText()
        let paragraphs = PlainTextSegmenter.segment(
            originalText,
            isFlowed: plainPart.format == "flowed",
            delSp: plainPart.delSp
        )

        var nodeMap: [String: String] = [:]
        var orderedSegments: [String] = []
        for paragraph in paragraphs where paragraph.isTranslatable {
            let key = String(orderedSegments.count)
            nodeMap[key] = paragraph.text
            orderedSegments.append(paragraph.text)
        }
        guard !nodeMap.isEmpty else {
            return .passthrough(reason: "纯文本中无可翻译段落")
        }

        let langResult = LanguageDetector.evaluate(
            plainText: orderedSegments.joined(separator: "\n"),
            targetLanguage: settings.targetLanguage,
            ignoredLanguages: settings.ignoredLanguages
        )
        guard langResult.shouldTranslate else {
            return .passthrough(reason: langResult.reason)
        }

        switch await translate(nodes: nodeMap, orderedSegments: orderedSegments, kind: .plainText, settings: settings) {
        case let .success(translations, fromCache):
            let combined = renderPlainTextDocument(
                paragraphs: paragraphs,
                originalText: originalText,
                translations: translations,
                model: settings.model,
                fromCache: fromCache
            )
            plainPart.replaceTextBody(combined, mediaType: "text/plain")
            return .translated(data: MIMEParser.serialize(rootPart), fromCache: fromCache)

        case let .failure(error):
            return .passthrough(reason: "纯文本翻译失败，原样透传：\(error.localizedDescription)")
        }
    }

    // MARK: - Manual Mode (Zero-Token Inspection + On-Demand Translation)

    /// 仅做本地 MIME/语言检测与缓存查询（绝不发起网络请求）：
    /// - 若已命中缓存，直接原位注入译文；
    /// - 否则提取待翻译片段返回，供 MailKit 原生横幅按钮按需触发。
    public func inspectForManualMode(
        rawMessageData: Data,
        settings: TranslationSettings
    ) -> ManualCheckOutcome {
        guard settings.triggerMode != .disabled else {
            return .passthrough(reason: "翻译插件已关闭")
        }

        guard let rootPart = MIMEParser.parse(rawMessageData) else {
            return .passthrough(reason: "MIME 解析失败，原样透传")
        }

        if MIMEParser.isProtectedEncryptedOrSigned(rootPart) {
            return .passthrough(reason: "检测到加密/签名邮件，原样透传")
        }

        if let htmlPart = MIMEParser.findPrimaryHTMLPart(in: rootPart) {
            let originalHTML = htmlPart.decodedText()
            guard !originalHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let extracted = try? HTMLProcessor.extract(from: originalHTML),
                  !extracted.entries.isEmpty else {
                return .passthrough(reason: "HTML 正文为空或无可翻译节点")
            }

            let allSegments = extracted.entries.map(\.coreText)
            let langResult = LanguageDetector.evaluate(
                plainText: allSegments.joined(separator: "\n"),
                targetLanguage: settings.targetLanguage,
                ignoredLanguages: settings.ignoredLanguages
            )
            guard langResult.shouldTranslate else {
                return .passthrough(reason: langResult.reason)
            }

            let capped = Self.capSegments(allSegments)
            let cacheKey = TranslationCache.cacheKey(
                segments: capped,
                kind: .html,
                targetLanguage: settings.targetLanguage,
                model: settings.model,
                customPrompt: settings.customPrompt
            )

            if let cached = cache.translations(forKey: cacheKey),
               (0..<capped.count).allSatisfy({ cached[String($0)] != nil }),
               let translatedBodyHTML = try? HTMLProcessor.applyTranslations(cached, to: extracted, mode: settings.displayMode) {
                let finalHTML = BannerRenderer.renderTranslatedDocument(
                    originalHTML: originalHTML,
                    translatedBodyHTML: translatedBodyHTML,
                    modelName: settings.model,
                    displayMode: settings.displayMode,
                    fromCache: true
                )
                htmlPart.replaceTextBody(finalHTML, mediaType: "text/html")
                return .cachedInline(data: MIMEParser.serialize(rootPart))
            }

            let payload = ManualTranslationPayload(
                cacheKey: cacheKey,
                contentKind: TranslationCache.ContentKind.html.rawValue,
                detectedLanguage: langResult.detectedCode ?? "外语",
                segments: capped
            )
            return .needsManualTranslation(payload: payload)
        }

        if let plainPart = MIMEParser.findPrimaryPlainTextPart(in: rootPart) {
            let originalText = plainPart.decodedText()
            let paragraphs = PlainTextSegmenter.segment(
                originalText,
                isFlowed: plainPart.format == "flowed",
                delSp: plainPart.delSp
            )
            let allSegments = paragraphs.filter(\.isTranslatable).map(\.text)
            guard !allSegments.isEmpty else {
                return .passthrough(reason: "纯文本中无可翻译段落")
            }

            let langResult = LanguageDetector.evaluate(
                plainText: allSegments.joined(separator: "\n"),
                targetLanguage: settings.targetLanguage,
                ignoredLanguages: settings.ignoredLanguages
            )
            guard langResult.shouldTranslate else {
                return .passthrough(reason: langResult.reason)
            }

            let capped = Self.capSegments(allSegments)
            let cacheKey = TranslationCache.cacheKey(
                segments: capped,
                kind: .plainText,
                targetLanguage: settings.targetLanguage,
                model: settings.model,
                customPrompt: settings.customPrompt
            )

            if let cached = cache.translations(forKey: cacheKey),
               (0..<capped.count).allSatisfy({ cached[String($0)] != nil }) {
                let combined = renderPlainTextDocument(
                    paragraphs: paragraphs,
                    originalText: originalText,
                    translations: cached,
                    model: settings.model,
                    fromCache: true
                )
                plainPart.replaceTextBody(combined, mediaType: "text/plain")
                return .cachedInline(data: MIMEParser.serialize(rootPart))
            }

            let payload = ManualTranslationPayload(
                cacheKey: cacheKey,
                contentKind: TranslationCache.ContentKind.plainText.rawValue,
                detectedLanguage: langResult.detectedCode ?? "外语",
                segments: capped
            )
            return .needsManualTranslation(payload: payload)
        }

        return .passthrough(reason: "未找到可翻译的 HTML 或纯文本正文")
    }

    /// 供用户点击「翻译此邮件」弹窗后异步调用：查缓存或调用 LLM，并写回缓存。
    public func translateManualPayload(
        _ payload: ManualTranslationPayload,
        settings: TranslationSettings
    ) async throws -> (translatedSegments: [String], fromCache: Bool) {
        let count = payload.segments.count
        guard count > 0 else { return ([], true) }

        if let cached = cache.translations(forKey: payload.cacheKey),
           (0..<count).allSatisfy({ cached[String($0)] != nil }) {
            let ordered = (0..<count).map { cached[String($0)] ?? payload.segments[$0] }
            return (ordered, true)
        }

        var nodes: [String: String] = [:]
        nodes.reserveCapacity(count)
        for (idx, seg) in payload.segments.enumerated() {
            nodes[String(idx)] = seg
        }

        do {
            let translations = try await provider.translateNodes(nodes, settings: settings)
            cache.setTranslations(translations, forKey: payload.cacheKey, maxBytes: settings.maxCacheBytes)
            let ordered = (0..<count).map { translations[String($0)] ?? payload.segments[$0] }
            return (ordered, false)
        } catch let TranslationClientError.partialFailure(partial, _, _, _) {
            let ordered = (0..<count).map { partial[String($0)] ?? payload.segments[$0] }
            return (ordered, false)
        }
    }

    /// 手动模式点击「翻译此邮件」后，在原地加载期间返回带纯 CSS 胶囊收缩点阵动效的临时文档
    public func renderManualTranslatingDocument(rawMessageData: Data, modelName: String) -> Data? {
        guard let rootPart = MIMEParser.parse(rawMessageData),
              !MIMEParser.isProtectedEncryptedOrSigned(rootPart) else {
            return nil
        }

        if let htmlPart = MIMEParser.findPrimaryHTMLPart(in: rootPart) {
            let originalHTML = htmlPart.decodedText()
            let loadingHTML = BannerRenderer.renderTranslatingDocument(
                originalHTML: originalHTML,
                modelName: modelName
            )
            htmlPart.replaceTextBody(loadingHTML, mediaType: "text/html")
            return MIMEParser.serialize(rootPart)
        }

        if let plainPart = MIMEParser.findPrimaryPlainTextPart(in: rootPart) {
            let originalText = plainPart.decodedText()
            plainPart.replaceTextBody("[MailLingo 正在翻译...]\n\n\(originalText)", mediaType: "text/plain")
            return MIMEParser.serialize(rootPart)
        }

        return nil
    }

    /// 手动模式请求失败时，在原文顶部注入可关闭的轻量错误横幅
    public func renderManualErrorDocument(rawMessageData: Data, reason: String) -> Data? {
        guard let rootPart = MIMEParser.parse(rawMessageData),
              !MIMEParser.isProtectedEncryptedOrSigned(rootPart) else {
            return nil
        }

        if let htmlPart = MIMEParser.findPrimaryHTMLPart(in: rootPart) {
            let originalHTML = htmlPart.decodedText()
            let fallbackHTML = BannerRenderer.renderErrorFallbackDocument(
                originalHTML: originalHTML,
                reason: reason
            )
            htmlPart.replaceTextBody(fallbackHTML, mediaType: "text/html")
            return MIMEParser.serialize(rootPart)
        }

        return nil
    }

    private func renderPlainTextDocument(
        paragraphs: [PlainTextSegmenter.Paragraph],
        originalText: String,
        translations: [String: String],
        model: String,
        fromCache: Bool
    ) -> String {
        let translatedBody = PlainTextSegmenter.render(paragraphs) { segIdx, paragraph in
            translations[String(segIdx)] ?? paragraph.text
        }
        let normalizedOriginal = originalText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cacheBadge = fromCache ? " · 缓存" : ""
        return """
        [MailLingo 已翻译\(cacheBadge)]
        \(translatedBody)

        --- 原文 ---
        \(normalizedOriginal)
        """
    }

    private static func capSegments(_ segments: [String], maxBytes: Int = 90_000) -> [String] {
        var total = 0
        var result: [String] = []
        for seg in segments {
            let cost = seg.utf8.count + 8
            if !result.isEmpty && (total + cost > maxBytes) {
                break
            }
            result.append(seg)
            total += cost
        }
        return result
    }
}

// MARK: - Plain Text Segmentation

/// 将纯文本按「段落」切分：连续、同一引用层级的非空行合并为一段送翻，
/// 避免 72 列硬折行把一句话切成多个碎片；保留引用前缀（`> `）与空行结构。
enum PlainTextSegmenter {
    struct Paragraph {
        /// 引用前缀，例如 "> " 或 ">> "
        let quotePrefix: String
        /// 合并后的段落正文（不含引用前缀）；空行段落为空字符串
        let text: String
        /// 原始行（用于不翻译时原样输出）
        let originalLines: [String]

        var isTranslatable: Bool {
            !text.isEmpty && HTMLProcessor.shouldTranslateText(text)
        }
    }

    static func segment(_ text: String, isFlowed: Bool, delSp: Bool) -> [Paragraph] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        var paragraphs: [Paragraph] = []
        var currentPrefix = ""
        var currentParts: [String] = []
        var currentLines: [String] = []
        var inSignature = false

        func flush() {
            guard !currentLines.isEmpty else { return }
            paragraphs.append(Paragraph(quotePrefix: currentPrefix, text: currentParts.joined(separator: isFlowed ? "" : " "), originalLines: currentLines))
            currentParts = []
            currentLines = []
        }

        for line in lines {
            // 签名分隔线之后原样保留
            if line == "-- " || line == "--" {
                flush()
                inSignature = true
            }
            if inSignature {
                paragraphs.append(Paragraph(quotePrefix: "", text: "", originalLines: [line]))
                continue
            }

            let (prefix, content) = splitQuotePrefix(line)
            let trimmed = content.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flush()
                paragraphs.append(Paragraph(quotePrefix: prefix, text: "", originalLines: [line]))
                continue
            }

            if !currentLines.isEmpty && prefix != currentPrefix {
                flush()
            }
            currentPrefix = prefix

            if isFlowed {
                // RFC 3676：以空格结尾的行是软换行；delsp=yes 时删除该空格
                var piece = content
                if piece.hasPrefix(" ") { piece.removeFirst() } // space-stuffing
                if piece.hasSuffix(" ") {
                    if delSp { piece.removeLast() }
                    currentParts.append(piece)
                    currentLines.append(line)
                } else {
                    currentParts.append(piece)
                    currentLines.append(line)
                    flush()
                }
            } else {
                currentParts.append(trimmed)
                currentLines.append(line)
            }
        }
        flush()
        return paragraphs
    }

    static func render(_ paragraphs: [Paragraph], translation: (Int, Paragraph) -> String) -> String {
        var out: [String] = []
        var segmentIndex = 0
        for paragraph in paragraphs {
            if paragraph.isTranslatable {
                let translated = translation(segmentIndex, paragraph)
                segmentIndex += 1
                for line in translated.components(separatedBy: "\n") {
                    out.append(paragraph.quotePrefix + line)
                }
            } else {
                out.append(contentsOf: paragraph.originalLines)
            }
        }
        return out.joined(separator: "\n")
    }

    private static func splitQuotePrefix(_ line: String) -> (String, String) {
        var idx = line.startIndex
        var sawQuote = false
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == ">" {
                sawQuote = true
                idx = line.index(after: idx)
            } else if ch == " " && sawQuote {
                // 允许 "> > " 形式
                let next = line.index(after: idx)
                if next < line.endIndex && line[next] == ">" {
                    idx = next
                } else {
                    idx = next
                    break
                }
            } else {
                break
            }
        }
        guard sawQuote else { return ("", line) }
        return (String(line[..<idx]), String(line[idx...]))
    }
}
