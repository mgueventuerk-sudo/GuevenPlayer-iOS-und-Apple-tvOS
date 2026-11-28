import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Bausteine der Hänger-Erkennung (Zähler, Datenrate, eingefrorenes Bild) – rein, ohne Player.
final class SupervisorMeterTests: XCTestCase {
    // MARK: ProgressTracker

    func testTrackerFollowsMovementAndStillness() {
        let t = ProgressTracker()
        XCTAssertFalse(t.update(10, now: 0))      // erster Wert ist nie „bewegt“
        XCTAssertTrue(t.update(20, now: 500))
        XCTAssertTrue(t.hasMoved)
        XCTAssertTrue(t.movingRecently(now: 1_000))
        XCTAssertFalse(t.update(20, now: 1_000))
        XCTAssertFalse(t.update(20, now: 3_000))
        XCTAssertEqual(t.stillFor(now: 3_000), 2_000)
        XCTAssertFalse(t.movingRecently(now: 3_000))
    }

    func testTrackerCounterResetIsNoMovement() {
        let t = ProgressTracker()
        t.update(100, now: 0); t.update(200, now: 500)
        XCTAssertFalse(t.update(5, now: 1_000), "Zähler-Rücksprung (Neustart) ist kein laufendes Bild")
        XCTAssertEqual(t.stillFor(now: 2_000), 1_000)
    }

    func testTrackerIgnoresNilAndResets() {
        let t = ProgressTracker()
        XCTAssertFalse(t.update(nil, now: 0))
        t.update(1, now: 0); t.update(2, now: 500)
        t.reset()
        XCTAssertFalse(t.hasMoved)
        XCTAssertEqual(t.stillFor(now: 9_000), 0)
    }

    // MARK: DataRateMeter

    func testRateNeedsTwoSecondsOfSamples() {
        let m = DataRateMeter()
        m.update(0, now: 0)
        XCTAssertNil(m.bytesPerSecond())
        m.update(1_000, now: 1_000)
        XCTAssertNil(m.bytesPerSecond(), "Spanne < 2 s ist zu kurz für eine Aussage")
        m.update(4_000, now: 2_000)
        XCTAssertEqual(m.bytesPerSecond(), 2_000)
    }

    func testRateDropsOldSamplesAndRestartsOnCounterReset() {
        let m = DataRateMeter()
        m.update(0, now: 0); m.update(10_000, now: 2_000); m.update(20_000, now: 4_000)
        m.update(20_000, now: 7_000)   // Fenster 4 s: alte Werte fallen heraus, Rate sinkt
        XCTAssertLessThan(m.bytesPerSecond() ?? .max, 5_000)
        m.update(100, now: 8_000)      // weniger Bytes als zuvor = neuer Stream
        XCTAssertNil(m.bytesPerSecond())
    }

    func testRateIgnoresNil() {
        let m = DataRateMeter()
        m.update(nil, now: 0); m.update(nil, now: 3_000)
        XCTAssertNil(m.bytesPerSecond())
    }

    // MARK: FrozenPictureDetector

    private func playing(frames: Int?, video: Bool? = true) -> HealthSnapshot {
        HealthSnapshot(phase: .ready, isPlaying: true, positionMs: 0, bytesLoaded: nil, renderedFrames: frames,
                       audioUnits: nil, hasVideoTrack: video, hasAudioTrack: true, liveOffsetMs: nil, pictureShown: nil)
    }

    private var ctx: DetectContext {
        DetectContext(session: SessionInfo(contentKey: "c", providerKey: "p", isLive: true, canSwitchVariant: false),
                      preparedAtMs: 0, config: SupervisorConfig(), picture: .tv)
    }

    func testFrozenPictureFiresOnceWhenFramesStand() {
        let d = FrozenPictureDetector()
        let limit = SupervisorConfig().frozenPicture
        var now = 0
        _ = d.check(playing(frames: 1), now: now, ctx: ctx)
        now = 500; XCTAssertNil(d.check(playing(frames: 2), now: now, ctx: ctx))
        var hits = 0
        while now < limit + 4_000 {
            now += 500
            if let f = d.check(playing(frames: 2), now: now, ctx: ctx) { hits += 1; XCTAssertEqual(f.symptom, .frozenPicture) }
        }
        XCTAssertEqual(hits, 1, "Ein eingefrorenes Bild wird genau einmal gemeldet")
    }

    func testFrozenPictureStaysQuietWithMovingFramesOrNoVideoTrackOrPause() {
        let d = FrozenPictureDetector()
        var now = 0
        for i in 0..<60 { now += 500; XCTAssertNil(d.check(playing(frames: i), now: now, ctx: ctx)) }
        for _ in 0..<60 { now += 500; XCTAssertNil(d.check(playing(frames: 5, video: false), now: now, ctx: ctx), "Radio hat kein Bild") }
        for _ in 0..<60 { now += 500; XCTAssertNil(d.check(playing(frames: nil), now: now, ctx: ctx), "Ohne Zähler ist die Erkennung aus") }
        var paused = playing(frames: 5); paused.isPlaying = false
        for _ in 0..<60 { now += 500; XCTAssertNil(d.check(paused, now: now, ctx: ctx), "Pause ist kein Einfrieren") }
    }

    func testFrozenPictureCanFireAgainAfterRecovery() {
        let d = FrozenPictureDetector()
        let limit = SupervisorConfig().frozenPicture
        var now = 0
        func freeze(_ frames: Int) -> Int {
            var hits = 0
            for _ in 0..<((limit + 2_000) / 500) { now += 500; if d.check(playing(frames: frames), now: now, ctx: ctx) != nil { hits += 1 } }
            return hits
        }
        _ = d.check(playing(frames: 1), now: now, ctx: ctx)
        XCTAssertEqual(freeze(1), 1)
        now += 500; _ = d.check(playing(frames: 50), now: now, ctx: ctx)   // Bild läuft wieder
        XCTAssertEqual(freeze(50), 1)
    }
}
