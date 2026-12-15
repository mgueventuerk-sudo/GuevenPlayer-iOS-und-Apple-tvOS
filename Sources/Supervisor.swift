import Foundation

// Wiedergabe-Wächter: Port von player/supervisor (Android).
// Rein (keine UI-/AVFoundation-Abhängigkeit, keine eigene Uhr): Zeit kommt als Parameter, dadurch deterministisch testbar.
// Nicht portiert, weil AVFoundation kein Signal liefert: Bilderzähler (renderedFrames), Tonblock-Zähler (audioUnits),
// A/V-Versatz, Decoder-Lag-Ereignisse; ebenso entfallen Engine-/Decoder-Stufen (nur AVPlayer vorhanden).

// MARK: - Symptome

enum Symptom: String, CaseIterable, Sendable {
    case startNoData = "S1"
    case startNoPicture = "S2"
    case stall = "S3"
    case frozenPicture = "S4"
    case audioWithoutVideo = "S5"
    case noVideoTrack = "S5t"
    case videoWithoutAudio = "S6"
    case liveDrift = "S9"
    case liveEnded = "S11"
    case auth = "S12"
    case notFound = "S13"
    case rateLimited = "S14"
    case network = "S15"
    case decoder = "S16"
    case format = "S16f"
    case devicePressure = "S18"
    case radioOnly = "S5i"
    case noAudioTrack = "S6i"

    var code: String { rawValue }

    var label: String {
        switch self {
        case .startNoData: "Start ohne Daten"
        case .startNoPicture: "Daten, aber keine Wiedergabe"
        case .stall: "Hänger beim Puffern"
        case .frozenPicture: "Standbild"
        case .audioWithoutVideo: "Ton ohne Bild"
        case .noVideoTrack: "Ton ohne Videospur"
        case .videoWithoutAudio: "Bild ohne Ton"
        case .liveDrift: "Live-Abstand wächst"
        case .liveEnded: "Live-Stream beendet"
        case .auth: "Zugang verweigert"
        case .notFound: "Nicht gefunden"
        case .rateLimited: "Server überlastet"
        case .network: "Verbindungsfehler"
        case .decoder: "Decoder-Fehler"
        case .format: "Format nicht abspielbar"
        case .devicePressure: "Gerät überlastet"
        case .radioOnly: "Nur Ton"
        case .noAudioTrack: "Ohne Ton"
        }
    }

    /// Nur Hinweis, keine Maßnahme.
    var informational: Bool { self == .radioOnly || self == .noAudioTrack }
}

struct Finding: Equatable, Sendable {
    var symptom: Symptom
    var evidence: String
    /// false = Vermutung (z. B. „vielleicht Radio“): wenige Versuche, dann als Radio merken.
    var confident: Bool = true
}

// MARK: - Eingabedaten

enum PlaybackPhase: Sendable { case idle, buffering, ready, ended, error }

/// Momentaufnahme der Wiedergabe. nil = AVFoundation liefert den Wert nicht, die zugehörige Erkennung ist dann aus.
struct HealthSnapshot: Equatable, Sendable {
    var phase: PlaybackPhase
    var isPlaying: Bool
    var positionMs: Int
    var bytesLoaded: Int?
    var renderedFrames: Int?
    var audioUnits: Int?
    var hasVideoTrack: Bool?
    var hasAudioTrack: Bool?
    var audioErrors: Int = 0
    var videoErrors: Int = 0
    var liveOffsetMs: Int?
    /// Wurde seit Start ein Bild gezeigt (AVPlayerLayer.isReadyForDisplay)?
    var pictureShown: Bool?

    var playing: Bool { phase == .ready && isPlaying }
}

enum ErrorKind: Sendable { case none, auth, notFound, format, network, other }

struct EngineState: Sendable {
    var phase: PlaybackPhase
    var isPlaying: Bool = false
    var errorKind: ErrorKind = .none
    var rateLimited: Bool = false
    var decoderFault: Bool = false
    var httpCode: Int?
    var retryAfterMs: Int?
    var formatUnsupported: Bool = false
}

struct SessionInfo: Equatable, Sendable {
    var contentKey: String
    var providerKey: String?
    var isLive: Bool
    var canSwitchVariant: Bool
    /// Name sieht nach Radio aus („… Radio“, „… FM“, „Radyo“).
    var radioByName: Bool = false
}

struct SupervisorConfig: Sendable {
    var startNoDataWithAlternative = 3_000
    var startNoDataLive = 12_000
    var startNoDataVod = 20_000
    var startNoDataVodWithAlternative = 8_000
    var startNoPictureWithAlternative = 3_000
    var startNoPicture = 8_000
    var stallWithAlternative = 2_000
    var stallWithAlternativeMax = 2_500
    var stallLive = 20_000
    var stallVod = 30_000
    var frozenPicture = 8_000
    var audioWithoutVideo = 6_000
    var audioWithoutVideoWithAlternative = 4_500
    var noVideoTrack = 5_000
    var noVideoTrackWithAlternative = 3_500
    /// Ab 100 KB/s kommt mehr an als bei Radio (~40 KB/s) – also steckt ein Bild im Stream.
    var videoDataRate = 100 * 1_024
    var maxGuessedNoVideoProbes = 2
    var cooldownPicture = 4_000
    var videoWithoutAudio = 5_000
    var radioHint = 3_000
    var liveDriftThreshold = 45_000
    var liveDriftDuration = 10_000
    var cooldown = 10_000
    var cooldownWithAlternative = 3_000
    var maxActionsPerSession = 6
    var maxActionsPerMinute = 3
    var stablePlayback = 30_000
    var recoveryConfirmation = 3_000
    var networkSettle = 1_500
    var audioErrorBurst = 3
}

enum PictureExpectation: Sendable { case radio, tv, unknown }

struct DetectContext {
    var session: SessionInfo
    var preparedAtMs: Int
    var config: SupervisorConfig
    var picture: PictureExpectation = .unknown

    /// Live mit Ersatzquelle: ein Wechsel ist billig, also früher reagieren.
    var quickSwitch: Bool { session.isLive && session.canSwitchVariant }

    func limit(withAlternative: Int, live: Int, vod: Int, vodWithAlternative: Int? = nil) -> Int {
        if quickSwitch { return withAlternative }
        if session.isLive { return live }
        if session.canSwitchVariant { return vodWithAlternative ?? vod }
        return vod
    }
}

// MARK: - Detektoren

protocol Detector: AnyObject {
    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding?
    func reset()
}

private let recentMs = 2_000

/// Verfolgt, ob ein steigender Zähler sich bewegt, und seit wann er steht.
final class ProgressTracker {
    private(set) var movedAt = -1
    private(set) var firstMoveAt = -1
    private var last = -1
    private var stillSince = -1

    var hasMoved: Bool { firstMoveAt >= 0 }

    @discardableResult
    func update(_ value: Int?, now: Int) -> Bool {
        guard let value else { return false }
        let moved = last >= 0 && value > last
        if last < 0 || value < last {
            // Zähler sprang zurück (Neustart): neuer Messabschnitt, kein Beleg für laufendes Bild.
            stillSince = now
        } else if moved {
            movedAt = now
            if firstMoveAt < 0 { firstMoveAt = now }
            stillSince = -1
        } else if stillSince < 0 {
            stillSince = now
        }
        last = value
        return moved
    }

