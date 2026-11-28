import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class TmdbGenresTests: XCTestCase {
    func testNamesDropUnknown() { XCTAssertEqual(TmdbGenreNames.of([28, 999999, 18]), ["Action", "Drama"]) }
    func testPreferredByCountThenFirstSeen() {
        XCTAssertEqual(GenreRanking.preferredGenres([["Drama", "Krimi"], ["Krimi"], ["Horror"]]), ["Krimi", "Drama"])
        XCTAssertEqual(GenreRanking.preferredGenres([["B"], ["A"]]), ["B", "A"])
        XCTAssertEqual(GenreRanking.preferredGenres([]), [])
    }
    func testRankStable() {
        let items = [("a", ["X"]), ("b", ["Y"]), ("c", ["Y"]), ("d", ["X"])]
        XCTAssertEqual(GenreRanking.rank(items, preferred: ["Y"], genres: { $0.1 }).map(\.0), ["b", "c", "a", "d"])
        XCTAssertEqual(GenreRanking.rank(items, preferred: [], genres: { $0.1 }).map(\.0), ["a", "b", "c", "d"])
    }
}
