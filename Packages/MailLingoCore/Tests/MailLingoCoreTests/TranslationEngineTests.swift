import Foundation
import XCTest
@testable import MailLingoCore

private struct MockTranslationProvider: TranslationProvider {
    let shouldFail: Bool
    let mapping: [String: String]

    func translateNodes(_ nodes: [String: String], settings: TranslationSettings) async throws -> [String: String] {
        if shouldFail {
            throw TranslationClientError.timeout
        }
        var out: [String: String] = [:]
        for (k, v) in nodes {
            out[k] = mapping[k] ?? "译:\(v)"
        }
        return out
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, [String: String], Data))?

    static func setHandler(_ newHandler: ((URLRequest) throws -> (Int, [String: String], Data))?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }

        do {
            let (statusCode, headers, body) = try currentHandler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class TranslationEngineTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.setHandler(nil)
        super.tearDown()
    }

    func testBaseURLNormalization() {
        XCTAssertEqual(
            TranslationSettings.normalizeChatCompletionsURL("https://api.openai.com/v1")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            TranslationSettings.normalizeChatCompletionsURL("https://api.openai.com/v1/")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            TranslationSettings.normalizeChatCompletionsURL("https://api.deepseek.com")?.absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            TranslationSettings.normalizeChatCompletionsURL("https://api.deepseek.com/v1")?.absoluteString,
            "https://api.deepseek.com/v1/chat/completions"
        )
        XCTAssertEqual(
            TranslationSettings.normalizeChatCompletionsURL("https://generativelanguage.googleapis.com/v1beta/openai/")?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )

        let deepseekPreset = ProviderPreset.presets.first(where: { $0.id == "deepseek" })
        XCTAssertEqual(deepseekPreset?.baseURL, "https://api.deepseek.com")
        XCTAssertEqual(deepseekPreset?.defaultModel, "deepseek-flash")

        XCTAssertFalse(OpenAIClient.supportsCustomTemperature(model: "gpt-5-mini"))
        XCTAssertFalse(OpenAIClient.supportsCustomTemperature(model: "openai/gpt-5-mini"))
        XCTAssertFalse(OpenAIClient.supportsCustomTemperature(model: "o3-mini"))
        XCTAssertTrue(OpenAIClient.supportsCustomTemperature(model: "deepseek-flash"))
        XCTAssertTrue(OpenAIClient.supportsCustomTemperature(model: "gpt-4.1-mini"))
        XCTAssertTrue(OpenAIClient.supportsCustomTemperature(model: "gemini-2.5-flash"))
    }

    func testFaultTolerantJSONParsingAndMissingKeyFallback() throws {
        let original = ["0": "Hello", "1": "Order shipped", "2": "Keep me if missing"]
        let wrappedOutput = """
        Here is the JSON translation:
        ```json
        {
          "0": "你好",
          "1": "订单已发货"
        }
        ```
        """
        let parsed = try OpenAIClient.parseTranslationJSON(from: wrappedOutput, fallbackOriginal: original)
        XCTAssertEqual(parsed["0"], "你好")
        XCTAssertEqual(parsed["1"], "订单已发货")
        XCTAssertEqual(parsed["2"], "Keep me if missing")

        let trailingCommentary = """
        {"0": "你好", "1": "订单已发货"}
        Note: translated successfully.
        """
        let parsedTrailing = try OpenAIClient.parseTranslationJSON(from: trailingCommentary, fallbackOriginal: original)
        XCTAssertEqual(parsedTrailing["0"], "你好")
        XCTAssertEqual(parsedTrailing["1"], "订单已发货")
    }

    func testChunkingRespectsBudget() {
        var nodes: [String: String] = [:]
        for i in 0..<20 {
            nodes[String(i)] = String(repeating: "a", count: 300)
        }
        let chunks = OpenAIClient.chunkNodes(nodes, maxCharsPerChunk: 1000)
        XCTAssertGreaterThan(chunks.count, 5)
        let totalCount = chunks.reduce(0) { $0 + $1.count }
        XCTAssertEqual(totalCount, 20)
    }

    func testLanguageDetectorSkipsTargetAndUndeterminedLanguage() {
        let chinese = "您好，这是一封简体中文测试邮件，确认不需要调用大模型翻译接口。"
        let resCN = LanguageDetector.evaluate(plainText: chinese, targetLanguage: "zh-Hans", ignoredLanguages: ["zh-Hant"])
        XCTAssertFalse(resCN.shouldTranslate)

        let english = "Hello team, please review the quarterly financial report attached to this message."
        let resEN = LanguageDetector.evaluate(plainText: english, targetLanguage: "zh-Hans", ignoredLanguages: ["zh-Hant"])
        XCTAssertTrue(resEN.shouldTranslate)

        let unreadable = "12345 67890 --- ###"
        let resUndetermined = LanguageDetector.evaluate(plainText: unreadable, targetLanguage: "zh-Hans", ignoredLanguages: [])
        XCTAssertFalse(resUndetermined.shouldTranslate)

        let lowConfidence = "a1b2 c3d4 e5f6"
        let resLowConf = LanguageDetector.evaluate(plainText: lowConfidence, targetLanguage: "zh-Hans", ignoredLanguages: [])
        XCTAssertFalse(resLowConf.shouldTranslate)

        let shortEnglish = "Hi Bob,\nSee you tomorrow."
        let resShortEN = LanguageDetector.evaluate(plainText: shortEnglish, targetLanguage: "zh-Hans", ignoredLanguages: [])
        XCTAssertTrue(resShortEN.shouldTranslate)
    }

    func testCacheHitLRUEvictionDisplayModeReuseAndLegacyCleanup() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoCacheTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = TranslationCache(directoryURL: tmpDir)
        let legacyURL = tmpDir.appendingPathComponent("legacy-entry.html")
        try Data(repeating: 0x41, count: 400).write(to: legacyURL)

        let k1 = TranslationCache.cacheKey(segments: ["mail-1"], kind: .html, targetLanguage: "zh-Hans", model: "gpt-4o-mini", customPrompt: "")
        let k2 = TranslationCache.cacheKey(segments: ["mail-2"], kind: .html, targetLanguage: "zh-Hans", model: "gpt-4o-mini", customPrompt: "")

        let t1 = ["0": String(repeating: "A", count: 800)]
        let t2 = ["0": String(repeating: "B", count: 800)]

        cache.setTranslations(t1, forKey: k1, maxBytes: 1000)
        // 旧版 .html 应最先被淘汰
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))

        Thread.sleep(forTimeInterval: 0.05)
        cache.setTranslations(t2, forKey: k2, maxBytes: 1000)

        // maxBytes=1000 应淘汰较早的 k1，保留 k2
        XCTAssertNil(cache.translations(forKey: k1))
        XCTAssertEqual(cache.translations(forKey: k2), t2)
        XCTAssertEqual(cache.stats().entryCount, 1)
    }

    func testCacheCollisionAcrossDifferentLinksAndDisplayModeReuse() async throws {
        final class CountingEchoProvider: TranslationProvider, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var calls = 0

            private func recordCall() {
                lock.withLock { calls += 1 }
            }

            func translateNodes(_ nodes: [String: String], settings: TranslationSettings) async throws -> [String: String] {
                recordCall()
                return nodes.mapValues { "译:" + $0 }
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoCollision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let provider = CountingEchoProvider()
        let pipeline = TranslationPipeline(provider: provider, cache: TranslationCache(directoryURL: tmpDir))

        func mail(token: String) -> Data {
            Data("""
            Content-Type: text/html; charset="UTF-8"\r
            \r
            <html><body><p>Please click the link below to reset your password for your account.</p><a href="https://x.com/reset?t=\(token)">Reset password now</a></body></html>\r
            """.utf8)
        }

        var settings = TranslationSettings(isEnabled: true, targetLanguage: "zh-Hans", model: "mock-model")
        _ = await pipeline.process(rawMessageData: mail(token: "OLD111"), settings: settings)

        let second = await pipeline.process(rawMessageData: mail(token: "NEW222"), settings: settings)
        guard case let .translated(data2, fromCache2) = second else {
            return XCTFail("Expected .translated")
        }
        XCTAssertTrue(fromCache2)
        let html2 = try XCTUnwrap(MIMEParser.parse(data2).flatMap(MIMEParser.findPrimaryHTMLPart)).decodedText()
        let translatedContainer = html2.components(separatedBy: "class=\"ml-translated")[1].components(separatedBy: "class=\"ml-original")[0]
        XCTAssertFalse(translatedContainer.contains("OLD111"))
        XCTAssertTrue(translatedContainer.contains("NEW222"))

        // 切换显示模式应直接复用缓存，不重新调用模型
        settings.displayMode = .bilingualParagraph
        let third = await pipeline.process(rawMessageData: mail(token: "NEW222"), settings: settings)
        guard case let .translated(data3, fromCache3) = third else {
            return XCTFail("Expected .translated")
        }
        XCTAssertTrue(fromCache3)
        let html3 = try XCTUnwrap(MIMEParser.parse(data3).flatMap(MIMEParser.findPrimaryHTMLPart)).decodedText()
        XCTAssertTrue(html3.contains("ml-bilingual-tr"))
        XCTAssertEqual(provider.calls, 1)
    }

    func testPlainTextCRLFParagraphMergeQuotesSignatureAndCache() async throws {
        final class CountingEchoProvider: TranslationProvider, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var capturedNodes: [String: String] = [:]
            private(set) var calls = 0

            private func recordCall(_ nodes: [String: String]) {
                lock.withLock {
                    calls += 1
                    capturedNodes = nodes
                }
            }

            func translateNodes(_ nodes: [String: String], settings: TranslationSettings) async throws -> [String: String] {
                recordCall(nodes)
                return nodes.mapValues { "译:\($0)" }
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoPlain-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let provider = CountingEchoProvider()
        let pipeline = TranslationPipeline(provider: provider, cache: TranslationCache(directoryURL: tmpDir))

        let rawStr = [
            "Content-Type: text/plain; charset=\"UTF-8\"\r\n",
            "Hello there my friend,",
            "This is the second line wrapped at 72 columns.",
            "",
            "> Quoted line one",
            "> wrapped quote line two.",
            "-- ",
            "Alice Signature",
            ""
        ].joined(separator: "\r\n")
        let raw = Data(rawStr.utf8)

        let settings = TranslationSettings(isEnabled: true, targetLanguage: "zh-Hans", model: "mock-model")
        let first = await pipeline.process(rawMessageData: raw, settings: settings)
        guard case let .translated(data1, fromCache1) = first else {
            return XCTFail("Expected .translated")
        }
        XCTAssertFalse(fromCache1)
        // 连续行被合并为 2 个段落（正文 + 引用），签名未送翻
        XCTAssertEqual(provider.capturedNodes.count, 2)
        XCTAssertTrue(provider.capturedNodes.values.contains("Hello there my friend, This is the second line wrapped at 72 columns."))
        XCTAssertTrue(provider.capturedNodes.values.contains("Quoted line one wrapped quote line two."))

        let txt = try XCTUnwrap(MIMEParser.parse(data1)).decodedText()
        let translatedSection = txt.components(separatedBy: "--- 原文 ---")[0]
        XCTAssertFalse(translatedSection.contains("friend,\n\nThis"))
        XCTAssertTrue(translatedSection.contains("> 译:Quoted line one wrapped quote line two."))
        XCTAssertTrue(translatedSection.contains("Alice Signature"))

        let second = await pipeline.process(rawMessageData: raw, settings: settings)
        guard case let .translated(_, fromCache2) = second else {
            return XCTFail("Expected .translated from cache")
        }
        XCTAssertTrue(fromCache2)
        XCTAssertEqual(provider.calls, 1)
    }

    func testCoordinatorTimeoutWarmsCacheWithoutCancellationAndDeduplicates() async throws {
        final class SlowCountingProvider: TranslationProvider, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var calls = 0

            private func recordCall() {
                lock.withLock { calls += 1 }
            }

            func translateNodes(_ nodes: [String: String], settings: TranslationSettings) async throws -> [String: String] {
                recordCall()
                try await Task.sleep(nanoseconds: 250_000_000)
                return nodes.mapValues { "译:" + $0 }
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoCoord-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let provider = SlowCountingProvider()
        let pipeline = TranslationPipeline(provider: provider, cache: TranslationCache(directoryURL: tmpDir))
        let coordinator = TranslationCoordinator(pipeline: pipeline)

        let email = Data("Content-Type: text/html; charset=\"UTF-8\"\r\n\r\n<html><body><p>Hello world, please confirm your email address right now.</p></body></html>\r\n".utf8)
        let settings = TranslationSettings(isEnabled: true, targetLanguage: "zh-Hans", model: "mock-model")

        // 1. 两个并发同步调用在短超时 (50ms) 下均返回 nil，且后台任务不取消、仅发起 1 次请求
        let outcomes = await withTaskGroup(of: PipelineOutcome?.self) { group -> [PipelineOutcome?] in
            for _ in 0..<2 {
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global().async {
                            continuation.resume(returning: coordinator.processSync(rawMessageData: email, settings: settings, timeout: 0.05))
                        }
                    }
                }
            }
            var collected: [PipelineOutcome?] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }
        XCTAssertEqual(outcomes.count, 2)
        XCTAssertNil(outcomes[0])
        XCTAssertNil(outcomes[1])

        // 2. 等待后台任务完成后，再次调用应直接命中缓存，且 provider 总调用次数仍为 1
        try await Task.sleep(nanoseconds: 350_000_000)
        let cachedOutcome = coordinator.processSync(rawMessageData: email, settings: settings, timeout: 1.0)
        guard case let .translated(_, fromCache) = cachedOutcome else {
            return XCTFail("Expected cached .translated, got \(String(describing: cachedOutcome))")
        }
        XCTAssertTrue(fromCache)
        XCTAssertEqual(provider.calls, 1)
    }

    func testPartialChunkFailureReturnsTranslatedWithoutCaching() async throws {
        struct PartialProvider: TranslationProvider {
            func translateNodes(_ nodes: [String: String], settings: TranslationSettings) async throws -> [String: String] {
                throw TranslationClientError.partialFailure(
                    translated: ["0": "译:First", "1": "Second paragraph stays English."],
                    failedChunks: 1,
                    totalChunks: 2,
                    underlying: "HTTP 500"
                )
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoPartial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = TranslationCache(directoryURL: tmpDir)
        let pipeline = TranslationPipeline(provider: PartialProvider(), cache: cache)
        let email = Data("Content-Type: text/html; charset=\"UTF-8\"\r\n\r\n<html><body><p>First paragraph in English.</p><p>Second paragraph stays English.</p></body></html>\r\n".utf8)
        let settings = TranslationSettings(isEnabled: true, targetLanguage: "zh-Hans", model: "mock-model")

        let outcome = await pipeline.process(rawMessageData: email, settings: settings)
        guard case let .translated(data, fromCache) = outcome else {
            return XCTFail("Expected partial .translated")
        }
        XCTAssertFalse(fromCache)
        XCTAssertEqual(cache.stats().entryCount, 0)

        let html = try XCTUnwrap(MIMEParser.parse(data).flatMap(MIMEParser.findPrimaryHTMLPart)).decodedText()
        XCTAssertTrue(html.contains("译:First"))
        XCTAssertTrue(html.contains("Second paragraph stays English."))
    }

    func testOpenAIClientRetryPartialFailureAndIsLocalHost() async throws {
        XCTAssertTrue(OpenAIClient.isLocalHost(URL(string: "http://[::1]:11434/v1/chat/completions")!))
        XCTAssertTrue(OpenAIClient.isLocalHost(URL(string: "http://localhost:11434/v1/chat/completions")!))
        XCTAssertTrue(OpenAIClient.isLocalHost(URL(string: "http://127.0.0.1:11434/v1/chat/completions")!))
        XCTAssertFalse(OpenAIClient.isLocalHost(URL(string: "https://api.openai.com/v1/chat/completions")!))

        let client = OpenAIClient(maxCharsPerChunk: 30, maxConcurrency: 2, protocolClasses: [StubURLProtocol.self])
        let settings = TranslationSettings(baseURL: "https://mock.local/v1", apiKey: "sk-test", model: "m1", timeoutSeconds: 5)

        // 1. 429 (Retry-After: 0.05) 后自动重试并成功
        let lock = NSLock()
        var attempts = 0
        StubURLProtocol.setHandler { _ in
            lock.lock()
            attempts += 1
            let current = attempts
            lock.unlock()
            if current == 1 {
                return (429, ["Retry-After": "0.05"], Data("rate limited".utf8))
            }
            let payload = #"{"choices":[{"message":{"content":"{\"0\":\"你好\"}"}}]}"#
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
        let retried = try await client.translateNodes(["0": "Hello"], settings: settings)
        XCTAssertEqual(retried["0"], "你好")
        XCTAssertEqual(attempts, 2)

        // 2. 401 不可重试，只请求 1 次
        attempts = 0
        StubURLProtocol.setHandler { _ in
            lock.lock()
            attempts += 1
            lock.unlock()
            return (401, [:], Data("unauthorized".utf8))
        }
        do {
            _ = try await client.translateNodes(["0": "Hello"], settings: settings)
            XCTFail("Expected HTTP 401 error")
        } catch let TranslationClientError.httpError(code, _) {
            XCTAssertEqual(code, 401)
            XCTAssertEqual(attempts, 1)
        }

        // 3. 2 个分块中 1 个成功、1 个 400 -> 抛出 partialFailure 并保留成功块译文
        StubURLProtocol.setHandler { request in
            let bodyData = request.httpBody ?? {
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open()
                defer { stream.close() }
                var buf = [UInt8](repeating: 0, count: 4096)
                var out = Data()
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    out.append(buf, count: n)
                }
                return out
            }()
            let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
            if bodyStr.contains("FIRST_CHUNK_TEXT") {
                let ok = #"{"choices":[{"message":{"content":"{\"0\":\"第一段译文\"}"}}]}"#
                return (200, ["Content-Type": "application/json"], Data(ok.utf8))
            } else {
                return (400, [:], Data("bad request".utf8))
            }
        }
        do {
            _ = try await client.translateNodes([
                "0": "FIRST_CHUNK_TEXT_1234567890",
                "1": "SECOND_CHUNK_TEXT_1234567890"
            ], settings: settings)
            XCTFail("Expected partialFailure")
        } catch let TranslationClientError.partialFailure(translated, failed, total, _) {
            XCTAssertEqual(failed, 1)
            XCTAssertEqual(total, 2)
            XCTAssertEqual(translated["0"], "第一段译文")
            XCTAssertEqual(translated["1"], "SECOND_CHUNK_TEXT_1234567890")
        }
    }

    func testSettingsForwardCompatibleDecoding() throws {
        let minimalJSON = Data(#"{"apiKey":"sk-keep","model":"m1"}"#.utf8)
        let decoded = try JSONDecoder().decode(TranslationSettings.self, from: minimalJSON)
        XCTAssertEqual(decoded.apiKey, "sk-keep")
        XCTAssertEqual(decoded.model, "m1")
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertEqual(decoded.triggerMode, .automatic)
        XCTAssertEqual(decoded.targetLanguage, "zh-Hans")
        XCTAssertEqual(decoded.displayMode, .replaceWithToggle)
        XCTAssertEqual(decoded.timeoutSeconds, 15.0)

        let legacyDisabled = try JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"isEnabled":false,"apiKey":"sk-1"}"#.utf8))
        XCTAssertEqual(legacyDisabled.triggerMode, .disabled)
        XCTAssertFalse(legacyDisabled.isEnabled)
        XCTAssertEqual(legacyDisabled.apiKey, "sk-1")

        let legacyEnabled = try JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"isEnabled":true}"#.utf8))
        XCTAssertEqual(legacyEnabled.triggerMode, .automatic)

        let manualDecoded = try JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"triggerMode":"manual"}"#.utf8))
        XCTAssertEqual(manualDecoded.triggerMode, .manual)
        XCTAssertTrue(manualDecoded.isEnabled)
    }

    func testManualModeInspectTranslateAndCacheHit() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoManual-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = TranslationCache(directoryURL: tmpDir)
        let pipeline = TranslationPipeline(provider: MockTranslationProvider(shouldFail: false, mapping: [:]), cache: cache)
        let settings = TranslationSettings(triggerMode: .manual, targetLanguage: "zh-Hans", model: "mock-model")

        let email = Data("""
        Content-Type: text/html; charset="UTF-8"\r
        \r
        <html><body><p>Hello world, your invoice is ready to review today.</p></body></html>\r
        """.utf8)

        // 1. 初次检测不触发网络，返回待翻译 payload
        let firstCheck = pipeline.inspectForManualMode(rawMessageData: email, settings: settings)
        guard case let .needsManualTranslation(payload) = firstCheck else {
            return XCTFail("Expected .needsManualTranslation")
        }
        XCTAssertEqual(payload.detectedLanguage, "en")
        XCTAssertFalse(payload.segments.isEmpty)

        // 2. 点击「翻译此邮件」后执行翻译并写入缓存
        let (translatedSegments, fromCache) = try await pipeline.translateManualPayload(payload, settings: settings)
        XCTAssertFalse(fromCache)
        XCTAssertEqual(translatedSegments.count, payload.segments.count)
        XCTAssertTrue(translatedSegments[0].hasPrefix("译:"))

        // 3. 下次再打开这封邮件直接命中缓存原位展示
        let secondCheck = pipeline.inspectForManualMode(rawMessageData: email, settings: settings)
        guard case let .cachedInline(inlineData) = secondCheck else {
            return XCTFail("Expected .cachedInline on second open")
        }
        let html = try XCTUnwrap(MIMEParser.parse(inlineData).flatMap(MIMEParser.findPrimaryHTMLPart)).decodedText()
        XCTAssertTrue(html.contains("译:Hello world, your invoice is ready to review today."))
    }

    func testEndToEndPipelineCacheAndErrorFallback() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MailLingoPipeTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = TranslationCache(directoryURL: tmpDir)
        let settings = TranslationSettings(isEnabled: true, targetLanguage: "zh-Hans", model: "mock-model")

        let email = """
        From: news@example.com\r
        To: me@example.com\r
        Content-Type: text/html; charset="UTF-8"\r
        Content-Transfer-Encoding: 7bit\r
        \r
        <html><body><p>Hello world, your subscription is now active and ready to use.</p></body></html>
        """
        let emailData = Data(email.utf8)

        // 1. 首次翻译（未命中缓存）
        let okPipeline = TranslationPipeline(provider: MockTranslationProvider(shouldFail: false, mapping: [:]), cache: cache)
        let first = await okPipeline.process(rawMessageData: emailData, settings: settings)
        guard case let .translated(_, fromCache1) = first else {
            return XCTFail("Expected .translated")
        }
        XCTAssertFalse(fromCache1)

        // 2. 二次打开（命中缓存）
        let second = await okPipeline.process(rawMessageData: emailData, settings: settings)
        guard case let .translated(_, fromCache2) = second else {
            return XCTFail("Expected .translated from cache")
        }
        XCTAssertTrue(fromCache2)

        // 3. 超时降级（清缓存后模拟失败，应注入轻量错误横幅）
        cache.clearAll()
        let failPipeline = TranslationPipeline(provider: MockTranslationProvider(shouldFail: true, mapping: [:]), cache: cache)
        let fallback = await failPipeline.process(rawMessageData: emailData, settings: settings)
        guard case let .fallbackWithBanner(fallbackData, reason) = fallback else {
            return XCTFail("Expected .fallbackWithBanner")
        }
        XCTAssertTrue(reason.contains("超时"))
        let reparsed = try XCTUnwrap(MIMEParser.parse(fallbackData))
        let html = try XCTUnwrap(MIMEParser.findPrimaryHTMLPart(in: reparsed)).decodedText()
        XCTAssertTrue(html.contains("MailLingo 翻译未生效"))
        XCTAssertTrue(html.contains("Hello world, your subscription is now active"))
    }
}
