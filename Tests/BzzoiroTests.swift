import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class BzzoiroTests: XCTestCase {
    func testParseTimeZones() {
        let utc = Bzzoiro.parseTime("2026-10-02T01:00:00Z")!
        XCTAssertEqual(Bzzoiro.parseTime("2026-10-02T01:00:00+00:00"), utc)
        XCTAssertEqual(Bzzoiro.parseTime("2026-10-02T03:00:00+02:00"), utc)
        XCTAssertEqual(Bzzoiro.parseTime("2026-10-02T03:00:00+0200"), utc)
        XCTAssertEqual(Bzzoiro.parseTime("2026-10-02T03:00:00.123+02"), utc)
        XCTAssertNil(Bzzoiro.parseTime("kaputt"))
    }
    func testParseBroadcastFieldVariants() {
        XCTAssertEqual(Bzzoiro.parseBroadcast(["channel_name": "Sky Sport 1", "event_id": 5])?.channel, "Sky Sport 1")
        XCTAssertEqual(Bzzoiro.parseBroadcast(["channel": ["name": "DAZN 1"], "event": ["id": 6]])?.eventID, 6)
        XCTAssertEqual(Bzzoiro.parseBroadcast(["channel": "beIN 1", "event": 7])?.channel, "beIN 1")
        XCTAssertNil(Bzzoiro.parseBroadcast(["channel_name": "x"]))
        XCTAssertNil(Bzzoiro.parseBroadcast(["event_id": 1, "channel_name": "null"]))
    }
    func testCleanDropsAppsAndSharedChannels() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var rows = [Bzzoiro.Broadcast(eventID: 1, channel: "Sky Go", start: t),
                    Bzzoiro.Broadcast(eventID: 1, channel: "Sky Sport 1", start: t),
                    Bzzoiro.Broadcast(eventID: 1, channel: "sky sport 1", start: t)]
        for id in 1...3 { rows.append(Bzzoiro.Broadcast(eventID: id, channel: "Sky Sport Mix", start: t.addingTimeInterval(Double(id) * 60))) }
        let out = Bzzoiro.cleanStations(rows)
        XCTAssertEqual(out[1], ["Sky Sport 1"])
        XCTAssertNil(out[2])
    }
    func testLeagueIDByNameAndCountry() {
        let leagues = [(id: 1, name: "Bundesliga", country: "Austria"), (id: 2, name: "Bundesliga", country: "Germany")]
        XCTAssertEqual(Bzzoiro.leagueID(for: "espn:soccer/ger.1", leagues: leagues), 2)
        XCTAssertNil(Bzzoiro.leagueID(for: "espn:soccer/xyz", leagues: leagues))
    }
    func testGameForEventByTeamsAndTime() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let event = SportEvent(id: "e", league: "Bundesliga", sport: "soccer", title: "x", homeTeam: "Borussia Dortmund", awayTeam: "Bayern München", start: t, status: "scheduled")
        let games = [Bzzoiro.Game(id: 9, home: "Dortmund", away: "Bayern Munich", start: t.addingTimeInterval(600))]
        XCTAssertEqual(Bzzoiro.game(for: event, in: games)?.id, 9)
        XCTAssertNil(Bzzoiro.game(for: event, in: [Bzzoiro.Game(id: 9, home: "Dortmund", away: "Bayern", start: t.addingTimeInterval(86400))]))
    }
    func testParseGameNeedsTeams() {
        XCTAssertNil(Bzzoiro.parseGame(["id": 1, "event_date": "2026-10-02T01:00:00Z", "home_team": "A"]))
        XCTAssertNotNil(Bzzoiro.parseGame(["id": 1, "event_date": "2026-10-02T01:00:00Z", "home_team": "A", "away_team": "B"]))
    }
}