    func movingRecently(now: Int) -> Bool { movedAt >= 0 && now - movedAt <= recentMs }
    func stillFor(now: Int) -> Int { stillSince < 0 ? 0 : now - stillSince }

    func reset() {
        last = -1
        movedAt = -1
        firstMoveAt = -1
        stillSince = -1
    }
}

/// Datenrate aus den geladenen Bytes der letzten Sekunden.
final class DataRateMeter {
    private var samples: [(t: Int, bytes: Int)] = []
    private let windowMs = 4_000
    private let minSpanMs = 2_000

    func update(_ bytes: Int?, now: Int) {
        guard let bytes else { return }
        if let last = samples.last, bytes < last.bytes { samples.removeAll() }
        samples.append((now, bytes))
        while samples.count > 1, now - samples[0].t > windowMs { samples.removeFirst() }
    }

    func bytesPerSecond() -> Int? {
        guard samples.count >= 2, let first = samples.first, let last = samples.last else { return nil }
        let span = last.t - first.t
        return span < minSpanMs ? nil : (last.bytes - first.bytes) * 1_000 / span
    }

    func reset() { samples.removeAll() }
}

/// S1/S2: Start kommt nicht zustande.
final class StartDetector: Detector {
    private var done = false
    private var firstDataAt = -1

    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        if s.phase == .ready || s.phase == .ended { done = true }
        if done || s.phase == .error { return nil }
        let bytes = s.bytesLoaded ?? 0
        if bytes > 0 && firstDataAt < 0 { firstDataAt = now }
        let finding = bytes > 0 ? noPicture(bytes: bytes, now: now, ctx: ctx) : noData(now: now, ctx: ctx)
        if finding != nil { done = true }
        return finding
    }

    private func noData(now: Int, ctx: DetectContext) -> Finding? {
        let waited = now - ctx.preparedAtMs
        let cfg = ctx.config
        let limit = ctx.limit(withAlternative: cfg.startNoDataWithAlternative, live: cfg.startNoDataLive,
                              vod: cfg.startNoDataVod, vodWithAlternative: cfg.startNoDataVodWithAlternative)
        guard waited >= limit else { return nil }
        return Finding(symptom: .startNoData, evidence: "seit \(waited) ms keine Daten")
    }

    private func noPicture(bytes: Int, now: Int, ctx: DetectContext) -> Finding? {
        let waited = now - firstDataAt
        let cfg = ctx.config
        guard waited >= (ctx.quickSwitch ? cfg.startNoPictureWithAlternative : cfg.startNoPicture) else { return nil }
        return Finding(symptom: .startNoPicture, evidence: "\(bytes / 1_024) KB geladen, seit \(waited) ms nicht startbereit")
    }

    func reset() {
        done = false
        firstDataAt = -1
    }
}

/// S3: Hänger nach dem Start – zu langes Puffern oder stehende Position bei „spielt“.
final class StallDetector: Detector {
    private var started = false
    private var bufferingSince = -1
    private var bufferedBytes = -1
    private var bytesStuckSince = 0
    private var lastPosition = -1
    private var positionStuckSince = -1
    private var fired = false

    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        if s.playing { started = true }
        guard started else { return nil }
        let cfg = ctx.config
        let quick = ctx.quickSwitch
        let latest = quick ? cfg.stallWithAlternativeMax : (ctx.session.isLive ? cfg.stallLive : cfg.stallVod)
        let starving = (quick && s.bytesLoaded == nil)
            ? latest
            : ctx.limit(withAlternative: cfg.stallWithAlternative, live: cfg.stallLive, vod: cfg.stallVod)
        if s.phase == .buffering {
            return buffering(s, now: now, max: starving, hard: latest)
        }
        if s.playing {
            return positionCheck(s.positionMs, now: now, max: quick ? latest : starving)
        }
        clear()
        return nil
    }

    /// Puffern allein ist kein Hänger: Solange Daten nachkommen, füllt der Player nur den Puffer.
    private func buffering(_ s: HealthSnapshot, now: Int, max: Int, hard: Int) -> Finding? {
        positionStuckSince = -1
        if bufferingSince < 0 { bufferingSince = now }
        let bytes = s.bytesLoaded ?? -1
        if bytes != bufferedBytes {
            bufferedBytes = bytes
            bytesStuckSince = now
        }
        let waited = now - bufferingSince
        let starving = bytes < 0 || now - bytesStuckSince >= max
        guard waited >= max, (starving || waited >= hard), !fired else { return nil }
        fired = true
        let why: String
        if bytes < 0 { why = "Player meldet keine Datenmenge" }
        else if starving { why = "keine neuen Daten seit \(now - bytesStuckSince) ms" }
        else { why = "Daten kommen, Wiedergabe startet nicht" }
        return Finding(symptom: .stall, evidence: "puffert seit \(waited) ms, \(why)")
    }

    private func positionCheck(_ position: Int, now: Int, max: Int) -> Finding? {
        bufferingSince = -1
        if position != lastPosition {
            lastPosition = position
            positionStuckSince = -1
            fired = false
            return nil
        }
        if positionStuckSince < 0 { positionStuckSince = now }
        let waited = now - positionStuckSince
        guard waited >= max, !fired else { return nil }
        fired = true
        return Finding(symptom: .stall, evidence: "spielt, aber Position steht seit \(waited) ms")
    }

    private func clear() {
        bufferingSince = -1
        bufferedBytes = -1
        bytesStuckSince = 0
        positionStuckSince = -1
        fired = false
    }

    func reset() {
        clear()
        started = false
        lastPosition = -1
    }
}

/// S4: Standbild – nur mit Bilderzähler. Ohne Zähler (AVFoundation) übernimmt der StallDetector die stehende Position.
final class FrozenPictureDetector: Detector {
    private let frames = ProgressTracker()
    private var fired = false
    private var playingSince = -1

    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        guard s.playing, s.hasVideoTrack != false, let counter = s.renderedFrames else {
            reset()
            return nil
        }
        if playingSince < 0 { playingSince = now }
        if frames.update(counter, now: now) { fired = false }
        let still = frames.hasMoved ? frames.stillFor(now: now) : now - playingSince
        guard !fired, still >= ctx.config.frozenPicture else { return nil }
        fired = true
        return Finding(symptom: .frozenPicture, evidence: "\(frames.hasMoved ? "kein neues Bild" : "kein erstes Bild") seit \(still) ms")
    }

    func reset() {
        frames.reset()
        fired = false
        playingSince = -1
    }
}

