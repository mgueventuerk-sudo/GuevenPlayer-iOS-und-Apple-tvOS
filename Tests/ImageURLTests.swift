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
