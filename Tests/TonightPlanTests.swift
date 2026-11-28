import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class TonightPlanTests: XCTestCase {
    private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: h, minute: m))! }
    private func slot(_ id: String, _ h: Int, group: String = "", title: String = "Film", minutes: Int = 90) -> TonightSlot {
        TonightSlot(channelID: id, groupKey: group, title: title, start: at(h), end: at(h).addingTimeInterval(Double(minutes) * 60))
    }

    func testRangeMorningStartsAtEvening() {
        let r = TonightPlan.range(now: at(10), calendar: cal)
        XCTAssertEqual(r.from, at(18)); XCTAssertEqual(r.to, at(23))
    }
    func testRangeLateStartsNow() {
        XCTAssertEqual(TonightPlan.range(now: at(21), calendar: cal).from, at(21))
    }
    func testUnknownChannelsDropped() {
        XCTAssertTrue(TonightPlan.pick(from: at(18), to: at(23), habitOrder: [], favorites: [], slots: [slot("a", 20)]).isEmpty)
    }
    func testFavoriteWithoutHabitKept() {
        XCTAssertEqual(TonightPlan.pick(from: at(18), to: at(23), habitOrder: [], favorites: ["a"], slots: [slot("a", 20)]).count, 1)
    }
    func testShortAndBlankAndOutsideDropped() {
        let slots = [slot("a", 20, minutes: 5), slot("a", 21, title: " "), slot("a", 23), slot("a", 17)]
        XCTAssertTrue(TonightPlan.pick(from: at(18), to: at(23), habitOrder: ["a"], favorites: [], slots: slots).isEmpty)
    }
    func testEarliestPerChannelAndSortedByTime() {
        let slots = [slot("a", 21), slot("a", 19), slot("b", 18)]
        let r = TonightPlan.pick(from: at(18), to: at(23), habitOrder: ["a", "b"], favorites: [], slots: slots)
        XCTAssertEqual(r.map(\.channelID), ["b", "a"])
        XCTAssertEqual(r[1].start, at(19))
    }
    func testQualitiesOfOneChannelCountOnce() {
        let slots = [slot("hd", 20, group: "g"), slot("sd", 20, group: "g")]
        XCTAssertEqual(TonightPlan.pick(from: at(18), to: at(23), habitOrder: ["hd", "sd"], favorites: [], slots: slots).count, 1)
    }
    func testMaxPicks() {
        let ids = (0..<20).map { "c\($0)" }
        let r = TonightPlan.pick(from: at(18), to: at(23), habitOrder: ids, favorites: [], slots: ids.map { slot($0, 20) })
        XCTAssertEqual(r.count, 12)
        XCTAssertTrue(r.contains { $0.channelID == "c0" }); XCTAssertFalse(r.contains { $0.channelID == "c19" })
    }
}
