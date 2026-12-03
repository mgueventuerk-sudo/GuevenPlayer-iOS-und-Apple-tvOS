import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SportEventFilterTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }()
    lazy var now: Date = cal.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 12))!
    let min: TimeInterval = 60, hour: TimeInterval = 3600, day: TimeInterval = 86400

    func ev(_ id: String, _ start: Date, status: String = "scheduled", sport: String = "soccer") -> SportEvent {
        SportEvent(id: id, league: "L", sport: sport, title: id, homeTeam: "A", awayTeam: "B", start: start, status: status)
    }

    func testLiveWindowAndPostPrecedence() {
        XCTAssertTrue(SportEventFilter.isLive(ev("a", now + 15 * min), now: now))
        XCTAssertFalse(SportEventFilter.isLive(ev("a", now + 16 * min), now: now))
        XCTAssertTrue(SportEventFilter.isLive(ev("b", now - 135 * min), now: now))
        XCTAssertFalse(SportEventFilter.isLive(ev("b", now - 136 * min), now: now))
        XCTAssertFalse(SportEventFilter.isLive(ev("c", now - 30 * min, status: "Final"), now: now))
        XCTAssertTrue(SportEventFilter.isLive(ev("d", now - 4 * hour, status: "In Progress"), now: now))
        XCTAssertFalse(SportEventFilter.isLive(ev("d", now - 9 * hour, status: "In Progress"), now: now))
    }

    func testUpcomingLimitedToSevenDays() {
        XCTAssertTrue(SportEventFilter.isUpcoming(ev("a", now + 7 * day), now: now))
        XCTAssertFalse(SportEventFilter.isUpcoming(ev("a", now + 7 * day + 1), now: now))
        XCTAssertFalse(SportEventFilter.isUpcoming(ev("a", now - 1), now: now))
        XCTAssertFalse(SportEventFilter.isUpcoming(ev("a", now + hour, status: "Final"), now: now))
    }

    func testGroupsByLocalDayAcrossMidnight() {
        let items = [ev("live", now - 10 * min), ev("late", now + 11.5 * hour), ev("night", now + 12.5 * hour), ev("week", now + 3 * day), ev("far", now + 8 * day)]
        let b = SportEventFilter.categorize(items, now: now, calendar: cal) { $0 }
        XCTAssertEqual(b.live.map(\.id), ["live"])
        XCTAssertEqual(b.upcoming[.today]?.map(\.id), ["late"])
        XCTAssertEqual(b.upcoming[.tomorrow]?.map(\.id), ["night"])
        XCTAssertEqual(b.upcoming[.thisWeek]?.map(\.id), ["week"])
        XCTAssertEqual(b.firstFocus?.id, "live")
    }

    func testSectionsSplitBySportOnlyWhenMixed() {
        let only = SportEventFilter.categorize([ev("a", now + hour), ev("b", now + 2 * hour)], now: now, calendar: cal) { $0 }
        XCTAssertFalse(only.mixed)
        XCTAssertEqual(only.sections().first?.groups.map(\.sport), [""])
        let items = [ev("f1", now + hour, sport: "racing"), ev("ufc", now + 2 * hour, sport: "mma"), ev("bl", now + 3 * hour), ev("bl2", now + 4 * hour),
                     ev("moto", now + 5 * hour, sport: "motogp"), ev("nba", now - 10 * min, status: "In Progress", sport: "basketball"), ev("darts", now + day, sport: "darts")]
        let b = SportEventFilter.categorize(items, now: now, calendar: cal) { $0 }
        let s = b.sections()
        XCTAssertEqual(s.map(\.title), ["Jetzt live", "Heute", "Morgen"])
        XCTAssertEqual(s[0].groups.map(\.sport), ["US-Sport"])
        XCTAssertEqual(s[1].groups.map(\.sport), ["Fußball", "Kampfsport", "Motorsport"])
        XCTAssertEqual(s[1].groups[0].events.map(\.id), ["bl", "bl2"])
        XCTAssertEqual(s[1].groups[2].events.map(\.id), ["f1", "moto"])
        XCTAssertEqual(s[2].groups.map(\.sport), ["Weitere Sportarten"])
        XCTAssertEqual(b.firstFocus?.id, "nba")
    }

    func testEmptyBoardHasNoFocus() {
        let b = SportEventFilter.categorize([ev("old", now - day, status: "Final")], now: now, calendar: cal) { $0 }
        XCTAssertTrue(b.isEmpty); XCTAssertNil(b.firstFocus)
    }

    func testCountdownFormats() {
        XCTAssertEqual(formatCountdown(start: now, now: now), "jetzt")
        XCTAssertEqual(formatCountdown(start: now + 23 * min + 5, now: now), "in 23:05")
        XCTAssertEqual(formatCountdown(start: now + 2 * hour + 12 * min, now: now), "in 2 Std 12 Min")
        XCTAssertEqual(formatCountdown(start: now + 4 * hour + 12 * min, now: now), "in 4 Std")
        XCTAssertEqual(formatCountdown(start: now + day + 3 * hour, now: now), "in 1 Tag")
        XCTAssertEqual(formatCountdown(start: now + 2 * day + 14 * hour, now: now), "in 2 Tagen")
    }

    func testStatusParsing() {
        XCTAssertEqual(SportEventFilter.state(of: "Full Time"), .post)
        XCTAssertEqual(SportEventFilter.state(of: "Halftime"), .inProgress)
        XCTAssertEqual(SportEventFilter.state(of: "Scheduled"), .pre)
        XCTAssertEqual(SportEventFilter.state(of: ""), .unknown)
    }

    func testStationReport() {
        XCTAssertTrue(StationReport(events: 0, matched: 0, missing: []).text().contains("noch kein Spiel"))
        let r = StationReport(events: 1, matched: 0, missing: ["TR| beIN SPORTS 1"])
        XCTAssertEqual(r.text(), "Bzzoiro-Senderliste: 1 Spiel mit Sender, 0 zugeordnet\nNicht gefunden: ‚beIN SPORTS 1 (TR)‘")
        let many = StationReport(events: 12, matched: 2, missing: (1...10).map { "S\($0)" })
        XCTAssertTrue(many.text().hasSuffix("und 2 weitere"))
        XCTAssertEqual(StationReport.distinctNames([" Sky ", "sky", "", "DAZN"]), ["Sky", "DAZN"])
    }
}
