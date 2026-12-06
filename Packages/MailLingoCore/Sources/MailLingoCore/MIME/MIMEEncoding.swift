import Foundation
import CoreFoundation

public enum MIMEEncoding {
    /// 根据 Content-Transfer-Encoding 解码字节流
    public static func decodeTransferEncoding(_ data: Data, encoding: String?) -> Data {
        let normalized = (encoding ?? "7bit").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "base64":
            return decodeBase64(data)
        case "quoted-printable":
            return decodeQuotedPrintable(data)
        default:
            return data
        }
    }

    /// 将字节流编码为 76 字符 CRLF 折行的 Base64 Data
    public static func encodeBase64(_ data: Data) -> Data {
        let encoded = data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data(encoded.utf8)
    }

    /// 宽松 Base64 解码：忽略换行、空格与非 Base64 噪点；整体失败时逐行解码（兼容中途带 padding 的拼接流）。
    /// 无法解码时返回空 Data，避免把 Base64 密文当成正文送去翻译。
    public static func decodeBase64(_ data: Data) -> Data {
        guard let raw = String(data: data, encoding: .isoLatin1) else {
            return Data()
        }
        if let decoded = decodeBase64Chunk(raw, lenient: false) {
            return decoded
        }
        var out = Data()
        var decodedAny = false
        for line in raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            if let chunk = decodeBase64Chunk(String(line), lenient: true) {
                out.append(chunk)
                decodedAny = true
            }
        }
        return decodedAny ? out : Data()
    }

    private static func decodeBase64Chunk(_ raw: String, lenient: Bool) -> Data? {
        var sanitized = ""
        sanitized.reserveCapacity(raw.utf8.count)
        for byte in raw.utf8 {
            if byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A {
                continue
            }
            let isValidBase64Byte =
                (byte >= 0x41 && byte <= 0x5A) || // 'A'-'Z'
                (byte >= 0x61 && byte <= 0x7A) || // 'a'-'z'
                (byte >= 0x30 && byte <= 0x39) || // '0'-'9'
                byte == 0x2B || byte == 0x2F || byte == 0x3D // '+', '/', '='
            guard isValidBase64Byte else { return nil }
            sanitized.append(Character(UnicodeScalar(byte)))
        }
        guard !sanitized.isEmpty else { return nil }
        if let decoded = Data(base64Encoded: sanitized) {
            return decoded
        }
        guard lenient else { return nil }
        // 去掉多余 padding 后补齐重试
        let stripped = sanitized.replacingOccurrences(of: "=", with: "")
        guard !stripped.isEmpty else { return nil }
        let remainder = stripped.count % 4
        guard remainder != 1 else { return nil }
        let padded = stripped + String(repeating: "=", count: (4 - remainder) % 4)
        return Data(base64Encoded: padded)
    }

    /// RFC 2045 Quoted-Printable 解码（支持软换行 =\r\n / =\n、软换行前的尾随空白及 =XX 字节序列）
    public static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)

        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x3D { // '='
                // 软换行：'=' 后可跟若干空格/Tab（传输中添加的尾随空白），再接 CRLF / LF / 结尾
                var j = i + 1
                while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 {
                    j += 1
                }
                if j == bytes.count {
                    i = j
                    continue
                }
                if bytes[j] == 0x0A {
                    i = j + 1
                    continue
                }
                if bytes[j] == 0x0D, j + 1 < bytes.count, bytes[j + 1] == 0x0A {
                    i = j + 2
                    continue
                }
                if i + 2 < bytes.count,
                   let hi = hexValue(bytes[i + 1]),
                   let lo = hexValue(bytes[i + 2]) {
                    out.append((hi << 4) | lo)
                    i += 3
                    continue
                }
            }
            out.append(b)
            i += 1
        }
        return Data(out)
    }

    /// 将原始字节按指定 IANA 字符集（UTF-8、ISO-8859-1、GBK、GB18030、Shift_JIS 等）解码为 Swift String
    public static func decodeText(_ data: Data, charset: String?) -> String {
        if let charsetName = charset?.trimmingCharacters(in: .whitespacesAndNewlines),
           !charsetName.isEmpty {
            let lowered = charsetName.lowercased()
            if lowered == "utf-8" || lowered == "utf8" {
                if let s = String(data: data, encoding: .utf8) { return s }
            }
            if lowered == "gb2312" || lowered == "gbk" || lowered == "gb18030" {
                let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
                if let s = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) {
                    return s
                }
            }
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(charsetName as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let s = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return s
                }
            }
        }

        // 回退顺序：UTF-8 -> GB18030 -> Windows-1252 -> ISO-8859-1
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gb = String(data: data, encoding: gbEnc) {
            return gb
        }
        if let win = String(data: data, encoding: .windowsCP1252) {
            return win
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30         // '0'-'9'
        case 0x41...0x46: return byte - 0x41 + 10    // 'A'-'F'
        case 0x61...0x66: return byte - 0x61 + 10    // 'a'-'f'
        default: return nil
        }
    }
}
