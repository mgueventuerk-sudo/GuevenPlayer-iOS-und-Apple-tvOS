import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class CombinedConfigTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()

    func testRanksFollowOrderThenAppearance() {
        let r = CombinedConfig.ranks(order: [c, UUID()], present: [a, b, c])
        XCTAssertEqual(r[c], 0)
        XCTAssertEqual(r[a], 1)
        XCTAssertEqual(r[b], 2)
    }

    func testMovedForwardSwapsWithPredecessor() {
        XCTAssertEqual(CombinedConfig.movedForward(b, order: [], all: [a, b, c]), [b, a, c])
        XCTAssertEqual(CombinedConfig.movedForward(a, order: [], all: [a, b, c]), [a, b, c])
    }

    func testSettingsDefaultsAndRoundTrip() throws {
        let fresh = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(fresh.combinedAutoSwitch)
        XCTAssertFalse(fresh.combinedByAccount)
        var s = AppSettings()
        s.combinedAutoSwitch = false; s.combinedByAccount = true; s.combinedExcluded = [a]; s.combinedOrder = [b, a]
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(back.combinedAutoSwitch)
        XCTAssertTrue(back.combinedByAccount)
        XCTAssertEqual(back.combinedExcluded, [a])
        XCTAssertEqual(back.combinedOrder, [b, a])
    }

    func testMergeUsesChosenAccountOrderAndExcludedAccountsDropOut() {
        func ch(_ id: String, _ acc: UUID, _ pos: Int) -> Channel {
            Channel(id: id, accountID: acc, name: "Das Erste HD", originalName: "Das Erste HD", logoURL: nil, streamURL: "http://x/\(id)", categoryID: "c", epgKey: "ard.de", listPosition: pos)
        }
        let chans = [ch("a", a, 0), ch("b", b, 0)]
        XCTAssertEqual(CombinedChannels.merge(chans).channels.first?.id, "a")
        XCTAssertEqual(CombinedChannels.merge(chans, accountOrder: [b, a]).channels.first?.id, "b")
        var settings = AppSettings()
        settings.showAllAccounts = true
        settings.combinedExcluded = [b]
        let visible = DerivedLibraryComputer.visibleChannels(channels: chans, categories: [], settings: settings, activeAccount: nil, unlockedCategoryIDs: [], favoriteKeys: [])
        XCTAssertEqual(visible.map(\.id), ["a"])
    }
}
