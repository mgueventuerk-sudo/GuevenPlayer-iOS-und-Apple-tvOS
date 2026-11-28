import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SportmonksTests: XCTestCase {
    func testStatus() {
        XCTAssertEqual(Sportmonks.statusText(1), "scheduled")
        XCTAssertEqual(Sportmonks.statusText(5), "final")
        XCTAssertEqual(Sportmonks.statusText(3), "in progress")
        XCTAssertNil(Sportmonks.statusText(99))
    }
    func testWithoutToken() {
        XCTAssertEqual(Sportmonks.withoutToken("https://a/x?api_token=abc&page=2"), "https://a/x?page=2")
        XCTAssertEqual(Sportmonks.withoutToken("https://a/x?page=2&api_token=abc"), "https://a/x?page=2")
        XCTAssertEqual(Sportmonks.withoutToken("https://a/x?api_token=abc"), "https://a/x")
    }
    func testNextPageHostCheck() {
        let ok: [String: Any] = ["pagination": ["has_more": true, "next_page": "https://api.sportmonks.com/v3/football/x?page=2"]]
        XCTAssertNotNil(Sportmonks.nextPage(ok))
        let evil: [String: Any] = ["pagination": ["has_more": true, "next_page": "https://api.sportmonks.com.fremd.example/x"]]
        XCTAssertNil(Sportmonks.nextPage(evil))
        XCTAssertNil(Sportmonks.nextPage(["pagination": ["has_more": false, "next_page": "https://api.sportmonks.com/x"]]))
    }
    func testParse() {
        let json: [String: Any] = ["data": [[
            "id": 7, "league_id": 82, "starting_at_timestamp": 1_800_000_000, "state_id": 1,
            "participants": [["name": "A", "meta": ["location": "home"]], ["name": "B", "meta": ["location": "away"]]],
        ], ["id": 8]]]
        let r = Sportmonks.parse(json, leagueName: "L")
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].id, "sm:82#7")
        XCTAssertEqual(r[0].homeTeam, "A")
        XCTAssertEqual(r[0].title, "A – B")
    }
}
