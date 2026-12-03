import Foundation
import AVKit
import AVFoundation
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

@MainActor
final class PlaybackManager: NSObject, ObservableObject {
    @Published var player: AVPlayer?
    /// MKV/AVI-Engine (nur mit VLCKit-Build); ersetzt dann den AVPlayer.
    @Published var vlcEngine: (any ExternalPlayerEngine)?
    private var vlcStarted = false
    @Published var currentItem: PlaybackItem?
    @Published var presentationItem: PlaybackItem?
    @Published var isPreviewing = false
    @Published var isPlaying = false
    /// Fortschritt liegt in eigenem Objekt: 2×/s Änderungen sollen nicht jede Ansicht mit `PlaybackManager` neu zeichnen.
    let progress = PlaybackClock()
    var position: TimeInterval { get { progress.position } set { progress.position = newValue } }
    var duration: TimeInterval { get { progress.duration } set { progress.duration = newValue } }
    var buffered: TimeInterval { get { progress.buffered } set { progress.buffered = newValue } }
    @Published var errorMessage: String? {
        didSet { if let errorMessage, errorMessage != oldValue { AppLog.shared.log("Player", "Fehler: \(errorMessage)") } }
    }
    @Published var isBuffering = false
    @Published var recoveryMessage: String?
    @Published var playbackRate: Float = 1.0
    @Published var sleepTimerEnd: Date?
    @Published var audioTracks: [TrackChoice] = []
    @Published var subtitleTracks: [TrackChoice] = []
    @Published var selectedAudioTrackID: String?
    @Published var selectedSubtitleTrackID: String?
    @Published var didReachEnd = false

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
    private static var hlsVariantRejectedHosts = Set<String>()
    private var transportIndex = 0
    private var proxySessionID: String?
    private var readinessTask: Task<Void, Never>?
    private var launchedAt = Date()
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
    private var variantIndex = 0 { didSet { if variantIndex != oldValue { activeVariant = variantIndex } } }
    @Published private(set) var activeVariant = 0
    private var hintClearTask: Task<Void, Never>?
    // Quellen-Failover (Android LiveFailover): unabhängig vom Wächter-Schalter.
    private var failoverStartedAt = Date()
    private var failoverPlayedOnce = false
    private var failoverStallSince: Date?
    private var failoverRemember = true
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature = ""
    private var lastPathSatisfied = true
    private let recoveryMemory = DefaultsRecoveryMemory()
    let pipState = PictureInPictureState()
    weak var store: AppStore?

