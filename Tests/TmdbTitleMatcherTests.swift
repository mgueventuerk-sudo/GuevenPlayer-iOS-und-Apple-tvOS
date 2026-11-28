import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class TmdbTitleMatcherTests: XCTestCase {
    func testExactAfterCleaning() {
        XCTAssertEqual(TmdbTitleMatcher.compare(catalogTitles: ["Der Pate"], libraryTitle: "DE: Der Pate (1972) FHD"), .exact)
        XCTAssertEqual(TmdbTitleMatcher.compare(catalogTitles: ["Dune: Part Two", "Dune Part Two"], libraryTitle: "Dune.Part.Two.2024.MULTI.1080p"), .exact)
    }
    func testOriginalTitleMatches() {
        XCTAssertEqual(TmdbTitleMatcher.compare(catalogTitles: ["Der Pate", "The Godfather"], libraryTitle: "The Godfather"), .exact)
    }
    func testTypoIsApproximateOnlyForLongTitles() {
        XCTAssertEqual(TmdbTitleMatcher.compare(catalogTitles: ["Interstellar"], libraryTitle: "Intersteller"), .approximate)
        XCTAssertNil(TmdbTitleMatcher.compare(catalogTitles: ["Taken"], libraryTitle: "Token"))
    }
    func testUnrelatedRejected() {
        XCTAssertNil(TmdbTitleMatcher.compare(catalogTitles: ["Avatar"], libraryTitle: "Titanic"))
        XCTAssertNil(TmdbTitleMatcher.compare(catalogTitles: ["Avatar"], libraryTitle: ""))
    }
    func testEditDistance() {
        XCTAssertTrue(TmdbTitleMatcher.editDistanceAtMost("abc", "abd", 1))
        XCTAssertTrue(TmdbTitleMatcher.editDistanceAtMost("abc", "abcd", 1))
        XCTAssertFalse(TmdbTitleMatcher.editDistanceAtMost("abc", "xyz", 1))
        XCTAssertFalse(TmdbTitleMatcher.editDistanceAtMost("abc", "abcde", 1))
    }
}
