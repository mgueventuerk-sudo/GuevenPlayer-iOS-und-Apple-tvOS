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

    func testBatchMatchesFindsExactAndApproximateCopies() {
        let acc = UUID()
        func movie(_ id: String, _ name: String, _ year: String?) -> Movie {
            Movie(id: id, accountID: acc, name: name, posterURL: nil, backdropURL: nil, rating: nil, year: year, streamURL: "https://x/\(id)", plot: nil, durationSec: nil, remoteID: id, categoryID: "c")
        }
        let movies = [movie("a", "Avatar", "2009"), movie("b", "DE: Der Pate (1972) FHD", "1972"), movie("c", "Intersteller", nil)]
        let recs = [
            TmdbRecommendation(tmdbID: 1, isSeries: false, title: "Der Pate", originalTitle: nil, year: "1972", rating: nil, overview: nil, posterURL: nil, genres: []),
            TmdbRecommendation(tmdbID: 2, isSeries: false, title: "Interstellar", originalTitle: nil, year: nil, rating: nil, overview: nil, posterURL: nil, genres: []),
            TmdbRecommendation(tmdbID: 3, isSeries: false, title: "Unbekannt", originalTitle: nil, year: nil, rating: nil, overview: nil, posterURL: nil, genres: []),
        ]
        let found = TmdbCatalog.matches(recs, movies: movies, series: [])
        XCTAssertEqual(found["movie:1"]?.movie?.id, "b")
        XCTAssertEqual(found["movie:1"]?.approximate, false)
        XCTAssertEqual(found["movie:2"]?.movie?.id, "c")
        XCTAssertEqual(found["movie:2"]?.approximate, true)
        XCTAssertNil(found["movie:3"])
    }
}
