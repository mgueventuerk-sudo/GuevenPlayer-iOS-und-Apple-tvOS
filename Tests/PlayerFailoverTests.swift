import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Quellenwechsel ohne Dialog: nächste ungetestete Quelle, Umbruch, freier Platz beim zweiten Zugang.
final class PlayerFailoverTests: XCTestCase {
    func testNextUntriedGoesForwardFirst() {
        XCTAssertEqual(SourceFailover.nextUntried(current: 0, count: 3, tried: [0]), 1)
        XCTAssertEqual(SourceFailover.nextUntried(current: 1, count: 3, tried: [0, 1]), 2)
    }

    func testNextUntriedWrapsToEarlierSources() {
        XCTAssertEqual(SourceFailover.nextUntried(current: 2, count: 3, tried: [2]), 0)
        XCTAssertEqual(SourceFailover.nextUntried(current: 2, count: 4, tried: [2, 0]), 3)
        XCTAssertEqual(SourceFailover.nextUntried(current: 2, count: 4, tried: [2, 3, 0]), 1)
    }

    func testNextUntriedSkipsTriedAndEndsWhenAllTried() {
        XCTAssertEqual(SourceFailover.nextUntried(current: 0, count: 4, tried: [0, 1]), 2)
        XCTAssertNil(SourceFailover.nextUntried(current: 1, count: 3, tried: [0, 1, 2]))
    }

    func testNextUntriedWithSingleSourceIsNil() {
        XCTAssertNil(SourceFailover.nextUntried(current: 0, count: 1, tried: []))
        XCTAssertNil(SourceFailover.nextUntried(current: 0, count: 0, tried: []))
    }

    func testNextUntriedNeverReturnsCurrentOrOutOfRange() {
        for count in 2...6 {
            for current in 0..<count {
                if let next = SourceFailover.nextUntried(current: current, count: count, tried: [current]) {
                    XCTAssertNotEqual(next, current)
                    XCTAssertTrue((0..<count).contains(next))
                }
            }
        }
    }

    func testFreeSlotRules() {
        XCTAssertTrue(SourceFailover.hasFreeSlot(active: nil, max: nil), "unbekannt = eine freie Leitung")
        XCTAssertTrue(SourceFailover.hasFreeSlot(active: 0, max: 1))
        XCTAssertFalse(SourceFailover.hasFreeSlot(active: 1, max: 1))
        XCTAssertTrue(SourceFailover.hasFreeSlot(active: 1, max: 2))
        XCTAssertFalse(SourceFailover.hasFreeSlot(active: nil, max: 0))
        XCTAssertFalse(SourceFailover.hasFreeSlot(active: 3, max: 2))
    }

    func testStandbyCandidateOrderIncludesEarlierSources() {
        XCTAssertEqual(SourceFailover.candidateOrder(current: 0, count: 3), [1, 2])
        XCTAssertEqual(SourceFailover.candidateOrder(current: 1, count: 3), [2, 0])
        XCTAssertEqual(SourceFailover.candidateOrder(current: 2, count: 3), [0, 1])
        XCTAssertTrue(SourceFailover.candidateOrder(current: 0, count: 1).isEmpty)
    }

    func testMaxStandbysIsTwo() {
        XCTAssertEqual(SourceFailover.maxStandbys, 2)
    }

    func testStableResetWindow() {
        XCTAssertEqual(SourceFailover.stableResetSeconds, 30)
    }
}
