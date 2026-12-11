import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
struct MainThreadBridgeTests {
    @Test
    func executesWorkOnMainThreadFromBackgroundWorker() async {
        let bridge = MainThreadBridge(defaultTimeout: 2.0)

        let outcome = await Task.detached {
            bridge.run {
                Thread.isMainThread
            }
        }.value

        guard case .completed(let ranOnMain) = outcome else {
            Issue.record("Expected .completed, got \(outcome)")
            return
        }
        #expect(ranOnMain)
    }

    @Test @MainActor
    func executesInlineWithoutDeadlockWhenCalledOnMainThread() {
        let bridge = MainThreadBridge(defaultTimeout: 1.0)
        let outcome = bridge.run { 42 }

        guard case .completed(let value) = outcome else {
            Issue.record("Expected .completed(42), got \(outcome)")
            return
        }
        #expect(value == 42)
    }

    @Test
    func beginShutdownImmediatelyUnblocksWaitingWorkerWhileMainThreadIsBlocked() async {
        let bridge = MainThreadBridge(defaultTimeout: 10.0)
        let mainBlocked = DispatchSemaphore(value: 0)
        let releaseMain = DispatchSemaphore(value: 0)
        let workerEnqueued = DispatchSemaphore(value: 0)
        let workerFinished = LockedBox<MainThreadBridge.ExecutionResult<Int>?>(nil)

        // Main スレッドを疑似的に専有状態にする（server.stop() 中に相当）。
        DispatchQueue.main.async {
            mainBlocked.signal()
            _ = releaseMain.wait(timeout: .now() + 5.0)
        }
        _ = mainBlocked.wait(timeout: .now() + 2.0)

        DispatchQueue.global(qos: .userInitiated).async {
            workerEnqueued.signal()
            let res = bridge.run { 99 }
            workerFinished.value = res
        }

        _ = workerEnqueued.wait(timeout: .now() + 2.0)
        Thread.sleep(forTimeInterval: 0.03)

        let start = Date()
        bridge.beginShutdown()

        let deadline = Date().addingTimeInterval(1.0)
        while workerFinished.value == nil && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let elapsed = Date().timeIntervalSince(start)
        releaseMain.signal()

        #expect(elapsed < 1.0)
        guard let result = workerFinished.value else {
            Issue.record("Worker remained blocked after beginShutdown()")
            return
        }
        if case .shuttingDown = result {
            // Expected
        } else {
            Issue.record("Expected .shuttingDown, got \(result)")
        }
    }

    @Test
    func returnsTimedOutWhenMainThreadDoesNotDrainWithinTimeout() async {
        let bridge = MainThreadBridge(defaultTimeout: 0.05)
        let holdMain = DispatchSemaphore(value: 0)
        let releaseMain = DispatchSemaphore(value: 0)

        DispatchQueue.main.async {
            holdMain.signal()
            _ = releaseMain.wait(timeout: .now() + 2.0)
        }
        _ = holdMain.wait(timeout: .now() + 2.0)

        let outcome = await Task.detached {
            bridge.run { 123 }
        }.value
        releaseMain.signal()

        guard case .timedOut = outcome else {
            Issue.record("Expected .timedOut, got \(outcome)")
            return
        }
    }

    @Test @MainActor
    func proxyStatusSnapshotReflectsProgressAndFailureUpdates() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProxySnapshot-\(UUID().uuidString)", isDirectory: true)
        let env = LibraryStorageEnvironment(
            moviesDirectory: { dir },
            downloadsDirectory: { nil },
            createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        )
        let library = LibraryViewModel(storageEnvironment: env)
        defer { try? FileManager.default.removeItem(at: dir) }

        library.proxyProgressMap["VIDEO-1_1080p"] = 0.65
        library.proxyFailureMap["VIDEO-2_1080p"] = "Failed decode"

        let snap = library.snapshotProxyState.value
        #expect(snap.progressMap["VIDEO-1_1080p"] == 0.65)
        #expect(snap.failureMap["VIDEO-2_1080p"] == "Failed decode")
    }
}
