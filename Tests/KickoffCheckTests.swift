import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class KickoffCheckTests: XCTestCase {
    private let kick = Date(timeIntervalSince1970: 1_800_000_000)
    private func event() -> SportEvent {
        SportEvent(id: "e1", league: "Bundesliga", sport: "soccer", title: "x", homeTeam: "Borussia Dortmund", awayTeam: "Bayern München", start: kick, status: "scheduled")
    }
    private func prog(_ t: String, _ d: String? = nil) -> EpgProgram {
        EpgProgram(id: UUID().uuidString, channelKey: "c", title: t, description: d, start: kick.addingTimeInterval(-60), end: kick.addingTimeInterval(7200))
    }
    func testConfirmed() { XCTAssertEqual(KickoffCheck.verdict(event: event(), programs: [prog("Dortmund - Bayern")]), .confirmed) }
    func testOtherPairing() { XCTAssertEqual(KickoffCheck.verdict(event: event(), programs: [prog("Mainz - Köln")]), .otherMatch) }
    func testPlaceholder() { XCTAssertEqual(KickoffCheck.verdict(event: event(), programs: [prog("Kein Event")]), .otherMatch) }
    func testLiveEventUnknown() { XCTAssertEqual(KickoffCheck.verdict(event: event(), programs: [prog("Live Event")]), .unknown) }
    func testNoProgramUnknown() { XCTAssertEqual(KickoffCheck.verdict(event: event(), programs: []), .unknown) }
    func testAdjusted() {
        XCTAssertEqual(KickoffCheck.adjusted(score: 85, verdict: .confirmed), 105)
        XCTAssertNil(KickoffCheck.adjusted(score: 105, verdict: .confirmed))
        XCTAssertEqual(KickoffCheck.adjusted(score: 85, verdict: .otherMatch), 30)
        XCTAssertNil(KickoffCheck.adjusted(score: 30, verdict: .otherMatch))
        XCTAssertNil(KickoffCheck.adjusted(score: 85, verdict: .unknown))
    }
    func testCandidates() {
        let c = KickoffCheck.candidates([("a", 85), ("b", 105), ("c", 30), ("d", 80), ("e", 60), ("f", 50)])
        XCTAssertEqual(c.map { $0.item }, ["a", "d", "e"])
    }
}

final class SourceStatsTests: XCTestCase {
    func testLearnOnce() {
        let s = SourceStats()
        let g = [SourceStats.Guess(source: .epg, playlist: "p", hit: true)]
        s.learn(eventID: "e", league: "espn:soccer/ger.1", start: Date(), provenStation: "sky", guesses: g)
        s.learn(eventID: "e", league: "espn:soccer/ger.1", start: Date(), provenStation: "sky", guesses: g)
        XCTAssertEqual(s.sample(source: .epg, league: "espn:soccer/ger.1", playlist: "p")?.total, 1)
    }
    func testSkipWeakButExplores() {
        let s = SourceStats()
        for i in 0..<6 { s.learn(eventID: "x\(i)", league: "L", start: Date(), provenStation: nil, guesses: [.init(source: .keyword, playlist: "p", hit: false)]) }
        XCTAssertNotNil(s.overallPercent(.keyword))
        let skipped = (0..<80).filter { s.shouldSkip(source: .keyword, league: "L", playlist: "p", eventID: "g\($0)") }.count
        XCTAssertGreaterThan(skipped, 50)
        XCTAssertLessThan(skipped, 80)
    }
    func testNoSkipFewSamples() {
        let s = SourceStats()
        s.learn(eventID: "a", league: "L", start: Date(), provenStation: nil, guesses: [.init(source: .keyword, playlist: "p", hit: false)])
        XCTAssertFalse(s.shouldSkip(source: .keyword, league: "L", playlist: "p", eventID: "z"))
    }
    func testMissCountsOnceAndNotAfterProof() {
        let s = SourceStats()
        s.learnMiss(eventID: "e", league: "L", source: .epg, playlist: "p")
        s.learnMiss(eventID: "e", league: "L", source: .epg, playlist: "p")
        XCTAssertEqual(s.sample(source: .epg, league: "L", playlist: "p")?.total, 1)
        s.learn(eventID: "e", league: "L", start: Date(), provenStation: nil, guesses: [.init(source: .epg, playlist: "p", hit: true)])
        XCTAssertEqual(s.sample(source: .epg, league: "L", playlist: "p")?.total, 1)
    }
    func testSlotStationsNeedTwoProofs() {
        let s = SourceStats()
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        s.learn(eventID: "1", league: "espn:soccer/ger.1", start: d, provenStation: "sky", guesses: [])
        XCTAssertTrue(s.slotStations(league: "espn:soccer/ger.1", start: d).isEmpty)
        s.learn(eventID: "2", league: "espn:soccer/ger.1", start: d.addingTimeInterval(7 * 86400 + 300), provenStation: "sky", guesses: [])
        XCTAssertEqual(s.slotStations(league: "espn:soccer/ger.1", start: d), ["sky"])
    }
    func testWilson() {
        XCTAssertEqual(SourceStats.wilsonUpper(hits: 0, total: 5), 0.43, accuracy: 0.01)
        XCTAssertLessThan(SourceStats.wilsonUpper(hits: 1, total: 30), 0.2)
    }
    func testZones() {
        XCTAssertEqual(SourceStats.zone(of: "espn:soccer/eng.1").identifier, "Europe/London")
        XCTAssertEqual(SourceStats.zone(of: "uefa.champions").identifier, "Europe/Berlin")
    }
}
