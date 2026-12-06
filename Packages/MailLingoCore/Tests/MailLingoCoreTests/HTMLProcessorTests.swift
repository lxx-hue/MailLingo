import XCTest
@testable import MailLingoCore

final class HTMLProcessorTests: XCTestCase {
    func testExtractionSkipsNonTranslatableAndPreservesStructure() throws {
        let html = """
        <html>
        <head>
            <style>.btn { color: red; }</style>
            <script>alert('ignore me');</script>
        </head>
        <body>
            <table width="100%">
                <tr>
                    <td>
                        <h2>Welcome to MailLingo</h2>
                        <p>Your order <code>#ORD-9921</code> total is <span>$129.00</span>.</p>
                        <pre>let x = 42;</pre>
                        <p>Visit <a href="https://example.com/order?id=1" class="btn">Track Your Package</a> or email support@example.com.</p>
                        <p>https://example.com/raw-link</p>
                        <img src="cid:hero-img" alt="Banner" />
                    </td>
                </tr>
            </table>
        </body>
        </html>
        """

        let extracted = try HTMLProcessor.extract(from: html)
        let values = Array(extracted.textMap.values)

        XCTAssertTrue(values.contains("Welcome to MailLingo"))
        XCTAssertTrue(values.contains("Track Your Package"))

        // 严格跳过 style, script, code, pre, 纯金额, 纯 URL, 纯邮箱
        XCTAssertFalse(values.contains(where: { $0.contains(".btn") }))
        XCTAssertFalse(values.contains(where: { $0.contains("alert") }))
        XCTAssertFalse(values.contains(where: { $0.contains("#ORD-9921") }))
        XCTAssertFalse(values.contains(where: { $0.contains("let x = 42") }))
        XCTAssertFalse(values.contains("$129.00"))
        XCTAssertFalse(values.contains("https://example.com/raw-link"))

        var mockTranslations: [String: String] = [:]
        for (k, v) in extracted.textMap {
            if v == "Welcome to MailLingo" {
                mockTranslations[k] = "欢迎使用 MailLingo"
            } else if v == "Track Your Package" {
                mockTranslations[k] = "追踪您的包裹"
            } else {
                mockTranslations[k] = "[译]\(v)"
            }
        }

        let translatedBody = try HTMLProcessor.applyTranslations(
            mockTranslations,
            to: extracted,
            mode: .replaceWithToggle
        )

        XCTAssertTrue(translatedBody.contains("欢迎使用 MailLingo"))
        XCTAssertTrue(translatedBody.contains("追踪您的包裹"))
        XCTAssertTrue(translatedBody.contains("href=\"https://example.com/order?id=1\""))
        XCTAssertTrue(translatedBody.contains("src=\"cid:hero-img\""))
        XCTAssertTrue(translatedBody.contains("<code>#ORD-9921</code>"))
        XCTAssertTrue(translatedBody.contains("<pre>let x = 42;</pre>"))

        // 验证纯 CSS 横幅渲染不包含任何 <script>，不展示模型名称，且符合 @Kubai087 动效规范（Grid 展开 + spring linear() + 减动效）
        let rendered = BannerRenderer.renderTranslatedDocument(
            originalHTML: html,
            translatedBodyHTML: translatedBody,
            modelName: "gpt-4o-mini",
            displayMode: .replaceWithToggle,
            fromCache: false
        )
        XCTAssertTrue(rendered.contains("type=\"checkbox\""))
        XCTAssertTrue(rendered.contains("prefers-color-scheme: dark"))
        XCTAssertTrue(rendered.contains("prefers-reduced-motion"))
        XCTAssertTrue(rendered.contains("grid-template-rows"))
        XCTAssertTrue(rendered.contains("linear("))
        XCTAssertTrue(rendered.contains("ml-banner-clip-"))
        XCTAssertFalse(rendered.contains("gpt-4o-mini"))
        XCTAssertTrue(rendered.contains("已翻译"))
        XCTAssertTrue(rendered.contains("查看原文"))

        // 验证手动模式纯 CSS + SVG `libraries.dev/orbs` working 思考球加载条（无新增 <script>，24 颗运动粒子 + 192 个轨道点，不展示模型名称）
        let cleanHTML = "<html><body><p>Welcome to MailLingo</p></body></html>"
        let loadingHTML = BannerRenderer.renderTranslatingDocument(originalHTML: cleanHTML, modelName: "deepseek-flash")
        XCTAssertFalse(loadingHTML.lowercased().contains("<script"))
        XCTAssertTrue(loadingHTML.contains("@keyframes"))
        XCTAssertTrue(loadingHTML.contains("ml-load-clip-"))
        XCTAssertTrue(loadingHTML.contains("grid-template-rows"))
        XCTAssertTrue(loadingHTML.contains("linear("))
        XCTAssertTrue(loadingHTML.contains("ml-orb-"))
        XCTAssertFalse(loadingHTML.contains("ml-pill-"))
        XCTAssertFalse(loadingHTML.contains("ml-dot-active-"))
        XCTAssertFalse(loadingHTML.contains("deepseek-flash"))
        XCTAssertTrue(loadingHTML.contains("正在翻译..."))
        XCTAssertTrue(loadingHTML.contains("Welcome to MailLingo"))
        let ghostDotCount = loadingHTML.components(separatedBy: "<circle class=\"ml-og-").count - 1
        let particleCount = loadingHTML.components(separatedBy: "<circle class=\"ml-op-").count - 1
        XCTAssertEqual(ghostDotCount, 192)
        XCTAssertEqual(particleCount, 24)

        let rawEmail = Data("Content-Type: text/html; charset=\"UTF-8\"\r\n\r\n\(cleanHTML)".utf8)
        let pipeline = TranslationPipeline()
        let loadingData = try XCTUnwrap(pipeline.renderManualTranslatingDocument(rawMessageData: rawEmail, modelName: "deepseek-flash"))
        let reparsed = try XCTUnwrap(MIMEParser.parse(loadingData).flatMap(MIMEParser.findPrimaryHTMLPart)).decodedText()
        XCTAssertFalse(reparsed.contains("deepseek-flash"))
        XCTAssertTrue(reparsed.contains("正在翻译..."))

        // 验证纯文本加载提示与错误横幅均不展示模型名称且含平滑动画
        let rawPlainEmail = Data("Content-Type: text/plain; charset=\"UTF-8\"\r\n\r\nHello world".utf8)
        let plainLoadingData = try XCTUnwrap(pipeline.renderManualTranslatingDocument(rawMessageData: rawPlainEmail, modelName: "deepseek-flash"))
        let plainReparsed = try XCTUnwrap(MIMEParser.parse(plainLoadingData).flatMap(MIMEParser.findPrimaryPlainTextPart)).decodedText()
        XCTAssertFalse(plainReparsed.contains("deepseek-flash"))
        XCTAssertTrue(plainReparsed.contains("[MailLingo 正在翻译...]"))

        let errHTML = BannerRenderer.renderErrorFallbackDocument(originalHTML: cleanHTML, reason: "超时")
        XCTAssertTrue(errHTML.contains("ml-err-slot-"))
        XCTAssertTrue(errHTML.contains("ml-err-clip-"))
        XCTAssertTrue(errHTML.contains("grid-template-rows"))
        XCTAssertTrue(errHTML.contains("linear("))
        XCTAssertTrue(errHTML.contains("prefers-reduced-motion"))
    }
}
