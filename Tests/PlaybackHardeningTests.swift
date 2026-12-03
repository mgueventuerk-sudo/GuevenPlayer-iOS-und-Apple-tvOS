import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Regressionstests für die Wiedergabe-Härtung (Failover-Fristen, Host-Sperre, Spuren, Proxy-Status, Player-Zustand).
@MainActor
final class PlaybackHardeningTests: XCTestCase {
    func testRepackagedLiveGetsLongerStartTimeout() {
        XCTAssertEqual(SourceFailover.startTimeout(isLive: true, repackaged: true), 10)
        XCTAssertEqual(SourceFailover.startTimeout(isLive: true, repackaged: false), 3)
        XCTAssertEqual(SourceFailover.startTimeout(isLive: false, repackaged: true), 8)
        XCTAssertEqual(SourceFailover.startTimeout(isLive: false), 8)
    }

    func testHostCooldownExpiresAndIsPerHost() {
        var cooldown = HostCooldown(ttl: 600)
        let start = Date()
        cooldown.insert("a.example", now: start)
        XCTAssertTrue(cooldown.contains("a.example", now: start.addingTimeInterval(599)))
        XCTAssertFalse(cooldown.contains("a.example", now: start.addingTimeInterval(601)))
        XCTAssertFalse(cooldown.contains("b.example", now: start))
    }

    func testPlayerPhaseResolution() {
        func phase(item: Bool = true, error: Bool = false, recovering: Bool = false, engine: Bool = true,
                   ready: Bool = true, playing: Bool = true, buffering: Bool = false) -> PlayerPhase {
            PlayerPhase.resolve(hasItem: item, hasError: error, isRecovering: recovering, hasEngine: engine,
                                firstReady: ready, isPlaying: playing, isBuffering: buffering)
        }
        XCTAssertEqual(phase(item: false, error: true), .idle)
        XCTAssertEqual(phase(error: true, recovering: true), .failed)
        XCTAssertEqual(phase(recovering: true), .retrying)
        XCTAssertEqual(phase(engine: false), .loading)
        XCTAssertEqual(phase(ready: false), .loading)
        XCTAssertEqual(phase(playing: false), .paused)
        XCTAssertEqual(phase(buffering: true), .buffering)
        XCTAssertEqual(phase(), .playing)
    }

    func testTrackIDsSortByIndexNotText() {
        let sorted = PlaybackManager.sortedTrackIDs(["10|tr|C", "2|en|B", "0|de|A", "1|fr|D"])
        XCTAssertEqual(sorted, ["0|de|A", "1|fr|D", "2|en|B", "10|tr|C"])
    }

    func testProxyPassesAuthAndRateLimitStatusThrough() {
        for code in [401, 403, 404, 410, 429] { XCTAssertTrue(LocalHLSProxy.isFinal(code), "\(code)") }
        for code in [500, 502, 503] { XCTAssertFalse(LocalHLSProxy.isFinal(code), "\(code)") }
        XCTAssertEqual(LocalHLSProxy.reasonPhrase(429), "Too Many Requests")
        XCTAssertEqual(LocalHLSProxy.reasonPhrase(401), "Unauthorized")
        XCTAssertEqual(LocalHLSProxy.reasonPhrase(504), "Gateway Timeout")
    }
}
