import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SortPolicyTests: XCTestCase {
    func testAutoIsAlphabeticalOnlyForAllAccounts() {
        XCTAssertTrue(SortPolicy.isAlphabetical(SortPolicy.auto, allAccounts: true))
        XCTAssertFalse(SortPolicy.isAlphabetical(SortPolicy.auto, allAccounts: false))
    }

    func testExplicitChoicesIgnoreScope() {
        for all in [true, false] {
            XCTAssertTrue(SortPolicy.isAlphabetical(SortPolicy.alphabetical, allAccounts: all))
            XCTAssertFalse(SortPolicy.isAlphabetical(SortPolicy.provider, allAccounts: all))
        }
    }

    func testUnknownValueBehavesLikeAuto() {
        XCTAssertFalse(SortPolicy.isAlphabetical("???", allAccounts: false))
        XCTAssertTrue(SortPolicy.isAlphabetical("???", allAccounts: true))
    }

    private func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    func testLegacySwitchOffBecomesProviderOrder() throws {
        XCTAssertEqual(try decode(#"{"channelsAlphabetical":false}"#).groupSort, SortPolicy.provider)
    }

    func testLegacySwitchOnStaysAuto() throws {
        XCTAssertEqual(try decode(#"{"channelsAlphabetical":true}"#).groupSort, SortPolicy.auto)
    }

    func testLegacySwitchDoesNotOverrideExplicitChoice() throws {
        XCTAssertEqual(try decode(#"{"channelsAlphabetical":false,"groupSort":"A–Z"}"#).groupSort, SortPolicy.alphabetical)
    }

    func testChoiceSurvivesEncodeDecode() throws {
        var settings = AppSettings()
        settings.groupSort = SortPolicy.provider
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).groupSort, SortPolicy.provider)
    }
}
