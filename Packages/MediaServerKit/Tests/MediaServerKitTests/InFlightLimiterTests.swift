import MediaServerKit
import XCTest

final class InFlightLimiterTests: XCTestCase {

    func testRefusesBeyondTheLimit() {
        let limiter = InFlightLimiter(limit: 2)
        XCTAssertTrue(limiter.tryEnter())
        XCTAssertTrue(limiter.tryEnter())
        XCTAssertFalse(limiter.tryEnter())
        XCTAssertEqual(limiter.activeCount, 2)
    }

    func testLeavingFreesASlot() {
        let limiter = InFlightLimiter(limit: 1)
        XCTAssertTrue(limiter.tryEnter())
        XCTAssertFalse(limiter.tryEnter())
        limiter.leave()
        XCTAssertTrue(limiter.tryEnter())
    }

    func testExtraLeaveNeverGoesNegative() {
        let limiter = InFlightLimiter(limit: 1)
        limiter.leave()
        XCTAssertEqual(limiter.activeCount, 0)
        XCTAssertTrue(limiter.tryEnter())
        XCTAssertFalse(limiter.tryEnter())
    }

    func testNeverExceedsLimitUnderConcurrency() {
        let limiter = InFlightLimiter(limit: 4)
        let lock = NSLock()
        var peak = 0
        var current = 0
        DispatchQueue.concurrentPerform(iterations: 2_000) { _ in
            guard limiter.tryEnter() else { return }
            lock.lock(); current += 1; peak = max(peak, current); lock.unlock()
            lock.lock(); current -= 1; lock.unlock()
            limiter.leave()
        }
        XCTAssertLessThanOrEqual(peak, 4)
        XCTAssertEqual(limiter.activeCount, 0)
    }
}