    override init() {
        super.init()
        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handleFailure("Wiedergabe endete durch einen Fehler")
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .AVPlayerItemPlaybackStalled)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handleStall()
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .sink { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) == self.player?.currentItem else { return }
                    self.handlePlaybackEnded()
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] note in
                Task { @MainActor in self?.handleAudioInterruption(note) }
            }
            .store(in: &cancellables)
        configureSupervisor()
        startNetworkMonitor()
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
            reload(item, variant: variantIndex)
            return true
        case .switchVariant:
            let variants = [item.streamURL] + item.fallbackStreamURLs
            guard variants.count > 1 else { return false }
            variantIndex = warmIndex ?? (variantIndex + 1) % variants.count
            reload(item, variant: variantIndex)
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
        if !failoverPlayedOnce {
            if now.timeIntervalSince(failoverStartedAt) > SourceFailover.startTimeout(isLive: item.isLive) {
                _ = failOver(reason: "Start-Zeitüberschreitung", remember: true)
            }
            return
        }
        guard isBuffering, isPlaying else { failoverStallSince = nil; return }
        let since = failoverStallSince ?? now
        failoverStallSince = since
        if now.timeIntervalSince(since) > SourceFailover.stallTimeout(isLive: item.isLive) {
            _ = failOver(reason: "Hänger", remember: false)
        }
    }

    /// Wechselt zur nächsten ungetesteten Quelle. false = keine weitere Quelle (normale Fehlerbehandlung folgt).
    @discardableResult
    private func failOver(reason: String, remember: Bool) -> Bool {
        guard let item = currentItem, let next = warmIndex ?? SourceFailover.nextIndex(current: variantIndex, count: 1 + item.fallbackStreamURLs.count) else { return false }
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

    private func reload(_ item: PlaybackItem, variant: Int) {
        var reloaded = item
        let variants = [item.streamURL] + item.fallbackStreamURLs
        reloaded.streamURL = variants[min(max(variant, 0), variants.count - 1)]
        if !item.isLive, position > 1 { reloaded.startPosition = position }
        playbackGeneration += 1
        readinessTask?.cancel()
        teardownEngineOnly()
        errorMessage = nil
        resetFailoverClock()
        if adoptStandby(index: variant, item: reloaded) { return }
        start(reloaded)
    }

    // MARK: Ersatzquelle auf Vorrat (Android StandbyPreloader)

    /// Spielt der Sender, hält ein zweiter, stummer Player dieselbe Quelle aus einem ANDEREN, unbelegten Zugang bereit.
    /// Fällt die laufende Quelle aus, übernimmt dieser Player ohne Ladezeit (Wächter und Quellenwechsel).
    private struct Standby {
        var index: Int
        var player: AVPlayer
        var sessionID: String?
        var ready = false
        var since = Date()
        var observer: NSKeyValueObservation?
    }
    private var standby: Standby?
    private var standbyLoading = false
    private var standbyFailed = Set<Int>()
    private var standbyRetryAt = Date.distantPast

    /// Index der bereitliegenden Ersatzquelle (nur wenn sie spielbereit ist).
    private var warmIndex: Int? {
        guard let standby, standby.ready, standby.index > variantIndex else { return nil }
        return standby.index
    }

    private func releaseStandby() {
        guard let held = standby else { return }
        held.observer?.invalidate()
        held.player.pause()
        held.player.replaceCurrentItem(with: nil)
        if let id = held.sessionID { LocalHLSProxy.shared.close(id) }
        standby = nil
    }

    private func standbyTick() {
        guard store?.settings.standbyPreload == true, let item = currentItem, !item.fallbackStreamURLs.isEmpty,
              !isPreviewing, vlcEngine == nil, errorMessage == nil, lastPathSatisfied else {
            if standby != nil { releaseStandby() }
            return
        }
        let now = Date()
        if let held = standby {
            if !held.ready, now.timeIntervalSince(held.since) > 20 {
                AppLog.shared.log("Player", "Ersatzquelle \(held.index + 1) nicht bereit nach 20 s – verworfen")
                standbyFailed.insert(held.index)
                standbyRetryAt = now.addingTimeInterval(20)
                releaseStandby()
            }
            return
        }
        guard !standbyLoading, failoverPlayedOnce, isPlaying, !isBuffering, now >= standbyRetryAt, let store else { return }
        let variants = [item.streamURL] + item.fallbackStreamURLs
        let currentOwner = AppStore.owningAccountID(of: variants[min(variantIndex, variants.count - 1)]) ?? item.accountID
        for index in (variantIndex + 1)..<max(variants.count, variantIndex + 1) where !standbyFailed.contains(index) {
            // Nur ein anderer Zugang mit nachweislich freiem Platz (sonst droht „Zugang belegt“ für die laufende Quelle).
            guard let owner = AppStore.owningAccountID(of: variants[index]), owner != currentOwner,
                  let account = store.accounts.first(where: { $0.id == owner }),
                  account.activeConnections == 0, (account.maxConnections ?? 0) > 0 else { continue }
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
        standbyLoading = true
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.standbyLoading = false }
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
            case .vlc, .ksplayer:
                self.standbyFailed.insert(index)
                return
            }
            guard self.playbackGeneration == generation, self.standby == nil else {
                if let sessionID { LocalHLSProxy.shared.close(sessionID) }
                return
            }
            let player = self.makeAVPlayer(item, url: url, headers: headers)
            player.isMuted = true
            if item.isLive { player.play() }   // Film/Serie: nur laden und puffern, Wechsel springt zur aktuellen Stelle
            var held = Standby(index: index, player: player, sessionID: sessionID)
            held.observer = player.currentItem?.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
                Task { @MainActor in self?.standbyStatusChanged(playerItem, index: index) }
            }
            self.standby = held
            AppLog.shared.log("Player", "Ersatzquelle wird vorgeladen: Quelle \(index + 1)")
        }
    }

    private func standbyStatusChanged(_ playerItem: AVPlayerItem, index: Int) {
        guard standby?.index == index, standby?.player.currentItem === playerItem else { return }
        switch playerItem.status {
        case .readyToPlay:
            standby?.ready = true
            AppLog.shared.log("Player", "Ersatzquelle bereit: Quelle \(index + 1)")
        case .failed:
            AppLog.shared.log("Player", "Ersatzquelle \(index + 1) fehlgeschlagen: \(playerItem.error?.localizedDescription ?? "?")")
            standbyFailed.insert(index)
            standbyRetryAt = Date().addingTimeInterval(20)
            releaseStandby()
        default: break
        }
    }

    /// Übernimmt die bereitliegende Ersatzquelle als Hauptplayer. false = nichts bereit (kalter Start folgt).
    private func adoptStandby(index: Int, item: PlaybackItem) -> Bool {
        guard let held = standby, held.ready, held.index == index else { return false }
        held.observer?.invalidate()
        standby = nil
        proxySessionID = held.sessionID
        attachEngine(held.player, item: item)
        if let playerItem = held.player.currentItem { itemStatusChanged(playerItem) }
        AppLog.shared.log("Player", "Wechsel auf vorgeladene Ersatzquelle \(index + 1) – ohne Ladezeit")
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

    /// Technische Daten des laufenden Streams als Anzeigezeilen.
    func streamInfoLines() -> [(String, String)] {
        var lines: [(String, String)] = []
        guard let item = player?.currentItem else { return lines }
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
        return lines
    }

    private func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }

    // MARK: Health-Snapshot

    private func healthSnapshot() -> HealthSnapshot? {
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
        player?.isMuted = false
        startPlayback(item)
        presentationItem = item
    }

    func playPreview(_ item: PlaybackItem) {
        AppLog.shared.log("Player", "Vorschau: \(item.title)")
        guard presentationItem == nil else { return }   // Vollbild-Player nie durch eine verspätete Vorschau schließen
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
        isPreviewing = false
        player?.isMuted = false
        presentationItem = currentItem
    }

    func hasActivePlayback(for item: PlaybackItem) -> Bool {
        guard player != nil, let currentItem else { return false }
        return currentItem.id == item.id && currentItem.streamURL == item.streamURL
    }

    private func startPlayback(_ item: PlaybackItem) {
        AppLog.shared.log("Player", "Start Abspielweg: \(item.title)")
        stop(clearItem: false)
        currentItem = item
        errorMessage = nil
        recoveryMessage = nil
        variantIndex = 0
        failoverRemember = true
        resetFailoverClock()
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
            let reason = store?.playbackURLFailureReason(for: item.streamURL, accountID: item.accountID) ?? "Stream-Adresse konnte nicht aufgelöst werden"
            AppLog.shared.log("Player", "Adresse nicht auflösbar: \(reason)")
            errorMessage = reason
            return
        }
        StreamPlan.externalEngines = (store?.settings.externalEngine ?? .auto).order
        transports = source.url.isFileURL ? [.direct(source.url)] : StreamPlan.candidates(for: source.url, isLive: item.isLive)
        // Host hat die HLS-Variante schon abgelehnt (z. B. 401): direkt zur Umpackung, spart die Wartezeit.
        if transports.count > 1, case .direct(let first) = transports[0], first.pathExtension.lowercased() == "m3u8",
           let host = first.host, Self.hlsVariantRejectedHosts.contains(host) {
            transports.removeFirst()
        }
        transportIndex = 0
        guard !transports.isEmpty else {
            let ext = source.url.pathExtension.uppercased()
            errorMessage = "Das Format \(ext) kann der Apple TV nicht abspielen (nur HLS, MP4, MOV). Bitte eine andere Quelle oder Variante wählen."
            return
        }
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
            switch transport {
            case .vlc(let u), .ksplayer(let u):
                guard let self, self.playbackGeneration == generation else { return }
                var kind = ExternalEngineKind.vlc
                if case .ksplayer = transport { kind = .ksplayer }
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
        let engine: any ExternalPlayerEngine = kind == .vlc ? VLCEngine(onEvent: handler) : KSEngine(onEvent: handler)
        AppLog.shared.log("Player", "\(kind.label)-Engine gestartet")
        box.engine = engine
        vlcEngine = engine
        let cushion = Int(store?.settings.liveCushionSeconds ?? 4) * 1000
        engine.open(url: url, headers: headers, startAt: item.isLive ? 0 : item.startPosition, cacheMs: max(1500, cushion))
        engine.setRate(playbackRate)
        isPlaying = true
        if supervisorEnabled { supervisor?.onPrepared() }
    }

    private func handleVLC(_ event: VLCEvent) {
        guard vlcEngine != nil else { return }
        switch event {
        case .playing:
            vlcStarted = true
            isPlaying = true
            errorMessage = nil
            recoveryMessage = nil
            failoverPlayedOnce = true
            if failoverRemember, var working = currentItem {
                let variants = [working.streamURL] + working.fallbackStreamURLs
                working.streamURL = variants[min(max(variantIndex, 0), variants.count - 1)]
                store?.recordWorkingStream(working)
            }
        case .paused: isPlaying = false
        case .buffering(let on): isBuffering = on
        case .ended: handlePlaybackEnded()
        case .failed:
            let generation = playbackGeneration
            if let item = currentItem {
                advanceTransport(item, headers: [:], generation: generation, reason: "Zusatz-Engine-Fehler")
            }
        case .time(let newPosition, let length):
            if abs(newPosition - position) >= 0.25 { position = newPosition }
            if length > 0 { duration = length }
            if Date().timeIntervalSince(lastProgressSave) > 5, let current = currentItem, !current.isLive {
                lastProgressSave = Date()
                store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
            }
        case .tracks(let audio, let subs):
            audioTracks = audio
            subtitleTracks = subs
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
            if failoverRemember, var working = currentItem {
                let variants = [working.streamURL] + working.fallbackStreamURLs
                working.streamURL = variants[min(max(variantIndex, 0), variants.count - 1)]
                store?.recordWorkingStream(working)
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
                self.audioTracks = self.audioOptions.keys.sorted().map { TrackChoice(id: $0, title: trackTitle($0).isEmpty ? $0 : trackTitle($0)) }
                let key = item.contentKey + "|audio"
                if let remembered = self.store?.settings.trackSelections[key], self.audioOptions[remembered] != nil {
                    self.selectAudioTrack(id: remembered, persist: false)
                }
            }
            if let group = subtitleSelectionGroup {
                self.subtitleGroup = group
                self.subtitleOptions = Dictionary(uniqueKeysWithValues: group.options.enumerated().map { (identifier(for: $0.element, index: $0.offset), $0.element) })
                self.subtitleTracks = self.subtitleOptions.keys.sorted().map { TrackChoice(id: $0, title: trackTitle($0).isEmpty ? $0 : trackTitle($0)) }
                let key = item.contentKey + "|subtitle"
                if let remembered = self.store?.settings.trackSelections[key] {
                    self.selectSubtitleTrack(id: remembered.isEmpty ? nil : remembered, persist: false)
                }
            }
        }
    }

    func selectAudioTrack(id: String, persist: Bool = true) {
        if let vlcEngine {
            vlcEngine.selectAudio(id: id)
            selectedAudioTrackID = id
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
        isPlaying = false
        isBuffering = false
        recoveryMessage = nil
    }

    func resume() {
        if didReachEnd, currentItem?.isLive == false {
            didReachEnd = false
            seek(to: 0)
        }
        if let seconds = player?.currentTime().seconds, seconds.isFinite { position = max(0, seconds) }
        player?.play()
        player?.rate = playbackRate
        vlcEngine?.play()
        isPlaying = true
    }

    func toggle() {
        isPlaying ? pause() : resume()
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
            try? await Task.sleep(nanoseconds: 300_000_000)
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
        standbyFailed.removeAll()
        standbyRetryAt = .distantPast
        teardownEngineOnly()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
        resetDisplayCriteria()
        vlcEngine?.stop()
        vlcEngine = nil
    }

    private func handlePlaybackEnded() {
        guard let current = currentItem else { return }
        if current.isLive {
            if supervisorEnabled { supervisor?.onEngineState(EngineState(phase: .ended)) }
            return
        }
        didReachEnd = true
        isPlaying = false
        isBuffering = false
        store?.saveProgress(key: current.contentKey, position: max(duration, position), duration: duration, watched: true)
    }

    /// Hänger erkennt der Wächter selbst (Detektoren im Takt); die System-Meldung dient nur als Anstoß.
    private func handleStall() {
        guard supervisorEnabled else { return }
        supervisor?.onTick(healthSnapshot())
    }

    private func handleFailure(_ message: String, state: EngineState = EngineState(phase: .error, errorKind: .other)) {
        if let item = currentItem, transportIndex + 1 < transports.count, position < 1 {
            let headers = store?.playbackURL(for: item.streamURL, accountID: item.accountID)?.headers ?? [:]
            advanceTransport(item, headers: headers, generation: playbackGeneration, reason: message)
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

final class PlayerLayerController: UIViewController {
    var player: AVPlayer? {
        didSet { playerLayer.player = player }
    }
    var onPictureInPictureController: ((AVPictureInPictureController?) -> Void)?
    #if os(iOS)
    private var pipController: AVPictureInPictureController?
    #endif
    var gravity: AVLayerVideoGravity = .resizeAspect {
        didSet { playerLayer.videoGravity = gravity }
    }
    private let playerLayer = AVPlayerLayer()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        playerLayer.videoGravity = gravity
        view.layer.addSublayer(playerLayer)
        #if os(iOS)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        }
        onPictureInPictureController?(pipController)
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer.frame = view.bounds
    }
}

struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer?
    var gravity: AVLayerVideoGravity = .resizeAspect
    var pipState: PictureInPictureState?

    func makeUIViewController(context: Context) -> PlayerLayerController {
        let controller = PlayerLayerController()
        controller.gravity = gravity
        controller.player = player
        controller.onPictureInPictureController = { pip in
            Task { @MainActor in
                #if os(iOS)
                self.pipState?.controller = pip
                #endif
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: PlayerLayerController, context: Context) {
        controller.player = player
        controller.gravity = gravity
    }
}


struct SystemPlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer?

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.player = player
    }
}

enum PlayerControlFocus: Hashable {
    case close, back15, playPause, forward15, channelList, previous, record, audio, more, surface
}


#if os(tvOS)
final class TVTransportControl: UIButton {
    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({
            self.backgroundColor = self.isFocused ? UIColor.white.withAlphaComponent(0.95) : UIColor.white.withAlphaComponent(0.14)
            self.tintColor = self.isFocused ? .black : .white
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
        }, completion: nil)
    }
}

