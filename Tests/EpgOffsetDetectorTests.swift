import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class EpgOffsetDetectorTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private func shows(_ pairs: (String, TimeInterval)...) -> [EpgShow] { pairs.map { EpgShow(title: $0.0, start: base.addingTimeInterval($0.1)) } }

    func testOneHourLaterGivesPlusOne() {
        let stored = shows(("Tagesschau", 0), ("Wetter", 3600))
        let live = shows(("Tagesschau", 3600), ("Wetter", 7200))
        XCTAssertEqual(EpgOffsetDetector.vote(stored: stored, live: live, maxHours: 12), 1)
    }

    func testNoOffsetGivesZero() {
        XCTAssertEqual(EpgOffsetDetector.vote(stored: shows(("Krimi", 0)), live: shows(("Krimi", 60)), maxHours: 12), 0)
    }

    func testNonWholeHourDoesNotCount() {
        XCTAssertNil(EpgOffsetDetector.vote(stored: shows(("Krimi", 0)), live: shows(("Krimi", 5400)), maxHours: 12))
    }

    func testNoSameTitleNoVote() {
        XCTAssertNil(EpgOffsetDetector.vote(stored: shows(("A", 0)), live: shows(("B", 3600)), maxHours: 12))
    }

    func testBeyondLimitDoesNotCount() {
        XCTAssertNil(EpgOffsetDetector.vote(stored: shows(("A", 0)), live: shows(("A", 5 * 3600)), maxHours: 3))
    }

    func testTooFewChannels() {
        XCTAssertNil(EpgOffsetDetector.suggest(votes: [1, 1, 1, 1]))
    }

    func testClearMajoritySuggests() {
        let f = EpgOffsetDetector.suggest(votes: [1, 1, 1, 1, 1, 1, 0, 2])
        XCTAssertEqual(f, EpgOffsetFinding(hours: 1, channels: 8, agreeing: 6))
    }

    func testZeroMajorityOrMixedGivesNothing() {
        XCTAssertNil(EpgOffsetDetector.suggest(votes: [0, 0, 0, 0, 0, 0, 1]))
        XCTAssertNil(EpgOffsetDetector.suggest(votes: [1, 1, 1, 2, 2, 2, 0, 0]))
    }

    func testTitleNormalizationIgnoresCaseAndPunctuation() {
        XCTAssertEqual(EpgOffsetDetector.vote(stored: shows(("Tages-Schau!", 0)), live: shows(("tagesschau", 7200)), maxHours: 12), 2)
    }

    func testShortEpgParsing() {
        let title = Data("Tagesschau".utf8).base64EncodedString()
        let json = #"{"epg_listings":[{"title":"\#(title)","start_timestamp":"1700000000","stop_timestamp":"1700003600"},{"title":"","start_timestamp":"1"},{"title":"x"}]}"#
        let shows = XtreamService.parseShortEpg(Data(json.utf8))
        XCTAssertEqual(shows, [EpgShow(title: "Tagesschau", start: Date(timeIntervalSince1970: 1_700_000_000))])
        XCTAssertTrue(XtreamService.parseShortEpg(Data("[]".utf8)).isEmpty)
    }
}