/// S5/S6: nur Ton oder nur Bild; unterscheidet Störung von Radio.
final class AvPresenceDetector: Detector {
    private let frames = ProgressTracker()
    private let audio = ProgressTracker()
    private let position = ProgressTracker()
    private let rate = DataRateMeter()
    private var lastAudioErrors = -1
    private var audioErrorBurst = 0
    private var fired = Set<Symptom>()

    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        guard s.playing else {
            frames.reset(); audio.reset(); position.reset(); rate.reset()
            return nil
        }
        frames.update(s.renderedFrames, now: now)
        audio.update(s.audioUnits, now: now)
        position.update(s.positionMs, now: now)
        rate.update(s.bytesLoaded, now: now)
        // Ein einzelner Ausgabefehler ist ein Ausrutscher; erst eine Häufung gilt als Tonausfall.
        if lastAudioErrors >= 0 && s.audioErrors > lastAudioErrors { audioErrorBurst += 1 }
        else if s.audioErrors == lastAudioErrors { audioErrorBurst = 0 }
        lastAudioErrors = s.audioErrors
        let newAudioErrors = audioErrorBurst >= ctx.config.audioErrorBurst
        let finding = audioOnly(s, now: now, ctx: ctx) ?? videoOnly(s, now: now, ctx: ctx, newAudioErrors: newAudioErrors)
        guard let finding, fired.insert(finding.symptom).inserted else { return nil }
        return finding
    }

    /// Wie lange Ton schon läuft (Tonzähler, sonst Position). nil = noch kein Beleg.
    private func soundFor(_ s: HealthSnapshot, now: Int) -> Int? {
        if s.audioUnits != nil { return audio.hasMoved ? now - audio.firstMoveAt : nil }
        return position.hasMoved && position.movingRecently(now: now) ? now - position.firstMoveAt : nil
    }

    private func audioOnly(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        guard let soundFor = soundFor(s, now: now) else { return nil }
        switch s.hasVideoTrack {
        case .some(false): return withoutVideoTrack(ctx: ctx, soundFor: soundFor)
        case .some(true): return withoutPicture(s, ctx: ctx, soundFor: soundFor)
        case .none: return nil
        }
    }

    private func withoutPicture(_ s: HealthSnapshot, ctx: DetectContext, soundFor: Int) -> Finding? {
        let cfg = ctx.config
        let limit = ctx.quickSwitch ? cfg.audioWithoutVideoWithAlternative : cfg.audioWithoutVideo
        let noPicture: Bool
        if let counter = s.renderedFrames { noPicture = counter == 0 && !frames.hasMoved } else { noPicture = s.pictureShown == false }
        guard noPicture, soundFor >= limit else { return nil }
        return Finding(symptom: .audioWithoutVideo, evidence: "Ton seit \(soundFor) ms, noch kein Bild (Videofehler: \(s.videoErrors))")
    }

    private func withoutVideoTrack(ctx: DetectContext, soundFor: Int) -> Finding? {
        let cfg = ctx.config
        let flowing = rate.bytesPerSecond().flatMap { $0 >= cfg.videoDataRate ? $0 / 1_024 : nil }
        let dataFlows = flowing != nil
        let suspicious = ctx.picture == .tv || dataFlows || ctx.session.canSwitchVariant
        let failure = ctx.session.isLive && ctx.picture != .radio && suspicious
        guard failure else { return radioHint(soundFor: soundFor, cfg: cfg) }
        let limit = ctx.quickSwitch ? cfg.noVideoTrackWithAlternative : cfg.noVideoTrack
        guard soundFor >= limit else { return nil }
        let sure = ctx.picture == .tv || dataFlows
        let why: String
        if ctx.picture == .tv { why = "hatte früher ein Bild" }
        else if let flowing { why = "\(flowing) KB/s kommen an – mehr als bei Radio" }
        else { why = "Radio nicht ausgeschlossen" }
        return Finding(symptom: .noVideoTrack, evidence: "Ton seit \(soundFor) ms, keine Videospur (\(why))", confident: sure)
    }

    private func radioHint(soundFor: Int, cfg: SupervisorConfig) -> Finding? {
        soundFor >= cfg.radioHint ? Finding(symptom: .radioOnly, evidence: "keine Videospur, Ton läuft") : nil
    }

    private func videoOnly(_ s: HealthSnapshot, now: Int, ctx: DetectContext, newAudioErrors: Bool) -> Finding? {
        guard s.renderedFrames != nil, frames.hasMoved, frames.movingRecently(now: now) else { return nil }
        let pictureFor = now - frames.firstMoveAt
        switch s.hasAudioTrack {
        case .some(false):
            return pictureFor >= ctx.config.videoWithoutAudio ? Finding(symptom: .noAudioTrack, evidence: "keine Tonspur, Bild läuft") : nil
        case .some(true):
            if newAudioErrors { return Finding(symptom: .videoWithoutAudio, evidence: "Ton-Ausgabefehler, Bild läuft") }
            guard s.audioUnits != nil else { return nil }
            let silentFor = audio.hasMoved ? audio.stillFor(now: now) : pictureFor
            return silentFor >= ctx.config.videoWithoutAudio ? Finding(symptom: .videoWithoutAudio, evidence: "kein Ton seit \(silentFor) ms, Bild läuft") : nil
        case .none:
            return nil
        }
    }

    func reset() {
        frames.reset(); audio.reset(); position.reset(); rate.reset()
        lastAudioErrors = -1
        audioErrorBurst = 0
        // Radio/stumm sind Eigenschaften des Senders: je Inhalt nur einmal melden (resetSession).
        fired = fired.filter { $0.informational }
    }

    func resetSession() {
        reset()
        fired.removeAll()
    }
}

/// Bedingung muss `durationMs` am Stück gelten, dann genau einmal melden.
private final class Sustained {
    private var since = -1
    private var fired = false

    func update(active: Bool, now: Int, durationMs: Int) -> Int? {
        guard active else { reset(); return nil }
        if since < 0 { since = now }
        if fired || now - since < durationMs { return nil }
        fired = true
        return now - since
    }

    func reset() {
        since = -1
        fired = false
    }
}

/// S9: Live-Wiedergabe fällt immer weiter hinter den Live-Rand zurück.
final class LiveDriftDetector: Detector {
    private let sustained = Sustained()

    func check(_ s: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        let offset = s.liveOffsetMs ?? 0
        let active = ctx.session.isLive && s.isPlaying && offset >= ctx.config.liveDriftThreshold
        guard sustained.update(active: active, now: now, durationMs: ctx.config.liveDriftDuration) != nil else { return nil }
        return Finding(symptom: .liveDrift, evidence: "\(offset / 1_000) s hinter dem Live-Rand")
    }

    func reset() { sustained.reset() }
}

final class DetectorSet {
    private let start = StartDetector()
    private let av: AvPresenceDetector
    private let followUp: [Detector]
    /// Hinweise, die im selben Takt einer echten Störung unterlagen – werden nachgereicht.
    private var deferred: [Finding] = []

    init() {
        let av = AvPresenceDetector()
        self.av = av
        followUp = [StallDetector(), FrozenPictureDetector(), av, LiveDriftDetector()]
    }

    func resetSession() {
        deferred.removeAll()
        av.resetSession()
    }

    func resetAll() {
        deferred.removeAll()
        start.reset()
        resetFollowUp()
    }

    func resetFollowUp() { followUp.forEach { $0.reset() } }

    /// Wichtigster Befund: informative nie vor echten Störungen.
    func check(_ health: HealthSnapshot, now: Int, ctx: DetectContext) -> Finding? {
        var found: [Finding] = []
        if let f = start.check(health, now: now, ctx: ctx) { found.append(f) }
        for detector in followUp {
            if let f = detector.check(health, now: now, ctx: ctx) { found.append(f) }
        }
        let best = found.first { !$0.symptom.informational } ?? found.first
        for lost in found where lost != best && lost.symptom.informational {
            if !deferred.contains(where: { $0.symptom == lost.symptom }) { deferred.append(lost) }
        }
        if let best { return best }
        return deferred.isEmpty ? nil : deferred.removeFirst()
    }
}

