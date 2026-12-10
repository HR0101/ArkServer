import Foundation

/// Swifter の HTTP ワーカースレッドから Main スレッド処理を呼び出す際のデッドロックを防ぐブリッジ。
///
/// 素の `DispatchQueue.main.sync` は、Main スレッドが `server.stop()` でソケット／ワーカー終了を
/// 待つタイミングと重なると相互待ちデッドロックを起こす。
/// 本ブリッジは次の 3 点でデッドロックを遮断する：
/// 1. すでに Main スレッド上なら再入せず即実行する。
/// 2. サーバー停止開始時（`beginShutdown()`）に待機中の全セマフォを即座に起床させ `.shuttingDown` を返す。
/// 3. 任意の応答遅延でもワーカーが永久固着しないようタイムアウト上限（既定 5 秒）を設ける。
nonisolated final class MainThreadBridge: @unchecked Sendable {
    enum ExecutionResult<T> {
        case completed(T)
        case shuttingDown
        case timedOut
    }

    private struct State {
        var isShuttingDown = false
        var waiters: [UUID: DispatchSemaphore] = [:]
    }

    private let lock = NSLock()
    private var state = State()
    private let defaultTimeout: TimeInterval

    init(defaultTimeout: TimeInterval = 5.0) {
        self.defaultTimeout = defaultTimeout
    }

    func reset() {
        lock.withLock {
            state.isShuttingDown = false
        }
    }

    /// `server.stop()` より先に呼び出し、待機中の全 HTTP ワーカーを即座に解放する。
    func beginShutdown() {
        let pending: [DispatchSemaphore] = lock.withLock {
            state.isShuttingDown = true
            let list = Array(state.waiters.values)
            state.waiters.removeAll()
            return list
        }
        pending.forEach { $0.signal() }
    }

    func run<T: Sendable>(
        timeout: TimeInterval? = nil,
        _ work: @escaping @Sendable @MainActor () -> T
    ) -> ExecutionResult<T> {
        if Thread.isMainThread {
            let shuttingDown = lock.withLock { state.isShuttingDown }
            guard !shuttingDown else { return .shuttingDown }
            return .completed(MainActor.assumeIsolated { work() })
        }

        let waiterID = UUID()
        let semaphore = DispatchSemaphore(value: 0)
        let registered: Bool = lock.withLock {
            guard !state.isShuttingDown else { return false }
            state.waiters[waiterID] = semaphore
            return true
        }
        guard registered else { return .shuttingDown }

        let resultBox = LockedBox<T?>(nil)
        DispatchQueue.main.async { [weak self] in
            defer {
                if let self {
                    let removed = self.lock.withLock { self.state.waiters.removeValue(forKey: waiterID) }
                    removed?.signal()
                } else {
                    semaphore.signal()
                }
            }
            if let self, self.lock.withLock({ self.state.isShuttingDown }) {
                return
            }
            resultBox.value = MainActor.assumeIsolated { work() }
        }

        let effectiveTimeout = timeout ?? defaultTimeout
        let waitOutcome = semaphore.wait(timeout: .now() + effectiveTimeout)
        let wasShuttingDown: Bool = lock.withLock {
            _ = state.waiters.removeValue(forKey: waiterID)
            return state.isShuttingDown
        }

        if let value = resultBox.value {
            return .completed(value)
        }
        if wasShuttingDown {
            return .shuttingDown
        }
        if waitOutcome == .timedOut {
            return .timedOut
        }
        return .shuttingDown
    }

    func run(
        timeout: TimeInterval? = nil,
        _ work: @escaping @Sendable @MainActor () -> Void
    ) -> ExecutionResult<Void> {
        let result = run(timeout: timeout) { () -> Bool in
            work()
            return true
        }
        switch result {
        case .completed:
            return .completed(())
        case .shuttingDown:
            return .shuttingDown
        case .timedOut:
            return .timedOut
        }
    }
}
