import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Port von GroupNamingTest (Android): einheitliche Gruppennamen und -ordnung in „Alle Zugänge“.
final class GroupNamingTests: XCTestCase {
    func testProviderDecorationsBecomeCountryAndTopic() {
        XCTAssertEqual(CategoryTopics.classify("MOVIE", "|DE| ✪ SCI-FI").label, "Deutschland · Science-Fiction")
        XCTAssertEqual(CategoryTopics.classify("MOVIE", "|DE| ✪ NEUE FILME").label, "Deutschland · Neuheiten")
        XCTAssertEqual(CategoryTopics.classify("LIVE", "DE | Sport").label, "Deutschland · Sport")
    }

    func testGroupsWithoutTopicGetTheSameFormat() {
        XCTAssertEqual(CategoryTopics.classify("MOVIE", "|DE| ✪ FILME 2023").label, "Deutschland · Filme 2023")
        XCTAssertEqual(CategoryTopics.classify("LIVE", "Eigene Sender").label, "Eigene Sender")
    }

    func testAbbreviationsStayUppercaseWordsAreNormalised() {
        XCTAssertEqual(CategoryTopics.labelWithoutTopic("DE ▸ KINO UHD", "DE", "Deutschland"), "Deutschland · Kino UHD")
        XCTAssertEqual(CategoryTopics.labelWithoutTopic("|DE| VIP KANÄLE", "DE", "Deutschland"), "Deutschland · VIP Kanäle")
    }

    func testOrderIsCountryThenTopicThenAlphabet() {
        let acc = UUID()
        func cat(_ id: String, _ name: String) -> MediaCategory { MediaCategory(id: id, name: name, type: .movie, accountID: acc) }
        let sorted = MediaCategory.displaySorted([
            cat("a", "TR | Action"), cat("b", "DE | Filme 2024"), cat("c", "DE | Action"), cat("d", "DE | Filme 2023"),
            cat("e", "DE | Neuheiten"), cat("f", "Eigene"), cat("g", "DE | XXX"),
        ])
        XCTAssertEqual(sorted.map(\.id), ["e", "c", "d", "b", "g", "a", "f"])
    }

    func testPinnedGroupsComeFirstThenOwnOrder() {
        let acc = UUID()
        var pinned = MediaCategory(id: "p", name: "TR | Action", type: .movie, accountID: acc); pinned.pinned = true
        let normal = MediaCategory(id: "n", name: "DE | Action", type: .movie, accountID: acc)
        XCTAssertEqual(MediaCategory.displaySorted([normal, pinned]).map(\.id), ["p", "n"])
    }

    func testSameTopicSameKeyAcrossProviderSpellings() {
        XCTAssertEqual(CategoryTopics.classify("LIVE", "DE | Sport").key, CategoryTopics.classify("LIVE", "Deutschland ▸ Sport").key)
        XCTAssertNotEqual(CategoryTopics.classify("LIVE", "DE | Sport").key, CategoryTopics.classify("MOVIE", "DE | Sport").key)
    }

    func testSportDoesNotMatchInsideWords() {
        XCTAssertNil(CategoryTopics.classify("LIVE", "DE | Transport").topic)
    }
}
