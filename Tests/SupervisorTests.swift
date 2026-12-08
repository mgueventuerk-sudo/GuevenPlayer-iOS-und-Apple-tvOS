import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

@MainActor
final class SupervisorTests: XCTestCase {
    private var now = 0
    private var executed: [(RecoveryStep, Symptom)] = []
    private var allowedSteps: ((RecoveryStep) -> Bool) = { _ in true }

    private let liveWithAlt = SessionInfo(contentKey: "live1", providerKey: "p1", isLive: true, canSwitchVariant: true)
    private let liveNoAlt = SessionInfo(contentKey: "live2", providerKey: "p1", isLive: true, canSwitchVariant: false)
    private let vod = SessionInfo(contentKey: "vod1", providerKey: "p1", isLive: false, canSwitchVariant: false)

    private func makeSupervisor(memory: RecoveryMemory = InMemoryRecoveryMemory(), breaker: ProviderBreaker = ProviderBreaker()) -> PlaybackSupervisor {
        executed = []
        now = 0
        return PlaybackSupervisor(
            actions: { [unowned self] step, symptom in
                self.executed.append((step, symptom))
                return self.allowedSteps(step)
            },
            memory: memory,
            breaker: breaker,
            clock: { [unowned self] in self.now }
        )
    }

    private func snapshot(_ phase: PlaybackPhase, playing: Bool = false, position: Int = 0, bytes: Int? = nil,
                          video: Bool? = nil, audio: Bool? = nil, pictureShown: Bool? = nil) -> HealthSnapshot {
        HealthSnapshot(phase: phase, isPlaying: playing, positionMs: position, bytesLoaded: bytes,
                       renderedFrames: nil, audioUnits: nil, hasVideoTrack: video, hasAudioTrack: audio,
                       liveOffsetMs: nil, pictureShown: pictureShown)
    }

    private func ctx(_ session: SessionInfo, preparedAt: Int = 0, picture: PictureExpectation = .unknown) -> DetectContext {
        DetectContext(session: session, preparedAtMs: preparedAt, config: SupervisorConfig(), picture: picture)
    }

    /// Takt im 500-ms-Raster mit konstantem Snapshot.
    private func run(_ supervisor: PlaybackSupervisor, for ms: Int, health: @autoclosure () -> HealthSnapshot) {
        let end = now + ms
        while now < end {
            now += 500
            supervisor.onTick(health())
        }
    }

    // MARK: Detektoren

    func testStartWithoutDataFiresAfterThreeSecondsWithAlternative() {
        let detector = StartDetector()
        XCTAssertNil(detector.check(snapshot(.idle), now: 2_000, ctx: ctx(liveWithAlt)))
        let finding = detector.check(snapshot(.idle), now: 3_000, ctx: ctx(liveWithAlt))
        XCTAssertEqual(finding?.symptom, .startNoData)
    }

    func testStartWithoutAlternativeWaitsTwelveSecondsLive() {
        let detector = StartDetector()
        XCTAssertNil(detector.check(snapshot(.idle), now: 11_999, ctx: ctx(liveNoAlt)))
        XCTAssertEqual(detector.check(snapshot(.idle), now: 12_000, ctx: ctx(liveNoAlt))?.symptom, .startNoData)
    }

    func testStartDetectorStaysQuietOnceReady() {
        let detector = StartDetector()
        XCTAssertNil(detector.check(snapshot(.ready, playing: true), now: 100, ctx: ctx(liveWithAlt)))
        XCTAssertNil(detector.check(snapshot(.idle), now: 60_000, ctx: ctx(liveWithAlt)))
    }

    func testBufferingWithFlowingDataIsNoStall() {
        let detector = StallDetector()
        _ = detector.check(snapshot(.ready, playing: true, position: 1_000), now: 0, ctx: ctx(liveWithAlt))
        var finding: Finding?
        for step in 1...20 {
            // Bytes wachsen bei jedem Takt: Der Player füllt nur den Puffer.
            finding = finding ?? detector.check(snapshot(.buffering, bytes: step * 100_000), now: step * 500, ctx: ctx(liveWithAlt))
        }
        // Erst die harte Grenze (2,5 s Dauerpuffern) darf auslösen, nicht „starving“ – hier kommt sie nach 2,5 s.
        XCTAssertEqual(finding?.symptom, .stall)
        XCTAssertTrue(finding?.evidence.contains("Daten kommen") == true)
    }

