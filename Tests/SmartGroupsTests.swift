import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SmartGroupsTests: XCTestCase {
    private func channel(_ name: String, in category: String = "mixed") -> Channel {
        Channel(id: UUID().uuidString, accountID: UUID(), name: name, originalName: name, logoURL: nil, streamURL: "http://x/\(name)", categoryID: category, epgKey: "")
    }

    func testMixedGroupNames() {
        for name in ["DE", "EU", "Europa", "Deutschland", "ALL", "International"] { XCTAssertTrue(SmartGroups.isMixedGroup(name), name) }
    }

    func testTopicGroupsAreNotMixed() {
        for name in ["DE | Sport", "Deutschland · Nachrichten", "Türkei Kinder", "Deutschland · Filme 2025"] { XCTAssertFalse(SmartGroups.isMixedGroup(name), name) }
    }

    func testNameWithoutSignalStaysEvenIfKnownBrand() {
        // Keine Marken-Heuristik mehr: „Das Erste HD“ trägt weder Länderkürzel noch Rubrik-Wort.
        XCTAssertNil(SmartGroups.target(for: channel("Das Erste HD"), groupCountry: nil))
        XCTAssertNil(SmartGroups.target(for: channel("TRT 1 HD"), groupCountry: nil))
    }

    func testSportKeywordUsesGroupCountry() {
        XCTAssertEqual(SmartGroups.target(for: channel("Sky Sport 1 HD"), groupCountry: "DE"), "Deutschland · Sport")
    }

    func testPrefixCountryWins() {
        XCTAssertEqual(SmartGroups.target(for: channel("TR: Show TV"), groupCountry: "DE"), "Türkei · Vollprogramm")
    }

    func testPrefixWithoutTopicIsWeitere() {
        XCTAssertEqual(SmartGroups.target(for: channel("DE: Irgendwas"), groupCountry: nil), "Deutschland · Weitere")
    }

    func testNewsChannel() {
        XCTAssertEqual(SmartGroups.target(for: channel("Euro News HD"), groupCountry: "DE"), "Deutschland · Nachrichten")
    }

    // Negativtests
    func testUnknownChannelStays() {
        XCTAssertNil(SmartGroups.target(for: channel("Zzzqq Kanal 77"), groupCountry: nil))
    }

    func testUnknownChannelWithGroupCountryAndNoTopicStays() {
        XCTAssertNil(SmartGroups.target(for: channel("Zzzqq Kanal 77"), groupCountry: "DE"))
    }

    func testLockedAndHiddenGroupsUntouched() {
        let account = UUID()
        var categories = [
            MediaCategory(id: "a", name: "EU", type: .live, accountID: account, locked: true),
            MediaCategory(id: "b", name: "DE", type: .live, accountID: account, hidden: true)
        ]
        var channels = [channel("Das Erste HD", in: "a"), channel("ZDF HD", in: "b")]
        let moved = SmartGroups.apply(accountID: account, categories: &categories, channels: &channels).movedChannels
        XCTAssertEqual(moved, 0)
        XCTAssertEqual(channels.map(\.categoryID), ["a", "b"])
    }

    func testApplyMovesAndRemovesEmptyMixedGroup() {
        let account = UUID()
        var categories = [MediaCategory(id: "mixed", name: "EU", type: .live, accountID: account)]
        var channels = [channel("DE: Das Erste HD"), channel("TR: TRT 1"), channel("DE: Sky Sport 1")]
        let moved = SmartGroups.apply(accountID: account, categories: &categories, channels: &channels).movedChannels
        XCTAssertEqual(moved, 3)
        XCTAssertFalse(categories.contains { $0.id == "mixed" })
        XCTAssertEqual(Set(categories.map(\.name)), ["Deutschland · Weitere", "Türkei · Weitere", "Deutschland · Sport"])
        XCTAssertEqual(Set(channels.map(\.categoryID)), Set(categories.map(\.id)))
    }

    func testApplyKeepsGroupWithRemainingChannels() {
        let account = UUID()
        var categories = [MediaCategory(id: "mixed", name: "EU", type: .live, accountID: account)]
        var channels = [channel("DE: Das Erste HD"), channel("Zzzqq Kanal 77")]
        SmartGroups.apply(accountID: account, categories: &categories, channels: &channels)
        XCTAssertTrue(categories.contains { $0.id == "mixed" })
        XCTAssertEqual(channels.last?.categoryID, "mixed")
    }
}