// MARK: - Maßnahmen

enum RecoveryStep: Equatable, Sendable {
    case reload(delayMs: Int)
    case seekToLive
    case switchVariant
    case hint(String)
    case giveUp

    static let reloadNow = RecoveryStep.reload(delayMs: 0)

    var label: String {
        switch self {
        case .reload(let delay): delay > 0 ? "neu verbinden nach \(String(format: "%.1f", Double(delay) / 1_000)) s" : "neu verbinden"
        case .seekToLive: "zum Live-Rand springen"
        case .switchVariant: "andere Quelle"
        case .hint: "Hinweis"
        case .giveUp: "aufgeben"
        }
    }
}

/// Maßnahmen-Leitern von sanft nach hart. Nicht anwendbare Stufen werden übersprungen. Am Ende steht immer `giveUp`.
/// Engine-/Decoder-Stufen (LibVLC, SafeDecoder, SafeAudio, RefreshVideo/Audio) entfallen: AVPlayer ist die einzige Engine.
enum Ladders {
    private static let variant = RecoveryStep.switchVariant

    private static let bySymptom: [Symptom: [RecoveryStep]] = [
        .startNoData: [Ladders.variant, .reload(delayMs: 1_000), Ladders.variant, .reload(delayMs: 4_000)],
        .startNoPicture: [Ladders.variant, .reloadNow],
        .stall: [Ladders.variant, .seekToLive, .reloadNow, .reload(delayMs: 2_000)],
        .frozenPicture: [.reloadNow],
        .audioWithoutVideo: [Ladders.variant, .reloadNow],
        .noVideoTrack: [Ladders.variant, .reloadNow],
        .videoWithoutAudio: [Ladders.variant, .reloadNow],
        .liveDrift: [.seekToLive, .reloadNow],
        .liveEnded: [.reload(delayMs: 1_000), Ladders.variant, .reload(delayMs: 4_000)],
        // Beim schnellen Zappen zählt der Anbieter die alte Verbindung oft noch kurz mit.
        .auth: [.reload(delayMs: 1_500), .reload(delayMs: 5_000)],
        .notFound: [Ladders.variant],
        .rateLimited: [.reload(delayMs: 5_000), Ladders.variant, .reload(delayMs: 15_000)],
        .network: [.reload(delayMs: 1_000), .reload(delayMs: 2_000), Ladders.variant, .reload(delayMs: 4_000), .reload(delayMs: 8_000)],
        .decoder: [Ladders.variant, .reloadNow],
        .format: [Ladders.variant],
        .devicePressure: [.hint("Das Gerät ist ausgelastet – Vorschau oder andere Apps schließen hilft.")],
        .radioOnly: [.hint("Nur Ton – dieser Sender sendet kein Bild.")],
        .noAudioTrack: [.hint("Dieser Sender sendet keinen Ton.")],
    ]

    static func forSymptom(_ symptom: Symptom) -> [RecoveryStep] {
        (bySymptom[symptom] ?? []) + [.giveUp]
    }

    static func failureMessage(_ symptom: Symptom, httpCode: Int?) -> String {
        let code = httpCode.map { " (HTTP \($0))" } ?? ""
        switch symptom {
        case .auth: return "Zugriff verweigert\(code) – Abo abgelaufen, gesperrt oder zu viele gleichzeitige Verbindungen."
        case .notFound: return "Dieser Inhalt ist beim Anbieter nicht (mehr) verfügbar\(code)."
        case .format, .decoder: return "Dieses Format kann das Gerät nicht abspielen – im Player-Menü eine andere Quelle wählen."
        case .audioWithoutVideo: return "Der Sender liefert Ton, aber kein Bild – im Player-Menü eine andere Quelle wählen."
        case .noVideoTrack: return "Der Sender liefert Ton, aber keine Bildspur – vermutlich fehlt dem Anbieter gerade das Bild. Andere Quelle wählen."
        case .videoWithoutAudio: return "Der Sender liefert kein Tonsignal – im Player-Menü eine andere Tonspur oder Quelle wählen."
        case .frozenPicture: return "Das Bild bleibt stehen – im Player-Menü eine andere Quelle wählen."
        case .rateLimited: return "Der Anbieter ist gerade überlastet\(code). Bitte gleich noch einmal versuchen."
        case .startNoPicture: return "Der Stream liefert Daten, aber das Gerät zeigt kein Bild – im Player-Menü eine andere Quelle wählen."
        case .liveEnded: return "Der Live-Stream ist beendet\(code) – bitte später erneut öffnen oder eine andere Quelle wählen."
        case .network, .startNoData, .stall:
            return "Keine Verbindung zum Stream\(code). Die Wiedergabe startet automatisch, sobald das Netzwerk wieder stabil ist."
        default: return "Die Wiedergabe ist fehlgeschlagen\(code) – bitte erneut versuchen oder im Player-Menü eine andere Quelle wählen."
        }
    }

    /// Nach dem Aufgeben beim nächsten Netzwechsel von selbst neu versuchen?
    static func retryOnNetworkChange(_ symptom: Symptom) -> Bool {
        [.network, .startNoData, .stall, .liveEnded, .rateLimited].contains(symptom)
    }
}

enum SupervisorRules {
    static func symptom(of state: EngineState) -> Symptom {
        switch state.errorKind {
        case .auth: return .auth
        case .notFound: return .notFound
        case .format: return state.decoderFault ? .decoder : .format
        case .network, .other, .none: return state.rateLimited ? .rateLimited : .network
        }
    }

    static func applicable(_ step: RecoveryStep, session: SessionInfo) -> Bool {
        switch step {
        case .switchVariant: session.canSwitchVariant
        case .seekToLive: session.isLive
        default: true
        }
    }

    /// Nächste anwendbare Stufe; `positions` merkt den Stand je Symptom.
    static func nextStep(_ symptom: Symptom, session: SessionInfo, positions: inout [Symptom: Int]) -> RecoveryStep {
        let ladder = Ladders.forSymptom(symptom)
        var index = positions[symptom] ?? 0
        while index < ladder.count - 1 && !applicable(ladder[index], session: session) { index += 1 }
        positions[symptom] = index + 1
        return ladder[min(index, ladder.count - 1)]
    }

    static func httpSuffix(_ code: Int?) -> String { code.map { " (HTTP \($0))" } ?? "" }

    static func isNetworkSymptom(_ s: Symptom) -> Bool { s == .network || s == .startNoData || s == .stall }
}

/// Gleitendes Minutenfenster: höchstens `maxPerMinute` Maßnahmen je Minute.
final class MinuteBudget {
    private var times: [Int] = []
    private let maxPerMinute: Int
    private let minute = 60_000

    init(maxPerMinute: Int) { self.maxPerMinute = maxPerMinute }

    func record(_ now: Int) { times.append(now) }
    func clear() { times.removeAll() }

