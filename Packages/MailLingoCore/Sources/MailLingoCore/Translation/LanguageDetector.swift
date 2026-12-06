import Foundation
import NaturalLanguage

public struct LanguageDetectionResult: Equatable, Sendable {
    public let detectedCode: String?
    public let shouldTranslate: Bool
    public let reason: String

    public init(detectedCode: String?, shouldTranslate: Bool, reason: String) {
        self.detectedCode = detectedCode
        self.shouldTranslate = shouldTranslate
        self.reason = reason
    }
}

public enum LanguageDetector {
    /// 使用系统原生 NaturalLanguage 判断主语言，并对比目标语言与忽略列表
    public static func evaluate(
        plainText: String,
        targetLanguage: String,
        ignoredLanguages: [String]
    ) -> LanguageDetectionResult {
        let cleaned = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 4 else {
            return LanguageDetectionResult(
                detectedCode: nil,
                shouldTranslate: false,
                reason: "正文过短，无需翻译"
            )
        }

        // 取前 4000 字符即可稳定识别主语言，避免超大邮件耗时
        let sample = String(cleaned.prefix(4000))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)

        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return LanguageDetectionResult(
                detectedCode: nil,
                shouldTranslate: false,
                reason: "未能确定主语言，跳过翻译"
            )
        }

        let topConfidence = recognizer.languageHypotheses(withMaximum: 1)[dominant] ?? 0
        guard topConfidence >= 0.35 else {
            return LanguageDetectionResult(
                detectedCode: nil,
                shouldTranslate: false,
                reason: "主语言置信度过低，跳过翻译"
            )
        }

        let detected = normalizeLanguageCode(dominant.rawValue)
        let normalizedTarget = normalizeLanguageCode(targetLanguage)
        let normalizedIgnored = Set(ignoredLanguages.map { normalizeLanguageCode($0) })

        if matchesLanguage(detected: detected, targetOrIgnored: normalizedTarget) {
            return LanguageDetectionResult(
                detectedCode: detected,
                shouldTranslate: false,
                reason: "主语言（\(detected)）已是目标语言"
            )
        }

        if normalizedIgnored.contains(where: { matchesLanguage(detected: detected, targetOrIgnored: $0) }) {
            return LanguageDetectionResult(
                detectedCode: detected,
                shouldTranslate: false,
                reason: "主语言（\(detected)）在忽略列表中"
            )
        }

        return LanguageDetectionResult(
            detectedCode: detected,
            shouldTranslate: true,
            reason: "检测到外语（\(detected)），需要翻译"
        )
    }

    public static func normalizeLanguageCode(_ code: String) -> String {
        let lower = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        switch lower {
        case "zh", "zh-cn", "zh-sg", "zh-hans":
            return "zh-Hans"
        case "zh-tw", "zh-hk", "zh-mo", "zh-hant":
            return "zh-Hant"
        default:
            return lower.split(separator: "-").first.map(String.init) ?? lower
        }
    }

    private static func matchesLanguage(detected: String, targetOrIgnored: String) -> Bool {
        if detected.caseInsensitiveCompare(targetOrIgnored) == .orderedSame {
            return true
        }
        // 处理 zh 与 zh-Hans / zh-Hant 的前缀匹配
        let dPrefix = detected.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        let tPrefix = targetOrIgnored.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        return !dPrefix.isEmpty && dPrefix == tPrefix && dPrefix != "zh"
    }
}
