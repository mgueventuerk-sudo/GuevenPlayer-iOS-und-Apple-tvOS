import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class PlaylistSourcesTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()
    private func rank(_ id: UUID) -> Int { id == a ? 0 : (id == b ? 1 : 2) }

    func testAlternatesAcrossAccounts() {
        // A1 läuft; A2, B1, B2 vorhanden → A1, B1, A2, B2
        let items = [(a, "A1"), (a, "A2"), (b, "B1"), (b, "B2")]
        let r = PlaylistSources.order(items, account: { $0.0 }, rank: rank).map(\.1)
        XCTAssertEqual(r, ["A1", "B1", "A2", "B2"])
    }
    func testThreeAccountsOwnLastPerRound() {
        let items = [(b, "B1"), (a, "A1"), (a, "A2"), (c, "C1"), (b, "B2"), (c, "C2")]
        let r = PlaylistSources.order(items, account: { $0.0 }, rank: rank).map(\.1)
        XCTAssertEqual(r, ["B1", "A1", "C1", "B2", "A2", "C2"])
    }
    func testSingleAccountKeepsOrder() {
        let items = [(a, "A1"), (a, "A2"), (a, "A3")]
        XCTAssertEqual(PlaylistSources.order(items, account: { $0.0 }, rank: rank).map(\.1), ["A1", "A2", "A3"])
    }
    func testEmpty() {
        XCTAssertTrue(PlaylistSources.order(Array<(UUID, String)>(), account: { $0.0 }, rank: rank).isEmpty)
    }
}
