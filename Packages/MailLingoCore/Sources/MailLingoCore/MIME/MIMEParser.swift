import Foundation

public struct MIMEHeader: Equatable, Sendable {
    /// 头字段名；为空表示无法识别的原始行（原样保留）
    public var name: String
    /// 头字段值（折行之间以 `\n` 连接，序列化时按 part 的换行风格还原）
    public var rawValue: String

    public init(name: String, rawValue: String) {
        self.name = name
        self.rawValue = rawValue
    }

    /// 展开折行（CRLF/LF + 空白）后的单行头值
    public var unfoldedValue: String {
        rawValue
            .replacingOccurrences(of: "\r?\n[ \t]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func serialize(lineEnding: String = "\r\n") -> String {
        let value = rawValue
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: lineEnding)
        return name.isEmpty ? value : "\(name): \(value)"
    }
}

public final class MIMEPart {
    public var headers: [MIMEHeader] {
        didSet { headersModified = true }
    }
    public var lineEnding: String
    public var rawBody: Data {
        didSet { isModified = true }
    }
    public var preamble: Data
    public var epilogue: Data
    public var boundary: String?
    public var children: [MIMEPart]
    /// 正文是否被修改
    public var isModified: Bool
    /// 头部是否被修改（未修改时序列化原样输出原始头字节）
    public private(set) var headersModified: Bool = false

    /// 解析时记录的原始字节，用于未修改子树的逐字节无损回写
    internal var rawSource: Data?
    /// 原始头部区（含头/体之间的空行）
    internal var rawHeaderSection: Data?

    public init(
        headers: [MIMEHeader],
        lineEnding: String = "\r\n",
        rawBody: Data = Data(),
        preamble: Data = Data(),
        epilogue: Data = Data(),
        boundary: String? = nil,
        children: [MIMEPart] = [],
        isModified: Bool = false
    ) {
        self.headers = headers
        self.lineEnding = lineEnding
        self.rawBody = rawBody
        self.preamble = preamble
        self.epilogue = epilogue
        self.boundary = boundary
        self.children = children
        self.isModified = isModified
        self.headersModified = false
    }

    /// 当前节点或任意后代被修改过
    public var isSubtreeModified: Bool {
        isModified || headersModified || children.contains { $0.isSubtreeModified }
    }

    // MARK: - Header Helpers

    public func headerValue(named name: String) -> String? {
        headers.first(where: { !$0.name.isEmpty && $0.name.caseInsensitiveCompare(name) == .orderedSame })?.unfoldedValue
    }

    public var contentTypeRaw: String {
        headerValue(named: "Content-Type") ?? "text/plain; charset=\"us-ascii\""
    }

    public var mediaType: String {
        let base = contentTypeRaw.split(separator: ";", maxSplits: 1).first ?? ""
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var charset: String? {
        parameter(named: "charset", in: contentTypeRaw)
    }

    /// Content-Type 中的 format 参数（如 format=flowed）
    public var format: String? {
        parameter(named: "format", in: contentTypeRaw)?.lowercased()
    }

    public var delSp: Bool {
        parameter(named: "delsp", in: contentTypeRaw)?.lowercased() == "yes"
    }

    public var contentTransferEncoding: String? {
        headerValue(named: "Content-Transfer-Encoding")
    }

    public var contentDisposition: String? {
        headerValue(named: "Content-Disposition")
    }

    public var contentID: String? {
        headerValue(named: "Content-ID")
    }

    public var isAttachment: Bool {
        guard let disp = contentDisposition?.lowercased() else { return false }
        return disp.hasPrefix("attachment")
    }

    public var isMultipart: Bool {
        mediaType.hasPrefix("multipart/")
    }

    public func decodedText() -> String {
        let decodedBytes = MIMEEncoding.decodeTransferEncoding(rawBody, encoding: contentTransferEncoding)
        return MIMEEncoding.decodeText(decodedBytes, charset: charset)
    }

    /// 以 UTF-8 + Base64 替换当前文本/HTML 子段正文并更新头
    public func replaceTextBody(_ newText: String, mediaType overrideMediaType: String? = nil) {
        let targetType = overrideMediaType ?? self.mediaType
        let utf8Data = Data(newText.utf8)
        self.rawBody = MIMEEncoding.encodeBase64(utf8Data)
        self.setHeader(name: "Content-Type", value: "\(targetType); charset=\"UTF-8\"")
        self.setHeader(name: "Content-Transfer-Encoding", value: "base64")
        self.isModified = true
    }

    public func setHeader(name: String, value: String) {
        if let idx = headers.firstIndex(where: { !$0.name.isEmpty && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            headers[idx].rawValue = value
        } else {
            headers.append(MIMEHeader(name: name, rawValue: value))
        }
    }

    private func parameter(named paramName: String, in headerValue: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: paramName)
        let pattern = "(?i)(?:;|\\s)\(escaped)\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: headerValue, range: NSRange(headerValue.startIndex..., in: headerValue)) else {
            return nil
        }
        if match.range(at: 1).location != NSNotFound, let r = Range(match.range(at: 1), in: headerValue) {
            return String(headerValue[r])
        }
        if match.range(at: 2).location != NSNotFound, let r = Range(match.range(at: 2), in: headerValue) {
            return String(headerValue[r])
        }
        return nil
    }
}

