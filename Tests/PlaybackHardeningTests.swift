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

final class SimilarTitlesTests: XCTestCase {
    func testSimilarTitlesParsesMovieAndSeriesFields() {
        let json = Data(#"{"results":[{"title":"Alien"},{"title":"  "},{"name":"Serie"},{"title":"Heat"}]}"#.utf8)
        XCTAssertEqual(TMDBService.similarTitles(from: json, series: false), ["Alien", "Heat"])
        XCTAssertEqual(TMDBService.similarTitles(from: json, series: true), ["Serie"])
        XCTAssertTrue(TMDBService.similarTitles(from: Data("kaputt".utf8), series: false).isEmpty)
    }

    func testMatchPicksLibraryTitlesSkipsExcludedAndShort() {
        struct Item: Sendable { var id: String; var name: String }
        let library = [Item(id: "1", name: "Heat"), Item(id: "2", name: "Alien Covenant"), Item(id: "3", name: "Heat Wave"), Item(id: "4", name: "XY")]
        let hits = SimilarRow.match(["Heat", "XY", "Alien", "Nichts da"], in: library, exclude: "2", name: { $0.name }, id: { $0.id }, raw: { $0.name })
        XCTAssertEqual(hits.map(\.id), ["1"])
    }
}

final class SportAssignTests: XCTestCase {
    private func event(_ id: String, league: String, key: String?, start: TimeInterval) -> SportEvent {
        SportEvent(id: id, league: league, sport: "Soccer", title: "A – B", homeTeam: "A", awayTeam: "B",
                   start: Date(timeIntervalSince1970: start), status: "", channelHint: nil, homeScore: nil, awayScore: nil, leagueKey: key)
    }

    func testRowsGroupByLeagueAndIncludeManualOnlyLeagues() {
        let rows = SportAssignView.rows(unmatched: [event("1", league: "Zeta", key: "z", start: 20), event("2", league: "Zeta", key: "z", start: 10),
                                                    event("3", league: "Alpha", key: nil, start: 5)],
                                        manual: ["x": "ch1"])
        XCTAssertEqual(rows.map(\.key), ["Alpha", "x", "z"])
        XCTAssertEqual(rows.first { $0.key == "z" }?.unmatchedCount, 2)
        XCTAssertEqual(rows.first { $0.key == "z" }?.next?.id, "2")
        XCTAssertEqual(rows.first { $0.key == "x" }?.unmatchedCount, 0)
    }

    func testSettingsKeepManualAndWrongChannelsThroughCoding() throws {
        var settings = AppSettings()
        settings.sportManualChannels = ["l": "c1"]
        settings.sportWrongChannels = ["l": ["c2"]]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.sportManualChannels, ["l": "c1"])
        XCTAssertEqual(decoded.sportWrongChannels, ["l": ["c2"]])
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).sportManualChannels, [:])
    }
}

@MainActor
final class PreviewReturnTests: XCTestCase {
    func testNoReturnToPreviewWithoutRunningPreviewOrigin() {
        XCTAssertFalse(PlaybackManager().returnToPreviewIfPossible())
    }
}
