import Foundation

enum LocalImportDeadlineSmoke {
    static func run() async throws {
        try await checkSuccessAndError()
        try await checkCooperativeTimeout()
        try await checkLateResult(throwsLate: false)
        try await checkLateResult(throwsLate: true)
        try await checkParentCancellation(cooperative: true)
        try await checkParentCancellation(cooperative: false)
        try await checkAlreadyCancelledParent()
        try await checkCommitCancellationDoesNotWaitForIO()
        print("本地导入有界等待、取消、迟到结果和资源释放：通过")
    }

    private enum OperationError: Error { case expected }
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    // 测试等待独立限时，不用被测 helper 给自己兜底，也不等待可能卡住的 task.value。
    private static func wait(_ message: String, seconds: TimeInterval = 1.5,
                             until condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            try require(ProcessInfo.processInfo.systemUptime < deadline, "测试等待超时：\(message)")
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private final class ResultBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<Value, Error>?

        func store(_ result: Result<Value, Error>) {
            lock.lock(); defer { lock.unlock() }
            value = result
        }

        var result: Result<Value, Error>? {
            lock.lock(); defer { lock.unlock() }
            return value
        }
    }

    private static func launch<Value>(_ operation: @escaping () async throws -> Value)
        -> (Task<Void, Never>, ResultBox<Value>) {
        let box = ResultBox<Value>()
        let task = Task.detached {
            do { box.store(.success(try await operation())) }
            catch { box.store(.failure(error)) }
        }
        return (task, box)
    }

    private static func result<Value>(_ box: ResultBox<Value>, seconds: TimeInterval = 1.5) async throws -> Result<Value, Error> {
        try await wait("调用方必须有界返回", seconds: seconds, until: { box.result != nil })
        return box.result!
    }

    private static func expectTimeout<Value>(_ result: Result<Value, Error>, _ message: String) throws {
        guard case .failure(let error) = result, let issue = error as? PlayerIssue else {
            throw Failure(message: "超时必须返回 PlayerIssue，不得被操作的取消或迟到结果覆盖")
        }
        try require(issue.message == message, "超时消息必须原样返回")
    }

    private static func expectCancellation<Value>(_ result: Result<Value, Error>) throws {
        guard case .failure(let error) = result, error is CancellationError else {
            throw Failure(message: "父取消必须立即返回 CancellationError")
        }
    }

    private final class Counters: @unchecked Sendable {
        struct Snapshot {
            var hooks = 0
            var cancellations = 0
            var cleanups = 0
            var cancelledAtCleanup = false
            var entries = 0
            var releasedValues = 0
        }
        private let lock = NSLock()
        private var state = Snapshot()

        private func update(_ action: (inout Snapshot) -> Void) {
            lock.lock(); defer { lock.unlock() }
            action(&state)
        }
        func hook() { update { $0.hooks += 1 } }
        func cancel() { update { $0.cancellations += 1 } }
        func enter() { update { $0.entries += 1 } }
        func cleanup(cancelled: Bool) {
            update { $0.cleanups += 1; $0.cancelledAtCleanup = cancelled }
        }
        func releaseValue() { update { $0.releasedValues += 1 } }
        var snapshot: Snapshot {
            lock.lock(); defer { lock.unlock() }
            return state
        }
    }

    private final class LateValue {
        private let counters: Counters
        init(_ counters: Counters) { self.counters = counters }
        deinit { counters.releaseValue() }
    }

    // 正常只由显式 release 或取消唤醒；独立看门狗保证失败路径也不会泄漏 continuation。
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var resolution: Result<Void, Error>?
        private var didEnter = false
        private var watchdog: DispatchWorkItem?

