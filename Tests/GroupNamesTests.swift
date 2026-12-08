import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class GroupNamesTests: XCTestCase {
    func testSeparatorsBecomeMiddleDot() {
        XCTAssertEqual(GroupNames.display("TR| ULUSAL HD"), "TR · Ulusal HD")
        XCTAssertEqual(GroupNames.display("SPORT / DAZN"), "Sport · DAZN")
        XCTAssertEqual(GroupNames.display("  DE | NACHRICHTEN  "), "DE · Nachrichten")
    }

    func testMixedCaseStaysUntouched() {
        XCTAssertEqual(GroupNames.display("Deutschland · Sport"), "Deutschland · Sport")
        XCTAssertEqual(GroupNames.display("Sky Sport"), "Sky Sport")
    }

    func testShortWordsAcronymsAndDigitsStay() {
        XCTAssertEqual(GroupNames.display("NBA LIVE"), "NBA Live")
        XCTAssertEqual(GroupNames.display("MOTOGP F1 4K"), "MOTOGP F1 4K")
        XCTAssertEqual(GroupNames.display("SPORT1 EXTRA"), "SPORT1 Extra")
        XCTAssertEqual(GroupNames.display("SİNEMA"), "Sinema")
    }

    func testEmptyPartsAreDropped() {
        XCTAssertEqual(GroupNames.display("||FILME||"), "Filme")
        XCTAssertEqual(GroupNames.display("   "), "")
    }
}

final class ChannelNoiseTests: XCTestCase {
    func testSeparatorLinesAreDetected() {
        for name in ["##### ULUSAL #####", "=== SPORT ===", "*** HD ***", "----------", "  ##### ULUSAL #####  ", "≣≣≣≣ TR | ULUSAL | ...", "≣≣≣≣ TR | KANALLAR", "═══ SPORT ═══", "▬▬▬ X"] {
            XCTAssertTrue(ChannelNoise.isSeparator(name), name)
        }
    }

    func testRealChannelsAreKept() {
        for name in ["TRT 1", "A&E", "Sky Sport 1", "TR| TRT 1", "24/7 Kanal", "Das Erste -", "#1 Hits", "ATV HD", "★ Sport", "🔴🔴🔴 LIVE", "...TV", "TR | ULUSAL"] {
            XCTAssertFalse(ChannelNoise.isSeparator(name), name)
        }
    }
}
