import Foundation
import AVKit
import AVFoundation
import MediaPlayer
import SwiftUI
import Combine
import Network

struct TrackChoice: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
}

struct PlaybackItem: Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String?
    var streamURL: String
    var accountID: UUID
    var contentKey: String
    var startPosition: TimeInterval = 0
    var isLive: Bool = false
    var headers: [String: String] = [:]
    var fallbackStreamURLs: [String] = []
    /// Anzeigenamen je Quelle (Reihenfolge wie `streamURL` + `fallbackStreamURLs`), z. B. „TR| BEIN SPORTS 1 HD“.
    var sourceNames: [String] = []
    var seriesID: String? = nil
    var season: Int? = nil
    var episode: Int? = nil
}

@MainActor
final class PictureInPictureState: ObservableObject {
    #if os(iOS)
    var controller: AVPictureInPictureController?
    var isActive: Bool { controller?.isPictureInPictureActive == true }
    #endif
}

final class PlaybackClock: ObservableObject {
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var buffered: TimeInterval = 0
}

/// Hosts, die nur für begrenzte Zeit gemieden werden (z. B. HLS-Variante abgelehnt): ein Netz-Aussetzer sperrt nicht für immer.
struct HostCooldown {
    let ttl: TimeInterval
    private var until: [String: Date] = [:]
    init(ttl: TimeInterval) { self.ttl = ttl }
    mutating func insert(_ host: String, now: Date = Date()) { until[host] = now.addingTimeInterval(ttl) }
    func contains(_ host: String, now: Date = Date()) -> Bool { until[host].map { $0 > now } ?? false }
}

/// Ein eindeutiger Zustand aus den verstreuten Feldern des Players (nur lesend, steuert nichts).
/// `retrying` umfasst auch Quellenwechsel und Wächter-Hinweise (`recoveryMessage`).
enum PlayerPhase: Equatable, Sendable {
    case idle, loading, playing, buffering, paused, retrying, failed

    static func resolve(hasItem: Bool, hasError: Bool, isRecovering: Bool, hasEngine: Bool,
                        firstReady: Bool, isPlaying: Bool, isBuffering: Bool) -> PlayerPhase {
        guard hasItem else { return .idle }
        if hasError { return .failed }
        if isRecovering { return .retrying }
        if !hasEngine || !firstReady { return .loading }
        if !isPlaying { return .paused }
        return isBuffering ? .buffering : .playing
    }
}

@MainActor
final class PlaybackManager: NSObject, ObservableObject {
    @Published var player: AVPlayer?
    /// MKV/AVI-Engine (nur mit VLCKit-Build); ersetzt dann den AVPlayer.
    @Published var vlcEngine: (any ExternalPlayerEngine)?
    private var vlcStarted = false
    @Published var currentItem: PlaybackItem? { didSet { updateIdleTimer() } }
    @Published var presentationItem: PlaybackItem?
    @Published var isPreviewing = false
    private var previewOriginID: String?
    @Published var isPlaying = false { didSet { updateIdleTimer() } }
    /// Fortschritt liegt in eigenem Objekt: 2×/s Änderungen sollen nicht jede Ansicht mit `PlaybackManager` neu zeichnen.
    let progress = PlaybackClock()
    var position: TimeInterval { get { progress.position } set { progress.position = newValue } }
    var duration: TimeInterval { get { progress.duration } set { progress.duration = newValue } }
    var buffered: TimeInterval { get { progress.buffered } set { progress.buffered = newValue } }
    @Published var errorMessage: String? {
        didSet { if let errorMessage, errorMessage != oldValue { AppLog.shared.log("Player", "Fehler: \(errorMessage)") } }
    }
    @Published var isBuffering = false { didSet { updateIdleTimer() } }
    @Published var recoveryMessage: String?
    @Published var playbackRate: Float = 1.0
    /// Ton- und Untertitel-Versatz in ms (nur VLC/mpv); je Inhalt gemerkt.
    @Published private(set) var audioDelayMs = 0
    @Published private(set) var subtitleDelayMs = 0
    private let audioDelayMemory = DelayMemory(kind: .audio)
    private let subtitleDelayMemory = DelayMemory(kind: .subtitle)
    @Published var sleepTimerEnd: Date?
    @Published var audioTracks: [TrackChoice] = []
    @Published var subtitleTracks: [TrackChoice] = []
    @Published var selectedAudioTrackID: String?
    @Published var selectedSubtitleTrackID: String?
    @Published var didReachEnd = false

    /// Bildschirmschoner/Display-Ruhe darf während Wiedergabe nicht starten (ohne Eingabe an der Fernbedienung).
    private func updateIdleTimer() {
        let active = currentItem != nil && (isPlaying || isBuffering)
        if UIApplication.shared.isIdleTimerDisabled != active { UIApplication.shared.isIdleTimerDisabled = active }
    }

    private var nextItem: PlaybackItem?
    private var autoAdvanceFired = false
    private var skipProgressSaveOnStop = false
    private var sleepTimerTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var cancellables = Set<AnyCancellable>()
    private var playbackGeneration = 0
    private var transports: [StreamTransport] = []
    /// Hosts, deren HLS-Variante (.m3u8 statt .ts) in dieser Sitzung scheiterte.
    private static var hlsVariantRejectedHosts = HostCooldown(ttl: 600)
    private var transportIndex = 0
    private var proxySessionID: String?
    private var readinessTask: Task<Void, Never>?
    private var launchedAt = Date()
    /// Quell-Header des laufenden Starts: Transportwechsel nutzen sie weiter, statt sie aus der Primärquelle neu zu raten.
    private var launchHeaders: [String: String] = [:]
    private var pausedAt: Date?
    private var liveEndReloads = 0
    private var autoIntroSkippedKey: String?
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var audioOptions: [String: AVMediaSelectionOption] = [:]
    private var subtitleOptions: [String: AVMediaSelectionOption] = [:]
    private var lastProgressSave = Date.distantPast
    private var wasPlayingBeforeInterruption = false
    private var supervisor: PlaybackSupervisor?
    /// Eigener Takt für den Supervisor: der AVPlayer-Zeitbeobachter feuert bei Stall/Fehler nicht.
    private var supervisorTicker: Task<Void, Never>?
    private var variantIndex = 0 { didSet { if variantIndex != oldValue { activeVariant = variantIndex }; triedVariants.insert(variantIndex) } }
    /// Quellen, die in dieser Wiedergabe schon liefen oder probiert wurden (der Wächter gibt erst auf, wenn alle durch sind).
    private var triedVariants: Set<Int> = [0]
    private var untriedVariantIndexes: [Int] {
        guard let item = currentItem else { return [] }
        return (0..<(1 + item.fallbackStreamURLs.count)).filter { !triedVariants.contains($0) }
    }
    @Published private(set) var activeVariant = 0
    private var hintClearTask: Task<Void, Never>?
    // Quellen-Failover (Android LiveFailover): unabhängig vom Wächter-Schalter.
    private var failoverStartedAt = Date()
    private var failoverPlayedOnce = false
    private var failoverStallSince: Date?
    private var failoverStableSince: Date?
    private var failoverRemember = true
    /// Aufeinanderfolgende Start-Timeouts je Quelladresse; ein Start mit Bild setzt sie zurück (Android `LiveFailover`).
    private var startTimeoutStrikes: [String: Int] = [:]
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature = ""
    private var lastPathSatisfied = true
    private let recoveryMemory = DefaultsRecoveryMemory()
    let pipState = PictureInPictureState()
    weak var store: AppStore?

    var phase: PlayerPhase {
        PlayerPhase.resolve(hasItem: currentItem != nil, hasError: errorMessage != nil, isRecovering: recoveryMessage != nil,
                            hasEngine: player != nil || vlcEngine != nil, firstReady: failoverPlayedOnce,
                            isPlaying: isPlaying, isBuffering: isBuffering)
    }

