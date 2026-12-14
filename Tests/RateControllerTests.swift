import XCTest

final class RateControllerTests: XCTestCase {
    /// Feeds one second of frames (60) with `drops` of them dropped; returns the level after.
    private func second(_ rate: inout RateController, at t: inout TimeInterval, drops: Int) -> Double {
        for i in 0..<60 {
            t += 1.0 / 60
            _ = rate.frame(dropped: i < drops, now: t)
        }
        return rate.level
    }

    func testCutsFastOnCongestion() {
        var t: TimeInterval = 0
        var rate = RateController(now: t)
        XCTAssertEqual(second(&rate, at: &t, drops: 20), 0.7, accuracy: 0.001)
        XCTAssertEqual(second(&rate, at: &t, drops: 20), 0.49, accuracy: 0.001)
        for _ in 0..<10 { _ = second(&rate, at: &t, drops: 30) }
        XCTAssertEqual(rate.level, RateController.floor, accuracy: 0.001)
    }

    func testRaisesSlowlyAfterCalm() {
        var t: TimeInterval = 0
        var rate = RateController(now: t)
        _ = second(&rate, at: &t, drops: 30)                       // 0.7
        for _ in 0..<3 { XCTAssertEqual(second(&rate, at: &t, drops: 0), 0.7, accuracy: 0.001) }
        _ = second(&rate, at: &t, drops: 0)
        _ = second(&rate, at: &t, drops: 0)
        XCTAssertGreaterThan(rate.level, 0.7)
        for _ in 0..<20 { _ = second(&rate, at: &t, drops: 0) }
        XCTAssertEqual(rate.level, 1, accuracy: 0.001)
    }

    func testOccasionalDropIsNotCongestion() {
        var t: TimeInterval = 0
        var rate = RateController(now: t)
        XCTAssertEqual(second(&rate, at: &t, drops: 3), 1, accuracy: 0.001)
    }

    func testRestartStartsAtLeastHalf() {
        var t: TimeInterval = 0
        var rate = RateController(now: t)
        for _ in 0..<10 { _ = second(&rate, at: &t, drops: 30) }
        rate.restart(now: t)
        XCTAssertEqual(rate.level, 0.5, accuracy: 0.001)
    }
}
