import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class CategoryMergeTests: XCTestCase {
    private let a = UUID(), b = UUID()
    private func cat(_ id: String, _ name: String, _ acc: UUID, locked: Bool = false) -> MediaCategory {
        MediaCategory(id: id, name: name, type: .live, accountID: acc, locked: locked)
    }

    func testSingleAccountUntouched() {
        let c = [cat("1", "DE | Sport", a), cat("2", "Deutschland ▸ Sport", a)]
        XCTAssertEqual(CategoryMerge.merge(c, accountCount: 1), c)
    }
    func testSameTopicAcrossAccountsMerged() {
        let r = CategoryMerge.merge([cat("1", "DE | Sport", a), cat("2", "Deutschland ▸ Sport", b)], accountCount: 2)
        XCTAssertEqual(r.count, 1)
        XCTAssertTrue(r[0].id.hasPrefix(CategoryMerge.prefix))
        XCTAssertEqual(Set(r[0].memberIDs ?? []), ["1", "2"])
        XCTAssertTrue(r[0].name.contains("Sport"))
    }
    func testSameAccountNotMerged() {
        let r = CategoryMerge.merge([cat("1", "DE | Sport", a), cat("2", "DE ▸ Sport", a)], accountCount: 2)
        XCTAssertEqual(r.count, 2)
    }
    func testLockedNeverMerged() {
        let r = CategoryMerge.merge([cat("1", "DE | Sport", a, locked: true), cat("2", "DE ▸ Sport", b)], accountCount: 2)
        XCTAssertEqual(r.count, 2); XCTAssertTrue(r.contains { $0.id == "1" && $0.locked })
    }
    func testDifferentTopicsStaySeparate() {
        let r = CategoryMerge.merge([cat("1", "DE | Sport", a), cat("2", "DE | Kinder", b)], accountCount: 2)
        XCTAssertEqual(r.count, 2)
    }
    func testMemberIDs() {
        let r = CategoryMerge.merge([cat("1", "DE | Sport", a), cat("2", "DE ▸ Sport", b)], accountCount: 2)
        XCTAssertEqual(CategoryMerge.memberIDs(of: r[0].id, in: r), ["1", "2"])
        XCTAssertEqual(CategoryMerge.memberIDs(of: "x", in: r), ["x"])
    }
}