    func testBufferingWithoutDataFiresStarvingEarly() {
        let detector = StallDetector()
        _ = detector.check(snapshot(.ready, playing: true, position: 1_000), now: 0, ctx: ctx(liveWithAlt))
        XCTAssertNil(detector.check(snapshot(.buffering, bytes: 5_000), now: 500, ctx: ctx(liveWithAlt)))
        XCTAssertNil(detector.check(snapshot(.buffering, bytes: 5_000), now: 2_000, ctx: ctx(liveWithAlt)))
        XCTAssertEqual(detector.check(snapshot(.buffering, bytes: 5_000), now: 2_500, ctx: ctx(liveWithAlt))?.symptom, .stall)
    }

    func testStandingPositionWhilePlayingFiresOnlyOnce() {
        let detector = StallDetector()
        _ = detector.check(snapshot(.ready, playing: true, position: 5_000), now: 0, ctx: ctx(liveWithAlt))
        var count = 0
        for step in 1...20 where detector.check(snapshot(.ready, playing: true, position: 5_000), now: step * 500, ctx: ctx(liveWithAlt)) != nil {
            count += 1
        }
        XCTAssertEqual(count, 1)
    }

    func testPauseIsNoStall() {
        let detector = StallDetector()
        _ = detector.check(snapshot(.ready, playing: true, position: 5_000), now: 0, ctx: ctx(liveNoAlt))
        for step in 1...80 {
            XCTAssertNil(detector.check(snapshot(.ready, playing: false, position: 5_000), now: step * 500, ctx: ctx(liveNoAlt)))
        }
    }

    func testRadioByNameOnlyGivesHintNotFailure() {
        let detector = AvPresenceDetector()
        var finding: Finding?
        for step in 1...10 where finding == nil {
            finding = detector.check(snapshot(.ready, playing: true, position: step * 500, bytes: step * 1_000, video: false, audio: true),
                                     now: step * 500, ctx: ctx(liveWithAlt, picture: .radio))
        }
        XCTAssertEqual(finding?.symptom, .radioOnly)
    }

    func testNoVideoTrackOnKnownTVChannelIsFailure() {
        let detector = AvPresenceDetector()
        var finding: Finding?
        for step in 1...20 where finding == nil {
            finding = detector.check(snapshot(.ready, playing: true, position: step * 500, bytes: step * 1_000, video: false, audio: true),
                                     now: step * 500, ctx: ctx(liveWithAlt, picture: .tv))
        }
        XCTAssertEqual(finding?.symptom, .noVideoTrack)
        XCTAssertEqual(finding?.confident, true)
    }

    func testLiveDriftNeedsSustainedOffset() {
        let detector = LiveDriftDetector()
        var health = snapshot(.ready, playing: true)
        health.liveOffsetMs = 50_000
        XCTAssertNil(detector.check(health, now: 0, ctx: ctx(liveNoAlt)))
        XCTAssertNil(detector.check(health, now: 9_000, ctx: ctx(liveNoAlt)))
        XCTAssertEqual(detector.check(health, now: 10_000, ctx: ctx(liveNoAlt))?.symptom, .liveDrift)
        XCTAssertNil(detector.check(health, now: 11_000, ctx: ctx(liveNoAlt)))
    }

    // MARK: Leitern & Regeln

    func testLadderSkipsVariantWithoutAlternative() {
        var positions: [Symptom: Int] = [:]
        XCTAssertEqual(SupervisorRules.nextStep(.startNoData, session: liveNoAlt, positions: &positions), .reload(delayMs: 1_000))
    }

    func testLadderStartsWithVariantWhenAvailable() {
        var positions: [Symptom: Int] = [:]
        XCTAssertEqual(SupervisorRules.nextStep(.stall, session: liveWithAlt, positions: &positions), .switchVariant)
        XCTAssertEqual(SupervisorRules.nextStep(.stall, session: liveWithAlt, positions: &positions), .seekToLive)
    }

    func testSeekToLiveIsSkippedForVOD() {
        var positions: [Symptom: Int] = [.stall: 1]
        XCTAssertEqual(SupervisorRules.nextStep(.stall, session: vod, positions: &positions), .reloadNow)
    }

    func testEveryLadderEndsWithGiveUp() {
        for symptom in Symptom.allCases {
            XCTAssertEqual(Ladders.forSymptom(symptom).last, .giveUp, symptom.code)
        }
    }

    func testFailureMessageMentionsHTTPCode() {
        XCTAssertTrue(Ladders.failureMessage(.auth, httpCode: 403).contains("HTTP 403"))
    }

    func testMinuteBudgetBlocksFourthActionAndHandlesClockRollback() {
        let budget = MinuteBudget(maxPerMinute: 3)
        budget.record(1_000); budget.record(2_000); budget.record(3_000)
        XCTAssertEqual(budget.waitMs(4_000), 57_000)
        XCTAssertEqual(budget.waitMs(61_000), 0)
        // Uhr springt zurück: Zeiten „in der Zukunft“ dürfen keine Stunden-Wartezeit erzeugen.
        let rolled = MinuteBudget(maxPerMinute: 1)
        rolled.record(1_000_000)
        XCTAssertEqual(rolled.waitMs(10), 0)
    }