    /// Wartezeit, bis wieder eine Maßnahme erlaubt ist.
    func waitMs(_ now: Int) -> Int {
        // Uhr zurückgesprungen: gemerkte Zeiten liegen „in der Zukunft“.
        if let last = times.last, now < last { times.removeAll() }
        while let first = times.first, now - first >= minute { times.removeFirst() }
        guard times.count >= maxPerMinute, let first = times.first else { return 0 }
        return minute - (now - first)
    }
}

// MARK: - Gedächtnis & Schutzschalter

protocol RecoveryMemory: AnyObject {
    func hadPicture(_ key: String) -> Bool
    func markHadPicture(_ key: String)
    func isRadio(_ key: String) -> Bool
    func markRadio(_ key: String)
    func count(_ symptom: Symptom, fixed: Bool)
}

final class InMemoryRecoveryMemory: RecoveryMemory {
    private var pictures = Set<String>()
    private var radios = Set<String>()
    private(set) var counts: [String: Int] = [:]

    func hadPicture(_ key: String) -> Bool { pictures.contains(key) }
    func markHadPicture(_ key: String) { pictures.insert(key); radios.remove(key) }
    func isRadio(_ key: String) -> Bool { radios.contains(key) && !pictures.contains(key) }
    func markRadio(_ key: String) { radios.insert(key) }
    func count(_ symptom: Symptom, fixed: Bool) {
        counts[symptom.code + (fixed ? ".ok" : ".seen"), default: 0] += 1
    }
}

/// Persistentes Gedächtnis (UserDefaults) für „hatte Bild“ / „ist Radio“ je Inhalt.
final class DefaultsRecoveryMemory: RecoveryMemory {
    private let defaults: UserDefaults
    private let picturesKey = "supervisor.hadPicture"
    private let radiosKey = "supervisor.isRadio"
    private let maxEntries = 2_000

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func set(_ key: String) -> [String] { defaults.stringArray(forKey: key) ?? [] }

    private func insert(_ value: String, into key: String) {
        var list = set(key).filter { $0 != value }
        list.append(value)
        if list.count > maxEntries { list.removeFirst(list.count - maxEntries) }
        defaults.set(list, forKey: key)
    }

    func hadPicture(_ key: String) -> Bool { set(picturesKey).contains(key) }

    func markHadPicture(_ key: String) {
        insert(key, into: picturesKey)
        defaults.set(set(radiosKey).filter { $0 != key }, forKey: radiosKey)
    }

    func isRadio(_ key: String) -> Bool { set(radiosKey).contains(key) && !hadPicture(key) }
    func markRadio(_ key: String) { insert(key, into: radiosKey) }
    func count(_ symptom: Symptom, fixed: Bool) {}
}

/// Schutzschalter je Anbieter: scheitern mehrere verschiedene Inhalte kurz hintereinander, liegt das Problem beim Anbieter.
final class ProviderBreaker {
    private var failures: [String: [(t: Int, content: String)]] = [:]
    private let windowMs: Int
    private let threshold: Int

    static let providerSymptoms: Set<Symptom> = [.auth, .network, .rateLimited, .startNoData]

    init(windowMs: Int = 120_000, threshold: Int = 3) {
        self.windowMs = windowMs
        self.threshold = threshold
    }

    func recordFailure(provider: String?, content: String, now: Int) {
        guard let provider else { return }
        var list = failures[provider] ?? []
        list.removeAll { now - $0.t > windowMs || $0.content == content }
        list.append((now, content))
        failures[provider] = list
    }

    func recordSuccess(provider: String?) {
        if let provider { failures[provider] = nil }
    }

    func isOpen(provider: String?, now: Int) -> Bool {
        guard let provider, var list = failures[provider] else { return false }
        list.removeAll { now - $0.t > windowMs }
        failures[provider] = list
        return list.count >= threshold
    }
}

// MARK: - Stabilitätsmessung

/// Misst, ob Position (und Bild/Ton, falls Zähler vorhanden) wirklich vorankommen. „Bereit“ allein reicht nicht.
final class StableProgress {
    private let config: SupervisorConfig
    private var positionAt = -1
    private var frameAt = -1
    private var audioAt = -1
    private var lastPosition: Int?
    private var lastFrames: Int?
    private var lastAudio: Int?
    private var lastTickAt = -1

    init(config: SupervisorConfig) { self.config = config }

    /// true = zwischen den Takten lag eine Lücke (Pause/Hintergrund).
    func gapBefore(_ now: Int, maxGap: Int) -> Bool {
        let gap = lastTickAt >= 0 && now - lastTickAt > maxGap
        lastTickAt = now
        if gap { reset() }
        return gap
    }

    func forgetTick() { lastTickAt = -1 }

    func reset() {
        positionAt = -1; frameAt = -1; audioAt = -1
        lastPosition = nil; lastFrames = nil; lastAudio = nil
    }

    func check(_ h: HealthSnapshot, session: SessionInfo, needsPicture: Bool, now: Int) -> Bool {
        guard h.phase == .ready, h.isPlaying else {
            reset()
            return false
        }
        let positionLimit: Int
        if session.isLive && session.canSwitchVariant { positionLimit = config.stallWithAlternativeMax }
        else if session.isLive { positionLimit = config.stallLive }
        else { positionLimit = config.stallVod }
        let position = positionProgress(h.positionMs, now: now, limit: positionLimit)
        let video = !(needsPicture && pictureMissing(h)) && videoProgress(h, now: now)
        let audio = audioProgress(h, now: now)
        return position && video && audio
    }

    private func pictureMissing(_ h: HealthSnapshot) -> Bool {
        let noTrack = h.hasVideoTrack == false
        let noFirstFrame = h.hasVideoTrack == true && h.renderedFrames == nil && h.pictureShown == false
        return noTrack || noFirstFrame
    }

    private func positionProgress(_ position: Int, now: Int, limit: Int) -> Bool {
        if let last = lastPosition, position != last { positionAt = now }
        lastPosition = position
        return positionAt >= 0 && now - positionAt <= limit
    }

    private func videoProgress(_ h: HealthSnapshot, now: Int) -> Bool {
        guard h.hasVideoTrack != false, let frames = h.renderedFrames else { return true }
        if let last = lastFrames, frames != last { frameAt = now }
        lastFrames = frames
        return frameAt >= 0 && now - frameAt <= config.frozenPicture
    }

    private func audioProgress(_ h: HealthSnapshot, now: Int) -> Bool {
        guard h.hasAudioTrack != false, let audio = h.audioUnits else { return true }
        if let last = lastAudio, audio != last { audioAt = now }
        lastAudio = audio
        return audioAt >= 0 && now - audioAt <= config.frozenPicture
    }
}

/// Muss der laufende Sender ein Bild haben? Gedächtnis, Name und Probeversuche.
final class PictureKnowledge {
    private let memory: RecoveryMemory
    private(set) var expectation: PictureExpectation = .unknown
    private(set) var probes = 0
    private var noted = false

    static let noPictureSymptoms: Set<Symptom> = [.audioWithoutVideo, .noVideoTrack]

    init(memory: RecoveryMemory) { self.memory = memory }

    func start(_ session: SessionInfo) {
        probes = 0
        noted = false
        if memory.hadPicture(session.contentKey) { expectation = .tv }
        else if session.radioByName || memory.isRadio(session.contentKey) { expectation = .radio }
        else { expectation = .unknown }
    }

    func probed() { probes += 1 }
    func resetProbes() { probes = 0 }

