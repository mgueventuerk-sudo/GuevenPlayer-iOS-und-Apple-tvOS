import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class CategoryOrderTests: XCTestCase {
    private func cat(_ id: String, _ name: String, pinned: Bool = false, order: Int? = nil) -> MediaCategory {
        MediaCategory(id: id, name: name, type: .live, accountID: UUID(), pinned: pinned, order: order)
    }

    func testCountriesThenTopics() {
        let rows = [cat("1", "Türkei · Sport"), cat("2", "Deutschland · Sport"), cat("3", "Frankreich · Sport"),
                    cat("4", "Deutschland · Vollprogramm"), cat("5", "Türkei · Vollprogramm"), cat("6", "Deutschland · Nachrichten")]
        let names = MediaCategory.displaySorted(rows).map(\.name)
        XCTAssertEqual(names, ["Deutschland · Vollprogramm", "Deutschland · Nachrichten", "Deutschland · Sport",
                               "Türkei · Vollprogramm", "Türkei · Sport", "Frankreich · Sport"])
    }

    func testPinnedAndCustomOrderStillWin() {
        let rows = [cat("1", "Deutschland · Sport"), cat("2", "Türkei · Sport", pinned: true),
                    cat("3", "Deutschland · Kinder", order: 0), cat("4", "Deutschland · Nachrichten", order: 1)]
        let names = MediaCategory.displaySorted(rows).map(\.name)
        XCTAssertEqual(names.first, "Türkei · Sport")
        XCTAssertEqual(Array(names.dropFirst().prefix(2)), ["Deutschland · Kinder", "Deutschland · Nachrichten"])
    }
}
