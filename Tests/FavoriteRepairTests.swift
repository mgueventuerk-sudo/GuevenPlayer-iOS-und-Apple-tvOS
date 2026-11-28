import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class FavoriteRepairTests: XCTestCase {
    private func ch(_ id: String, _ name: String) -> Channel {
        Channel(id: id, accountID: UUID(), name: name, originalName: name, logoURL: nil, streamURL: "http://x/\(id)", categoryID: "", epgKey: "")
    }
    func testMetaRoundTrip() {
        let m = FavoriteRepair.Meta(name: "ARD HD", groupKey: "ard")
        XCTAssertEqual(FavoriteRepair.decode(FavoriteRepair.encode(m)), m)
        XCTAssertNil(FavoriteRepair.decode("nur-name"))
    }
    func testOrphanWithSuggestion() {
        let channels = [ch("new", "ARD HD")]
        let key = "ARD HD".normalizedChannelGroupKey
        let r = FavoriteRepair.orphans(favoriteIDs: ["old"], channels: channels) { _ in .init(name: "ARD HD", groupKey: key) }
        XCTAssertEqual(r.count, 1); XCTAssertEqual(r[0].suggestion?.id, "new")
    }
    func testExistingFavoriteIsNoOrphanAndNoMetaIsSkipped() {
        let channels = [ch("a", "A")]
        XCTAssertTrue(FavoriteRepair.orphans(favoriteIDs: ["a"], channels: channels) { _ in nil }.isEmpty)
        XCTAssertTrue(FavoriteRepair.orphans(favoriteIDs: ["gone"], channels: channels) { _ in nil }.isEmpty)
    }
    func testSuggestionSkipsAlreadyFavorite() {
        let c = ch("b", "ZDF")
        let key = "ZDF".normalizedChannelGroupKey
        let r = FavoriteRepair.orphans(favoriteIDs: ["old", "b"], channels: [c]) { _ in .init(name: "ZDF", groupKey: key) }
        XCTAssertNil(r.first?.suggestion)
    }
}
