import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SearchEngineTests: XCTestCase {
    private func channel(_ id: String, _ name: String, account: UUID) -> Channel {
        Channel(id: id, accountID: account, name: name, originalName: name, logoURL: nil, streamURL: "http://x/\(id)", categoryID: "", epgKey: "")
    }

    func testTooShortQueryFindsNothing() {
        let out = SearchEngine.run(query: "a", channels: [], movies: [], series: [], names: [:], cache: [:])
        XCTAssertTrue(out.hits.isEmpty)
        XCTAssertTrue(out.added.isEmpty)
    }

    func testRanksExactBeforeContainsAndReportsCacheEntries() {
        let account = UUID()
        let rows = [channel("1", "xx sky sport", account: account), channel("2", "sky sport", account: account)]
        let out = SearchEngine.run(query: "sky sport", channels: rows, movies: [], series: [], names: [account: "Konto"], cache: [:])
        XCTAssertEqual(out.hits.map(\.id), ["2", "1"])
        XCTAssertEqual(out.hits.first?.source, "Konto")
        XCTAssertEqual(out.added["sky sport"], "sky sport")
    }

    func testUsesCacheInsteadOfRenormalizing() {
        let account = UUID()
        let rows = [channel("1", "Sky Sport", account: account)]
        let out = SearchEngine.run(query: "sky", channels: rows, movies: [], series: [], names: [:], cache: ["Sky Sport": "sky sport"])
        XCTAssertEqual(out.hits.count, 1)
        XCTAssertNil(out.added["Sky Sport"])
    }
}