        init() {
            let watchdog = DispatchWorkItem { [weak self] in
                self?.open(.failure(Failure(message: "挂起操作触发资源释放看门狗")))
            }
            self.watchdog = watchdog
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3, execute: watchdog)
        }

        func suspend() async throws {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                didEnter = true
                if let resolution {
                    lock.unlock()
                    continuation.resume(with: resolution)
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
        }

        func open(_ result: Result<Void, Error> = .success(())) {
            lock.lock()
            guard resolution == nil else { lock.unlock(); return }
            resolution = result
            let continuation = self.continuation
            self.continuation = nil
            let watchdog = self.watchdog
            self.watchdog = nil
            lock.unlock()
            watchdog?.cancel()
            continuation?.resume(with: result)
        }

        var entered: Bool {
            lock.lock(); defer { lock.unlock() }
            return didEnter
        }
        var released: Bool {
            lock.lock(); defer { lock.unlock() }
            return resolution != nil
        }
    }

    private static func suspend(_ gate: Gate, counters: Counters, cooperative: Bool) async throws {
        counters.enter()
        defer { counters.cleanup(cancelled: Task.isCancelled) }
        try await withTaskCancellationHandler(operation: {
            try await gate.suspend()
        }, onCancel: {
            counters.cancel()
            if cooperative { gate.open(.failure(CancellationError())) }
        })
    }

    private static func checkSuccessAndError() async throws {
        let counters = Counters()
        let (success, successBox) = launch {
            try await LocalImportDeadline.run(seconds: 1, message: "不应发生的成功超时", onCancel: { counters.hook() }) { 42 }
        }
        let (failure, failureBox): (Task<Void, Never>, ResultBox<Int>) = launch {
            try await LocalImportDeadline.run(seconds: 1, message: "不应发生的错误超时", onCancel: { counters.hook() }) {
                throw OperationError.expected
            }
        }
        defer { success.cancel(); failure.cancel() }
        let value = try await result(successBox).get()
        try require(value == 42, "正常成功值必须保留")
        let error = try await result(failureBox)
        guard case .failure(let operationError) = error, operationError is OperationError else {
            throw Failure(message: "操作错误必须原样传播")
        }
        success.cancel(); failure.cancel()
        try await Task.sleep(nanoseconds: 1_050_000_000)
        try require(counters.snapshot.hooks == 0, "完成后不得再触发超时或取消回调")
        let finalValue = try successBox.result!.get()
        try require(finalValue == 42, "完成值不能被晚超时覆盖")
    }

    private static func checkCooperativeTimeout() async throws {
        let gate = Gate(), counters = Counters()
        let cancellation = LocalMusicImportCancellation()
        let (parent, box): (Task<Void, Never>, ResultBox<Int>) = launch {
            try await LocalImportDeadline.run(seconds: 0.1, message: "可取消操作超时", onAbort: { cancellation.cancel() }, onCancel: { counters.hook() }) {
                try await suspend(gate, counters: counters, cooperative: true)
                return 1
            }
        }
        defer { parent.cancel(); gate.open() }
        try await wait("操作进入挂起", until: { gate.entered })
        try expectTimeout(try await result(box), "可取消操作超时")
        do { try cancellation.commit {}; throw Failure(message: "超时返回前必须作废提交令牌") }
        catch is CancellationError {}
        try await wait("超时取消和 defer 清理", until: {
            let state = counters.snapshot
            return state.hooks == 1 && state.cancellations == 1 && state.cleanups == 1
        })
        parent.cancel(); parent.cancel()
        try await Task.sleep(nanoseconds: 30_000_000)
        let state = counters.snapshot
        try require(state.cancelledAtCleanup && state.hooks == 1, "取消必须传至 operation，且 onCancel 仅一次")
        try expectTimeout(box.result!, "可取消操作超时")
    }

    private static func checkLateResult(throwsLate: Bool) async throws {
        let gate = Gate(), counters = Counters()
        let message = throwsLate ? "迟到错误超时" : "迟到成功超时"
        let (parent, box): (Task<Void, Never>, ResultBox<LateValue>) = launch {
            try await LocalImportDeadline.run(seconds: 0.1, message: message, onCancel: { counters.hook() }) {
                try await suspend(gate, counters: counters, cooperative: false)
                if throwsLate { throw OperationError.expected }
                return LateValue(counters)
            }
        }
        defer { parent.cancel(); gate.open() }
        try await wait("不响应取消的操作进入挂起", until: { gate.entered })
        try expectTimeout(try await result(box), message)
        try require(!gate.released && counters.snapshot.cleanups == 0, "超时返回不能等待不响应取消的操作")
        parent.cancel(); parent.cancel()
        try await wait("取消信号和回调已送出", until: {
            let state = counters.snapshot
            return state.hooks == 1 && state.cancellations == 1
        })
        gate.open()
        try await wait("迟到结果释放", until: {
            let state = counters.snapshot
            return state.cleanups == 1 && (throwsLate || state.releasedValues == 1)
        })
        let state = counters.snapshot
        try require(state.cancelledAtCleanup && state.hooks == 1, "不合作操作最终仍执行自己的 defer，回调不得重复")
        try expectTimeout(box.result!, message)
    }

    private static func checkParentCancellation(cooperative: Bool) async throws {
        let gate = Gate(), counters = Counters()
        let (parent, box): (Task<Void, Never>, ResultBox<Int>) = launch {
            try await LocalImportDeadline.run(seconds: 0.8, message: "父取消不能变为超时", onCancel: { counters.hook() }) {
                try await suspend(gate, counters: counters, cooperative: cooperative)
                return 7
            }
        }
        defer { parent.cancel(); gate.open() }
        try await wait("父取消前操作已挂起", until: { gate.entered })
        parent.cancel(); parent.cancel()
        try expectCancellation(try await result(box, seconds: 0.5))
        if !cooperative {
            try require(!gate.released && counters.snapshot.cleanups == 0, "父取消不能等待不合作操作清理")
        }
        try await wait("父取消传递", until: {
            let state = counters.snapshot
            return state.hooks == 1 && state.cancellations == 1
        })
        gate.open()
        try await wait("父取消后操作最终清理", until: { counters.snapshot.cleanups == 1 })
        try await Task.sleep(nanoseconds: 850_000_000)
        let state = counters.snapshot
        try require(state.hooks == 1 && state.cancelledAtCleanup, "父取消与晚超时竞争只调用一次 onCancel")
        try expectCancellation(box.result!)
    }

    private static func checkAlreadyCancelledParent() async throws {
        let gate = Gate(), counters = Counters()
        let (parent, box) = launch {
            // 此门刻意忽略取消，让 run 在父任务已经取消的状态下注册 continuation。
            try await gate.suspend()
            return try await LocalImportDeadline.run(seconds: 0.05, message: "预取消不能变为超时", onCancel: { counters.hook() }) {
                counters.enter()
                return 1
            }
        }
        defer { parent.cancel(); gate.open() }
        try await wait("预取消门就绪", until: { gate.entered })
        parent.cancel(); parent.cancel()
        gate.open()
        try expectCancellation(try await result(box))
        try await wait("预取消回调", until: { counters.snapshot.hooks == 1 })
        try await Task.sleep(nanoseconds: 80_000_000)
        let state = counters.snapshot
        try require(state.entries == 0 && state.hooks == 1, "预取消不启动操作、不遗漏或重复回调")
    }

    private static func checkCommitCancellationDoesNotWaitForIO() async throws {
        let cancellation = LocalMusicImportCancellation(), counters = Counters()
        let release = DispatchSemaphore(value: 0)
        let (worker, box): (Task<Void, Never>, ResultBox<Int>) = launch {
            try cancellation.commit {
                counters.enter()
                guard release.wait(timeout: .now() + 3) == .success else {
                    throw Failure(message: "模拟磁盘写入未在测试期限内结束")
                }
                return 1
            }
        }
        defer { release.signal(); worker.cancel() }
        try await wait("原子提交进入模拟 I/O", until: { counters.snapshot.entries == 1 })
        let started = ProcessInfo.processInfo.systemUptime
        cancellation.cancel()
        try require(ProcessInfo.processInfo.systemUptime - started < 0.5, "取消不能等锁内的磁盘 I/O")
        do {
            _ = try cancellation.commit { 2 }
            throw Failure(message: "取消后不能开始新的提交")
        } catch is CancellationError {}
        release.signal()
        let value = try await result(box).get()
        try require(value == 1, "取消前已经进入的原子提交允许安全完成")
    }
}
