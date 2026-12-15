import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class ProviderScorecardTests: XCTestCase {
    func testNoScoreBeforeEnoughPlays() {
        let s = ProviderScorecard()
        for _ in 0..<(ProviderScorecard.minPlays - 1) { s.recordPlay("a") }
        XCTAssertNil(s.card("a").score)
        s.recordPlay("a")
        XCTAssertEqual(s.card("a").score, 100)
    }

    func testProblemsWeighHeavierTheWorseTheyAre() {
        let a = ProviderScorecard(), b = ProviderScorecard()
        for _ in 0..<10 { a.recordPlay("a"); b.recordPlay("a") }
        a.recordProblem("a", points: ProviderScorecard.shortStall)
        b.recordProblem("a", points: ProviderScorecard.failed)
        let hiccup = a.card("a").score!, failure = b.card("a").score!
        XCTAssertTrue((1...99).contains(hiccup))
        XCTAssertLessThan(failure, hiccup)
    }

    func testProblemPointsMapToTheRightCounter() {
        let s = ProviderScorecard()
        s.recordProblem("a", points: ProviderScorecard.shortStall)
        s.recordProblem("a", points: ProviderScorecard.longStall)
        s.recordProblem("a", points: ProviderScorecard.failed)
        XCTAssertEqual(s.card("a"), ProviderScorecard.Card(hiccups: 1, stalls: 1, failures: 1))
    }

    func testFakeShareNeedsEnoughSamples() {
        let s = ProviderScorecard()
        s.recordClaim4k("a", real: false)
        s.recordClaim4k("a", real: true)
        XCTAssertNil(s.card("a").fakeShare)
        s.recordClaim4k("a", real: false)
        XCTAssertEqual(s.card("a").fakeShare!, 2.0 / 3, accuracy: 1e-9)
    }

    func testCardsPersistAndForget() {
        let d = UserDefaults(suiteName: "ProviderScorecardTests.\(UUID().uuidString)")!
        let s = ProviderScorecard(defaults: d)
        s.recordPlay("7"); s.recordClaim4k("7", real: false)
        let reloaded = ProviderScorecard(defaults: d)
        XCTAssertEqual(reloaded.card("7"), ProviderScorecard.Card(plays: 1, claimed4k: 1, fake4k: 1))
        reloaded.forget("7")
        XCTAssertEqual(ProviderScorecard(defaults: d).card("7"), ProviderScorecard.Card())
    }

    func testCorruptEntriesAreIgnored() {
        let d = UserDefaults(suiteName: "ProviderScorecardTests.\(UUID().uuidString)")!
        d.set("x,y", forKey: "providerscore.1")
        d.set("1,2,3", forKey: "providerscore.2")
        let s = ProviderScorecard(defaults: d)
        XCTAssertEqual(s.card("1"), ProviderScorecard.Card())
        XCTAssertEqual(s.card("2"), ProviderScorecard.Card())
        XCTAssertNil(ProviderScorecard.Card.decode("1,2,3,4,5,"))
    }

    func testCountersHalve() {
        let s = ProviderScorecard()
        for _ in 0..<ProviderScorecard.halveAt { s.recordPlay("a") }
        XCTAssertEqual(s.card("a").plays, ProviderScorecard.halveAt / 2)
    }

    func testEmptyIDNotStored() {
        let d = UserDefaults(suiteName: "ProviderScorecardTests.\(UUID().uuidString)")!
        ProviderScorecard(defaults: d).recordPlay("")
        XCTAssertTrue(d.dictionaryRepresentation().keys.filter { $0.hasPrefix("providerscore.") }.isEmpty)
    }

    func testRealFourK() {
        XCTAssertTrue(ProviderScorecard.isReal4k(width: 3840, height: 2160))
        XCTAssertTrue(ProviderScorecard.isReal4k(width: nil, height: 2160))
        XCTAssertFalse(ProviderScorecard.isReal4k(width: 1920, height: 1080))
        XCTAssertFalse(ProviderScorecard.isReal4k(width: nil, height: nil))
        XCTAssertTrue(ProviderScorecard.claims4k("4K"))
        XCTAssertFalse(ProviderScorecard.claims4k("FHD"))
        XCTAssertFalse(ProviderScorecard.claims4k(nil))
    }

    func testSummaryIsHonestAboutMissingData() {
        let text = ProviderScorecard.Card(plays: 2).summary()
        XCTAssertTrue(text.contains("zu wenig"))
        XCTAssertFalse(text.contains("4K"))
    }
}
