import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class NameSortSearchTests: XCTestCase {
    func testNaturalNumbers() {
        let names = ["Sky Sport 10", "Sky Sport 2", "Sky Sport 1"]
        XCTAssertEqual(NameSort.sorted(names) { $0 }, ["Sky Sport 1", "Sky Sport 2", "Sky Sport 10"])
    }

    func testPrefixAndQualityIgnored() {
        XCTAssertEqual(NameSort.key("ARD-alpha"), "ard alpha")
        XCTAssertEqual(NameSort.key("ZDF neo"), "zdf neo")
        XCTAssertEqual(NameSort.key("|DE| ✪ RTL HD"), "rtl")
        let names = ["TR: Show TV", "DE: ARD", "|DE| Zdf FHD"]
        XCTAssertEqual(NameSort.sorted(names) { $0 }, ["DE: ARD", "TR: Show TV", "|DE| Zdf FHD"])
    }

    func testSearchAnyWordOrder() {
        XCTAssertNotNil(SearchMatch.score(SearchMatch.tokens("sport sky"), in: "sky sport 1"))
    }

    func testSearchCompactAndRanking() {
        XCTAssertNotNil(SearchMatch.score(SearchMatch.tokens("sky sport"), in: "skysport 1"))
        let rows = ["xx sky sport", "sky sport", "sky sport hd 2"]
        let out = SearchMatch.filter(rows, query: "sky sport") { [$0] }
        XCTAssertEqual(out, ["sky sport", "sky sport hd 2", "xx sky sport"])
    }

    func testSearchNegative() {
        XCTAssertNil(SearchMatch.score(SearchMatch.tokens("zdf sport"), in: "sky sport 1"))
        XCTAssertTrue(SearchMatch.filter(["a"], query: "   ") { [$0] } == ["a"])
    }
}

final class KeychainFallbackTests: XCTestCase {
    func testRoundTripAndDelete() {
        let key = "test.fallback.\(UUID().uuidString)"
        KeychainStore.set("geheim", key: key)
        XCTAssertEqual(KeychainStore.get(key), "geheim")
        KeychainStore.delete(key)
        XCTAssertNil(KeychainStore.get(key))
    }
}