    func needsPicture(activeProblem: Symptom?) -> Bool {
        expectation == .tv || (activeProblem.map { Self.noPictureSymptoms.contains($0) } ?? false)
    }

    func noteStablePicture(session: SessionInfo, health: HealthSnapshot) {
        let proven = health.hasVideoTrack == true && (health.renderedFrames != nil || health.pictureShown == true)
        guard !noted, session.isLive, proven else { return }
        noted = true
        memory.markHadPicture(session.contentKey)
        expectation = .tv
    }

    func rememberRadio(_ key: String) {
        memory.markRadio(key)
        expectation = .radio
    }
}

// MARK: - Wächter

struct SupervisorStatus: Equatable, Sendable {
    var reconnecting = false
    var waitingForNetwork = false
    var text: String?
    var failure: String?
    var failedSymptom: Symptom?
}

/// Führt eine Maßnahme aus. false = hier nicht möglich (nächste Stufe).
typealias SupervisorAction = @MainActor (RecoveryStep, Symptom) -> Bool

/// Eine Stelle, die über Gegenmaßnahmen entscheidet. Ohne eigene Timer: verzögerte Maßnahmen werden im Takt von `onTick`
/// fällig. Dadurch mit virtueller Uhr vollständig testbar.
@MainActor
final class PlaybackSupervisor {
    private struct Failure {
        var symptom: Symptom
        var evidence: String
        var httpCode: Int?
        var retryAfterMs: Int?
        var guessed: Bool
    }

    private struct Pending {
        var dueAt: Int
        var step: RecoveryStep
        var symptom: Symptom
        var counted: Bool
        var failure: Failure?
    }

    private let actions: SupervisorAction
    private let memory: RecoveryMemory
    private let breaker: ProviderBreaker
    private let config: SupervisorConfig
    private let clock: @MainActor () -> Int
    private let log: @MainActor (String) -> Void

    private let detectors = DetectorSet()
    private let budget: MinuteBudget
    private let progress: StableProgress
    private let knowledge: PictureKnowledge

    private(set) var status = SupervisorStatus()
    private var onStatus: (@MainActor (SupervisorStatus) -> Void)?

    /// Gibt es noch eine Quelle, die in dieser Wiedergabe nicht probiert wurde? Setzt der Player.
    var hasUntriedVariant: () -> Bool = { false }

    /// Anbieter-Bewertung: (Anbieter, Strafpunkte); nil = Wiedergabe lief stabil. Setzt der Player.
    var onScore: (String, Double?) -> Void = { _, _ in }
    private var scoredProblems = Set<Symptom>()

    private var session: SessionInfo?
    private var preparedAt = 0
    private var ladderPosition: [Symptom: Int] = [:]
    private var actionsThisSession = 0
    private var cooldownUntil = 0
    private var pending: Pending?
    private var online = true
    private var waitingForNetwork = false
    private var onlineSince = -1
    private var gaveUp: Symptom?
    private var stableSince = -1
    private var stableHandled = false
    private var recoverySince = -1
    private var lastProblem: Symptom?
    private var problemSince = -1
    private var formatHandledForPrepare = false
    private var reportedOncePerSession = Set<Symptom>()
    private var reportedWhileGivenUp = Set<Symptom>()

    private let maxTickGap = 5_000
    private let maxRetryAfter = 30_000
    private let pictureSymptoms: Set<Symptom> = [.frozenPicture, .audioWithoutVideo, .noVideoTrack]

    var actionCount: Int { actionsThisSession }

    init(actions: @escaping SupervisorAction,
         memory: RecoveryMemory = InMemoryRecoveryMemory(),
         breaker: ProviderBreaker = ProviderBreaker(),
         config: SupervisorConfig = SupervisorConfig(),
         clock: @escaping @MainActor () -> Int,
         log: @escaping @MainActor (String) -> Void = { _ in }) {
        self.actions = actions
        self.memory = memory
        self.breaker = breaker
        self.config = config
        self.clock = clock
        self.log = log
        self.budget = MinuteBudget(maxPerMinute: config.maxActionsPerMinute)
        self.progress = StableProgress(config: config)
        self.knowledge = PictureKnowledge(memory: memory)
    }

    func observeStatus(_ handler: @escaping @MainActor (SupervisorStatus) -> Void) { onStatus = handler }

    /// Neuer Inhalt (anderer Sender, Film, Folge).
    func start(_ session: SessionInfo) {
        self.session = session
        scoredProblems.removeAll()
        ladderPosition.removeAll()
        budget.clear()
        actionsThisSession = 0
        pending = nil
        gaveUp = nil
        waitingForNetwork = false
        // Ruhezeit gehört zur Maßnahme am vorigen Inhalt: darf neue Erkennung nicht verzögern.
        cooldownUntil = 0
        stableSince = -1
        stableHandled = false
        recoverySince = -1
        progress.reset()
        progress.forgetTick()
        lastProblem = nil
        problemSince = -1
        reportedOncePerSession.removeAll()
        reportedWhileGivenUp.removeAll()
        knowledge.start(session)
        detectors.resetSession()
        publish(SupervisorStatus())
    }

    /// Variante gewechselt (gleicher Inhalt).
    func updateSession(_ session: SessionInfo) { self.session = session }

    /// Jeder Start des Players (auch nach Neu-Verbinden): Start-Erkennung neu beginnen.
    func onPrepared() {
        preparedAt = clock()
        stableSince = -1
        recoverySince = -1
        progress.reset()
        formatHandledForPrepare = false
        detectors.resetAll()
    }

    func onEngineState(_ state: EngineState) {
        switch state.phase {
        case .ready where state.isPlaying:
            onPlaying()
        case .error:
            stableSince = -1
            progress.reset()
            onFailure(SupervisorRules.symptom(of: state), evidence: describe(state), httpCode: state.httpCode, retryAfterMs: state.retryAfterMs)
        case .ended where session?.isLive == true:
            onFailure(.liveEnded, evidence: "Server hat den Stream beendet", httpCode: nil)
        case .buffering:
            stableSince = -1
            recoverySince = -1
            progress.reset()
        default:
            break
        }
        if state.formatUnsupported, state.phase != .error, !formatHandledForPrepare {
            formatHandledForPrepare = true
            onFailure(.format, evidence: "Spur nicht abspielbar", httpCode: nil)
        }
    }

    /// Player-Takt: fällige Maßnahmen ausführen, Netz abwarten, Detektoren füttern.
    func onTick(_ health: HealthSnapshot?) {
        let now = clock()
        if progress.gapBefore(now, maxGap: maxTickGap) {
            stableSince = -1
            recoverySince = -1
        }
        if let item = pending, now >= item.dueAt { runPending(item) }
        if networkBackFor(now) {
            waitingForNetwork = false
            log("Wächter: Netz wieder da – verbinde neu")
            publish(SupervisorStatus(reconnecting: true, text: "Netz wieder da – verbinde neu"))
            schedule(Pending(dueAt: now + budget.waitMs(now), step: .reloadNow, symptom: .network, counted: false))
        }
        guard let current = session, let health, !waitingForNetwork else { return }
        if gaveUp != nil {
            detect(current, health, now)
            resumeMonitoringAfterStablePlayback(health, now)
            return
        }
        trackStability(health, now)
        if !hasPendingAction, now >= cooldownUntil { detect(current, health, now) }
    }