public enum MIMEParser {
    private static let protectedMediaTypes: Set<String> = [
        "application/pkcs7-mime",
        "application/x-pkcs7-mime",
        "multipart/encrypted",
        "application/pgp-encrypted",
        "multipart/signed"
    ]

    /// 最大嵌套深度；超过后该子树按叶子节点原样保留（不丢弃）
    private static let maxDepth = 12

    /// 解析完整 RFC 822 / MIME 邮件树
    public static func parse(_ rawData: Data) -> MIMEPart? {
        guard !rawData.isEmpty else { return nil }
        return parsePart(Data(rawData), depth: 0)
    }

    /// 递归检测邮件是否包含 S/MIME 或 PGP 加密/签名类型（命中时必须原样透传）
    public static func isProtectedEncryptedOrSigned(_ part: MIMEPart) -> Bool {
        if protectedMediaTypes.contains(part.mediaType) {
            return true
        }
        return part.children.contains { isProtectedEncryptedOrSigned($0) }
    }

    /// 查找主展示 HTML 子段（跳过附件）
    public static func findPrimaryHTMLPart(in part: MIMEPart) -> MIMEPart? {
        findPrimaryPart(in: part, mediaType: "text/html")
    }

    /// 查找主展示纯文本子段（跳过附件）
    public static func findPrimaryPlainTextPart(in part: MIMEPart) -> MIMEPart? {
        findPrimaryPart(in: part, mediaType: "text/plain")
    }

    private static func findPrimaryPart(in part: MIMEPart, mediaType: String) -> MIMEPart? {
        if !part.isMultipart {
            return (part.mediaType == mediaType && !part.isAttachment) ? part : nil
        }
        for child in part.children {
            if let found = findPrimaryPart(in: child, mediaType: mediaType) {
                return found
            }
        }
        return nil
    }

    /// 将修改后的 MIME 树重组回 RFC 822 Data：未修改子树逐字节原样输出
    public static func serialize(_ part: MIMEPart) -> Data {
        if !part.isSubtreeModified, let raw = part.rawSource {
            return raw
        }

        var out = Data()
        let nl = part.lineEnding
        let nlData = Data(nl.utf8)

        if !part.headersModified, let rawHeaders = part.rawHeaderSection {
            out.append(rawHeaders)
        } else if part.headers.isEmpty {
            out.append(nlData)
        } else {
            let headerBlock = part.headers.map { $0.serialize(lineEnding: nl) }.joined(separator: nl)
            // ISO-8859-1 与解析时对称，保证原始 8-bit 头字节逐字节还原
            out.append(headerBlock.data(using: .isoLatin1) ?? Data(headerBlock.utf8))
            out.append(nlData)
            out.append(nlData)
        }

        if part.isMultipart, let boundary = part.boundary, !part.children.isEmpty {
            out.append(part.preamble)
            let delim = Data("--\(boundary)".utf8)
            for child in part.children {
                out.append(delim)
                out.append(nlData)
                out.append(serialize(child))
                // 解析时恰好剥离了下一个分隔线前的一个换行，这里对称补回
                out.append(nlData)
            }
            out.append(Data("--\(boundary)--".utf8))
            out.append(part.epilogue)
        } else {
            out.append(part.rawBody)
        }

        return out
    }

