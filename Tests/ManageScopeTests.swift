import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Stufe U: „Kategorien verwalten“ wirkt nur auf den aktiven Zugang; Favoriten-Reihenfolge je Sparte.
@MainActor
final class ManageScopeTests: XCTestCase {
    private let a = UUID(), b = UUID()

    private func store() -> AppStore {
        let s = AppStore()
        s.channels = []; s.movies = []; s.series = []
        s.categories = [
            MediaCategory(id: "a1", name: "A1", type: .live, accountID: a),
            MediaCategory(id: "a2", name: "A2", type: .live, accountID: a),
            MediaCategory(id: "b1", name: "B1", type: .live, accountID: b),
            MediaCategory(id: "b2", name: "B2", type: .live, accountID: b),
        ]
        return s
    }

    func testMovingOnlyTouchesGivenAccount() {
        let s = store()
        s.moveCategory(id: "a1", type: .live, by: 1, account: a)
        XCTAssertNotNil(s.categories.first { $0.id == "a1" }?.order)
        XCTAssertNil(s.categories.first { $0.id == "b1" }?.order)
        XCTAssertNil(s.categories.first { $0.id == "b2" }?.order)
        let a1 = s.categories.first { $0.id == "a1" }!.order!, a2 = s.categories.first { $0.id == "a2" }!.order!
        XCTAssertGreaterThan(a1, a2)
    }

    func testResetOnlyTouchesGivenAccount() {
        let s = store()
        for i in s.categories.indices { s.categories[i].hidden = true; s.categories[i].order = i }
        s.resetCategories(type: .live, account: a)
        XCTAssertFalse(s.categories.first { $0.id == "a1" }!.hidden)
        XCTAssertNil(s.categories.first { $0.id == "a1" }?.order)
        XCTAssertTrue(s.categories.first { $0.id == "b1" }!.hidden)
        XCTAssertNotNil(s.categories.first { $0.id == "b1" }?.order)
    }

    func testFavoriteOrderIsStoredPerType() {
        let s = store()
        let before = (s.favoriteOrder(for: .live), s.favoriteOrder(for: .movie), s.favoriteOrder(for: .series))
        defer {
            s.saveFavoriteOrder(before.0, type: .live)
            s.saveFavoriteOrder(before.1, type: .movie)
            s.saveFavoriteOrder(before.2, type: .series)
        }
        s.saveFavoriteOrder(["m2", "m1"], type: .movie)
        s.saveFavoriteOrder(["s1"], type: .series)
        s.saveFavoriteOrder(["c1"], type: .live)
        XCTAssertEqual(s.favoriteOrder(for: .movie), ["m2", "m1"])
        XCTAssertEqual(s.favoriteOrder(for: .series), ["s1"])
        XCTAssertEqual(s.favoriteOrder(for: .live), ["c1"])
    }
}
