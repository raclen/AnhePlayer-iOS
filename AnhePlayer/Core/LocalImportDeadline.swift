import Foundation

enum LocalImportDeadline {
    // 不依赖 Swift 协作线程池，也不让取消回调占住超时调度队列。
    private static let timeoutQueue = DispatchQueue(label: "AnhePlayer.LocalImportDeadline.timeout", qos: .userInitiated)
    private static let cancellationQueue = DispatchQueue(label: "AnhePlayer.LocalImportDeadline.cancel", qos: .userInitiated, attributes: .concurrent)

    /// 有界等待，不保证能停止阻塞 I/O。operation 仍负责自己的 defer 清理。
    /// onCancel 在独立队列最多调用一次，须可跨线程调用，不保证在 run 返回前完成。
    /// onAbort 只用于快速作废提交令牌，在返回前同步执行；不得进行阻塞 I/O 或等待任务。
    /// 超时/取消后不等待 operation，迟到的成功值或错误会被丢弃并释放。
    static func run<T>(seconds: TimeInterval, message: String, onAbort: @escaping () -> Void = {}, onCancel: @escaping () -> Void = {},
                       operation: @escaping () async throws -> T) async throws -> T {
        let race = Race<T>(onAbort: onAbort, onCancel: onCancel)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                race.start(continuation, seconds: seconds, message: message, operation: operation)
            }
        }, onCancel: {
            race.finish(.failure(CancellationError()), cancelling: true)
        })
    }

    private final class Race<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var deliveryReady = false
        private var terminalResult: Result<Value, Error>?
        private var continuation: CheckedContinuation<Value, Error>?
        private var worker: Task<Void, Never>?
        private var timeout: DispatchSourceTimer?
        private var onCancel: (() -> Void)?
        private var onAbort: (() -> Void)?

        init(onAbort: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.onAbort = onAbort; self.onCancel = onCancel
        }

        private var mayStartOperation: Bool {
            lock.lock(); defer { lock.unlock() }
            return !finished
        }

        func start(_ continuation: CheckedContinuation<Value, Error>, seconds: TimeInterval,
                   message: String, operation: @escaping () async throws -> Value) {
            lock.lock()
            if finished {
                // 提前取消仍须先执行 onAbort，再交付结果；不能越过正在作废的提交令牌。
                if deliveryReady, let result = terminalResult {
                    lock.unlock()
                    continuation.resume(with: result)
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
                return
            }
            self.continuation = continuation
            // 无效或已到期的预算直接失败，不启动文件操作。
            guard seconds.isFinite && seconds > 0 else {
                lock.unlock()
                finish(.failure(PlayerIssue(message)), cancelling: true)
                return
            }

            let timeout = DispatchSource.makeTimerSource(queue: LocalImportDeadline.timeoutQueue)
            // 避免极大 TimeInterval 转换为纳秒时溢出。
            let delay = min(seconds, TimeInterval(Int.max / 1_000_000_000))
            timeout.schedule(deadline: .now() + delay)
            timeout.setEventHandler { [weak self] in
                self?.finish(.failure(PlayerIssue(message)), cancelling: true)
            }
            self.timeout = timeout
            timeout.resume()

            // 在放锁前登记任务。超时或父取消赢得仲裁后，尚未开始的操作会跳过。
            worker = Task.detached { [self] in
                guard mayStartOperation else { return }
                do {
                    try Task.checkCancellation()
                    finish(.success(try await operation()))
                } catch {
                    finish(.failure(error))
                }
            }
            lock.unlock()
        }

        func finish(_ result: Result<Value, Error>, cancelling: Bool = false) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            terminalResult = result
            let timeout = self.timeout
            self.timeout = nil
            let worker = self.worker
            self.worker = nil
            let callback = onCancel
            onCancel = nil
            let abort = onAbort
            onAbort = nil
            lock.unlock()

            // 不在锁内 resume/cancel，也不保留已结束的任务或取消回调。
            timeout?.cancel()
            if cancelling {
                abort?()
                // Task.cancel 会同步执行操作的取消 handler，独立调度以免阻塞返回。
                if let worker { LocalImportDeadline.cancellationQueue.async { worker.cancel() } }
                if let callback { LocalImportDeadline.cancellationQueue.async { callback() } }
            }
            lock.lock()
            deliveryReady = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
}