    func onNetwork(online: Bool, changed: Bool) {
        let now = clock()
        let wasOnline = self.online
        self.online = online
        if !online {
            if session != nil, pending != nil || status.reconnecting { enterNetworkWait() }
            return
        }
        if !wasOnline { onlineSince = now }
        guard session != nil else { return }
        if changed, let failed = gaveUp, Ladders.retryOnNetworkChange(failed) {
            log("Wächter: Netzwechsel – neuer Versuch nach Aufgeben (\(failed.code))")
            gaveUp = nil
            ladderPosition.removeAll()
            actionsThisSession = 0
            reportedWhileGivenUp.removeAll()
            pending = Pending(dueAt: now + max(config.networkSettle, budget.waitMs(now)), step: .reloadNow, symptom: .network, counted: false)
            publish(SupervisorStatus(reconnecting: true, text: "Netz geändert – verbinde neu"))
        }
    }

    /// Wenig Speicher oder Gerät zu heiß: einmal je Inhalt gegensteuern.
    func onDevicePressure() {
        guard session != nil, !hasPendingAction, gaveUp == nil else { return }
        if reportedOncePerSession.insert(.devicePressure).inserted {
            onFailure(.devicePressure, evidence: "Speicherdruck/Temperatur", httpCode: nil)
        }
    }

    /// Der Nutzer greift ein (Umschalten, Quelle von Hand, „Erneut“): laufende Maßnahmen verwerfen.
    func onUserInterrupt() {
        pending = nil
        gaveUp = nil
        waitingForNetwork = false
        stableSince = -1
        recoverySince = -1
        progress.reset()
        ladderPosition.removeAll()
        actionsThisSession = 0
        knowledge.resetProbes()
        budget.clear()
        reportedWhileGivenUp.removeAll()
        detectors.resetFollowUp()
        publish(SupervisorStatus())
    }

    /// Der Player wurde außerhalb des Wächters neu gestartet (Quellenwechsel, Fortsetzen): eine noch geplante Maßnahme
    /// galt der alten Sitzung und verfällt, sonst bricht sie den gesunden Neustart ab.
    func onExternalRestart() {
        guard pending != nil else { return }
        pending = nil
        publish(SupervisorStatus())
    }

    func stop() {
        pending = nil
        session = nil
        gaveUp = nil
        waitingForNetwork = false
        reportedWhileGivenUp.removeAll()
        publish(SupervisorStatus())
    }

    // MARK: intern

    private var hasPendingAction: Bool { pending != nil }
    private var isIdle: Bool { !hasPendingAction && gaveUp == nil && !waitingForNetwork }

    private func describe(_ state: EngineState) -> String {
        var text = "\(state.errorKind)"
        if state.rateLimited { text += "/rateLimited" }
        if let code = state.httpCode { text += " HTTP \(code)" }
        return text
    }

    private func detect(_ current: SessionInfo, _ health: HealthSnapshot, _ now: Int) {
        let ctx = DetectContext(session: current, preparedAtMs: preparedAt, config: config, picture: knowledge.expectation)
        if let finding = detectors.check(health, now: now, ctx: ctx) {
            onFailure(finding.symptom, evidence: finding.evidence, httpCode: nil, guessed: !finding.confident)
        }
    }

    private func networkBackFor(_ now: Int) -> Bool {
        waitingForNetwork && online && onlineSince >= 0 && now - onlineSince >= config.networkSettle
    }

    private func resumeMonitoringAfterStablePlayback(_ health: HealthSnapshot, _ now: Int) {
        guard hasStableProgress(health, now) else {
            stableSince = -1
            return
        }
        if stableSince < 0 { stableSince = now }
        guard now - stableSince >= config.stablePlayback, let recovered = gaveUp else { return }
        gaveUp = nil
        ladderPosition.removeAll()
        actionsThisSession = 0
        stableHandled = true
        cooldownUntil = now
        detectors.resetFollowUp()
        reportedWhileGivenUp.removeAll()
        confirmProblemRecovered(now)
        progress.reset()
        publish(SupervisorStatus())
        log("Wächter: Überwachung nach stabiler Wiedergabe fortgesetzt (\(recovered.code))")
    }

    private func onPlaying() {
        breaker.recordSuccess(provider: session?.providerKey)
        if lastProblem == nil, isIdle, status != SupervisorStatus() { publish(SupervisorStatus()) }
    }

    private func trackStability(_ health: HealthSnapshot, _ now: Int) {
        guard hasStableProgress(health, now) else {
            stableSince = -1
            stableHandled = false
            recoverySince = -1
            return
        }
        if lastProblem != nil {
            if recoverySince < 0 { recoverySince = now }
            if now - recoverySince >= config.recoveryConfirmation { confirmProblemRecovered(now) }
        }
        if stableSince < 0 { stableSince = now }
        guard !stableHandled, now - stableSince >= config.stablePlayback, let current = session else { return }
        stableHandled = true
        ladderPosition.removeAll()
        actionsThisSession = 0
        knowledge.resetProbes()
        knowledge.noteStablePicture(session: current, health: health)
        if let provider = current.providerKey { onScore(provider, nil) }
    }

    private func hasStableProgress(_ health: HealthSnapshot, _ now: Int) -> Bool {
        guard let current = session else { return false }
        return progress.check(health, session: current, needsPicture: knowledge.needsPicture(activeProblem: lastProblem ?? gaveUp), now: now)
    }

    private func confirmProblemRecovered(_ now: Int) {
        guard let problem = lastProblem else { return }
        if problemSince >= 0 {
            log("Wächter: \(problem.code) \(problem.label) behoben nach \(String(format: "%.1f", Double(now - problemSince) / 1_000)) s")
            memory.count(problem, fixed: true)
        }
        lastProblem = nil
        problemSince = -1
        recoverySince = -1
        if isIdle, status != SupervisorStatus() { publish(SupervisorStatus()) }
    }

    private func onFailure(_ symptom: Symptom, evidence: String, httpCode: Int?, retryAfterMs: Int? = nil,
                           guessed: Bool = false, repeated: Bool = false) {
        guard let current = session else { return }
        if symptom.informational {
            reportInfo(symptom, evidence: evidence)
            return
        }
        if gaveUp != nil {
            stableSince = -1
            recoverySince = -1
            progress.reset()
            if reportedWhileGivenUp.insert(symptom).inserted {
                log("Wächter: erneute Störung \(symptom.code) \(symptom.label) (\(evidence)) – keine weitere Maßnahme nach Aufgeben")
            }
            return
        }
        stableSince = -1
        stableHandled = false
        recoverySince = -1
        progress.reset()
        if SupervisorRules.isNetworkSymptom(symptom), !online {
            enterNetworkWait()
        } else if !hasPendingAction {
            react(current, Failure(symptom: symptom, evidence: evidence, httpCode: httpCode, retryAfterMs: retryAfterMs, guessed: guessed), repeated: repeated)
        }
    }

