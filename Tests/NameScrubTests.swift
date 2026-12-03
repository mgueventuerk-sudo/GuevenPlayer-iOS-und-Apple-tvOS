import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class NameScrubTests: XCTestCase {
    private func name(_ raw: String) -> String { NameCleaning.clean(raw).name }

    func testQualityAndCountryAreRemovedFromChannelNames() {
        XCTAssertEqual(name("TR: TRT 1 HD"), "TRT 1")
        XCTAssertEqual(name("TR| Show TV FHD"), "Show TV")
        XCTAssertEqual(name("DE - ZDF 4K"), "ZDF")
        XCTAssertEqual(name("AR ► MBC 1 HD"), "MBC 1")
        XCTAssertEqual(name("EU: Eurosport 1 8K"), "Eurosport 1")
        XCTAssertEqual(name("EU Euronews"), "Euronews")
        XCTAssertEqual(name("RTL hd"), "RTL")
        XCTAssertEqual(name("RTL Full HD"), "RTL")
        XCTAssertEqual(name("Sky Sport DE"), "Sky Sport")
        XCTAssertEqual(name("TRT 1 ᴴᴰ"), "TRT 1")
        XCTAssertEqual(name("ARD HD+"), "ARD")
    }

    func testPlainNamesStayUntouched() {
        XCTAssertEqual(name("Sport1"), "Sport1")
        XCTAssertEqual(name("TRT 1"), "TRT 1")
        XCTAssertEqual(name("Arte"), "Arte")
        XCTAssertEqual(name("WDR (Köln)"), "WDR (Köln)")
        XCTAssertEqual(name("Das Erste"), "Das Erste")
    }

    func testMoviesAndSeriesLoseQualityTags() {
        XCTAssertEqual(name("DE: Der Pate (1972) FHD"), "Der Pate")
        XCTAssertEqual(name("Dune Part Two 4K"), "Dune Part Two")
    }

    func testOriginalNameIsKeptForGrouping() {
        let r = NameCleaning.clean("TR: TRT 1 HD")
        XCTAssertEqual(r.original, "TR: TRT 1 HD")
        XCTAssertEqual(r.resolution, "HD")
    }
}