    // MARK: - Internal Recursive Parser

    private static func parsePart(_ data: Data, depth: Int) -> MIMEPart {
        let (headerData, headerSection, lineEnding, bodyData) = splitHeaderAndBody(data)

        let headers = parseHeaders(headerData)
        let part = MIMEPart(headers: headers, lineEnding: lineEnding, rawBody: bodyData)

        if depth < maxDepth, part.isMultipart, let boundary = extractBoundary(from: part.contentTypeRaw) {
            let (preamble, rawChildren, epilogue) = splitMultipartBody(bodyData, boundary: boundary)
            if !rawChildren.isEmpty {
                part.boundary = boundary
                part.preamble = preamble
                part.epilogue = epilogue
                part.children = rawChildren.map { parsePart($0, depth: depth + 1) }
            }
        }

        part.rawSource = data
        part.rawHeaderSection = headerSection
        part.isModified = false
        part.resetHeadersModified()
        return part
    }

    /// 返回 (头部字节, 含空行的头部区字节, 换行风格, 正文字节)
    private static func splitHeaderAndBody(_ data: Data) -> (Data, Data, String, Data) {
        let bytes = [UInt8](data)

        // 无头子段：以空行开头（RFC 2046 允许，默认 text/plain; charset=us-ascii）
        if bytes.starts(with: [0x0D, 0x0A]) {
            return (Data(), Data(bytes[0..<2]), "\r\n", Data(bytes[2...]))
        }
        if bytes.first == 0x0A {
            return (Data(), Data(bytes[0..<1]), "\n", Data(bytes[1...]))
        }

        // 找第一个空行
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A {
                if i + 1 < bytes.count, bytes[i + 1] == 0x0A {
                    let crlf = i > 0 && bytes[i - 1] == 0x0D
                    let headerEnd = crlf ? i - 1 : i
                    return (Data(bytes[0..<headerEnd]), Data(bytes[0...(i + 1)]), crlf ? "\r\n" : "\n", Data(bytes[(i + 2)...]))
                }
                if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A {
                    let crlf = i > 0 && bytes[i - 1] == 0x0D
                    let headerEnd = crlf ? i - 1 : i
                    return (Data(bytes[0..<headerEnd]), Data(bytes[0...(i + 2)]), "\r\n", Data(bytes[(i + 3)...]))
                }
            }
            i += 1
        }