    private func reportInfo(_ symptom: Symptom, evidence: String) {
        guard reportedOncePerSession.insert(symptom).inserted else { return }
        log("Wächter: \(symptom.code) \(symptom.label) (\(evidence))")
        if symptom == .radioOnly, knowledge.probes > 0, let key = session?.contentKey { rememberRadio(key) }
        if let hint = Ladders.forSymptom(symptom).first(where: { if case .hint = $0 { return true } else { return false } }) {
            _ = actions(hint, symptom)
        }
    }

    private func react(_ current: SessionInfo, _ failure: Failure, repeated: Bool) {
        let now = clock()
        let symptom = failure.symptom
        if failure.guessed, knowledge.probes >= config.maxGuessedNoVideoProbes {
            assumeRadio(current, failure)
            return
        }
        if !repeated { memory.count(symptom, fixed: false) }
        if lastProblem == nil {
            lastProblem = symptom
            problemSince = now
        }
        if !repeated, providerDown(current, symptom, now) {
            giveUp(symptom, httpCode: failure.httpCode,
                   message: "Der Anbieter antwortet gerade bei mehreren Sendern nicht\(SupervisorRules.httpSuffix(failure.httpCode)). Bitte später erneut versuchen.")
            return
        }
        let step = SupervisorRules.nextStep(symptom, session: current, positions: &ladderPosition)
        let budgetLeft = actionsThisSession < config.maxActionsPerSession
        if !budgetLeft { log("Wächter: Budget von \(config.maxActionsPerSession) Maßnahmen ausgeschöpft") }
        if step == .giveUp || !budgetLeft {
            // Android `LiveFailover`: erst alle Quellen durchprobieren, dann erst aufgeben (kein Dialog, solange eine ungetestete bleibt).
            if Ladders.forSymptom(symptom).contains(.switchVariant), hasUntriedVariant() {
                log("Wächter: \(symptom.code) – weitere Quelle ungetestet, wechsle statt aufzugeben")
                scheduleStep(.switchVariant, failure, now)
                return
            }
            giveUp(symptom, httpCode: failure.httpCode)
            return
        }
        if failure.guessed, !repeated { knowledge.probed() }
        scheduleStep(step, failure, now)
    }

    private func assumeRadio(_ current: SessionInfo, _ failure: Failure) {
        log("Wächter: \(failure.symptom.code) \(failure.symptom.label) (\(failure.evidence)) – nach \(knowledge.probes) Versuchen als Radio gemerkt")
        rememberRadio(current.contentKey)
        ladderPosition[failure.symptom] = nil
        if let hint = Ladders.forSymptom(.radioOnly).first { _ = actions(hint, .radioOnly) }
        publish(SupervisorStatus())
    }

    private func rememberRadio(_ key: String) {
        knowledge.rememberRadio(key)
        lastProblem = nil
        problemSince = -1
    }

    private func providerDown(_ current: SessionInfo, _ symptom: Symptom, _ now: Int) -> Bool {
        guard ProviderBreaker.providerSymptoms.contains(symptom) else { return false }
        breaker.recordFailure(provider: current.providerKey, content: current.contentKey, now: now)
        return breaker.isOpen(provider: current.providerKey, now: now)
    }

    private func scheduleStep(_ step: RecoveryStep, _ failure: Failure, _ now: Int) {
        // Je Symptom und Sitzung nur einmal zählen; eigene Netzprobleme gehen nicht auf das Konto des Anbieters.
        if failure.symptom != .network, let provider = session?.providerKey, scoredProblems.insert(failure.symptom).inserted {
            onScore(provider, failure.symptom == .stall ? ProviderScorecard.longStall : ProviderScorecard.shortStall)
        }
        var isHint = false
        if case .hint = step { isHint = true }
        var stepDelay = 0
        if case .reload(let delay) = step { stepDelay = delay }
        let budgetWait = isHint ? 0 : budget.waitMs(now)
        let retryAfter = min(failure.retryAfterMs ?? 0, maxRetryAfter)
        let wait = max(stepDelay, budgetWait, retryAfter)
        let progressText = "\(actionsThisSession + 1)/\(config.maxActionsPerSession)"
        log("Wächter: \(failure.symptom.code) \(failure.symptom.label) (\(failure.evidence)) → \(step.label) (\(progressText))")
        publish(SupervisorStatus(reconnecting: true, text: "\(failure.symptom.label) – \(step.label) (\(progressText))"))
        schedule(Pending(dueAt: now + wait, step: step, symptom: failure.symptom, counted: !isHint, failure: failure))
    }

    private func schedule(_ item: Pending) {
        if item.dueAt <= clock() { execute(item) } else { pending = item }
    }

    private func runPending(_ item: Pending) {
        pending = nil
        if SupervisorRules.isNetworkSymptom(item.symptom), !online {
            enterNetworkWait()
            return
        }
        var isHint = false
        if case .hint = item.step { isHint = true }
        // Budget erst beim Ausführen prüfen: dazwischen kann eine andere Maßnahme gelaufen sein.
        let wait = isHint ? 0 : budget.waitMs(clock())
        if wait > 0 {
            var delayed = item
            delayed.dueAt = clock() + wait
            pending = delayed
            return
        }
        execute(item)
    }

    private func execute(_ item: Pending) {
        finishAction(item, done: actions(item.step, item.symptom))
    }

    private func finishAction(_ item: Pending, done: Bool) {
        let now = clock()
        if !done {
            // Hier nicht möglich: sofort nächste Stufe, ohne den Befund ein zweites Mal zu zählen.
            let origin = item.failure
            onFailure(item.symptom, evidence: "Stufe nicht möglich: \(item.step.label)", httpCode: origin?.httpCode,
                      retryAfterMs: origin?.retryAfterMs, guessed: origin?.guessed ?? false, repeated: true)
            return
        }
        var isHint = false
        if case .hint = item.step { isHint = true }
        if !isHint { budget.record(now) }
        if item.counted { actionsThisSession += 1 }
        // Mit Ersatzquelle nur kurz warten, sonst verdeckt die Ruhezeit die Start-Frist der nächsten Quelle.
        let quick = session?.canSwitchVariant == true
        let base = quick ? config.cooldownWithAlternative : config.cooldown
        cooldownUntil = now + (pictureSymptoms.contains(item.symptom) ? min(base, config.cooldownPicture) : base)
        stableHandled = false
        // Zähler beginnen nach der Maßnahme neu; die Start-Erkennung setzt erst onPrepared zurück.
        detectors.resetFollowUp()
        if isHint { publish(SupervisorStatus()) }
    }

    private func giveUp(_ symptom: Symptom, httpCode: Int?, message: String? = nil) {
        gaveUp = symptom
        reportedWhileGivenUp.removeAll()
        pending = nil
        if symptom != .network, let provider = session?.providerKey { onScore(provider, ProviderScorecard.failed) }
        log("Wächter: \(symptom.code) \(symptom.label) – aufgegeben nach \(actionsThisSession) Maßnahmen")
        publish(SupervisorStatus(failure: message ?? Ladders.failureMessage(symptom, httpCode: httpCode), failedSymptom: symptom))
    }

    private func enterNetworkWait() {
        pending = nil
        waitingForNetwork = true
        onlineSince = -1
        publish(SupervisorStatus(reconnecting: true, waitingForNetwork: true, text: "Warte auf Netzwerk"))
    }

    private func publish(_ new: SupervisorStatus) {
        status = new
        onStatus?(new)
    }
}
