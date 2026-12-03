import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Xtream liefert `backdrop_path` als Liste; als Text gespeichert war das ein ungültiges Bild.
final class ImageURLTests: XCTestCase {
    func testPlainURLStays() { XCTAssertEqual(ImageURL.clean("https://a.b/c.jpg"), "https://a.b/c.jpg") }
    func testListDescriptionYieldsFirstURL() {
        XCTAssertEqual(ImageURL.clean("(\n    \"https://a.b/c.jpg\",\n    \"https://a.b/d.jpg\"\n)"), "https://a.b/c.jpg")
    }
    func testJSONArrayText() { XCTAssertEqual(ImageURL.clean("[\"http://x.y/z.png\"]"), "http://x.y/z.png") }
    func testNilEmptyAndGarbage() {
        XCTAssertNil(ImageURL.clean(nil))
        XCTAssertNil(ImageURL.clean(""))
        XCTAssertNil(ImageURL.clean("null"))
        XCTAssertNil(ImageURL.clean("(\n)"))
    }
}

final class TmdbLogoPickTests: XCTestCase {
    private func l(_ p: String, _ lang: String?, _ v: Double) -> TMDBService.LogoCandidate { .init(filePath: p, language: lang, voteAverage: v) }
    func testGermanBeatsBetterRatedEnglish() { XCTAssertEqual(TMDBService.pickLogo([l("/en.png", "en", 9), l("/de.png", "de", 3)]), "/de.png") }
    func testBestVoteWithinLanguage() { XCTAssertEqual(TMDBService.pickLogo([l("/a.png", "en", 3), l("/b.png", "en", 5)]), "/b.png") }
    func testNoLanguageAfterEnglish() { XCTAssertEqual(TMDBService.pickLogo([l("/n.png", nil, 9), l("/en.png", "en", 1)]), "/en.png") }
    func testSvgAndForeignSkipped() { XCTAssertNil(TMDBService.pickLogo([l("/x.svg", "de", 9), l("/fr.png", "fr", 9)])) }
    func testEmpty() { XCTAssertNil(TMDBService.pickLogo([])) }
    func testTieKeepsFirst() { XCTAssertEqual(TMDBService.pickLogo([l("/1.png", "de", 5), l("/2.png", "de", 5)]), "/1.png") }
}
