import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// „Alle N Tage“ muss nicht nur einstellbar sein, sondern auch ausgeführt werden.
final class AutoRefreshScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func testDueAfterConfiguredDays() {
        XCTAssertFalse(AutoRefreshSchedule.isDue(days: 2, lastUpdated: ago(1.9), now: now))
        XCTAssertTrue(AutoRefreshSchedule.isDue(days: 2, lastUpdated: ago(2), now: now))
        XCTAssertTrue(AutoRefreshSchedule.isDue(days: 2, lastUpdated: ago(10), now: now))
    }

    func testNeverUpdatedIsDue() {
        XCTAssertTrue(AutoRefreshSchedule.isDue(days: 1, lastUpdated: nil, now: now))
    }

    func testZeroDaysMeansOff() {
        XCTAssertFalse(AutoRefreshSchedule.isDue(days: 0, lastUpdated: nil, now: now))
        XCTAssertFalse(AutoRefreshSchedule.isDue(days: 0, lastUpdated: ago(100), now: now))
    }

    func testRetryPauseAfterAttempt() {
        XCTAssertTrue(AutoRefreshSchedule.retryAllowed(lastAttempt: nil, now: now))
        XCTAssertFalse(AutoRefreshSchedule.retryAllowed(lastAttempt: now.addingTimeInterval(-600), now: now))
        XCTAssertTrue(AutoRefreshSchedule.retryAllowed(lastAttempt: now.addingTimeInterval(-3600), now: now))
    }

    func testPlaybackDefersUnlessMuchOverdue() {
        XCTAssertTrue(AutoRefreshSchedule.mayRun(days: 2, lastUpdated: ago(2.5), now: now, playbackActive: false))
        XCTAssertFalse(AutoRefreshSchedule.mayRun(days: 2, lastUpdated: ago(2.5), now: now, playbackActive: true))
        XCTAssertTrue(AutoRefreshSchedule.mayRun(days: 2, lastUpdated: ago(3), now: now, playbackActive: true))
    }

    func testTickIsShorterThanShortestInterval() {
        XCTAssertLessThan(AutoRefreshSchedule.tick, 86_400)
    }
}
