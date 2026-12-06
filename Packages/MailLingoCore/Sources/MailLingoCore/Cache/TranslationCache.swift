import CryptoKit
import Foundation

public struct CacheStats: Equatable, Sendable {
    public let entryCount: Int
    public let totalBytes: Int

    public init(entryCount: Int, totalBytes: Int) {
        self.entryCount = entryCount
        self.totalBytes = totalBytes
    }
}

/// 译文缓存。
///
/// 只缓存「按顺序编号的文本片段 → 译文」映射（JSON），**不缓存渲染后的 HTML**：
/// 命中后由调用方把译文重新回填到当前邮件自己的 DOM 上，
/// 因此两封可见文本相同但链接 / 图片 / cid 不同的邮件不会串用彼此的 HTML。
public final class TranslationCache: @unchecked Sendable {
    public static let shared = TranslationCache()

    public enum ContentKind: String, Sendable {
        case html
        case plainText = "plain"
    }

    private static let fileExtension = "json"
    /// 旧版本（缓存整段 HTML）遗留的文件扩展名，统计/清理时一并处理
    private static let legacyExtension = "html"

    private let directoryURL: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()

    public init(appGroupID: String = AppGroupConfig.appGroupID) {
        let baseURL: URL
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            baseURL = groupURL
        } else {
            baseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
        }
        self.directoryURL = baseURL.appendingPathComponent("MailLingoCache", isDirectory: true)
        ensureDirectoryExists()
    }

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
        ensureDirectoryExists()
    }

    /// 对有序文本片段 + 目标语言 + 模型名 + 自定义 Prompt + 内容类型计算 SHA-256。
    /// 显示模式只影响渲染，不参与缓存键（切换模式可直接复用译文）。
    public static func cacheKey(
        segments: [String],
        kind: ContentKind,
        targetLanguage: String,
        model: String,
        customPrompt: String
    ) -> String {
        // 用 JSON 数组编码片段，避免简单拼接导致的边界歧义
        let segmentData = (try? JSONSerialization.data(withJSONObject: segments)) ?? Data(segments.joined(separator: "\u{1F}").utf8)
        var hasher = SHA256()
        hasher.update(data: Data("v2|\(kind.rawValue)|\(targetLanguage)|\(model)|\(customPrompt)|".utf8))
        hasher.update(data: segmentData)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func translations(forKey key: String) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = url(forKey: key)
        guard let data = try? Data(contentsOf: fileURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        // 更新修改时间以实现 LRU 活跃刷新
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return map
    }

    public func setTranslations(_ translations: [String: String], forKey key: String, maxBytes: Int) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoryExists()
        guard let data = try? JSONEncoder().encode(translations) else { return }
        try? data.write(to: url(forKey: key), options: [.atomic])
        evictLRUIfNeeded(maxBytes: maxBytes)
    }

    public func stats() -> CacheStats {
        lock.lock()
        defer { lock.unlock() }

        let files = listCacheFiles()
        let total = files.reduce(0) { $0 + $1.size }
        return CacheStats(entryCount: files.count, totalBytes: total)
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }

        for item in listCacheFiles() {
            try? fileManager.removeItem(at: item.url)
        }
    }

    // MARK: - Private

    private struct CacheFileInfo {
        let url: URL
        let size: Int
        let modifiedAt: Date
    }

    private func url(forKey key: String) -> URL {
        directoryURL.appendingPathComponent("\(key).\(Self.fileExtension)")
    }

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    private func listCacheFiles() -> [CacheFileInfo] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.compactMap { url -> CacheFileInfo? in
            guard url.pathExtension == Self.fileExtension || url.pathExtension == Self.legacyExtension,
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                return nil
            }
            return CacheFileInfo(
                url: url,
                size: values.fileSize ?? 0,
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
        }
    }

    private func evictLRUIfNeeded(maxBytes: Int) {
        guard maxBytes > 0 else { return }
        var files = listCacheFiles()
        var totalBytes = files.reduce(0) { $0 + $1.size }
        guard totalBytes > maxBytes else { return }

        // 旧版 HTML 缓存优先清理，其余按最近访问/修改时间升序淘汰
        files.sort {
            let lhsLegacy = $0.url.pathExtension == Self.legacyExtension
            let rhsLegacy = $1.url.pathExtension == Self.legacyExtension
            if lhsLegacy != rhsLegacy { return lhsLegacy }
            return $0.modifiedAt < $1.modifiedAt
        }
        for item in files {
            guard totalBytes > maxBytes else { break }
            try? fileManager.removeItem(at: item.url)
            totalBytes -= item.size
        }
    }
}
