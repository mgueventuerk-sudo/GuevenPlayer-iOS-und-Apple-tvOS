import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class EpgScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }

    func testEmptyRetriesAfter12h() {
        XCTAssertTrue(EpgSchedule.shouldLoad(hasPrograms: false, lastAttempt: nil, lastSuccess: nil, now: now))
        XCTAssertFalse(EpgSchedule.shouldLoad(hasPrograms: false, lastAttempt: ago(11), lastSuccess: nil, now: now))
        XCTAssertTrue(EpgSchedule.shouldLoad(hasPrograms: false, lastAttempt: ago(13), lastSuccess: nil, now: now))
    }
    func testFreshNotReloaded() {
        XCTAssertFalse(EpgSchedule.shouldLoad(hasPrograms: true, lastAttempt: ago(2), lastSuccess: ago(2), now: now))
    }
    func testStaleReloadedUnlessFailedRecently() {
        XCTAssertTrue(EpgSchedule.shouldLoad(hasPrograms: true, lastAttempt: ago(30), lastSuccess: ago(30), now: now))
        XCTAssertFalse(EpgSchedule.shouldLoad(hasPrograms: true, lastAttempt: ago(2), lastSuccess: ago(30), now: now))
        XCTAssertTrue(EpgSchedule.shouldLoad(hasPrograms: true, lastAttempt: ago(7), lastSuccess: ago(30), now: now))
    }
    func testOldFormatForcesReloadOnce() {
        XCTAssertTrue(EpgSchedule.shouldLoad(hasPrograms: true, lastAttempt: ago(1), lastSuccess: ago(1), now: now, attemptedFormat: 1))
    }
    func testOverridesRoundTrip() {
        let defaults = UserDefaults(suiteName: "EpgOverridesTests")!
        defaults.removePersistentDomain(forName: "EpgOverridesTests")
        let o = EpgOverrides(defaults: defaults)
        XCTAssertNil(o.get("c1"))
        o.set("c1", .init(key: "ard.de", original: "old"))
        XCTAssertEqual(o.get("c1"), .init(key: "ard.de", original: "old"))
        o.clear("c1")
        XCTAssertNil(o.get("c1"))
        XCTAssertNil(EpgOverrides.parse("nokey"))
        XCTAssertNil(EpgOverrides.parse("\nold"))
    }
    func testGapText() {
        XCTAssertTrue(epgGapText(loadFailed: true, short: true).contains("neuer Versuch"))
        XCTAssertTrue(epgGapText(loadFailed: false).contains("liefert für diesen Sender keine"))
    }
}
