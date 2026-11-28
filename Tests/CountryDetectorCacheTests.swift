import XCTest

#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class CountryDetectorCacheTests: XCTestCase {
    func testCachedResultEqualsFirstResult() {
        for name in ["DE | Sport", "|AR| News", "GERMANY HD", "Zufälliger Name ohne Hinweis", "LIGA DE CAMPEONES"] {
            let first = CountryDetector.detect(name)
            XCTAssertEqual(CountryDetector.detect(name), first, name)
        }
        XCTAssertEqual(CountryDetector.detect("DE | Sport"), "DE")
        XCTAssertNil(CountryDetector.detect("Zufälliger Name ohne Hinweis"))
    }

    /// Falsifikation der Performance-Diagnose: 100k Kanalnamen mit Wiederholungen müssen deutlich unter 2 s bleiben.
    func testLargeLibraryDetectionStaysFast() {
        let prefixes = ["DE", "AT", "TR", "UK", "FR", "US", "NL", "IT"]
        let names = (0..<100_000).map { "\(prefixes[$0 % prefixes.count]) | Sender \($0 % 3_000) HD" }
        let start = Date()
        var hits = 0
        for name in names where CountryDetector.detect(name) != nil { hits += 1 }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(hits, names.count)
        XCTAssertLessThan(elapsed, 2.0, "100k Erkennungen dauerten \(elapsed) s")
    }
}
