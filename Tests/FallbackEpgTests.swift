import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class FallbackEpgTests: XCTestCase {
    private func gate() -> FallbackEpgGate {
        let d = UserDefaults(suiteName: "fb.\(UUID().uuidString)")!
        return FallbackEpgGate(defaults: d)
    }
    func testSourceByRegion() {
        XCTAssertTrue(FallbackEpg.sourceURL(country: "AT", language: "de").hasSuffix("DE1.xml.gz"))
        XCTAssertTrue(FallbackEpg.sourceURL(country: "IE", language: "en").hasSuffix("UK1.xml.gz"))
        XCTAssertTrue(FallbackEpg.sourceURL(country: "CA", language: "fr").hasSuffix("FR1.xml.gz"))
        XCTAssertTrue(FallbackEpg.sourceURL(country: "BR", language: "pt").hasSuffix("US1.xml.gz"))
    }
    func testSignatureOrderIndependent() {
        XCTAssertEqual(FallbackEpg.signature(["a", "b"]), FallbackEpg.signature(["b", "a"]))
        XCTAssertNotEqual(FallbackEpg.signature(["a", "b"]), FallbackEpg.signature(["a", "c"]))
    }
    func testGatePauses() {
        let g = gate(), now = Date(), sig = FallbackEpg.signature(["x"])
        XCTAssertTrue(g.allowed(account: "A", signature: sig, now: now))
        g.record(account: "A", signature: sig, now: now, matched: 3)
        XCTAssertFalse(g.allowed(account: "A", signature: sig, now: now.addingTimeInterval(3600)))
        XCTAssertTrue(g.allowed(account: "A", signature: sig, now: now.addingTimeInterval(25 * 3600)))
        g.record(account: "A", signature: sig, now: now, matched: 0)
        XCTAssertFalse(g.allowed(account: "A", signature: sig, now: now.addingTimeInterval(25 * 3600)))
        XCTAssertTrue(g.allowed(account: "A", signature: sig, now: now.addingTimeInterval(8 * 24 * 3600)))
        XCTAssertTrue(g.allowed(account: "A", signature: FallbackEpg.signature(["y"]), now: now))
    }
    func testUnreachableUsesShortPause() {
        let g = gate(), now = Date(), sig = FallbackEpg.signature(["x"])
        g.record(account: "A", signature: sig, now: now, matched: nil)
        XCTAssertTrue(g.allowed(account: "A", signature: sig, now: now.addingTimeInterval(25 * 3600)))
    }
    func testMatchUniqueNamesOnly() {
        let r = FallbackEpg.match(unmatched: [("1", "DE: Das Erste HD"), ("2", "RTL"), ("3", "Unbekannt")],
                                  xmltv: ["ard.de": "Das Erste", "rtl.de": "RTL", "rtl2.de": "RTL", "x": "Anderes"])
        XCTAssertEqual(r["1"], "ard.de")
        XCTAssertNil(r["2"])
        XCTAssertNil(r["3"])
    }
}
