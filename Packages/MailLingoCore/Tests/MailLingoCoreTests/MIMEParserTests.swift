import Foundation
import XCTest
@testable import MailLingoCore

final class MIMEParserTests: XCTestCase {
    func testNestedMultipartPreservesCIDImageAndAttachment() throws {
        let htmlContent = "<html><body><h1>Order Confirmed</h1><img src=\"cid:logo@maillingo\" /><p>Thank you.</p></body></html>"
        let qpHTML = "<html><body><h1>Order Con=\r\nfirmed</h1><img src=3D\"cid:logo@maillingo\" /><p>Thank you.</p></body></html>"
        let fakeImageBase64 = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]).base64EncodedString()
        let fakePDFBase64 = Data("%PDF-1.4 fake invoice".utf8).base64EncodedString()

        let rawEmail = """
        From: shop@example.com\r
        To: user@example.com\r
        Subject: Your Order\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="MIXED_B"\r
        \r
        --MIXED_B\r
        Content-Type: multipart/related; boundary="RELATED_B"\r
        \r
        --RELATED_B\r
        Content-Type: multipart/alternative; boundary="ALT_B"\r
        \r
        --ALT_B\r
        Content-Type: text/plain; charset="UTF-8"\r
        Content-Transfer-Encoding: 7bit\r
        \r
        Order Confirmed. Thank you.\r
        --ALT_B\r
        Content-Type: text/html; charset="UTF-8"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        \(qpHTML)\r
        --ALT_B--\r
        --RELATED_B\r
        Content-Type: image/png; name="logo.png"\r
        Content-Transfer-Encoding: base64\r
        Content-ID: <logo@maillingo>\r
        Content-Disposition: inline; filename="logo.png"\r
        \r
        \(fakeImageBase64)\r
        --RELATED_B--\r
        --MIXED_B\r
        Content-Type: application/pdf; name="invoice.pdf"\r
        Content-Transfer-Encoding: base64\r
        Content-Disposition: attachment; filename="invoice.pdf"\r
        \r
        \(fakePDFBase64)\r
        --MIXED_B--\r
        """

        let rawData = Data(rawEmail.utf8)
        let root = try XCTUnwrap(MIMEParser.parse(rawData))
        XCTAssertFalse(MIMEParser.isProtectedEncryptedOrSigned(root))

        let htmlPart = try XCTUnwrap(MIMEParser.findPrimaryHTMLPart(in: root))
        XCTAssertEqual(htmlPart.decodedText(), htmlContent)

        // 修改 HTML 并无损重组
        htmlPart.replaceTextBody("<html><body><h1>订单已确认</h1><img src=\"cid:logo@maillingo\" /></body></html>")
        let serialized = MIMEParser.serialize(root)

        // 重新解析验证内嵌图片、附件与新 HTML 均完好
        let reparsed = try XCTUnwrap(MIMEParser.parse(serialized))
        let reparsedHTML = try XCTUnwrap(MIMEParser.findPrimaryHTMLPart(in: reparsed))
        XCTAssertTrue(reparsedHTML.decodedText().contains("订单已确认"))
        XCTAssertTrue(reparsedHTML.decodedText().contains("cid:logo@maillingo"))
        XCTAssertEqual(reparsedHTML.charset?.uppercased(), "UTF-8")
        XCTAssertEqual(reparsedHTML.contentTransferEncoding?.lowercased(), "base64")

        let serializedStr = String(data: serialized, encoding: .utf8) ?? ""
        XCTAssertTrue(serializedStr.contains(fakeImageBase64))
        XCTAssertTrue(serializedStr.contains(fakePDFBase64))
        XCTAssertTrue(serializedStr.contains("Content-ID: <logo@maillingo>"))
    }

    func testEncryptedSMIMEAndPGPAreDetectedForPassthrough() throws {
        let smimeEmail = """
        From: alice@example.com\r
        To: bob@example.com\r
        Content-Type: application/pkcs7-mime; smime-type=enveloped-data\r
        Content-Transfer-Encoding: base64\r
        \r
        MIIBFAKEENCRYPTEDPAYLOAD==\r
        """
        let smimeRoot = try XCTUnwrap(MIMEParser.parse(Data(smimeEmail.utf8)))
        XCTAssertTrue(MIMEParser.isProtectedEncryptedOrSigned(smimeRoot))

        let pgpEmail = """
        From: alice@example.com\r
        To: bob@example.com\r
        Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="PGP_B"\r
        \r
        --PGP_B\r
        Content-Type: application/pgp-encrypted\r
        \r
        Version: 1\r
        --PGP_B\r
        Content-Type: application/octet-stream\r
        \r
        -----BEGIN PGP MESSAGE-----\r
        --PGP_B--\r
        """
        let pgpRoot = try XCTUnwrap(MIMEParser.parse(Data(pgpEmail.utf8)))
        XCTAssertTrue(MIMEParser.isProtectedEncryptedOrSigned(pgpRoot))
    }

    func testGBKAndISO88591CharsetDecoding() {
        // ISO-8859-1: "Café"
        let latinBytes = Data([0x43, 0x61, 0x66, 0xE9])
        XCTAssertEqual(MIMEEncoding.decodeText(latinBytes, charset: "ISO-8859-1"), "Café")

        // GBK: "你好" -> C4 E3 BA C3
        let gbkBytes = Data([0xC4, 0xE3, 0xBA, 0xC3])
        XCTAssertEqual(MIMEEncoding.decodeText(gbkBytes, charset: "GBK"), "你好")
    }

    func testRawUTF8HeaderRoundTripsByteForByte() throws {
        let raw = Data("Subject: 你好\r\nContent-Type: text/plain; charset=\"UTF-8\"\r\n\r\nhello\r\n".utf8)
        let root = try XCTUnwrap(MIMEParser.parse(raw))
        XCTAssertEqual(MIMEParser.serialize(root), raw)

        // 修改 HTML 子段时，根部原始 UTF-8 头与未修改附件仍保持逐字节一致
        let attachmentPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF, 0xFE])
        let mixed = Data((
            "Subject: 你好世界\r\n" +
            "Content-Type: multipart/mixed; boundary=\"B\"\r\n\r\n" +
            "--B\r\nContent-Type: text/html; charset=\"UTF-8\"\r\n\r\n<p>Hi</p>\r\n" +
            "--B\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment\r\n\r\n"
        ).utf8) + attachmentPayload + Data("\r\n--B--\r\n".utf8)

        let mixedRoot = try XCTUnwrap(MIMEParser.parse(mixed))
        let htmlPart = try XCTUnwrap(MIMEParser.findPrimaryHTMLPart(in: mixedRoot))
        htmlPart.replaceTextBody("<p>你好</p>")
        let serialized = MIMEParser.serialize(mixedRoot)

        XCTAssertTrue(serialized.starts(with: Data("Subject: 你好世界\r\nContent-Type: multipart/mixed; boundary=\"B\"\r\n\r\n".utf8)))
        XCTAssertNotNil(serialized.range(of: attachmentPayload))
    }

    func testHeaderlessPartPreservesBody() throws {
        let raw = Data("Content-Type: multipart/mixed; boundary=\"B\"\r\n\r\n--B\r\n\r\nLine one\r\n\r\nX-Fake: yes\r\n--B--\r\n".utf8)
        let root = try XCTUnwrap(MIMEParser.parse(raw))
        let child = try XCTUnwrap(root.children.first)
        XCTAssertTrue(child.headers.isEmpty)
        XCTAssertEqual(child.decodedText(), "Line one\r\n\r\nX-Fake: yes")
    }

    func testOuterBoundaryPrefixDoesNotSplitInnerMultipart() throws {
        let raw = """
        Content-Type: multipart/mixed; boundary="B"\r
        \r
        --B\r
        Content-Type: multipart/alternative; boundary="B_inner"\r
        \r
        --B_inner\r
        Content-Type: text/plain\r
        \r
        hi\r
        --B_inner\r
        Content-Type: text/html\r
        \r
        <p>hi</p>\r
        --B_inner--\r
        --B\r
        Content-Type: application/pdf\r
        Content-Disposition: attachment\r
        \r
        JVBERi0=\r
        --B--\r
        """
        let root = try XCTUnwrap(MIMEParser.parse(Data(raw.utf8)))
        XCTAssertEqual(root.children.count, 2)
        XCTAssertEqual(root.children.first?.mediaType, "multipart/alternative")
        XCTAssertEqual(root.children.first?.children.count, 2)
        XCTAssertEqual(root.children.last?.mediaType, "application/pdf")
    }

    func testDeepNestingBeyondLimitPreservesInnermostPayload() throws {
        var payload = "Content-Type: text/plain\r\n\r\ndeep body"
        for level in (0..<14).reversed() {
            let b = "L\(level)"
            payload = "Content-Type: multipart/mixed; boundary=\"\(b)\"\r\n\r\n--\(b)\r\n\(payload)\r\n--\(b)--\r\n"
        }
        let raw = Data(payload.utf8)
        let root = try XCTUnwrap(MIMEParser.parse(raw))
        let serialized = MIMEParser.serialize(root)
        XCTAssertEqual(serialized, raw)
        let serializedStr = String(data: serialized, encoding: .utf8) ?? ""
        XCTAssertTrue(serializedStr.contains("deep body"))
    }

    func testQPSoftNewlineWithTrailingSpacesAndCorruptBase64() {
        let qp = Data("Hello=  \r\n World=09!".utf8)
        XCTAssertEqual(String(data: MIMEEncoding.decodeQuotedPrintable(qp), encoding: .utf8), "Hello World\t!")

        let badBase64 = Data("not!valid@base64###".utf8)
        XCTAssertTrue(MIMEEncoding.decodeBase64(badBase64).isEmpty)
    }
}
