import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class FavoriteOrderTests: XCTestCase {
    func testKnownInOrderUnknownOnTop() {
        let r = FavoriteOrder.apply(["b", "a"], to: ["a", "b", "c"], id: { $0 })
        XCTAssertEqual(r, ["c", "b", "a"])
    }
    func testEmptyOrderKeepsItems() {
        XCTAssertEqual(FavoriteOrder.apply([], to: ["x", "y"], id: { $0 }), ["x", "y"])
    }
    func testStaleIdsIgnored() {
        XCTAssertEqual(FavoriteOrder.apply(["gone", "a"], to: ["a"], id: { $0 }), ["a"])
    }
    func testMoveClampedAndNoop() {
        XCTAssertEqual(FavoriteOrder.move(["a", "b", "c"], from: 2, by: -1), ["a", "c", "b"])
        XCTAssertEqual(FavoriteOrder.move(["a", "b", "c"], from: 0, by: -1), ["a", "b", "c"])
        XCTAssertEqual(FavoriteOrder.move(["a", "b", "c"], from: 0, by: 5), ["b", "c", "a"])
        XCTAssertEqual(FavoriteOrder.move(["a"], from: 3, by: 1), ["a"])
    }
}
