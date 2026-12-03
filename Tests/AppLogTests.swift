import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class AppLogTests: XCTestCase {
    func testRedactsUrlParameters() {
        let r = LogRedactor.redact("GET http://h:8080/get.php?username=bob&password=geheim&type=m3u")
        XCTAssertFalse(r.contains("bob")); XCTAssertFalse(r.contains("geheim")); XCTAssertTrue(r.contains("type=m3u"))
    }
    func testRedactsXtreamPathsAndUserinfo() {
        XCTAssertFalse(LogRedactor.redact("http://h/live/bob/geheim/105.ts").contains("geheim"))
        XCTAssertFalse(LogRedactor.redact("http://h/bob/geheim/105.ts").contains("geheim"))
        XCTAssertFalse(LogRedactor.redact("https://bob:geheim@host/x").contains("geheim"))
    }
    func testRedactsMovieSeriesAndTimeshiftPaths() {
        for url in ["http://h:8080/movie/bob/geheim/77.mkv", "https://h/series/bob/geheim/88.mp4?x=1",
                    "http://h/timeshift/bob/geheim/60/2026-11-27:20-00/10.ts", "http://h/live/bob/geheim/105.m3u8"] {
            let r = LogRedactor.redact("Fehler bei \(url)")
            XCTAssertFalse(r.contains("bob"), r); XCTAssertFalse(r.contains("geheim"), r)
        }
    }
    func testRedactsHeadersJsonAndMail() {
        XCTAssertFalse(LogRedactor.redact("Authorization: Basic Zm9vOmJhcg==").contains("Zm9v"))
        XCTAssertFalse(LogRedactor.redact("{\"password\":\"geheim\"}").contains("geheim"))
        XCTAssertFalse(LogRedactor.redact("Mail an a.b@example.com").contains("example.com"))
        XCTAssertFalse(LogRedactor.redact("Bearer abcdefgh12345678").contains("abcdefgh"))
    }
    func testPlainTextUntouched() {
        XCTAssertEqual(LogRedactor.redact("Sender gestartet nach 3 s"), "Sender gestartet nach 3 s")
    }

    private func makeLog() -> (AppLog, UserDefaults, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        return (AppLog(directory: dir, defaults: defaults), defaults, dir)
    }
    func testLogWritesRedacted() {
        let (log, _, _) = makeLog()
        log.log("Test", "password=geheim ok")
        let text = log.read()
        XCTAssertTrue(text.contains("[Test]")); XCTAssertFalse(text.contains("geheim"))
        log.clear(); XCTAssertEqual(log.read(), "")
    }
    func testUncleanExitReportedOnce() {
        let (log, _, _) = makeLog()
        XCTAssertNil(log.takeLastProblem())
        log.sessionActive(true)
        XCTAssertNotNil(log.takeLastProblem())
        XCTAssertNil(log.takeLastProblem())
        log.sessionActive(true); log.sessionActive(false)
        XCTAssertNil(log.takeLastProblem())
    }
}
