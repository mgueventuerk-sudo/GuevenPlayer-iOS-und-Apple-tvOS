import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class TmdbCatalogTests: XCTestCase {
    private func json(_ items: String) -> Data { Data("{\"results\":[\(items)]}".utf8) }

    func testParseMovie() {
        let d = json("""
        {"id":1,"title":"Der Film","original_title":"The Film","release_date":"2024-05-01","vote_average":7.5,"poster_path":"/a.jpg","genre_ids":[28,999],"overview":"x"},
        {"id":1,"title":"Doppelt","release_date":"2024-05-01"},
        {"id":0,"title":"Null"},
        {"id":3,"title":"A"},
        {"id":4,"release_date":"2020-01-01"}
        """)
        let r = TmdbCatalog.parse(d, series: false)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].year, "2024")
        XCTAssertEqual(r[0].genres, ["Action"])
        XCTAssertEqual(r[0].posterURL, "https://image.tmdb.org/t/p/w500/a.jpg")
        XCTAssertEqual(r[0].originalTitle, "The Film")
    }
    func testParseSeriesUsesName() {
        let r = TmdbCatalog.parse(json("{\"id\":9,\"name\":\"Die Serie\",\"first_air_date\":\"2019-01-01\",\"vote_average\":0}"), series: true)
        XCTAssertEqual(r.first?.title, "Die Serie")
        XCTAssertNil(r.first?.rating)
    }
    func testParseGarbage() { XCTAssertTrue(TmdbCatalog.parse(Data("nope".utf8), series: false).isEmpty) }
    func testLimit() {
        let items = (1...40).map { "{\"id\":\($0),\"title\":\"Film \($0)\"}" }.joined(separator: ",")
        XCTAssertEqual(TmdbCatalog.parse(json(items), series: false).count, TmdbCatalog.rowLimit)
    }
    func testPathUsesDate() {
        XCTAssertTrue(TmdbCatalog.path(series: false, feed: .newest, today: "2026-11-28").contains("primary_release_date.lte=2026-11-28"))
        XCTAssertTrue(TmdbCatalog.path(series: true, feed: .topRated, today: "x").hasPrefix("discover/tv"))
    }
    func testRowKeys() {
        XCTAssertEqual(TmdbCatalogService.rowKey(series: true, feed: .topRated), "tv.topRated")
    }
}