    override init() {
        super.init()
        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handleFailure("Wiedergabe endete durch einen Fehler")
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .AVPlayerItemPlaybackStalled)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handleStall()
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handlePlaybackEnded()
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                Task { @MainActor in self?.handleAudioInterruption(note) }
            }
            .store(in: &cancellables)
        // Speicherwarnung oder Hitze: der Wächter meldet einmal je Inhalt einen Hinweis (Leiter S18), steuert sonst nichts um.
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.reportDevicePressure() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) else { return }
                    self?.reportDevicePressure()
                }
            }
            .store(in: &cancellables)
        configureSupervisor()
        startNetworkMonitor()
    }

    private func reportDevicePressure() {
        guard supervisorEnabled, currentItem != nil else { return }
        supervisor?.onDevicePressure()
    }

    // MARK: Wiedergabe-Wächter

    private static func uptimeMs() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1_000) }

    private func configureSupervisor() {
        let supervisor = PlaybackSupervisor(
            actions: { [weak self] step, symptom in
                self?.performRecovery(step, symptom: symptom) ?? false
            },
            memory: recoveryMemory,
            clock: { PlaybackManager.uptimeMs() }
        )
        supervisor.hasUntriedVariant = { [weak self] in !(self?.untriedVariantIndexes.isEmpty ?? true) }
        supervisor.onScore = { [weak self] provider, points in
            guard let self, let card = self.store?.providerScorecard else { return }
            guard points == nil else { card.recordProblem(provider, points: points ?? 0); return }
            card.recordPlay(provider)
            self.recordClaim4k(provider, card)
        }
        supervisor.observeStatus { [weak self] status in
            self?.applySupervisorStatus(status)
        }
        self.supervisor = supervisor
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let signature = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            Task { @MainActor in self?.networkChanged(satisfied: satisfied, signature: signature) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "guevenplayer.path", qos: .utility))
    }

    private func networkChanged(satisfied: Bool, signature: String) {
        let changed = satisfied != lastPathSatisfied || (satisfied && signature != lastPathSignature && !lastPathSignature.isEmpty)
        lastPathSatisfied = satisfied
        lastPathSignature = signature
        supervisor?.onNetwork(online: satisfied, changed: changed)
    }

    private var supervisorEnabled: Bool { store?.settings.playbackSupervisor == true }

    /// 401/403: Steht der Grund schon in den Kontodaten (Abo abgelaufen, alle Verbindungen belegt), nennt die Meldung ihn.
    private func refinedAuthFailure(_ failure: String) -> String {
        guard failure.hasPrefix("Zugriff verweigert"), let item = currentItem,
              let account = store?.accounts.first(where: { $0.id == item.accountID }),
              let reason = ConnectionStatus(account: account)?.accessDeniedReason(now: Date()) else { return failure }
        return reason
    }

    private func applySupervisorStatus(_ status: SupervisorStatus) {
        hintClearTask?.cancel()
        recoveryMessage = status.text
        if let failure = status.failure {
            errorMessage = refinedAuthFailure(failure)
            recoveryMessage = nil
        }
    }

    private func sessionInfo(for item: PlaybackItem) -> SessionInfo {
        let name = item.title.lowercased()
        let radio = name.contains("radio") || name.contains("radyo") || name.hasSuffix(" fm") || name.contains(" fm ")
        return SessionInfo(
            contentKey: item.contentKey,
            providerKey: item.accountID.uuidString,
            isLive: item.isLive,
            canSwitchVariant: !item.fallbackStreamURLs.isEmpty,
            radioByName: item.isLive && radio
        )
    }

    /// Führt eine Maßnahme des Wächters aus. false = hier nicht möglich (der Wächter nimmt die nächste Stufe).
    private func performRecovery(_ step: RecoveryStep, symptom: Symptom) -> Bool {
        guard let item = currentItem else { return false }
        switch step {
        case .reload:
            reload(item, variant: variantIndex, bySupervisor: true)
            return true
        case .switchVariant:
            let variants = [item.streamURL] + item.fallbackStreamURLs
            guard variants.count > 1 else { return false }
            let untried = untriedVariantIndexes
            variantIndex = warmIndex ?? untried.first(where: { $0 > variantIndex }) ?? untried.first ?? (variantIndex + 1) % variants.count
            reload(item, variant: variantIndex, bySupervisor: true)
            return true
        case .seekToLive:
            guard let range = player?.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return false }
            let edge = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
            guard edge.isFinite else { return false }
            player?.seek(to: CMTime(seconds: edge, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            player?.play()
            return true
        case .hint(let text):
            recoveryMessage = text
            hintClearTask?.cancel()
            hintClearTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { if self?.errorMessage == nil { self?.recoveryMessage = nil } }
            }
            return true
        case .giveUp:
            return false
        }
    }

    private func resetFailoverClock() {
        failoverStartedAt = Date()
        failoverPlayedOnce = false
        failoverStallSince = nil
    }

    /// Android `LiveFailover`: kein Bild nach der Startfrist oder Puffern über der Hängerfrist → nächste Quelle
    /// (Reihenfolge der Quellenliste, ohne Wiederholung). Ohne Netz wird nicht umgeschaltet.
    private func failoverTick() {
        guard let item = currentItem, !item.fallbackStreamURLs.isEmpty, lastPathSatisfied, errorMessage == nil else { return }
        let now = Date()
        if failoverPlayedOnce, isPlaying, !isBuffering, triedVariants.count > 1 {
            let since = failoverStableSince ?? now
            failoverStableSince = since
            if now.timeIntervalSince(since) >= SourceFailover.stableResetSeconds { triedVariants = [variantIndex]; failoverStableSince = nil }
        } else {
            failoverStableSince = nil
        }
        if !failoverPlayedOnce {
            // Frist zählt ab dem Start des laufenden Abspielwegs; die Umpackung braucht mindestens zwei Segmente (≥ 4 s).
            var repackaged = false
            if transports.indices.contains(transportIndex), case .repackaged = transports[transportIndex] { repackaged = true }
            let began = max(failoverStartedAt, launchedAt)
            if now.timeIntervalSince(began) > SourceFailover.startTimeout(isLive: item.isLive, repackaged: repackaged) {
                // Ein einzelnes Überschreiten kann ein langsamer Kaltstart sein: erst beim zweiten Mal in Folge die Ausweichquelle merken.
                let url = ([item.streamURL] + item.fallbackStreamURLs)[min(max(variantIndex, 0), item.fallbackStreamURLs.count)]
                if startTimeoutStrikes.count >= SourceFailover.maxTrackedVariants { startTimeoutStrikes.removeAll() }
                let strikes = (startTimeoutStrikes[url] ?? 0) + 1
                startTimeoutStrikes[url] = strikes
                _ = failOver(reason: "Start-Zeitüberschreitung", remember: strikes >= SourceFailover.startTimeoutsBeforeRemember)
            }
            return
        }
        // Hänger erkennt bei eingeschaltetem Wächter dessen Detektor; zwei Wechsler gegeneinander wären Doppelsprünge.
        guard !supervisorEnabled else { failoverStallSince = nil; return }
        // isBuffering kommt nur aus dem Zeitbeobachter, der bei stehender Zeit schweigt: Status des Players direkt prüfen.
        let stalled = isBuffering || player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard stalled, isPlaying else { failoverStallSince = nil; return }
        let since = failoverStallSince ?? now
        failoverStallSince = since
        if now.timeIntervalSince(since) > SourceFailover.stallTimeout(isLive: item.isLive) {
            _ = failOver(reason: "Hänger", remember: false)
        }
    }

    /// Wechselt zur nächsten ungetesteten Quelle. false = keine weitere Quelle (normale Fehlerbehandlung folgt).
    @discardableResult
    private func failOver(reason: String, remember: Bool) -> Bool {
        guard let item = currentItem, let next = warmIndex ?? SourceFailover.nextUntried(current: variantIndex, count: 1 + item.fallbackStreamURLs.count, tried: triedVariants) else { return false }
        AppLog.shared.log("Player", "Quellenwechsel \(variantIndex + 1) → \(next + 1) (\(reason))")
        if !remember { failoverRemember = false }
        variantIndex = next
        reload(item, variant: next)
        let label = sourceLabels.indices.contains(next) ? sourceLabels[next] : "Quelle \(next + 1)"
        recoveryMessage = "Quelle nicht erreichbar – wechsle automatisch zu \(label) …"
        hintClearTask?.cancel()
        hintClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { if self?.errorMessage == nil { self?.recoveryMessage = nil } }
        }
        return true
    }

    /// `bySupervisor`: Maßnahme des Wächters selbst. Jeder andere Neustart (Quellenwechsel, Fortsetzen) verwirft dessen geplante Maßnahme.
    private func reload(_ item: PlaybackItem, variant: Int, bySupervisor: Bool = false) {
        var reloaded = item
        let variants = [item.streamURL] + item.fallbackStreamURLs
        reloaded.streamURL = variants[min(max(variant, 0), variants.count - 1)]
        if !item.isLive, position > 1 { reloaded.startPosition = position }
        playbackGeneration += 1
        readinessTask?.cancel()
        teardownEngineOnly()
        errorMessage = nil
        resetFailoverClock()
        selectedAudioTrackID = nil       // Spuren-IDs gelten nur für die Quelle, die sie geliefert hat
        selectedSubtitleTrackID = nil
        pausedAt = nil
        if !bySupervisor, supervisorEnabled { supervisor?.onExternalRestart() }
        if adoptStandby(index: variant, item: reloaded) { return }
        start(reloaded)
    }

    // MARK: Now Playing (Kontrollzentrum, Siri-Remote, Bildschirmschoner-Anzeige)

    private var lastNowPlayingUpdate = Date.distantPast

    /// Meldet Titel, Position und Dauer an das System; höchstens alle 5 s, damit der Zeitbeobachter nicht belastet wird.
    private func updateNowPlaying() {
        let now = Date()
        guard let item = currentItem, now.timeIntervalSince(lastNowPlayingUpdate) >= 5 else { return }
        lastNowPlayingUpdate = now
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyIsLiveStream: item.isLive,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if !item.isLive, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: Ersatzquelle auf Vorrat (Android StandbyPreloader)

    /// Spielt der Sender, hält ein zweiter, stummer Player dieselbe Quelle aus einem ANDEREN, unbelegten Zugang bereit.
    /// Fällt die laufende Quelle aus, übernimmt dieser Player ohne Ladezeit (Wächter und Quellenwechsel).
    private struct Standby {
        var index: Int
        var owner: UUID
        var player: AVPlayer
        var sessionID: String?
        var ready = false
        var since = Date()
        var observer: NSKeyValueObservation?
    }
    /// Pro Zugang höchstens ein Platz (jeder Zugang hat nur eine Verbindung), insgesamt höchstens `SourceFailover.maxStandbys`.
    private var standbys: [Int: Standby] = [:]
    private var standbyLoading = Set<Int>()
    private var standbyFailed = Set<Int>()
    private var standbyRetryAt = Date.distantPast

    /// Index der nächsten bereitliegenden Ersatzquelle (nur wenn sie spielbereit ist), in Wechselreihenfolge.
    private var warmIndex: Int? {
        guard let count = currentItem.map({ 1 + $0.fallbackStreamURLs.count }) else { return nil }
        return SourceFailover.candidateOrder(current: variantIndex, count: count).first { standbys[$0].map(isUsable) == true }
    }

    /// Bereit UND gesund: ein Live-Standby spielt stumm mit; steht er oder ist sein Stream abgebrochen, darf er nie übernommen werden (schwarzes Bild).
    private func isUsable(_ held: Standby) -> Bool {
        guard held.ready, held.player.currentItem?.status == .readyToPlay else { return false }
        // Frisch bereite Standbys dürfen noch kurz puffern; danach muss ein Live-Standby laufen.
        return currentItem?.isLive != true || held.player.timeControlStatus == .playing || Date().timeIntervalSince(held.since) < 8
    }

    private func releaseStandby(index: Int) {
        guard let held = standbys.removeValue(forKey: index) else { return }
        held.observer?.invalidate()
        held.player.pause()
        held.player.replaceCurrentItem(with: nil)
        if let id = held.sessionID { LocalHLSProxy.shared.close(id) }
    }

    private func releaseStandby() {
        for index in Array(standbys.keys) { releaseStandby(index: index) }
    }

    private func standbyTick() {
        guard store?.settings.standbyPreload == true, let item = currentItem, !item.fallbackStreamURLs.isEmpty,
              !isPreviewing, vlcEngine == nil, errorMessage == nil, lastPathSatisfied else {
            if !standbys.isEmpty { releaseStandby() }
            return
        }
        let now = Date()
        for (index, held) in standbys {
            if index == variantIndex { releaseStandby(index: index); continue }
            if held.ready, !isUsable(held) {
                AppLog.shared.log("Player", "Ersatzquelle \(index + 1) steht oder ist abgebrochen – wird neu geladen")
                standbyRetryAt = now.addingTimeInterval(2)
                releaseStandby(index: index)
                continue
            }
            if !held.ready, now.timeIntervalSince(held.since) > 20 {
                AppLog.shared.log("Player", "Ersatzquelle \(index + 1) nicht bereit nach 20 s – verworfen")
                standbyFailed.insert(index)
                standbyRetryAt = now.addingTimeInterval(20)
                releaseStandby(index: index)
            }
        }
        guard standbyLoading.isEmpty, standbys.count < SourceFailover.maxStandbys,
              now.timeIntervalSince(failoverStartedAt) >= 1, now >= standbyRetryAt, let store else { return }
        let variants = [item.streamURL] + item.fallbackStreamURLs
        let currentOwner = AppStore.owningAccountID(of: variants[min(variantIndex, variants.count - 1)]) ?? item.accountID
        var usedOwners = Set(standbys.values.map(\.owner))
        usedOwners.insert(currentOwner)
        // Jede andere Playlist hält denselben Sender bereit (auch Quellen vor der laufenden).
        for index in SourceFailover.candidateOrder(current: variantIndex, count: variants.count)
        where !standbyFailed.contains(index) && !triedVariants.contains(index) && standbys[index] == nil {
            // Nur ein anderer Zugang mit nachweislich freiem Platz (sonst droht „Zugang belegt“ für die laufende Quelle).
            guard let owner = AppStore.owningAccountID(of: variants[index]), !usedOwners.contains(owner),
                  let account = store.accounts.first(where: { $0.id == owner }),
                  SourceFailover.hasFreeSlot(active: account.activeConnections, max: account.maxConnections) else { continue }
            startStandby(index: index, streamURL: variants[index], owner: owner)
            return
        }
        standbyRetryAt = now.addingTimeInterval(20)
    }

    private func startStandby(index: Int, streamURL: String, owner: UUID) {
        guard let item = currentItem, let source = store?.playbackURL(for: streamURL, accountID: owner) else {
            standbyFailed.insert(index)
            return
        }
        standbyLoading.insert(index)
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.standbyLoading.remove(index) }
            guard let first = StreamPlan.candidates(for: source.url, isLive: item.isLive).first else { self.standbyFailed.insert(index); return }
            var headers = source.headers
            var sessionID: String?
            let url: URL
            switch first {
            case .direct(let u):
                url = u
                if headers["User-Agent"] == nil { headers["User-Agent"] = "GuevenPlayer" }
            case .repackaged(let u):
                guard let opened = await LocalHLSProxy.shared.open(url: u, headers: headers, spillToDisk: self.store?.settings.preloadStorage == .disk) else { self.standbyFailed.insert(index); return }
                sessionID = opened.id
                url = opened.playlist
                headers = [:]
            case .vlc, .ksplayer, .mpv:
                self.standbyFailed.insert(index)
                return
            }
            guard self.playbackGeneration == generation, self.standbys[index] == nil else {
                if let sessionID { LocalHLSProxy.shared.close(sessionID) }
                return
            }
            let player = self.makeAVPlayer(item, url: url, headers: headers)
            player.isMuted = true
            if item.isLive { player.play() }   // Film/Serie: nur laden und puffern, Wechsel springt zur aktuellen Stelle
            if !item.isLive, self.position > 1 {   // Film/Serie: schon an der laufenden Stelle puffern, damit der Wechsel nicht von vorn lädt
                player.seek(to: CMTime(seconds: self.position, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity, completionHandler: { _ in })
            }
            var held = Standby(index: index, owner: owner, player: player, sessionID: sessionID)
            held.observer = player.currentItem?.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
                Task { @MainActor in self?.standbyStatusChanged(playerItem, index: index) }
            }
            self.standbys[index] = held
            AppLog.shared.log("Player", "Ersatzquelle wird vorgeladen: Quelle \(index + 1)")
        }
    }

    private func standbyStatusChanged(_ playerItem: AVPlayerItem, index: Int) {
        guard standbys[index]?.player.currentItem === playerItem else { return }
        switch playerItem.status {
        case .readyToPlay:
            standbys[index]?.ready = true
            AppLog.shared.log("Player", "Ersatzquelle bereit: Quelle \(index + 1)")
        case .failed:
            AppLog.shared.log("Player", "Ersatzquelle \(index + 1) fehlgeschlagen: \(playerItem.error?.localizedDescription ?? "?")")
            standbyFailed.insert(index)
            standbyRetryAt = Date().addingTimeInterval(20)
            releaseStandby(index: index)
        default: break
        }
    }

    /// Übernimmt die bereitliegende Ersatzquelle als Hauptplayer. false = nichts bereit (kalter Start folgt).
    private func adoptStandby(index: Int, item: PlaybackItem) -> Bool {
        guard let held = standbys[index], isUsable(held) else { return false }
        held.observer?.invalidate()
        standbys[index] = nil
        // Der Zugang der neuen Hauptquelle ist belegt: weitere Plätze desselben Zugangs freigeben.
        for (other, slot) in standbys where slot.owner == held.owner { releaseStandby(index: other) }
        proxySessionID = held.sessionID
        launchHeaders = store?.playbackURL(for: item.streamURL, accountID: item.accountID)?.headers ?? [:]
        attachEngine(held.player, item: item)
        if let playerItem = held.player.currentItem { itemStatusChanged(playerItem) }
        AppLog.shared.log("Player", "Wechsel auf vorgeladene Ersatzquelle \(index + 1) – ohne Ladezeit (Hauptindex \(variantIndex + 1))")
        return true
    }

    // MARK: Quellen und Streaminfo (Android: SourceLabels, StreamInfoPanel)

    /// Bezeichnungen aller Quellen des laufenden Titels (Hauptquelle plus Ausweichadressen).
    /// Bezeichnung des laufenden Abspielwegs (z. B. „Direkt“, „Lokaler HLS-Proxy“).
    var transportLabel: String? {
        transports.isEmpty ? nil : transports[min(transportIndex, transports.count - 1)].label
    }

    var sourceLabels: [String] {
        guard let item = currentItem else { return [] }
        return ([item.streamURL] + item.fallbackStreamURLs).enumerated().map { index, raw in
            let host = URL(string: raw)?.host ?? "lokal"
            if item.sourceNames.indices.contains(index), !item.sourceNames[index].isEmpty {
                return "Quelle \(index + 1) · \(item.sourceNames[index])"
            }
            return "Quelle \(index + 1) · \(host)"
        }
    }

    func selectVariant(_ index: Int) {
        guard let item = currentItem else { return }
        let count = 1 + item.fallbackStreamURLs.count
        guard index >= 0, index < count, index != variantIndex else { return }
        if supervisorEnabled { supervisor?.onUserInterrupt() }
        variantIndex = index
        reload(item, variant: index)
    }

    /// Native Qualität des laufenden Bildes: gemessene Auflösung, sonst die der gewählten Quelle laut Name.
    var nativeQualityBadge: String? {
        if let size = player?.currentItem?.presentationSize, let measured = NameCleaning.resolution(width: size.width, height: size.height) {
            return measured
        }
        guard let item = currentItem else { return nil }
        let names = item.sourceNames
        let raw = variantIndex < names.count ? names[variantIndex] : item.title
        return MediaTitle.parse(raw).resolution
    }

    /// Wirbt die gewählte Quelle mit 4K/8K und läuft stabil: Stimmt das Bild? Zählt für die Anbieter-Bewertung.
    private func recordClaim4k(_ provider: String, _ card: ProviderScorecard) {
        guard let item = currentItem, let size = player?.currentItem?.presentationSize, size.width > 0 else { return }
        let names = item.sourceNames
        let raw = variantIndex < names.count ? names[variantIndex] : item.title
        guard ProviderScorecard.claims4k(MediaTitle.parse(raw).resolution) else { return }
        card.recordClaim4k(provider, real: ProviderScorecard.isReal4k(width: Int(size.width), height: Int(size.height)))
    }

    private func applyDelays(to engine: any ExternalPlayerEngine) {
        guard engine.supportsDelay else { return }
        engine.setAudioDelay(ms: audioDelayMs)
        engine.setSubtitleDelay(ms: subtitleDelayMs)
    }

    /// Schaltet den Versatz eine Stufe weiter und merkt ihn für diesen Inhalt.
    func cycleDelay(_ kind: DelayKind) {
        guard let engine = vlcEngine, engine.supportsDelay, let key = currentItem?.contentKey else { return }
        switch kind {
        case .audio:
            audioDelayMs = kind.next(after: audioDelayMs)
            audioDelayMemory.save(key, ms: audioDelayMs)
        case .subtitle:
            subtitleDelayMs = kind.next(after: subtitleDelayMs)
            subtitleDelayMemory.save(key, ms: subtitleDelayMs)
        }
        applyDelays(to: engine)
    }

    /// Technische Daten des laufenden Streams als Anzeigezeilen.
    func streamInfoLines() -> [(String, String)] {
        var lines: [(String, String)] = []
        let engineType = vlcEngine.map { String(describing: type(of: $0)) }
        func extras() -> [(String, String)] {
            var rows: [(String, String)] = []
            if let item = currentItem,
               let row = StreamInfoExtras.source(index: activeVariant, count: 1 + item.fallbackStreamURLs.count,
                                                 name: item.sourceNames.indices.contains(activeVariant) ? item.sourceNames[activeVariant] : nil) {
                rows.append(row)
            }
            rows.append(("Player", StreamInfoExtras.engineName(typeName: engineType)))
            return rows
        }
        guard let item = player?.currentItem else { return extras() }
        if !transports.isEmpty { lines.append(("Abspielweg", transports[min(transportIndex, transports.count - 1)].label)) }
        let size = item.presentationSize
        if size.width > 0 { lines.append(("Auflösung", "\(Int(size.width))×\(Int(size.height))")) }
        if let event = item.accessLog()?.events.last {
            if event.indicatedBitrate > 0 { lines.append(("Angebotene Bitrate", String(format: "%.1f Mbit/s", event.indicatedBitrate / 1_000_000))) }
            if event.observedBitrate > 0 { lines.append(("Gemessene Bitrate", String(format: "%.1f Mbit/s", event.observedBitrate / 1_000_000))) }
            if event.numberOfDroppedVideoFrames > 0 { lines.append(("Verworfene Bilder", "\(event.numberOfDroppedVideoFrames)")) }
            if event.numberOfStalls > 0 { lines.append(("Aussetzer", "\(event.numberOfStalls)")) }
        }
        lines.append(("Puffer", String(format: "%.0f s", max(buffered - position, 0))))
        if let video = item.tracks.first(where: { $0.assetTrack?.mediaType == .video })?.assetTrack,
           let desc = (video.formatDescriptions as? [CMFormatDescription])?.first {
            let codec = CMFormatDescriptionGetMediaSubType(desc)
            lines.append(("Videocodec", fourCC(codec)))
            if video.nominalFrameRate > 0 { lines.append(("Bildrate", String(format: "%.0f fps", video.nominalFrameRate))) }
        }
        if let audio = item.tracks.first(where: { $0.assetTrack?.mediaType == .audio })?.assetTrack,
           let desc = (audio.formatDescriptions as? [CMFormatDescription])?.first {
            lines.append(("Audiocodec", fourCC(CMFormatDescriptionGetMediaSubType(desc))))
        }
        return lines + extras()
    }

    private func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }

    // MARK: Health-Snapshot

    private func healthSnapshot() -> HealthSnapshot? {
        if vlcEngine != nil {
            // Externe Engine: nur Position und Puffern bekannt (Bytes, Bilder, Spuren: nil = Erkennung aus).
            // Vor dem ersten Ton gilt die Transportfrist (20 s), nicht der Wächter.
            guard vlcStarted else { return nil }
            return HealthSnapshot(phase: isBuffering ? .buffering : .ready, isPlaying: isPlaying,
                                  positionMs: Int(max(0, position) * 1_000), bytesLoaded: nil, renderedFrames: nil,
                                  audioUnits: nil, hasVideoTrack: nil, hasAudioTrack: nil, liveOffsetMs: nil, pictureShown: nil)
        }
        guard let player, let item = player.currentItem else { return nil }
        let phase: PlaybackPhase
        switch item.status {
        case .failed: phase = .error
        case .unknown: phase = .idle
        case .readyToPlay: phase = player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? .buffering : .ready
        @unknown default: phase = .idle
        }
        let seconds = player.currentTime().seconds
        let positionMs = seconds.isFinite ? Int(max(0, seconds) * 1_000) : 0
        var bytes: Int?
        if let events = item.accessLog()?.events {
            let sum = events.reduce(0) { $0 + max(0, Int($1.numberOfBytesTransferred)) }
            bytes = sum
        }
        let tracks = item.tracks.compactMap { $0.assetTrack?.mediaType }
        var hasVideo: Bool?
        var hasAudio: Bool?
        if !tracks.isEmpty {
            hasVideo = tracks.contains(.video)
            hasAudio = tracks.contains(.audio)
        }
        var liveOffset: Int?
        if currentItem?.isLive == true, let range = item.seekableTimeRanges.last?.timeRangeValue {
            let edge = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
            if edge.isFinite, seconds.isFinite { liveOffset = Int(max(0, edge - seconds) * 1_000) }
        }
        return HealthSnapshot(
            phase: phase,
            isPlaying: player.timeControlStatus == .playing,
            positionMs: positionMs,
            bytesLoaded: bytes,
            renderedFrames: nil,
            audioUnits: nil,
            hasVideoTrack: hasVideo,
            hasAudioTrack: hasAudio,
            liveOffsetMs: liveOffset,
            pictureShown: hasVideo == true ? (item.presentationSize.width > 0 && item.presentationSize.height > 0) : nil
        )
    }

    private func engineState(forFailure item: AVPlayerItem) -> EngineState {
        let events = item.errorLog()?.events ?? []
        let status = events.last(where: { $0.errorStatusCode != 0 })?.errorStatusCode
        var state = EngineState(phase: .error)
        state.httpCode = status
        if let error = item.error as NSError? {
            if error.domain == NSURLErrorDomain {
                switch error.code {
                case NSURLErrorUserAuthenticationRequired, NSURLErrorNoPermissionsToReadFile: state.errorKind = .auth
                case NSURLErrorFileDoesNotExist: state.errorKind = .notFound
                default: state.errorKind = .network
                }
            } else if error.domain == AVFoundationErrorDomain {
                switch error.code {
                case AVError.decoderNotFound.rawValue, AVError.fileFormatNotRecognized.rawValue,
                     AVError.failedToParse.rawValue:
                    state.errorKind = .format
                    state.formatUnsupported = true
                default: state.errorKind = .other
                }
            } else {
                state.errorKind = .other
            }
        } else {
            state.errorKind = .other
        }
        switch status {
        case 401?, 403?: state.errorKind = .auth
        case 404?, 410?: state.errorKind = .notFound
        case 429?: state.rateLimited = true; state.errorKind = .network
        default: break
        }
        return state
    }

    func play(_ item: PlaybackItem) {
        AppLog.shared.log("Player", "Wiedergabe: \(item.title)\(item.isLive ? " (live)" : "") ab \(Int(item.startPosition)) s")
        isPreviewing = false
        previewOriginID = nil
        player?.isMuted = false
        startPlayback(item)
        presentationItem = item
    }

    func playPreview(_ item: PlaybackItem) {
        AppLog.shared.log("Player", "Vorschau: \(item.title)")
        guard presentationItem == nil else {   // Vollbild-Player nie durch eine verspätete Vorschau schließen
            AppLog.shared.log("Player", "Vorschau übersprungen: Vollbild ist offen")
            return
        }
        guard !hasActivePlayback(for: item) else {
            presentationItem = nil
            isPreviewing = true
            player?.isMuted = false
            if !isPlaying { resume() }
            return
        }
        presentationItem = nil
        startPlayback(item)
        isPreviewing = true
        player?.isMuted = false
    }

    func presentCurrentPlayback() {
        guard let currentItem else { return }
        previewOriginID = isPreviewing ? currentItem.id : nil
        isPreviewing = false
        player?.isMuted = false
        presentationItem = currentItem
    }

    /// Das Vollbild wurde aus der laufenden Vorschau geöffnet: Zurück gibt denselben, weiterlaufenden Stream an die Vorschau
    /// zurück (kein Stopp, keine neue Verbindung). Nur für Live (AVPlayer oder Zusatz-Engine) ohne Fehler und solange nicht umgeschaltet wurde.
    @discardableResult
    func returnToPreviewIfPossible() -> Bool {
        defer { previewOriginID = nil }
        guard let origin = previewOriginID, let item = currentItem, item.isLive, item.id == origin,
              (player != nil || vlcEngine != nil), errorMessage == nil else { return false }
        presentationItem = nil
        isPreviewing = true
        player?.isMuted = false
        return true
    }

    func hasActivePlayback(for item: PlaybackItem) -> Bool {
        guard player != nil || vlcEngine != nil, let currentItem else { return false }   // Zusatz-Engines (VLC/mpv) haben keinen AVPlayer
        // Live: Sender-ID genügt. Die Rangfolge der Quellen ändert sich, sobald die Vorschau einen Zugang belegt; eine andere URL darf nicht neu verbinden.
        if item.isLive, currentItem.isLive { return currentItem.id == item.id }
        return currentItem.id == item.id && currentItem.streamURL == item.streamURL
    }

    private func startPlayback(_ item: PlaybackItem) {
        AppLog.shared.log("Player", "Start Abspielweg: \(item.title)")
        stop(clearItem: false)
        store?.cancelAutoRefreshForPlayback()
        currentItem = item
        errorMessage = nil
        recoveryMessage = nil
        variantIndex = 0
        triedVariants = [0]
        failoverRemember = true
        resetFailoverClock()
        pausedAt = nil
        liveEndReloads = 0
        autoIntroSkippedKey = nil
        autoAdvanceFired = false
        didReachEnd = false
        audioTracks = []
        subtitleTracks = []
        selectedAudioTrackID = nil
        selectedSubtitleTrackID = nil
        audioOptions = [:]
        subtitleOptions = [:]
        audioGroup = nil
        subtitleGroup = nil
        nextItem = store?.nextPlaybackItem(after: item)
        activateAudioSession()
        store?.setQuietProgress(!item.isLive)
        if supervisorEnabled { supervisor?.start(sessionInfo(for: item)) }
        supervisorTicker?.cancel()
        supervisorTicker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.supervisorEnabled, self.currentItem != nil { self.supervisor?.onTick(self.healthSnapshot()) }
                self.failoverTick()
                self.standbyTick()
            }
        }
        start(item)
    }

    private func start(_ item: PlaybackItem) {
        guard let source = store?.playbackURL(for: item.streamURL, accountID: item.accountID) else {
            // Quelle nicht auflösbar (z. B. Passwort dieses Zugangs fehlt): erste auflösbare Ausweichquelle eines anderen Zugangs nehmen.
            if let current = currentItem, !current.fallbackStreamURLs.isEmpty {
                let variants = [current.streamURL] + current.fallbackStreamURLs
                if let index = variants.indices.first(where: { variants[$0] != item.streamURL && store?.playbackURL(for: variants[$0], accountID: item.accountID) != nil }) {
                    AppLog.shared.log("Player", "Quelle nicht auflösbar – wechsle zu Ausweichquelle \(index + 1)")
                    variantIndex = index
                    reload(current, variant: index)
                    return
                }
            }
            let reason = store?.playbackURLFailureReason(for: item.streamURL, accountID: item.accountID) ?? "Stream-Adresse konnte nicht aufgelöst werden"
            AppLog.shared.log("Player", "Adresse nicht auflösbar: \(reason)")
            errorMessage = reason
            return
        }
        StreamPlan.externalEngines = (store?.settings.externalEngine ?? .auto).order
        StreamPlan.preferredEngine = ((item.isLive ? store?.settings.liveEngine : store?.settings.vodEngine) ?? .avplayer).externalKind.flatMap { $0.isAvailable ? $0 : nil }
        transports = source.url.isFileURL ? [.direct(source.url)] : StreamPlan.candidates(for: source.url, isLive: item.isLive)
        // Host hat die HLS-Variante schon abgelehnt (z. B. 401): direkt zur Umpackung, spart die Wartezeit.
        if transports.count > 1, case .direct(let first) = transports[0], first.pathExtension.lowercased() == "m3u8",
           let host = first.host, Self.hlsVariantRejectedHosts.contains(host) {
            transports.removeFirst()
        }
        transportIndex = 0
        guard !transports.isEmpty else {
            let ext = source.url.pathExtension.uppercased()
            if failOver(reason: "Format \(ext) nicht abspielbar", remember: true) { return }
            errorMessage = "Das Format \(ext) kann der Apple TV nicht abspielen (nur HLS, MP4, MOV). Bitte eine andere Quelle oder Variante wählen."
            return
        }
        // DRM: reservierte Pseudo-Header aus der Playlist auswerten (nie ins Netz); ClearKey nur über mpv.
        var drmHeaders = source.headers
        for (key, value) in item.headers { drmHeaders[key] = value }
        switch DRMProps.extract(from: &drmHeaders) {
        case .unsupported(let what)?:
            errorMessage = DRMProps.unsupportedMessage(what)
            return
        case .clearKey?:
            guard ExternalEngineKind.mpv.isAvailable else {
                errorMessage = "Dieser Sender nutzt ClearKey-Verschlüsselung; dafür ist der mpv-Player nötig (nicht im Build)."
                return
            }
            transports = [.mpv(source.url)]
        case nil: break
        }
        launchHeaders = source.headers
        launch(item, headers: source.headers, generation: playbackGeneration)
    }

    /// Startet den Abspielweg `transportIndex`; bei Fehler oder Zeitüberschreitung folgt der nächste.
    private func launch(_ item: PlaybackItem, headers sourceHeaders: [String: String], generation: Int) {
        teardownEngineOnly()
        readinessTask?.cancel()
        let transport = transports[transportIndex]
        launchedAt = Date()
        readinessTask = Task { @MainActor [weak self] in
            let url: URL
            var headers = sourceHeaders
            for (key, value) in item.headers { headers[key] = value }
            let drm = DRMProps.extract(from: &headers)
            if case .clearKey(let hex)? = drm { headers[DRMProps.clearKeyHeader] = hex }
            switch transport {
            case .vlc(let u), .ksplayer(let u), .mpv(let u):
                guard let self, self.playbackGeneration == generation else { return }
                var kind = ExternalEngineKind.vlc
                if case .ksplayer = transport { kind = .ksplayer }
                if case .mpv = transport { kind = .mpv }
                self.startVLC(item, url: u, headers: headers, kind: kind)
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, self.playbackGeneration == generation else { return }
                if self.position < 0.2 && !self.vlcStarted {
                    self.advanceTransport(item, headers: sourceHeaders, generation: generation, reason: "Keine Wiedergabe nach 20 s")
                }
                return
            case .direct(let u):
                url = u
                // Gleicher Absender wie bei der Umpackung: Manche Anbieter lehnen AppleCoreMedia mit 401 ab.
                if !u.isFileURL, headers["User-Agent"] == nil { headers["User-Agent"] = "GuevenPlayer" }
            case .repackaged(let u):
                guard let opened = await LocalHLSProxy.shared.open(url: u, headers: headers, spillToDisk: self?.store?.settings.preloadStorage == .disk) else {
                    self?.advanceTransport(item, headers: sourceHeaders, generation: generation, reason: "Lokaler Server nicht verfügbar")
                    return
                }
                guard let self, !Task.isCancelled, self.playbackGeneration == generation else { LocalHLSProxy.shared.close(opened.id); return }
                self.proxySessionID = opened.id
                url = opened.playlist
                headers = [:]
            }
            guard let self, self.playbackGeneration == generation else { return }
            self.startEngine(item, url: url, headers: headers)
            // Wächter: Bild muss innerhalb von 15 s laufen, sonst nächster Weg.
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, self.playbackGeneration == generation else { return }
            if self.player?.currentItem?.status != .readyToPlay || self.position < 0.2 && self.player?.timeControlStatus != .playing {
                self.advanceTransport(item, headers: sourceHeaders, generation: generation, reason: "Keine Wiedergabe nach 15 s")
            }
        }
    }

    private func advanceTransport(_ item: PlaybackItem, headers: [String: String], generation: Int, reason: String) {
        guard playbackGeneration == generation else { return }
        if transportIndex + 1 < transports.count {
            if case .direct(let failed) = transports[transportIndex], failed.pathExtension.lowercased() == "m3u8", let host = failed.host {
                Self.hlsVariantRejectedHosts.insert(host)
            }
            transportIndex += 1
            AppLog.shared.log("Player", "Abspielweg-Wechsel → \(transports[transportIndex].label) (\(reason))")
            launch(item, headers: headers, generation: generation)
        } else {
            // Erst die nächste Quelle probieren; der Dialog erscheint nur, wenn keine mehr übrig ist.
            if lastPathSatisfied, failOver(reason: "kein Abspielweg (\(reason))", remember: true) { return }
            errorMessage = "Der Stream konnte auf keinem Weg gestartet werden (\(reason)). Bitte Verbindung, Zugangsdaten und Quelle prüfen."
            isBuffering = false
        }
    }

    private func teardownEngineOnly() {
        if let id = proxySessionID { LocalHLSProxy.shared.close(id); proxySessionID = nil }
        tearDownPlayer()
    }

    private func makeAVPlayer(_ item: PlaybackItem, url: URL, headers: [String: String]) -> AVPlayer {
        let options = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        let liveCushion = TimeInterval(store?.settings.liveCushionSeconds ?? 4)
        let multiplier: TimeInterval
        switch store?.settings.bufferProfile ?? .standard {
        case .fast: multiplier = 0.5
        case .standard: multiplier = 1.0
        case .stable: multiplier = 2.0
        }
        let vodAhead: TimeInterval = store?.settings.standbyPreload == true ? 30 : 10   // Vorladen an: Film/Serie puffert weit voraus
        playerItem.preferredForwardBufferDuration = item.isLive ? max(1, liveCushion * multiplier) : vodAhead * multiplier
        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        return player
    }

    /// Macht einen fertig aufgebauten AVPlayer zum Hauptplayer (Beobachter, Spuren, Start).
    private func attachEngine(_ player: AVPlayer, item: PlaybackItem) {
        guard let playerItem = player.currentItem, let asset = playerItem.asset as? AVURLAsset else { return }
        player.isMuted = false   // Vorschau mit Ton (Wunsch: wie im Vollbild hörbar)
        self.player = player
        configureTrackOptions(asset: asset, item: item)

        statusObserver = playerItem.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
            Task { @MainActor in self?.itemStatusChanged(playerItem) }
        }
        itemObserver = playerItem.observe(\.loadedTimeRanges, options: [.new]) { [weak self] playerItem, _ in
            Task { @MainActor in self?.updateBuffered(playerItem) }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time) }
        }
        if item.startPosition > 1 && !item.isLive {
            player.seek(to: CMTime(seconds: item.startPosition, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
        player.rate = playbackRate
        isPlaying = true
        if supervisorEnabled { supervisor?.onPrepared() }
    }

    private func startEngine(_ item: PlaybackItem, url: URL, headers: [String: String]) {
        attachEngine(makeAVPlayer(item, url: url, headers: headers), item: item)
    }

    private func startVLC(_ item: PlaybackItem, url: URL, headers: [String: String], kind: ExternalEngineKind) {
        vlcStarted = false
        let box = WeakEngineBox()
        let handler: @Sendable (VLCEvent) -> Void = { [weak self] event in
            Task { @MainActor in
                // Späte Ereignisse einer alten Engine (Zappen/Neustart) nicht auf die neue Sitzung anwenden.
                guard let self, let source = box.engine, self.vlcEngine === source else { return }
                self.handleVLC(event)
            }
        }
        let engine: any ExternalPlayerEngine
        switch kind {
        case .vlc: engine = VLCEngine(onEvent: handler)
        case .ksplayer: engine = KSEngine(onEvent: handler)
        case .mpv: engine = MPVEngine(onEvent: handler)
        }
        AppLog.shared.log("Player", "\(kind.label)-Engine gestartet")
        box.engine = engine
        vlcEngine = engine
        let cushion = Int(store?.settings.liveCushionSeconds ?? 4) * 1000
        engine.open(url: url, headers: headers, startAt: item.isLive ? 0 : item.startPosition, cacheMs: max(1500, cushion))
        engine.setRate(playbackRate)
        audioDelayMs = audioDelayMemory.get(item.contentKey) ?? 0
        subtitleDelayMs = subtitleDelayMemory.get(item.contentKey) ?? 0
        applyDelays(to: engine)
        isPlaying = true
        if supervisorEnabled { supervisor?.onPrepared() }
    }

    private func handleVLC(_ event: VLCEvent) {
        guard vlcEngine != nil else { return }
        switch event {
        case .playing:
            vlcStarted = true
            if let engine = vlcEngine { applyDelays(to: engine) }   // VLC setzt den Versatz beim Start des Mediums zurück
            isPlaying = true
            errorMessage = nil
            recoveryMessage = nil
            failoverPlayedOnce = true
            if var working = currentItem {
                let variants = [working.streamURL] + working.fallbackStreamURLs
                working.streamURL = variants[min(max(variantIndex, 0), variants.count - 1)]
                startTimeoutStrikes[working.streamURL] = nil
                if failoverRemember { store?.recordWorkingStream(working) }
            }
        case .paused: isPlaying = false
        case .buffering(let on): isBuffering = on
        case .ended: handlePlaybackEnded()
        case .failed:
            let generation = playbackGeneration
            if let item = currentItem {
                advanceTransport(item, headers: launchHeaders, generation: generation, reason: "Zusatz-Engine-Fehler")
            }
        case .time(let newPosition, let length):
            if pendingSeek == nil, abs(newPosition - position) >= 0.25 { position = newPosition }
            if length > 0 { duration = length }
            updateNowPlaying()
        if Date().timeIntervalSince(lastProgressSave) > 5, let current = currentItem, !current.isLive {
                lastProgressSave = Date()
                store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
            }
        case .tracks(let audio, let subs):
            audioTracks = audio
            subtitleTracks = subs
            restoreExternalTrackSelection()
        }
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item == player?.currentItem else { return }
        switch item.status {
        case .failed:
            handleFailure(item.error?.localizedDescription ?? "Unbekannter Wiedergabefehler", state: engineState(forFailure: item))
        case .readyToPlay:
            errorMessage = nil
            recoveryMessage = nil
            failoverPlayedOnce = true
            applyDisplayCriteria(for: item)
            if var working = currentItem {
                let variants = [working.streamURL] + working.fallbackStreamURLs
                working.streamURL = variants[min(max(variantIndex, 0), variants.count - 1)]
                startTimeoutStrikes[working.streamURL] = nil
                if failoverRemember { store?.recordWorkingStream(working) }
            }
        default:
            break
        }
    }

    private func updateBuffered(_ item: AVPlayerItem) {
        guard item == player?.currentItem, let range = item.loadedTimeRanges.first?.timeRangeValue else { return }
        let end = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
        // @Published meldet auch bei gleichem Wert: nur bei spürbarer Änderung veröffentlichen.
        if abs(end - buffered) >= 0.5 { buffered = end }
    }

    private func tick(_ time: CMTime) {
        let newPosition = max(0, time.seconds)
        if abs(newPosition - position) >= 0.25 { position = newPosition }
        if let item = player?.currentItem {
            let itemDuration = item.duration.seconds
            let newDuration = itemDuration.isFinite && !itemDuration.isNaN ? max(0, itemDuration) : 0
            if abs(newDuration - duration) >= 0.5 { duration = newDuration }
            let nowBuffering = item.isPlaybackBufferEmpty && item.status == .readyToPlay
            if nowBuffering != isBuffering { isBuffering = nowBuffering }
        }
        if let current = currentItem,
           !current.isLive,
           store?.settings.introSkipMode == "Automatisch",
           autoIntroSkippedKey != current.contentKey,
           duration > 90,
           position > 1,
           position < 10 {
            autoIntroSkippedKey = current.contentKey
            skipIntro()
        }
        if Date().timeIntervalSince(lastProgressSave) > 5, let current = currentItem, !current.isLive {
            lastProgressSave = Date()
            store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
        }
        guard let live = currentItem, !live.isLive, duration > 0, store?.settings.autoPlayNext == true,
              !autoAdvanceFired, duration - position <= TimeInterval(store?.settings.nextEpisodeTriggerSeconds ?? 30) else { return }
        let queuedNext = nextItem ?? store?.nextPlaybackItem(after: currentItem)
        if let next = queuedNext,
           !autoAdvanceFired,
           store?.settings.autoPlayNext == true,
           duration > 0,
           duration - position <= TimeInterval(store?.settings.nextEpisodeTriggerSeconds ?? 30) {
            autoAdvanceFired = true
            store?.saveProgress(key: currentItem?.contentKey ?? "", position: duration, duration: duration, watched: true)
            nextItem = nil
            skipProgressSaveOnStop = true   // sonst überschreibt stop() das „gesehen“ mit der Echtposition
            play(next)
        }
    }

    private func configureTrackOptions(asset: AVURLAsset, item: PlaybackItem) {
        func identifier(for option: AVMediaSelectionOption, index: Int) -> String {
            let language = option.locale?.language.languageCode?.identifier ?? "und"
            return "\(index)|\(language)|\(option.displayName)"
        }

        func trackTitle(_ id: String) -> String {
            id.components(separatedBy: "|").dropFirst(2).joined(separator: "|")
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let audioSelectionGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            let subtitleSelectionGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard self.currentItem?.id == item.id, self.player?.currentItem?.asset === asset else { return }
            if let group = audioSelectionGroup {
                self.audioGroup = group
                self.audioOptions = Dictionary(uniqueKeysWithValues: group.options.enumerated().map { (identifier(for: $0.element, index: $0.offset), $0.element) })
                self.audioTracks = Self.sortedTrackIDs(self.audioOptions.keys).map { TrackChoice(id: $0, title: trackTitle($0).isEmpty ? $0 : trackTitle($0)) }
                let key = item.contentKey + "|audio"
                if let remembered = self.store?.settings.trackSelections[key], self.audioOptions[remembered] != nil {
                    self.selectAudioTrack(id: remembered, persist: false)
                }
            }
            if let group = subtitleSelectionGroup {
                self.subtitleGroup = group
                self.subtitleOptions = Dictionary(uniqueKeysWithValues: group.options.enumerated().map { (identifier(for: $0.element, index: $0.offset), $0.element) })
                self.subtitleTracks = Self.sortedTrackIDs(self.subtitleOptions.keys).map { TrackChoice(id: $0, title: trackTitle($0).isEmpty ? $0 : trackTitle($0)) }
                let key = item.contentKey + "|subtitle"
                if let remembered = self.store?.settings.trackSelections[key] {
                    self.selectSubtitleTrack(id: remembered.isEmpty ? nil : remembered, persist: false)
                }
            }
        }
    }

    /// Spuren-IDs beginnen mit ihrem Index („10|tr|…“): numerisch sortieren, nicht als Text („10“ vor „2“).
    static func sortedTrackIDs(_ ids: some Sequence<String>) -> [String] {
        func index(_ id: String) -> Int { Int(id.prefix { $0 != "|" }) ?? 0 }
        return ids.sorted { (index($0), $0) < (index($1), $1) }
    }

    /// Zusatz-Engine: gemerkte Spur wiederherstellen. Eigene Schlüssel („|ext-…“), weil die Spur-IDs der Engine
    /// (Indizes) nicht zu den AVPlayer-IDs („0|de|Deutsch“) passen.
    private func restoreExternalTrackSelection() {
        guard vlcEngine != nil, let key = currentItem?.contentKey, let saved = store?.settings.trackSelections else { return }
        if selectedAudioTrackID == nil, let id = saved[key + "|ext-audio"], audioTracks.contains(where: { $0.id == id }) {
            selectAudioTrack(id: id, persist: false)
        }
        if selectedSubtitleTrackID == nil, let id = saved[key + "|ext-subtitle"], !id.isEmpty, subtitleTracks.contains(where: { $0.id == id }) {
            selectSubtitleTrack(id: id, persist: false)
        }
    }

    func selectAudioTrack(id: String, persist: Bool = true) {
        if let vlcEngine {
            vlcEngine.selectAudio(id: id)
            selectedAudioTrackID = id
            if persist, let key = currentItem?.contentKey {
                store?.settings.trackSelections[key + "|ext-audio"] = id
                store?.save([.settings])
            }
            return
        }
        guard let group = audioGroup, let option = audioOptions[id] else { return }
        player?.currentItem?.select(option, in: group)
        selectedAudioTrackID = id
        if persist, let key = currentItem?.contentKey {
            store?.settings.trackSelections[key + "|audio"] = id
            store?.save([.settings])
        }
    }

    func selectSubtitleTrack(id: String?, persist: Bool = true) {
        if let vlcEngine {
            vlcEngine.selectSubtitle(id: id)
            selectedSubtitleTrackID = id
            if persist, let key = currentItem?.contentKey {
                store?.settings.trackSelections[key + "|ext-subtitle"] = id ?? ""
                store?.save([.settings])
            }
            return
        }
        guard let group = subtitleGroup else { return }
        if let id, let option = subtitleOptions[id] {
            player?.currentItem?.select(option, in: group)
            selectedSubtitleTrackID = id
        } else {
            player?.currentItem?.select(nil, in: group)
            selectedSubtitleTrackID = nil
        }
        if persist, let key = currentItem?.contentKey {
            store?.settings.trackSelections[key + "|subtitle"] = id ?? ""
            store?.save([.settings])
        }
    }

    func pause() {
        // Nur mit laufender Engine entwerten: eine Pause während des Starts darf den Start nicht abbrechen.
        if player != nil || vlcEngine != nil { playbackGeneration += 1 }
        if let seconds = player?.currentTime().seconds, seconds.isFinite { position = max(0, seconds) }
        player?.pause()
        vlcEngine?.pause()
        pausedAt = Date()
        isPlaying = false
        isBuffering = false
        recoveryMessage = nil
    }

    /// Nach der Pause neu starten, wenn Fortsetzen allein nicht reicht: Der Start wurde nie fertig (die Pause hat die
    /// Transportfrist abgeschaltet) oder ein Live-Strom lag so lange still, dass Fenster und lokaler Server weg sind.
    private func restartAfterPause(_ item: PlaybackItem) -> Bool {
        let pausedFor = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        pausedAt = nil
        let neverStarted = !failoverPlayedOnce && !transports.isEmpty && (player != nil || vlcEngine != nil)
        if neverStarted {
            isPlaying = true
            launch(item, headers: launchHeaders, generation: playbackGeneration)
            return true
        }
        if item.isLive, pausedFor > 30 {
            isPlaying = true
            reload(item, variant: variantIndex)
            return true
        }
        return false
    }

    /// App im Hintergrund (Home-Taste, Standby): Ton, Wächter-Eingriffe und Ersatzquelle dürfen nicht weiterlaufen.
    func suspendForBackground() {
        guard let current = currentItem else { return }
        releaseStandby()
        if isPlaying { pause() }
        if !current.isLive {
            store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
        }
    }

    func resume() {
        if didReachEnd, currentItem?.isLive == false {
            didReachEnd = false
            seek(to: 0)
        }
        if let item = currentItem, restartAfterPause(item) { return }
        if let seconds = player?.currentTime().seconds, seconds.isFinite { position = max(0, seconds) }
        player?.play()
        player?.rate = playbackRate
        vlcEngine?.play()
        isPlaying = true
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    /// Nächste Folge der laufenden Serie (nil bei Live, Film oder letzter Folge).
    var upcomingEpisode: PlaybackItem? {
        guard let current = currentItem, !current.isLive, current.seriesID != nil else { return nil }
        return nextItem ?? store?.nextPlaybackItem(after: current)
    }

    /// „Nächste Folge“ aus der Player-Leiste: Fortschritt der aktuellen Folge bleibt erhalten (nicht als gesehen markiert).
    func playNextEpisode() {
        guard let next = upcomingEpisode else { return }
        nextItem = nil
        play(next)
    }

    private var pendingSeek: TimeInterval?
    private var seekTask: Task<Void, Never>?

    /// Mehrfachklicks addieren sich auf das Ziel und lösen nur EINEN Seek aus (300 ms Ruhe), statt einen Seek-Sturm.
    func seek(by seconds: TimeInterval) {
        guard vlcEngine != nil || player != nil else { return }
        let target = max(0, (pendingSeek ?? position) + seconds)
        pendingSeek = target
        position = target
        seekTask?.cancel()
        seekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self, let t = self.pendingSeek else { return }
            self.pendingSeek = nil
            self.seek(to: t)
        }
    }

    func seek(to seconds: TimeInterval) {
        if let vlcEngine { vlcEngine.seek(to: seconds); return }
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying { player?.rate = rate }
        vlcEngine?.setRate(rate)
    }

    func skipIntro() {
        let seconds = TimeInterval(store?.settings.introSkipSeconds ?? 85)
        seek(to: min(seconds, max(duration - 1, 0)))
    }

    func scheduleSleepTimer(minutes: Int?) {
        sleepTimerTask?.cancel()
        guard let minutes, minutes > 0 else {
            sleepTimerEnd = nil
            return
        }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEnd = end
        sleepTimerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.pause()
                self?.sleepTimerEnd = nil
            }
        }
    }

    func togglePictureInPicture() {
        #if os(iOS)
        guard let controller = pipState.controller else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        else { controller.startPictureInPicture() }
        #endif
    }

    var pictureInPicturePossible: Bool {
        #if os(iOS)
        pipState.controller != nil && AVPictureInPictureController.isPictureInPictureSupported()
        #else
        false
        #endif
    }

    func stop(clearItem: Bool = true) {
        AppLog.shared.log("Player", "Stopp (Position \(Int(position)) s)")
        if let current = currentItem, !current.isLive, !skipProgressSaveOnStop {
            store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
        }
        skipProgressSaveOnStop = false
        playbackGeneration += 1
        if clearItem { store?.setQuietProgress(false) }
        readinessTask?.cancel()
        hintClearTask?.cancel()
        supervisorTicker?.cancel()
        supervisorTicker = nil
        supervisor?.stop()
        releaseStandby()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        standbyFailed.removeAll()
        standbyRetryAt = .distantPast
        teardownEngineOnly()
        pausedAt = nil
        previewOriginID = nil
        if clearItem {
            // Nur beim echten Verlassen: beim Zappen (clearItem == false) bleiben Audio-Session und Display-Modus stehen.
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            resetDisplayCriteria()
        }
        if clearItem { currentItem = nil }
        if clearItem { nextItem = nil }
        presentationItem = nil
        isPreviewing = false
        player?.isMuted = false
        isPlaying = false
        position = 0
        duration = 0
        buffered = 0
    }

    private func activateAudioSession() {
        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            store?.lastError = "Audioausgabe konnte nicht aktiviert werden: \(error.localizedDescription)"
        }
        #endif
    }

    private func handleAudioInterruption(_ note: Notification) {
        guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            pause()
        case .ended:
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            if wasPlayingBeforeInterruption && options.contains(.shouldResume) { resume() }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    /// Bildrate/HDR des Displays an den Stream anpassen (eigener AVPlayerLayer macht das nicht von selbst).
    private func applyDisplayCriteria(for item: AVPlayerItem) {
        #if os(tvOS)
        Self.displayManager?.preferredDisplayCriteria = item.asset.preferredDisplayCriteria
        #endif
    }

    private func resetDisplayCriteria() {
        #if os(tvOS)
        Self.displayManager?.preferredDisplayCriteria = nil
        #endif
    }

    #if os(tvOS)
    private static var displayManager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.avDisplayManager
    }
    #endif

    private func tearDownPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObserver = nil
        itemObserver = nil
        seekTask?.cancel()
        pendingSeek = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)   // Decoder + Netz-Session sofort frei (schnelleres Zappen)
        player = nil
        vlcEngine?.stop()
        vlcEngine = nil
    }

    private func handlePlaybackEnded() {
        guard let current = currentItem else { return }
        if current.isLive {
            if supervisorEnabled { supervisor?.onEngineState(EngineState(phase: .ended)) } else { reloadEndedLive(current) }
            return
        }
        didReachEnd = true
        isPlaying = false
        isBuffering = false
        store?.saveProgress(key: current.contentKey, position: max(duration, position), duration: duration, watched: true)
    }

    /// Wächter aus: Live-Ende nicht als Standbild stehen lassen. Höchstens 3 Neustarts je Sender, je 1 s Abstand.
    private func reloadEndedLive(_ item: PlaybackItem) {
        guard liveEndReloads < 3 else {
            errorMessage = "Der Live-Stream wurde beendet – bitte erneut öffnen oder eine andere Quelle wählen."
            return
        }
        liveEndReloads += 1
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.playbackGeneration == generation, self.currentItem != nil else { return }
            self.reload(item, variant: self.variantIndex)
        }
    }

    /// Hänger erkennt der Wächter selbst (Detektoren im Takt); die System-Meldung dient nur als Anstoß.
    private func handleStall() {
        guard supervisorEnabled else { return }
        supervisor?.onTick(healthSnapshot())
    }

    private func handleFailure(_ message: String, state: EngineState = EngineState(phase: .error, errorKind: .other)) {
        if let item = currentItem, transportIndex + 1 < transports.count, position < 1 {
            advanceTransport(item, headers: launchHeaders, generation: playbackGeneration, reason: message)
            return
        }
        if lastPathSatisfied, failOver(reason: message, remember: true) { return }
        if supervisorEnabled {
            supervisor?.onEngineState(state)
            // Ohne eigene Meldung des Wächters (Maßnahme läuft) bleibt die Fehlermeldung leer; sie erscheint erst beim Aufgeben.
        } else {
            errorMessage = "Der Stream konnte nicht geladen werden. Bitte Verbindung und Adresse prüfen.\n\nTechnische Details: \(message)"
        }
    }
}

