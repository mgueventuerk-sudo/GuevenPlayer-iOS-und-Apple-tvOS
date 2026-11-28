import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SportRightsTests: XCTestCase {
    private func event(league: String, key: String? = nil) -> SportEvent {
        SportEvent(id: "1", league: league, sport: "soccer", title: "A vs B", homeTeam: "A", awayTeam: "B",
                   start: Date(), status: "", channelHint: nil, homeScore: nil, awayScore: nil, leagueKey: key)
    }

    func testEspnKey() {
        XCTAssertEqual(SportService.espnKey("https://site.api.espn.com/apis/site/v2/sports/soccer/ger.1/scoreboard"), "espn:soccer/ger.1")
        XCTAssertNil(SportService.espnKey("https://example.com/x"))
    }

    func testCompetitionByKeyAndByName() {
        XCTAssertEqual(SportRights.competition(of: event(league: "x", key: "espn:soccer/ger.1"))?.id, "bundesliga")
        XCTAssertEqual(SportRights.competition(of: event(league: "Trendyol Süper Lig"))?.id, "super-lig")
        XCTAssertNil(SportRights.competition(of: event(league: "Unbekannt")))
    }

    func testFamilyAndVerdict() {
        let e = event(league: "Bundesliga", key: "espn:soccer/ger.1")
        XCTAssertEqual(SportRights.family(of: "DE: Sky Sport Bundesliga 1"), "sky")
        XCTAssertEqual(SportRights.verdict(event: e, channelName: "DE: DAZN 1", country: "DE"), .allowed)
        XCTAssertEqual(SportRights.verdict(event: e, channelName: "DE: Prime Video 1", country: "DE"), .conflict)
        XCTAssertEqual(SportRights.verdict(event: e, channelName: "FR: Canal+", country: "FR"), .unknown)
        XCTAssertEqual(SportRights.verdict(event: e, channelName: "Irgendein Sender", country: "DE"), .unknown)
    }

    func testMatchSourceBands() {
        XCTAssertEqual(MatchSource.of(score: 120), .confirmed)
        XCTAssertEqual(MatchSource.of(score: 90), .guide)
        XCTAssertEqual(MatchSource.of(score: 85), .station)
        XCTAssertEqual(MatchSource.of(score: 80), .epg)
        XCTAssertEqual(MatchSource.of(score: 60), .keyword)
        XCTAssertEqual(MatchSource.of(score: 50), .manual)
        XCTAssertEqual(MatchSource.of(score: 46), .conflict)
        XCTAssertEqual(MatchSource.of(score: 40), .eventName)
        XCTAssertTrue(MatchSource.keyword.guessed)
        XCTAssertFalse(MatchSource.station.guessed)
    }
}