    func testProviderBreakerOpensAfterThreeDistinctContents() {
        let breaker = ProviderBreaker()
        breaker.recordFailure(provider: "p", content: "a", now: 0)
        breaker.recordFailure(provider: "p", content: "a", now: 1_000)
        XCTAssertFalse(breaker.isOpen(provider: "p", now: 2_000))
        breaker.recordFailure(provider: "p", content: "b", now: 2_000)
        breaker.recordFailure(provider: "p", content: "c", now: 3_000)
        XCTAssertTrue(breaker.isOpen(provider: "p", now: 4_000))
        XCTAssertFalse(breaker.isOpen(provider: "p", now: 200_000))
    }

    func testErrorStateMapsToSymptom() {
        XCTAssertEqual(SupervisorRules.symptom(of: EngineState(phase: .error, errorKind: .auth)), .auth)
        XCTAssertEqual(SupervisorRules.symptom(of: EngineState(phase: .error, errorKind: .notFound)), .notFound)
        XCTAssertEqual(SupervisorRules.symptom(of: EngineState(phase: .error, errorKind: .network, rateLimited: true)), .rateLimited)
        XCTAssertEqual(SupervisorRules.symptom(of: EngineState(phase: .error, errorKind: .format)), .format)
    }

    // MARK: Wächter (virtuelle Uhr)

    func testStallOnLiveWithAlternativeSwitchesVariantQuickly() {
        let supervisor = makeSupervisor()
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        run(supervisor, for: 1_000, health: snapshot(.ready, playing: true, position: 1_000))
        run(supervisor, for: 5_000, health: snapshot(.ready, playing: true, position: 1_000))
        XCTAssertEqual(executed.first?.0, .switchVariant)
        XCTAssertEqual(executed.first?.1, .stall)
    }