        // 没有空行：若首行形如头字段，则视为只有头部、正文为空；否则视为无头纯正文
        let lineEnding = bytes.contains(0x0D) ? "\r\n" : "\n"
        if looksLikeHeaderLine(bytes) {
            return (data, data, lineEnding, Data())
        }
        return (Data(), Data(), lineEnding, data)
    }

    private static func looksLikeHeaderLine(_ bytes: [UInt8]) -> Bool {
        for b in bytes {
            if b == 0x3A { return true }                                   // ':'
            if b <= 0x20 || b >= 0x7F { return false }                     // 头字段名不允许空白/控制/非 ASCII
        }
        return false
    }

    private static func parseHeaders(_ headerData: Data) -> [MIMEHeader] {
        guard !headerData.isEmpty,
              let text = String(data: headerData, encoding: .isoLatin1) else { return [] }
        let normalizedLines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)

        var headers: [MIMEHeader] = []
        for rawLine in normalizedLines {
            let line = String(rawLine)
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !headers.isEmpty {
                headers[headers.count - 1].rawValue += "\n" + line
            } else if let colonIdx = line.firstIndex(of: ":"),
                      case let name = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces),
                      !name.isEmpty, !name.contains(where: { $0 == " " || $0 == "\t" }) {
                var value = String(line[line.index(after: colonIdx)...])
                if value.hasPrefix(" ") {
                    value.removeFirst()
                }
                headers.append(MIMEHeader(name: name, rawValue: value))
            } else if !line.isEmpty {
                // 无法识别的行（如 mbox "From " 行）原样保留
                headers.append(MIMEHeader(name: "", rawValue: line))
            }
        }
        return headers
    }

    private static func extractBoundary(from contentType: String) -> String? {
        let pattern = #"(?i)(?:^|[;\s])boundary\s*=\s*(?:"([^"]+)"|([^;\s\r\n]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: contentType, range: NSRange(contentType.startIndex..., in: contentType)) else {
            return nil
        }
        if match.range(at: 1).location != NSNotFound, let r = Range(match.range(at: 1), in: contentType) {
            return String(contentType[r])
        }
        if match.range(at: 2).location != NSNotFound, let r = Range(match.range(at: 2), in: contentType) {
            return String(contentType[r])
        }
        return nil
    }

    private static func splitMultipartBody(_ body: Data, boundary: String) -> (Data, [Data], Data) {
        let bytes = [UInt8](body)
        let marker = [UInt8]("--\(boundary)".utf8)

        struct Marker {
            let start: Int        // "--boundary" 起始位置
            let lineEnd: Int      // 分隔线（含行尾换行）之后的位置
            let isClosing: Bool
            let closeEnd: Int     // 关闭标记 "--" 之后的位置
        }

        var markers: [Marker] = []
        var i = 0
        while i + marker.count <= bytes.count {
            let atLineStart = i == 0 || bytes[i - 1] == 0x0A
            guard atLineStart, bytes[i] == 0x2D, Array(bytes[i..<(i + marker.count)]) == marker else {
                i += 1
                continue
            }
            var j = i + marker.count
            var isClosing = false
            if j + 2 <= bytes.count, bytes[j] == 0x2D, bytes[j + 1] == 0x2D {
                isClosing = true
                j += 2
            }
            let closeEnd = j
            // 分隔线后只允许 transport padding（空格/Tab）再接换行或结尾，否则只是前缀相同的其他 boundary
            while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 {
                j += 1
            }
            var valid = false
            if j == bytes.count {
                valid = true
            } else if bytes[j] == 0x0A {
                j += 1
                valid = true
            } else if bytes[j] == 0x0D, j + 1 < bytes.count, bytes[j + 1] == 0x0A {
                j += 2
                valid = true
            } else if bytes[j] == 0x0D, j + 1 == bytes.count {
                j += 1
                valid = true
            }
            guard valid else {
                i += 1
                continue
            }
            markers.append(Marker(start: i, lineEnd: j, isClosing: isClosing, closeEnd: closeEnd))
            if isClosing { break }
            i = j
        }

        guard let first = markers.first, !first.isClosing else {
            return (body, [], Data())
        }

        let preamble = Data(bytes[0..<first.start])
        var parts: [Data] = []
        var epilogue = Data()

        for idx in 0..<markers.count {
            let current = markers[idx]
            if current.isClosing {
                epilogue = Data(bytes[current.closeEnd...])
                break
            }
            let partStart = current.lineEnd
            let nextStart = idx + 1 < markers.count ? markers[idx + 1].start : bytes.count
            // 去掉属于下一个分隔线的单个换行
            var partEnd = nextStart
            if idx + 1 < markers.count, partEnd > partStart, bytes[partEnd - 1] == 0x0A {
                partEnd -= 1
                if partEnd > partStart, bytes[partEnd - 1] == 0x0D {
                    partEnd -= 1
                }
            }
            if partStart <= partEnd {
                parts.append(Data(bytes[partStart..<partEnd]))
            }
            if idx + 1 == markers.count {
                // 缺少关闭标记：最后一段视为正文直到结尾，无 epilogue
                break
            }
        }

        return (preamble, parts, epilogue)
    }
}

extension MIMEPart {
    fileprivate func resetHeadersModified() {
        headersModified = false
    }
}