struct TVTransportButton: UIViewRepresentable {
    final class Coordinator: NSObject {
        var action: () -> Void = {}
        @objc func performAction() { action() }
    }

    let systemImage: String
    let label: String
    let size: CGFloat
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TVTransportControl {
        let button = TVTransportControl(type: .custom)
        button.addTarget(context.coordinator, action: #selector(Coordinator.performAction), for: .primaryActionTriggered)
        button.layer.cornerRadius = size / 2
        button.clipsToBounds = true
        button.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        button.tintColor = .white
        button.accessibilityLabel = label
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        update(button)
        return button
    }

    func updateUIView(_ uiView: TVTransportControl, context: Context) {
        context.coordinator.action = action
        uiView.accessibilityLabel = label
        update(uiView)
    }

    private func update(_ button: TVTransportControl) {
        let configuration = UIImage.SymbolConfiguration(pointSize: size * 0.43, weight: .bold)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: configuration), for: .normal)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: configuration), for: .focused)
    }
}
#endif

struct PlayerTransportButton: View {
    let systemImage: String
    let label: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        #if os(tvOS)
        TVTransportButton(systemImage: systemImage, label: label, size: size, action: action)
            .frame(width: size, height: size)
            .accessibilityLabel(label)
        #else
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.58, weight: .bold))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        #endif
    }
}

