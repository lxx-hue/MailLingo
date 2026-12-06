import CryptoKit
import Foundation

/// 负责在多封邮件 / 重复调用间对同一翻译任务去重，并在同步硬超时后让后台任务继续跑完以预热缓存。
public final class TranslationCoordinator: @unchecked Sendable {
    private let pipeline: TranslationPipeline
    private let lock = NSLock()
    private var inFlight: [String: Task<PipelineOutcome, Never>] = [:]

    public init(pipeline: TranslationPipeline = TranslationPipeline()) {
        self.pipeline = pipeline
    }

    /// 复用进行中的同 key 任务，或在没有进行中任务时启动一个后台任务并在完成后清理索引。
    public func process(
        rawMessageData: Data,
        settings: TranslationSettings
    ) -> Task<PipelineOutcome, Never> {
        let key = requestKey(rawMessageData: rawMessageData, settings: settings)

        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            return existing
        }

        let task = Task.detached(priority: .userInitiated) { [pipeline, weak self] in
            let outcome = await pipeline.process(rawMessageData: rawMessageData, settings: settings)
            self?.removeInFlight(forKey: key)
            return outcome
        }
        inFlight[key] = task
        lock.unlock()
        return task
    }

    /// 同步等待翻译结果；超时时直接返回 `nil`，但**不取消**后台任务，让其跑完并写入缓存。
    public func processSync(
        rawMessageData: Data,
        settings: TranslationSettings,
        timeout: TimeInterval
    ) -> PipelineOutcome? {
        let task = process(rawMessageData: rawMessageData, settings: settings)
        let box = OutcomeBox()
        let semaphore = DispatchSemaphore(value: 0)

        Task.detached(priority: .userInitiated) {
            let outcome = await task.value
            box.set(outcome)
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + max(0.01, timeout))
        if waitResult == .timedOut {
            return nil
        }
        return box.get()
    }

    private func removeInFlight(forKey key: String) {
        lock.lock()
        inFlight.removeValue(forKey: key)
        lock.unlock()
    }

    private func requestKey(rawMessageData: Data, settings: TranslationSettings) -> String {
        var hasher = SHA256()
        hasher.update(data: rawMessageData)
        let suffix = "|\(settings.targetLanguage)|\(settings.model)|\(settings.displayMode.rawValue)|\(settings.customPrompt)"
        hasher.update(data: Data(suffix.utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: PipelineOutcome?

    func set(_ value: PipelineOutcome) {
        lock.lock()
        outcome = value
        lock.unlock()
    }

    func get() -> PipelineOutcome? {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }
}