enum SourceFailover {
    /// So viele Start-Timeouts derselben Quelle in Folge, bis die Ausweichquelle gemerkt wird.
    static let startTimeoutsBeforeRemember = 2
    static let maxTrackedVariants = 64
    /// Wie Android `LiveFailover`: 3 s Live, 8 s Film/Serie (Start und Hänger).
    /// Umpackung (lokaler HLS-Server) liefert die Playlist erst nach zwei Segmenten: dort 10 s statt 3 s.
    static func startTimeout(isLive: Bool, repackaged: Bool = false) -> TimeInterval {
        if isLive && repackaged { return 10 }
        return isLive ? 3 : 8
    }
    static func stallTimeout(isLive: Bool) -> TimeInterval { isLive ? 3 : 8 }

    /// Nächste Quelle in Listenreihenfolge, ohne Umbruch (Android `nextSourceIndex`).
    static func nextIndex(current: Int, count: Int) -> Int? {
        current + 1 < count ? current + 1 : nil
    }

    /// Nächste noch nicht probierte Quelle: zuerst die folgenden, dann (mit Umbruch) die davor. nil = alle probiert.
    static func nextUntried(current: Int, count: Int, tried: Set<Int>) -> Int? {
        guard count > 1 else { return nil }
        let order = Array((current + 1)..<count) + Array(0..<min(current, count))
        return order.first { !tried.contains($0) }
    }