/// Textaktion in der unteren Leiste: ohne Rahmen, Fokus = helle Kapsel.
struct PlayerActionButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(.white.opacity(focused ? 0.28 : 0)))
            .scaleEffect(focused ? 1.08 : (configuration.isPressed ? 0.95 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Eigener Stil: kein tvOS-Standardkasten, Fokus = hell und größer.
struct PlayerToolButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(focused ? 1.18 : (configuration.isPressed ? 0.94 : 1))
            .shadow(color: .white.opacity(focused ? 0.45 : 0), radius: 14)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct PlayerView: View {
    @ObservedObject var manager: PlaybackManager
    @State private var progressTick = 0
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var fillScreen = false
    @State private var showQuickZap = false
    @State private var lastRemoteKey: RemoteKey?
    @State private var lastRemoteAt = Date.distantPast
    @State private var sidePanel: PlayerSidePanelKind?
    @State private var recordingChannel: Channel?
    @State private var previousChannelID: String?
    @State private var lastTransportInteraction = Date.distantPast
    @State private var zapBanner: ZapBannerInfo?
    @State private var zapTask: Task<Void, Never>?
    @State private var bannerHideTask: Task<Void, Never>?
    @FocusState private var transportFocus: PlayerControlFocus?

    private var useSystemPlayer: Bool {
        if manager.vlcEngine != nil { return false }
        #if os(tvOS)
        // Live braucht eigene Bedienung (Hoch/Runter = Sender, OK = Overlay); Filme/Serien nutzen den Apple-Player.
        return manager.currentItem?.isLive != true
        #else
        let isLive = manager.currentItem?.isLive == true
        return (isLive ? store.settings.liveEngine : store.settings.vodEngine) == .system
        #endif
    }

    var body: some View {
        let _ = progressTick
        ZStack {
            Color.black.ignoresSafeArea()
            if useSystemPlayer {
                SystemPlayerSurface(player: manager.player)
                    .ignoresSafeArea()
                #if !os(tvOS)
                VStack {
                    HStack {
                        Button { manager.stop(); dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.title2.weight(.semibold))
                                .padding(12)
                                .frame(width: 48, height: 48)
                                .background(.black.opacity(0.55), in: Circle())
                                .contentShape(Circle())
                        }
                        .accessibilityLabel("Schließen")
                        Spacer()
                    }
                    .padding()
                    Spacer()
                }
                .zIndex(10)
                #endif
            } else {
                if let engine = manager.vlcEngine {
                    VLCSurface(view: engine.view)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else {
                    PlayerSurface(player: manager.player, gravity: fillScreen ? .resizeAspectFill : .resizeAspect, pipState: manager.pipState)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                #if os(tvOS)
                // OK/Pfeile kommen als UIPress direkt aus UIKit (unabhängig vom SwiftUI-Fokus); der Wächter holt den Fokus zurück.
                RemoteAnchor(active: !controlsVisible && !showQuickZap && sidePanel == nil) { remoteKey($0) }
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
                if !controlsVisible && !showQuickZap && sidePanel == nil {
                    // Rückfall, falls der UIKit-Anker den Fokus nicht bekommt: OK blendet die Leiste ein, Pfeile laufen über onMoveCommand.
                    Button { revealControls() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                        .buttonStyle(PlayerSurfaceButtonStyle())
                        .focused($transportFocus, equals: .surface)
                        .ignoresSafeArea()
                }
                #else
                Color.clear
                    .contentShape(Rectangle())
                    .allowsHitTesting(!controlsVisible)
                    .onTapGesture { revealControls() }
                #endif
                if manager.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.4)
                }
                if controlsVisible {
                    controls
                        .disabled(sidePanel != nil || showQuickZap)
                        .zIndex(10)
                        .allowsHitTesting(true)
                } else {
                    #if !os(tvOS)
                    VStack {
                        HStack {
                            Button { manager.stop(); dismiss() } label: {
                                Image(systemName: "xmark")
                                    .font(.title2.weight(.semibold))
                                    .padding(12)
                                    .frame(width: 56, height: 56)
                                    .background(.black.opacity(0.62), in: Circle())
                                    .contentShape(Circle())
                            }
                            .accessibilityLabel("Schließen")
                            Spacer()
                        }
                        .padding()
                        Spacer()
                    }
                    .zIndex(11)
                    #endif
                }
                if let banner = zapBanner, !controlsVisible {
                    VStack {
                        Spacer()
                        ZapBanner(info: banner, store: store)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(9)
                }
                if showQuickZap {
                    QuickZapPanel(manager: manager, isPresented: $showQuickZap) { channel in
                        manager.play(store.playbackItem(for: channel))
                    }
                    .zIndex(20)
                }
                if let kind = sidePanel {
                    PlayerSidePanel(kind: kind, manager: manager, fillScreen: $fillScreen, switchTo: { sidePanel = $0 }) { sidePanel = nil }
                        .zIndex(21)
                }
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #endif
        .onReceive(manager.progress.objectWillChange) { if controlsVisible { progressTick &+= 1 } }
        .onAppear {
            revealControls()
            #if os(tvOS)
            if transportFocus == nil { transportFocus = .playPause }
            #endif
        }
        .onChange(of: manager.didReachEnd) { _, ended in
            if ended {
                hideTask?.cancel()
                controlsVisible = true
            }
        }
        #if os(tvOS)
        .onExitCommand {
            if useSystemPlayer { manager.stop(); dismiss() }
            else if sidePanel != nil { sidePanel = nil }
            else if showQuickZap { showQuickZap = false }
            else if controlsVisible { controlsVisible = false }
            else { manager.stop(); dismiss() }
        }
        .onPlayPauseCommand {
            transportPlayPause()
        }
        .onMoveCommand { direction in
            switch direction {
            case .left: remoteKey(.left)
            case .right: remoteKey(.right)
            case .up: remoteKey(.up)
            case .down: remoteKey(.down)
            @unknown default: break
            }
        }
        // Fokus-Rückgabe: nach Schließen von Senderliste/Seitenpanel zurück auf den auslösenden Knopf, nie ins Leere.
        .onChange(of: controlsVisible) { _, visible in
            Task { @MainActor in transportFocus = visible ? .playPause : .surface }
        }
        .onChange(of: showQuickZap) { _, open in
            if !open { Task { @MainActor in transportFocus = controlsVisible ? .channelList : .surface } }
        }
        .onChange(of: sidePanel == nil) { _, closed in
            if closed { Task { @MainActor in transportFocus = controlsVisible ? .more : .surface } }
        }
        #endif
        .onChange(of: manager.currentItem?.id) { old, new in
            if manager.currentItem?.isLive == true, let old, old != new { previousChannelID = old }
        }
        .appSheet(item: $recordingChannel) { channel in
            RecordingScheduleView(channel: channel)
                .environmentObject(store)
        }
        .onDisappear { hideTask?.cancel(); zapTask?.cancel(); bannerHideTask?.cancel() }
        .alert("Wiedergabeproblem", isPresented: Binding(get: { manager.errorMessage != nil }, set: { if !$0 { manager.errorMessage = nil } })) {
            Button("Schließen") { manager.errorMessage = nil }
            Button("Erneut versuchen") {
                if let item = manager.currentItem { manager.play(item) }
            }
        } message: {
            Text(manager.errorMessage ?? "")
        }
    }


    /// UIKit-Press und SwiftUI-Move können dieselbe Taste doppelt melden; innerhalb von 150 ms zählt sie einmal.
    private func remoteKey(_ key: RemoteKey) {
        let now = Date()
        if key == lastRemoteKey, now.timeIntervalSince(lastRemoteAt) < 0.15 { return }
        lastRemoteKey = key
        lastRemoteAt = now
        guard !controlsVisible, !showQuickZap, sidePanel == nil else { return }
        switch key {
        case .select: revealControls()
        case .left: handleMove(.left)
        case .right: handleMove(.right)
        case .up: handleMove(.up)
        case .down: handleMove(.down)
        }
    }

    private func handleMove(_ direction: MoveCommandDirection) {
        guard manager.currentItem?.isLive == true else {
            switch direction {
            case .left: manager.seek(by: -10); revealControls()
            case .right: manager.seek(by: 10); revealControls()
            default: revealControls()
            }
            return
        }
        switch direction {
        case .up: zap(-1)
        case .down: zap(1)
        case .left: showQuickZap = true  // Schnellwahl-Liste; die Leiste kommt mit OK
        default: break
        }
    }

    /// Wie Android: Name und Nummer erscheinen sofort, der Stream startet nach kurzer Pause (schnelles Durchzappen).
    private func zap(_ delta: Int) {
        let baseID = zapBanner?.channel.id ?? manager.currentItem?.id
        guard let baseID, let target = store.zapChannel(from: baseID, delta: delta) else { return }
        zapBanner = ZapBannerInfo(channel: target.channel, number: target.number)
        bannerHideTask?.cancel()
        zapTask?.cancel()
        let channel = target.channel
        zapTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                store.markChannelWatched(channel)
                manager.play(store.playbackItem(for: channel))
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { zapBanner = nil }
        }
    }

    private func transportPlayPause() {
        let now = Date()
        guard now.timeIntervalSince(lastTransportInteraction) > 0.35 else { return }
        lastTransportInteraction = now
        manager.toggle()
        revealControls()
    }

    #if os(tvOS)
    private var controlIconFont: Font { .title3 }
    private var controlTransportSmall: CGFloat { 60 }
    private var controlTool: CGFloat { 58 }
    private var controlEdge: CGFloat { 80 }
    private var controlHeadline: Font { .system(size: 46, weight: .bold) }
    #else
    private var controlIconFont: Font { .title3 }
    private var controlTransportSmall: CGFloat { 52 }
    private var controlTool: CGFloat { 44 }
    private var controlEdge: CGFloat { 20 }
    private var controlHeadline: Font { .system(size: 30, weight: .bold) }
    #endif

    /// Rundes Glas-Symbol für Werkzeuge (Stil „Kino“).
    private func toolIcon(_ name: String, tint: Color = .white) -> some View {
        Image(systemName: name)
            .font(controlIconFont)
            .foregroundStyle(tint)
            .frame(width: controlTool, height: controlTool)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .contentShape(Circle())
    }

    private var liveChannel: Channel? {
        guard manager.currentItem?.isLive == true, let id = manager.currentItem?.id else { return nil }
        return store.channel(withID: id)
    }

    private func channelNumber(_ channel: Channel) -> Int? {
        if let index = store.zapIDs.firstIndex(of: channel.id) { return index + 1 }
        return store.visibleChannels.firstIndex(where: { $0.id == channel.id }).map { $0 + 1 }
    }

    #if os(tvOS)
    private var controlClockFont: Font { .system(size: 36, weight: .semibold) }
    private var controlEpgTitleFont: Font { .system(size: 38, weight: .semibold) }
    private var controlBodyFont: Font { .system(size: 28) }
    private var controlActionFont: Font { .system(size: 28, weight: .semibold) }
    private var controlCenter: CGFloat { 100 }
    #else
    private var controlClockFont: Font { .title3.weight(.semibold) }
    private var controlEpgTitleFont: Font { .title2.weight(.semibold) }
    private var controlBodyFont: Font { .footnote }
    private var controlActionFont: Font { .footnote.weight(.semibold) }
    private var controlCenter: CGFloat { 76 }
    #endif

    private func actionLabel(_ icon: String, _ title: String, tint: Color = .white) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(title).lineLimit(1)
        }
        .font(controlActionFont)
        .foregroundStyle(.white)
    }

    private func goPrevious() {
        guard let id = previousChannelID, let channel = store.channel(withID: id) else { return }
        store.markChannelWatched(channel)
        manager.play(store.playbackItem(for: channel))
        revealControls()
    }

    /// Obere Zeile wie auf Android: Zurück, Nummer, Name, Qualität, LIVE, rechts die Uhrzeit.
    private var topBar: some View {
        HStack(spacing: 18) {
            Button { manager.stop(); dismiss() } label: { toolIcon("arrow.left") }
                .accessibilityLabel("Schließen")
                .buttonStyle(PlayerToolButtonStyle())
                .focused($transportFocus, equals: .close)
            if let channel = liveChannel, let number = channelNumber(channel) {
                Text("\(number)").font(controlHeadline).foregroundStyle(.white.opacity(0.55))
            }
            Text(manager.currentItem?.title ?? "")
                .font(controlHeadline)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let badge = manager.nativeQualityBadge { BadgeRow(badges: [badge]) }
            if manager.currentItem?.isLive == true {
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 1, green: 0.23, blue: 0.31)).frame(width: 16, height: 16)
                    Text("LIVE").font(controlActionFont.weight(.bold))
                }
            }
            if let end = manager.sleepTimerEnd {
                Label(end.formatted(date: .omitted, time: .shortened), systemImage: "moon.fill")
                    .font(.tvSmall)
                    .foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 12)
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened)).font(controlClockFont)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, controlEdge)
        .padding(.top, 28)
        .padding(.bottom, 40)
        .background(alignment: .top) { LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom) }
        .tvFocusSection()
    }

    /// Große Mitte: bei Live nur Pause/Play, bei Filmen mit ±15 Sekunden.
    private var centerTransport: some View {
        HStack(spacing: 40) {
            if manager.currentItem?.isLive == false {
                PlayerTransportButton(systemImage: "gobackward.15", label: "15 Sekunden zurück", size: controlTransportSmall) {
                    manager.seek(by: -15)
                    revealControls()
                }
                .focused($transportFocus, equals: .back15)
            }
            PlayerTransportButton(systemImage: manager.isPlaying ? "pause.fill" : "play.fill",
                                  label: manager.isPlaying ? "Wiedergabe pausieren" : "Wiedergabe fortsetzen",
                                  size: controlCenter) {
                transportPlayPause()
            }
            .focused($transportFocus, equals: .playPause)
            if manager.currentItem?.isLive == false {
                PlayerTransportButton(systemImage: "goforward.15", label: "15 Sekunden vor", size: controlTransportSmall) {
                    manager.seek(by: 15)
                    revealControls()
                }
                .focused($transportFocus, equals: .forward15)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Sendung (Titel, Zeit, Fortschritt, Beschreibung, „Danach“) bzw. Film-Fortschritt.
    @ViewBuilder
    private var programBlock: some View {
        let now = Date()
        if let channel = liveChannel {
            let programs = store.programs(for: channel)
            let current = programs.first(where: { $0.start <= now && $0.end > now })
            let next = programs.first(where: { $0.start > now })
            VStack(alignment: .leading, spacing: 10) {
                if let current {
                    Text(current.title).font(controlEpgTitleFont).lineLimit(1)
                    HStack(spacing: 16) {
                        Text(current.start.formatted(date: .omitted, time: .shortened))
                        ProgressBar(fraction: now.timeIntervalSince(current.start) / max(current.end.timeIntervalSince(current.start), 1))
                            .frame(height: 6)
                        Text(current.end.formatted(date: .omitted, time: .shortened))
                    }
                    .font(controlBodyFont.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    if let text = current.description, !text.isEmpty {
                        Text(text).font(controlBodyFont).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                    }
                } else if let subtitle = manager.currentItem?.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(controlEpgTitleFont).lineLimit(1)
                }
                if let next {
                    Text("Danach: \(next.start.formatted(date: .omitted, time: .shortened))  \(next.title)")
                        .font(controlBodyFont)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
        } else if manager.currentItem?.isLive == false {
            VStack(alignment: .leading, spacing: 10) {
                if let subtitle = manager.currentItem?.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(controlEpgTitleFont).lineLimit(1)
                }
                HStack(spacing: 16) {
                    Text(manager.position.clockText)
                    #if os(tvOS)
                    ProgressBar(fraction: min(max(manager.position / max(manager.duration, 1), 0), 1)).frame(height: 6)
                    #else
                    Slider(value: Binding(get: { manager.position }, set: { manager.seek(to: $0) }), in: 0...max(manager.duration, 1))
                        .tint(.white)
                    #endif
                    Text(manager.duration.clockText)
                }
                .font(controlBodyFont.monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    /// Untere Aktionsleiste: Senderliste · Vorheriger Sender · Aufnehmen · Ton & Untertitel · Mehr.
    private var actionBar: some View {
        let live = manager.currentItem?.isLive == true
        return HStack(spacing: 0) {
            if live {
                Button { showQuickZap = true } label: { actionLabel("list.bullet", "Senderliste") }
                    .accessibilityLabel("Senderliste")
                    .focused($transportFocus, equals: .channelList)
                    .frame(maxWidth: .infinity)
                Button { goPrevious() } label: { actionLabel("arrow.left.arrow.right", "Vorheriger Sender") }
                    .accessibilityLabel("Vorheriger Sender")
                    .disabled(previousChannelID == nil)
                    .opacity(previousChannelID == nil ? 0.45 : 1)
                    .focused($transportFocus, equals: .previous)
                    .frame(maxWidth: .infinity)
                Button { recordingChannel = liveChannel } label: { actionLabel("circle.fill", "Aufnehmen", tint: Color(red: 1, green: 0.23, blue: 0.31)) }
                    .accessibilityLabel("Aufnehmen")
                    .disabled(liveChannel == nil)
                    .focused($transportFocus, equals: .record)
                    .frame(maxWidth: .infinity)
            }
            Button { sidePanel = .audio } label: { actionLabel("speaker.wave.2.fill", "Ton & Untertitel") }
                .accessibilityLabel("Ton und Untertitel")
                .focused($transportFocus, equals: .audio)
                .frame(maxWidth: .infinity)
            Button { sidePanel = .more } label: { actionLabel("gearshape", "Mehr") }
                .accessibilityLabel("Mehr")
                .focused($transportFocus, equals: .more)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PlayerActionButtonStyle())
        .padding(.horizontal, controlEdge)
        .tvFocusSection()
    }

    private var controls: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            centerTransport
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 18) {
                if let recovery = manager.recoveryMessage {
                    Text(recovery)
                        .font(.tvSmall)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.orange.opacity(0.85), in: Capsule())
                }
                if store.settings.introSkipMode == "Button einblenden", manager.currentItem?.isLive == false, manager.duration > TimeInterval(store.settings.introSkipSeconds + 30), manager.position < TimeInterval(90), manager.position < 10 {
                    Button { manager.skipIntro() } label: {
                        Label("Intro überspringen", systemImage: "forward.end.fill")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.white.opacity(0.92), in: Capsule())
                            .foregroundStyle(.black)
                    }
                }
                programBlock
                    .foregroundStyle(.white)
                    .padding(.horizontal, controlEdge)
                actionBar
            }
            .padding(.top, 70)
            .padding(.bottom, 36)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func revealControls() {
        controlsVisible = true
        #if os(tvOS)
        if transportFocus == nil { transportFocus = .playPause }
        #endif
        hideTask?.cancel()
        guard manager.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled {
                await MainActor.run { controlsVisible = false }
            }
        }
    }
}


struct ZapBannerInfo: Equatable {
    let channel: Channel
    let number: Int
}

/// Sender-Banner beim Zappen (Nummer, Logo, Name, Jetzt/Danach mit Fortschritt) – für den Blick aus 3 m ausgelegt.
struct ZapBanner: View {
    let info: ZapBannerInfo
    let store: AppStore
    @Environment(\.accentPalette) private var accent

    var body: some View {
        let epg = store.nowNext(for: info.channel)
        HStack(spacing: 28) {
            Text("\(info.number)")
                .font(.system(size: 64, weight: .heavy, design: .rounded).monospacedDigit())
                .foregroundStyle(accent.primary)
                .frame(minWidth: 120)
            LogoImage(urlString: info.channel.logoURL, size: 96)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    Text(info.channel.name).font(.title.weight(.bold)).lineLimit(1)
                    BadgeRow(badges: info.channel.qualityBadges)
                }
                if let now = epg.now {
                    Text("Jetzt: \(now.title)").font(.title3).lineLimit(1)
                    ProgressView(value: min(max(Date().timeIntervalSince(now.start) / max(now.end.timeIntervalSince(now.start), 1), 0), 1))
                        .tint(accent.primary)
                }
                if let next = epg.next {
                    Text("Danach: \(next.title)").font(.headline).foregroundStyle(Color.dimText).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 40)
        .padding(.vertical, 28)
        .liquidGlass(cornerRadius: 36)
        .padding(.horizontal, 48)
        .padding(.bottom, 36)
        .frame(maxWidth: .infinity)
    }
}

enum SourceFailover {
    /// Wie Android `LiveFailover`: 3 s Live, 8 s Film/Serie (Start und Hänger).
    static func startTimeout(isLive: Bool) -> TimeInterval { isLive ? 3 : 8 }
    static func stallTimeout(isLive: Bool) -> TimeInterval { isLive ? 3 : 8 }

    /// Nächste Quelle in Listenreihenfolge, ohne Umbruch (Android `nextSourceIndex`).
    static func nextIndex(current: Int, count: Int) -> Int? {
        current + 1 < count ? current + 1 : nil
    }
}

enum PlayerSidePanelKind { case more, sources, info, audio }

/// Seitenpanel im Player wie auf Android: „Mehr“ (Engine, Bildformat, Quelle, Streaminfo …), Quellenwahl, Streaminfo, Ton & Untertitel.
struct PlayerSidePanel: View {
    let kind: PlayerSidePanelKind
    @ObservedObject var manager: PlaybackManager
    @Binding var fillScreen: Bool
    let switchTo: (PlayerSidePanelKind) -> Void
    let close: () -> Void
    @Environment(\.accentPalette) private var accent
    @State private var tick = 0

    private var title: String {
        switch kind {
        case .more: "Mehr"
        case .sources: "Quelle"
        case .info: "Streaminfo"
        case .audio: "Ton & Untertitel"
        }
    }

    // Schriftgrößen wie die Steuerleiste (tvOS: 28 pt semibold), damit Panel und Leiste einheitlich wirken.
    #if os(tvOS)
    private var rowFont: Font { .system(size: 28, weight: .semibold) }
    private var smallFont: Font { .system(size: 24, weight: .medium) }
    private var sectionFont: Font { .system(size: 22, weight: .semibold) }
    private var titleFont: Font { .system(size: 38, weight: .bold) }
    #else
    private var rowFont: Font { .title3.weight(.medium) }
    private var smallFont: Font { .callout }
    private var sectionFont: Font { .callout.weight(.semibold) }
    private var titleFont: Font { .largeTitle.weight(.bold) }
    #endif

    private static let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private static let sleepSteps: [Int?] = [nil, 15, 30, 45, 60, 90]

    private func row(_ icon: String?, _ text: String, selected: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                if let icon { Image(systemName: icon).frame(width: 34) }
                Text(text).lineLimit(1)
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").foregroundStyle(accent.primary) }
            }
            .font(rowFont)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(PlayerPanelRowStyle())
        .disabled(!enabled)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(sectionFont).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 18).padding(.top, 10)
    }

    private var sourceCount: Int { manager.sourceLabels.count }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .more:
            sectionTitle("Bild & Ton")
            row("cpu", "Player-Engine: \(manager.vlcEngine != nil ? "VLC" : "AVPlayer") · \(manager.transportLabel ?? "Standard")", enabled: false) {}
            row("square.stack.3d.up", "Bildformat: \(fillScreen ? "Füllen" : "Anpassen (Standard)")") { fillScreen.toggle() }
            row("clock", "Ton-Versatz (nur mit LibVLC)", enabled: false) {}
            if manager.currentItem?.isLive == true || sourceCount > 1 {
                let quality = manager.nativeQualityBadge.map { " · \($0)" } ?? ""
                row("square.stack.3d.up", "Quelle \(manager.activeVariant + 1)/\(max(sourceCount, 1))\(quality)") { switchTo(.sources) }
            }
            sectionTitle("Wiedergabe")
            if manager.currentItem?.isLive == false {
                row("gauge.with.dots.needle.33percent", "Geschwindigkeit: \(manager.playbackRate.formatted())×") {
                    let next = Self.rates.first(where: { $0 > manager.playbackRate + 0.01 }) ?? Self.rates[0]
                    manager.setRate(next)
                }
            }
            row(manager.sleepTimerEnd == nil ? "moon" : "moon.fill", "Sleep-Timer: \(sleepLabel)") {
                manager.scheduleSleepTimer(minutes: nextSleepMinutes())
            }
            row("info.circle", "Streaminfo") { switchTo(.info) }
            #if os(iOS)
            if manager.pictureInPicturePossible {
                row("pip.enter", "Bild im Bild") { manager.togglePictureInPicture(); close() }
            }
            #endif
        case .sources:
            let labels = manager.sourceLabels
            if labels.count < 2 {
                Text("Für diesen Titel gibt es nur eine Quelle.")
                    .font(smallFont).foregroundStyle(.white.opacity(0.7)).padding(18)
            }
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                row(nil, label, selected: manager.activeVariant == index) {
                    manager.selectVariant(index)
                    close()
                }
            }
        case .info:
            let _ = tick
            ForEach(Array(manager.streamInfoLines().enumerated()), id: \.offset) { _, line in
                HStack {
                    Text(line.0).foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Text(line.1).fontWeight(.semibold)
                }
                .font(smallFont)
                .padding(.horizontal, 18).padding(.vertical, 8)
            }
        case .audio:
            sectionTitle("Ton")
            if manager.audioTracks.isEmpty {
                Text("Keine alternativen Tonspuren.").font(smallFont).foregroundStyle(.white.opacity(0.7)).padding(18)
            }
            ForEach(manager.audioTracks) { track in
                row("waveform", track.title, selected: manager.selectedAudioTrackID == track.id) { manager.selectAudioTrack(id: track.id) }
            }
            sectionTitle("Untertitel")
            row("captions.bubble", "Aus", selected: manager.selectedSubtitleTrackID == nil) { manager.selectSubtitleTrack(id: nil) }
            ForEach(manager.subtitleTracks) { track in
                row("captions.bubble", track.title, selected: manager.selectedSubtitleTrackID == track.id) { manager.selectSubtitleTrack(id: track.id) }
            }
        }
    }

    private var sleepLabel: String {
        guard let end = manager.sleepTimerEnd else { return "Aus" }
        return "bis \(end.formatted(date: .omitted, time: .shortened))"
    }

    private func nextSleepMinutes() -> Int? {
        guard let end = manager.sleepTimerEnd else { return Self.sleepSteps[1] }
        let remaining = Int(end.timeIntervalSinceNow / 60)
        return Self.sleepSteps.compactMap { $0 }.first(where: { $0 > remaining + 1 })
    }

    var body: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(titleFont)
                    Spacer()
                    Button(action: kind == .more || kind == .audio ? close : { switchTo(.more) }) {
                        Image(systemName: kind == .more || kind == .audio ? "xmark" : "chevron.left")
                            .font(.system(size: 26, weight: .semibold))
                            .frame(width: 56, height: 56)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(PlayerToolButtonStyle())
                    .accessibilityLabel(kind == .more || kind == .audio ? "Panel schließen" : "Zurück")
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                ScrollView { VStack(spacing: 4) { content }.padding(.bottom, 12) }
            }
            .padding(24)
            .frame(width: 640)
            .frame(maxHeight: 820)
            .liquidGlass(cornerRadius: 36)
            .padding(40)
            .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                tick &+= 1
            }
        }
    }
}