    func testStepThatIsNotPossibleFallsThroughToNextRung() {
        allowedSteps = { $0 != .switchVariant }
        let supervisor = makeSupervisor()
        allowedSteps = { $0 != .switchVariant }
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .notFound))
        // notFound-Leiter: nur switchVariant, danach giveUp.
        XCTAssertEqual(executed.first?.0, .switchVariant)
        XCTAssertEqual(supervisor.status.failedSymptom, .notFound)
        XCTAssertNotNil(supervisor.status.failure)
    }

    func testAuthErrorRetriesWithDelayThenGivesUpWithMessage() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .auth, httpCode: 403))
        XCTAssertTrue(executed.isEmpty, "Erste Stufe wartet 1,5 s")
        run(supervisor, for: 2_000, health: snapshot(.error))
        XCTAssertEqual(executed.count, 1)
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .auth, httpCode: 403))
        run(supervisor, for: 6_000, health: snapshot(.error))
        XCTAssertEqual(executed.count, 2)
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .auth, httpCode: 403))
        XCTAssertTrue(supervisor.status.failure?.contains("HTTP 403") == true)
        XCTAssertEqual(supervisor.status.failedSymptom, .auth)
    }

    func testSessionBudgetCapsActionsAndGivesUp() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        for _ in 0..<40 {
            supervisor.onEngineState(EngineState(phase: .error, errorKind: .network))
            run(supervisor, for: 70_000, health: snapshot(.error))
            if supervisor.status.failure != nil { break }
        }
        XCTAssertLessThanOrEqual(executed.count, SupervisorConfig().maxActionsPerSession)
        XCTAssertNotNil(supervisor.status.failure)
    }

    func testUntriedSourceIsSwitchedToInsteadOfGivingUp() {
        let supervisor = makeSupervisor()
        supervisor.hasUntriedVariant = { true }
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        // notFound-Leiter: switchVariant, dann giveUp – mit ungetesteter Quelle wird weiter gewechselt.
        for _ in 0..<3 {
            supervisor.onEngineState(EngineState(phase: .error, errorKind: .notFound))
            run(supervisor, for: 5_000, health: snapshot(.error))
        }
        XCTAssertGreaterThanOrEqual(executed.filter { $0.0 == .switchVariant }.count, 2)
        XCTAssertNil(supervisor.status.failure, "kein Dialog, solange eine Quelle ungetestet ist")
    }

    func testGivesUpWhenAllSourcesTried() {
        let supervisor = makeSupervisor()
        supervisor.hasUntriedVariant = { false }
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        for _ in 0..<3 where supervisor.status.failure == nil {
            supervisor.onEngineState(EngineState(phase: .error, errorKind: .notFound))
            run(supervisor, for: 5_000, health: snapshot(.error))
        }
        XCTAssertNotNil(supervisor.status.failure)
    }

    func testOfflineEntersNetworkWaitInsteadOfBurningBudget() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onNetwork(online: false, changed: true)
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .network))
        XCTAssertTrue(supervisor.status.waitingForNetwork)
        XCTAssertEqual(supervisor.actionCount, 0)
        supervisor.onNetwork(online: true, changed: true)
        run(supervisor, for: 3_000, health: snapshot(.idle))
        XCTAssertEqual(executed.first?.0, .reloadNow)
        XCTAssertFalse(supervisor.status.waitingForNetwork)
    }

    func testPendingActionRunsWithoutExternalRestart() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .network))
        run(supervisor, for: 5_000, health: snapshot(.ready, playing: true, position: now))
        XCTAssertFalse(executed.isEmpty, "Ohne externen Neustart läuft die geplante Maßnahme")
    }

    /// Nutzer oder Quellenwechsel startet neu, während der Wächter noch eine Maßnahme plant: die alte Maßnahme verfällt.
    func testExternalRestartDropsPendingAction() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .network))
        supervisor.onExternalRestart()
        run(supervisor, for: 5_000, health: snapshot(.ready, playing: true, position: now))
        XCTAssertTrue(executed.isEmpty)
        XCTAssertNil(supervisor.status.failure)
    }

    func testProviderBreakerStopsLadderAcrossManyChannels() {
        let breaker = ProviderBreaker()
        let supervisor = makeSupervisor(breaker: breaker)
        for index in 0..<3 {
            supervisor.start(SessionInfo(contentKey: "c\(index)", providerKey: "prov", isLive: true, canSwitchVariant: false))
            supervisor.onPrepared()
            supervisor.onEngineState(EngineState(phase: .error, errorKind: .network))
        }
        XCTAssertTrue(supervisor.status.failure?.contains("Anbieter antwortet") == true)
    }

    func testUserInterruptClearsGiveUp() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .notFound))
        XCTAssertNotNil(supervisor.status.failure)
        supervisor.onUserInterrupt()
        XCTAssertNil(supervisor.status.failure)
    }

    func testNewSessionResetsStatusAndBudget() {
        let supervisor = makeSupervisor()
        supervisor.start(liveNoAlt)
        supervisor.onPrepared()
        supervisor.onEngineState(EngineState(phase: .error, errorKind: .notFound))
        supervisor.start(liveWithAlt)
        XCTAssertEqual(supervisor.status, SupervisorStatus())
        XCTAssertEqual(supervisor.actionCount, 0)
    }

    private func playStable(_ supervisor: PlaybackSupervisor, seconds: Int, position: inout Int) {
        for _ in 0..<(seconds * 2) {
            now += 500; position += 500
            supervisor.onTick(snapshot(.ready, playing: true, position: position, video: true, audio: true, pictureShown: true))
        }
    }

    func testThirtySecondsOfStablePictureIsRemembered() {
        let memory = InMemoryRecoveryMemory()
        let supervisor = makeSupervisor(memory: memory)
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        var position = 0
        playStable(supervisor, seconds: 35, position: &position)
        XCTAssertTrue(memory.hadPicture("live1"))
    }

    func testPauseGapDoesNotCountAsStablePlayback() {
        let memory = InMemoryRecoveryMemory()
        let supervisor = makeSupervisor(memory: memory)
        supervisor.start(liveWithAlt)
        supervisor.onPrepared()
        var position = 0
        playStable(supervisor, seconds: 20, position: &position)
        now += 60_000 // lange Pause ohne Takte
        playStable(supervisor, seconds: 15, position: &position)
        // 20 s + 15 s = 35 s Wiedergabe, aber nie 30 s am Stück: darf nicht gemerkt werden.
        XCTAssertFalse(memory.hadPicture("live1"), "Pause darf nicht als 30 s stabil zählen")
    }

    func testAudioOnlyChannelIsRememberedAsRadioAfterProbes() {
        let memory = InMemoryRecoveryMemory()
        let supervisor = makeSupervisor(memory: memory)
        let session = SessionInfo(contentKey: "mystery", providerKey: "p", isLive: true, canSwitchVariant: true)
        supervisor.start(session)
        supervisor.onPrepared()
        var position = 0
        for _ in 0..<200 {
            now += 500; position += 500
            supervisor.onTick(snapshot(.ready, playing: true, position: position, bytes: position * 10, video: false, audio: true))
        }
        XCTAssertTrue(memory.isRadio("mystery"))
        XCTAssertNil(supervisor.status.failure)
    }
}