    /// Reihenfolge, in der Ersatzquellen zum Vorladen geprüft werden: erst die folgenden, dann die davor.
    static func candidateOrder(current: Int, count: Int) -> [Int] {
        guard count > 1, current >= 0 else { return [] }
        return Array(min(current + 1, count)..<count) + Array(0..<min(current, count))
    }

    /// Hat der Zugang einen freien Platz? Unbekannte Obergrenze gilt als eine Verbindung (eine Playlist = eine Leitung).
    static func hasFreeSlot(active: Int?, max: Int?) -> Bool { (max ?? 1) > (active ?? 0) }

    /// Nach so langer stabiler Wiedergabe gilt die Quellenliste wieder als unverbraucht (späterer Ausfall darf wieder wechseln).
    static let stableResetSeconds: TimeInterval = 30
    /// Höchstens so viele Ersatzquellen gleichzeitig vorgeladen (je Zugang eine).
    static let maxStandbys = 2
}

/// Schwache Referenz, damit der VLC-Callback die eigene Engine vergleichen kann, ohne sie zu halten.
private final class WeakEngineBox: @unchecked Sendable {
    weak var engine: (any ExternalPlayerEngine)?
}

extension PlaybackManager {
    /// Einziger Einstieg für Live-Sender aus Liste, Guide, Suche, Start und Sport: Verlauf, Zap-Reihenfolge und
    /// Wiedereinstieg in laufende Wiedergabe sind überall gleich. `zap` = Reihenfolge, in der Hoch/Runter springt.
    @MainActor
    func playLive(_ channel: Channel, store: AppStore, zap: [String]? = nil) {
        store.markChannelWatched(channel)
        if let zap, zap.contains(channel.id) { store.zapIDs = zap }
        let item = store.playbackItem(for: channel)
        if hasActivePlayback(for: item) { presentCurrentPlayback() } else { play(item) }
    }
}