/// Zeile im Seitenpanel: Fokus = helle Fläche.
struct PlayerPanelRowStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(focused ? 0.28 : 0)))
            .scaleEffect(focused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

struct QuickZapPanel: View {
    @EnvironmentObject private var store: AppStore
    /// Explizit übergeben: Der Player wird in einer eigenen Präsentation gezeigt, dort fehlt `PlaybackManager` in der Umgebung.
    @ObservedObject var manager: PlaybackManager
    @Environment(\.accentPalette) private var accent
    @Binding var isPresented: Bool
    let playChannel: (Channel) -> Void
    @Namespace private var focusScope

    /// Fenster um den laufenden Sender (statt immer die ersten 150): er steht in der Mitte und hat beim Öffnen den Fokus.
    private static func window(_ all: [Channel], around currentID: String?) -> [Channel] {
        guard let id = currentID, let idx = all.firstIndex(where: { $0.id == id }) else { return Array(all.prefix(150)) }
        let lo = max(0, idx - 75)
        return Array(all[lo..<min(all.count, lo + 150)])
    }

    #if os(tvOS)
    private var quickWidth: CGFloat { 760 }
    private var quickLogo: CGFloat { 72 }
    private var quickFont: Font { .body }
    private var quickSubFont: Font { .tvSmall }
    #else
    private var quickWidth: CGFloat { 390 }
    private var quickLogo: CGFloat { 38 }
    private var quickFont: Font { .caption }
    private var quickSubFont: Font { .caption2 }
    #endif

    var body: some View {
        // Alles Umgebungsabhängige HIER auslesen: In den Lazy-Closures von ScrollView/LazyVStack ist `@EnvironmentObject`
        // nicht garantiert verfügbar (SIGTRAP „No ObservableObject of type … found“ beim Öffnen der Schnellwahl).
        let store = self.store
        let manager = self.manager
        let accent = self.accent
        let currentID = manager.currentItem?.id
        let windowChannels = Self.window(store.visibleChannels, around: currentID)
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("Quick Zap", systemImage: "bolt.fill")
                        .font(.headline)
                    Spacer()
                    Button { isPresented = false } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Quick Zap schließen")
                }
                .padding()
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(windowChannels) { channel in
                            Button {
                                playChannel(channel)
                                isPresented = false
                            } label: {
                                HStack(spacing: 9) {
                                    LogoImage(urlString: channel.logoURL, size: quickLogo)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(channel.name)
                                            .font(quickFont.weight(.semibold))
                                            .lineLimit(1)
                                        BadgeRow(badges: channel.qualityBadges)
                                        if let now = store.nowNext(for: channel).now {
                                            Text(now.title).font(quickSubFont).foregroundStyle(Color.dimText).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if currentID == channel.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(accent.primary)
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Brand.panelLight.opacity(currentID == channel.id ? 0.95 : 0.58), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(GuevenCardButtonStyle())
                            .id(channel.id)
                            #if os(tvOS)
                            .prefersDefaultFocus(currentID == channel.id, in: focusScope)
                            #endif
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                }
                .onAppear {
                    if let id = currentID { proxy.scrollTo(id, anchor: .center) }
                }
                }
                #if os(tvOS)
                .focusScope(focusScope)
                #endif
            }
            .frame(width: quickWidth)
            .frame(maxHeight: .infinity)
            .liquidGlass(cornerRadius: 0)
            Spacer()
        }
        .ignoresSafeArea()
        .transition(.move(edge: .leading))
    }
}

/// Schwache Referenz, damit der VLC-Callback die eigene Engine vergleichen kann, ohne sie zu halten.
private final class WeakEngineBox: @unchecked Sendable {
    weak var engine: (any ExternalPlayerEngine)?
}


#if os(tvOS)
/// Unsichtbarer Vollbild-Button: kein Fokusrahmen, keine Skalierung.
private struct PlayerSurfaceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
#endif
