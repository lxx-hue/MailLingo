import Foundation
import SwiftSoup

public struct ExtractedHTMLDocument {
    public let document: Document
    public let originalHTML: String
    /// 按顺序分配的 "0", "1", "2"... 索引到原始可见文本的映射（已去除首尾空白）
    public let textMap: [String: String]
    internal let entries: [NodeEntry]

    internal struct NodeEntry {
        let key: String
        let node: TextNode
        let leadingWhitespace: String
        let coreText: String
        let trailingWhitespace: String
    }
}

public enum HTMLProcessor {
    private static let skippedTags: Set<String> = [
        "style", "script", "pre", "code", "noscript", "svg", "textarea", "title", "head"
    ]

    /// 解析 HTML DOM，按顺序提取可见文本节点，跳过 style/script/pre/code/纯数字/符号/URL/邮箱
    public static func extract(from html: String) throws -> ExtractedHTMLDocument {
        let doc = try SwiftSoup.parse(html)
        doc.outputSettings().prettyPrint(pretty: false)

        var entries: [ExtractedHTMLDocument.NodeEntry] = []
        var textMap: [String: String] = [:]

        let root: Node = doc.body() ?? doc
        collectTextNodes(from: root, entries: &entries, textMap: &textMap)

        return ExtractedHTMLDocument(
            document: doc,
            originalHTML: html,
            textMap: textMap,
            entries: entries
        )
    }

    /// 按索引一对一精确回填译文，完整保留原 DOM、CSS、表格、按钮与 <a> 超链接结构
    public static func applyTranslations(
        _ translations: [String: String],
        to extracted: ExtractedHTMLDocument,
        mode: DisplayMode
    ) throws -> String {
        for entry in extracted.entries {
            guard let translated = translations[entry.key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !translated.isEmpty else {
                continue
            }

            switch mode {
            case .replaceWithToggle:
                entry.node.text(entry.leadingWhitespace + translated + entry.trailingWhitespace)
            case .bilingualParagraph:
                // 段落/行内双语：在原文本节点后插入轻量译文节点，保留原文与原排版
                let escapedTranslated = Entities.escape(translated)
                let bilingualFragment = "<span class=\"ml-bilingual-tr\" style=\"display:block;margin-top:3px;color:#0b57d0;opacity:0.92;\">\(escapedTranslated)</span>"
                if let parent = entry.node.parent() as? Element,
                   parent.tagName().lowercased() != "a" && parent.tagName().lowercased() != "button" {
                    try entry.node.after(bilingualFragment)
                } else {
                    // 按钮或链接内直接原位替换，避免撑破按钮样式
                    entry.node.text(entry.leadingWhitespace + translated + entry.trailingWhitespace)
                }
            }
        }

        if let body = extracted.document.body() {
            return try body.html()
        }
        return try extracted.document.outerHtml()
    }

    /// 提取邮件纯文本（用于语言检测与 SHA-256 缓存键计算）
    public static func extractVisiblePlainText(from html: String) -> String {
        guard let extracted = try? extract(from: html) else {
            return html
        }
        let orderedKeys = extracted.entries.map(\.key)
        return orderedKeys.compactMap { extracted.textMap[$0] }.joined(separator: "\n")
    }

    /// 供单元测试和内部过滤调用：判断一段文本是否值得送交翻译
    public static func shouldTranslateText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // 跳过纯数字、货币符号、标点符号、日期格式等（不含任何字母或表意文字）
        let hasLetter = trimmed.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        guard hasLetter else { return false }

        // 跳过纯 URL
        if isPureURL(trimmed) { return false }

        // 跳过纯邮箱地址
        if isPureEmail(trimmed) { return false }

        return true
    }

    // MARK: - Private DOM Traversal

    private static func collectTextNodes(
        from node: Node,
        entries: inout [ExtractedHTMLDocument.NodeEntry],
        textMap: inout [String: String]
    ) {
        if let element = node as? Element {
            if skippedTags.contains(element.tagName().lowercased()) {
                return
            }
        }

        if let textNode = node as? TextNode {
            let whole = textNode.getWholeText()
            let (leading, core, trailing) = splitWhitespace(whole)
            if shouldTranslateText(core) {
                let key = String(entries.count)
                entries.append(
                    ExtractedHTMLDocument.NodeEntry(
                        key: key,
                        node: textNode,
                        leadingWhitespace: leading,
                        coreText: core,
                        trailingWhitespace: trailing
                    )
                )
                textMap[key] = core
            }
            return
        }

        for child in node.getChildNodes() {
            collectTextNodes(from: child, entries: &entries, textMap: &textMap)
        }
    }

    private static func splitWhitespace(_ s: String) -> (String, String, String) {
        guard !s.isEmpty else { return ("", "", "") }
        let scalars = s.unicodeScalars
        var start = scalars.startIndex
        while start < scalars.endIndex && CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        if start == scalars.endIndex {
            return (s, "", "")
        }
        var end = scalars.endIndex
        while end > start {
            let prev = scalars.index(before: end)
            if CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        let leading = String(scalars[scalars.startIndex..<start])
        let core = String(scalars[start..<end])
        let trailing = String(scalars[end..<scalars.endIndex])
        return (leading, core, trailing)
    }

    private static func isPureURL(_ text: String) -> Bool {
        guard !text.contains(" ") else { return false }
        let lower = text.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") || lower.hasPrefix("mailto:")
    }

    private static func isPureEmail(_ text: String) -> Bool {
        guard !text.contains(" "), text.contains("@") else { return false }
        let pattern = #"^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
