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
        XCTAssertEqual(GroupNames.display("NBA LIVE"), "NBA LIVE")
        XCTAssertEqual(GroupNames.display("MOTOGP F1 4K"), "MOTOGP F1 4K")
        XCTAssertEqual(GroupNames.display("SPORT1 EXTRA"), "SPORT1 Extra")
        XCTAssertEqual(GroupNames.display("SİNEMA"), "Sinema")
    }

    func testEmptyPartsAreDropped() {
        XCTAssertEqual(GroupNames.display("||FILME||"), "Filme")
        XCTAssertEqual(GroupNames.display("   "), "")
    }
}
