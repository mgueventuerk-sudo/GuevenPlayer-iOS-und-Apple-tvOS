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
    @Published var vlcEngine: VLCEngine?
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
            variantIndex = (variantIndex + 1) % variants.count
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
        guard let item = currentItem, let next = SourceFailover.nextIndex(current: variantIndex, count: 1 + item.fallbackStreamURLs.count) else { return false }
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
        start(reloaded)
    }

    // MARK: Quellen und Streaminfo (Android: SourceLabels, StreamInfoPanel)

    /// Bezeichnungen aller Quellen des laufenden Titels (Hauptquelle plus Ausweichadressen).
    var sourceLabels: [String] {
        guard let item = currentItem else { return [] }
        return ([item.streamURL] + item.fallbackStreamURLs).enumerated().map { index, raw in
            let host = URL(string: raw)?.host ?? "lokal"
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
            pictureShown: nil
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
            player?.isMuted = true
            if !isPlaying { resume() }
            return
        }
        presentationItem = nil
        startPlayback(item)
        isPreviewing = true
        player?.isMuted = true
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
            }
        }
        start(item)
    }

    func queueNext(_ item: PlaybackItem?) {
        nextItem = item
        autoAdvanceFired = false
    }

    private func start(_ item: PlaybackItem) {
        guard let source = store?.playbackURL(for: item.streamURL, accountID: item.accountID) else {
            errorMessage = "Stream-Adresse konnte nicht aufgelöst werden"
            return
        }
        StreamPlan.vlcAvailable = VLCEngine.isAvailable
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
            case .vlc(let u):
                guard let self, self.playbackGeneration == generation else { return }
                self.startVLC(item, url: u, headers: headers)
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
                guard let opened = await LocalHLSProxy.shared.open(url: u, headers: headers) else {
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

    private func startEngine(_ item: PlaybackItem, url: URL, headers: [String: String]) {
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
        playerItem.preferredForwardBufferDuration = item.isLive ? max(1, liveCushion * multiplier) : 10 * multiplier
        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        player.isMuted = isPreviewing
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

    private func startVLC(_ item: PlaybackItem, url: URL, headers: [String: String]) {
        vlcStarted = false
        let box = WeakEngineBox()
        let engine = VLCEngine { [weak self] event in
            Task { @MainActor in
                // Späte Ereignisse einer alten Engine (Zappen/Neustart) nicht auf die neue Sitzung anwenden.
                guard let self, let source = box.engine, self.vlcEngine === source else { return }
                self.handleVLC(event)
            }
        }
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
                advanceTransport(item, headers: [:], generation: generation, reason: "VLC-Fehler")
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

    func seek(by seconds: TimeInterval) {
        if let vlcEngine { vlcEngine.seek(to: max(0, position + seconds)); return }
        guard let player else { return }
        let target = max(0, position + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(to seconds: TimeInterval) {
        if let vlcEngine { vlcEngine.seek(to: seconds); return }
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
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

    private func tearDownPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObserver = nil
        itemObserver = nil
        player?.pause()
        player = nil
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
    case close, back15, playPause, forward15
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
    @State private var sidePanel: PlayerSidePanelKind?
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
                Color.clear
                    .contentShape(Rectangle())
                    .allowsHitTesting(!controlsVisible)
                    .onTapGesture { revealControls() }
                    #if os(tvOS)
                    .focusable(!controlsVisible && !showQuickZap && sidePanel == nil)
                    .onMoveCommand { direction in handleMove(direction) }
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
                    QuickZapPanel(isPresented: $showQuickZap) { channel in
                        manager.play(store.playbackItem(for: channel))
                    }
                    .zIndex(20)
                }
                if let kind = sidePanel {
                    PlayerSidePanel(kind: kind, manager: manager) { sidePanel = nil }
                        .zIndex(21)
                }
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #endif
        .onReceive(manager.progress.objectWillChange) { progressTick &+= 1 }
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
        #endif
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
        case .left: showQuickZap = true
        default: revealControls()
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
    private var controlTitleFont: Font { .title3.weight(.semibold) }
    private var controlPad: CGFloat { 16 }
    private var controlTransportSmall: CGFloat { 72 }
    private var controlTransportBig: CGFloat { 88 }
    #else
    private var controlIconFont: Font { .title3 }
    private var controlTitleFont: Font { .headline }
    private var controlPad: CGFloat { 12 }
    private var controlTransportSmall: CGFloat { 52 }
    private var controlTransportBig: CGFloat { 64 }
    #endif

    private var controls: some View {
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
                .focused($transportFocus, equals: .close)
                VStack(alignment: .leading) {
                    Text(manager.currentItem?.title ?? "")
                        .font(controlTitleFont)
                        .lineLimit(1)
                    if let subtitle = manager.currentItem?.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Button { fillScreen.toggle() } label: {
                        Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left.rectangle" : "arrow.up.left.and.arrow.down.right.rectangle")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel(fillScreen ? "Vollbildfüllung aus" : "Vollbildfüllung ein")
                    Menu {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                            Button("\(rate, format: .number)×") { manager.setRate(Float(rate)) }
                        }
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Wiedergabegeschwindigkeit")
                    if !manager.audioTracks.isEmpty {
                        Menu {
                            ForEach(manager.audioTracks) { track in
                                Button {
                                    manager.selectAudioTrack(id: track.id)
                                } label: {
                                    HStack {
                                        Text(track.title)
                                        if manager.selectedAudioTrackID == track.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "waveform")
                                .font(controlIconFont)
                                .padding(12)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .accessibilityLabel("Tonspur")
                    }
                    if !manager.subtitleTracks.isEmpty {
                        Menu {
                            Button("Untertitel aus") { manager.selectSubtitleTrack(id: nil) }
                            ForEach(manager.subtitleTracks) { track in
                                Button {
                                    manager.selectSubtitleTrack(id: track.id)
                                } label: {
                                    HStack {
                                        Text(track.title)
                                        if manager.selectedSubtitleTrackID == track.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "captions.bubble")
                                .font(controlIconFont)
                                .padding(12)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .accessibilityLabel("Untertitel")
                    }
                    Menu {
                        Button("Sleep-Timer aus") { manager.scheduleSleepTimer(minutes: nil) }
                        ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                            Button("\(minutes) Minuten") { manager.scheduleSleepTimer(minutes: minutes) }
                        }
                    } label: {
                        Image(systemName: manager.sleepTimerEnd == nil ? "moon" : "moon.fill")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Sleep-Timer")
                    Button { showQuickZap.toggle() } label: {
                        Image(systemName: "bolt.fill")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Quick Zap")
                    Button { sidePanel = .sources } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Quellen")
                    Button { sidePanel = .info } label: {
                        Image(systemName: "info.circle")
                            .font(controlIconFont)
                            .padding(controlPad)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Streaminfo")
                    #if os(iOS)
                    if manager.pictureInPicturePossible {
                        Button { manager.togglePictureInPicture() } label: {
                            Image(systemName: "pip.enter")
                                .font(controlIconFont)
                                .padding(12)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .accessibilityLabel("Bild im Bild")
                    }
                    #endif
                }
            }
            .foregroundStyle(.white)
            .padding()
            .tvFocusSection()
            Spacer()
            VStack(spacing: 14) {
                if let recovery = manager.recoveryMessage {
                    Text(recovery)
                        .font(.caption)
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
                HStack(spacing: 24) {
                    PlayerTransportButton(systemImage: "gobackward.15", label: "15 Sekunden zurück", size: controlTransportSmall) {
                        manager.seek(by: -15)
                        revealControls()
                    }
                    .focused($transportFocus, equals: .back15)
                    if manager.isPlaying {
                        PlayerTransportButton(systemImage: "pause.fill", label: "Wiedergabe pausieren", size: controlTransportBig) {
                            transportPlayPause()
                        }
                        .focused($transportFocus, equals: .playPause)
                    } else {
                        PlayerTransportButton(systemImage: "play.fill", label: "Wiedergabe fortsetzen", size: controlTransportBig) {
                            transportPlayPause()
                        }
                        .focused($transportFocus, equals: .playPause)
                    }
                    PlayerTransportButton(systemImage: "goforward.15", label: "15 Sekunden vor", size: controlTransportSmall) {
                        manager.seek(by: 15)
                        revealControls()
                    }
                    .focused($transportFocus, equals: .forward15)
                }
                .foregroundStyle(.white)
                if let end = manager.sleepTimerEnd {
                    Text("Sleep-Timer: \(end.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                }
                if manager.currentItem?.isLive == false {
                    HStack {
                        Text(manager.position.clockText)
                        #if os(tvOS)
                        HStack(spacing: 12) {
                            Button { manager.seek(by: -15) } label: { Image(systemName: "gobackward.15") }
                                .accessibilityLabel("15 Sekunden zurück")
                            ProgressView(value: min(max(manager.position / max(manager.duration, 1), 0), 1))
                                .tint(accent.primary)
                            Button { manager.seek(by: 15) } label: { Image(systemName: "goforward.15") }
                                .accessibilityLabel("15 Sekunden vor")
                        }
                        #else
                        Slider(value: Binding(get: { manager.position }, set: { manager.seek(to: $0) }), in: 0...max(manager.duration, 1))
                            .tint(accent.primary)
                        #endif
                        Text(manager.duration.clockText)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                } else {
                    Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                }
            }
            .padding()
            .background(.linearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .tvFocusSection()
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
                Text(info.channel.name).font(.title.weight(.bold)).lineLimit(1)
                if let now = epg.now {
                    Text("Jetzt: \(now.title)").font(.title3).lineLimit(1)
                    ProgressView(value: min(max(Date().timeIntervalSince(now.start) / max(now.end.timeIntervalSince(now.start), 1), 0), 1))
                        .tint(accent.primary)
                }
                if let next = epg.next {
                    Text("Danach: \(next.title)").font(.headline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 48)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .background(.linearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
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

enum PlayerSidePanelKind { case sources, info }

/// Seitenpanel im Player: Quellenwahl und technische Streaminfo (Android: OptionPanel, StreamInfoPanel).
struct PlayerSidePanel: View {
    let kind: PlayerSidePanelKind
    @ObservedObject var manager: PlaybackManager
    let close: () -> Void
    @Environment(\.accentPalette) private var accent
    @State private var tick = 0

    var body: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label(kind == .sources ? "Quellen" : "Streaminfo", systemImage: kind == .sources ? "list.bullet.rectangle" : "info.circle")
                        .font(.headline)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }
                        .accessibilityLabel("Panel schließen")
                }
                .padding()
                ScrollView {
                    VStack(spacing: 8) {
                        switch kind {
                        case .sources:
                            let labels = manager.sourceLabels
                            if labels.count < 2 {
                                Text("Für diesen Titel gibt es nur eine Quelle.")
                                    .font(.callout).foregroundStyle(.secondary).padding()
                            }
                            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                                Button {
                                    manager.selectVariant(index)
                                    close()
                                } label: {
                                    HStack {
                                        Text(label).font(.callout.weight(.semibold)).lineLimit(1)
                                        Spacer()
                                        if manager.activeVariant == index { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent.primary) }
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Brand.panelLight.opacity(manager.activeVariant == index ? 0.95 : 0.58), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(GuevenCardButtonStyle())
                            }
                        case .info:
                            let _ = tick
                            ForEach(Array(manager.streamInfoLines().enumerated()), id: \.offset) { _, line in
                                HStack {
                                    Text(line.0).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(line.1).fontWeight(.semibold)
                                }
                                .font(.callout)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                    }
                    .padding([.horizontal, .bottom])
                }
            }
            .frame(width: 520)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.88))
            .foregroundStyle(.white)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                tick &+= 1
            }
        }
    }
}

struct QuickZapPanel: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: PlaybackManager
    @Environment(\.accentPalette) private var accent
    @Binding var isPresented: Bool
    let playChannel: (Channel) -> Void

    #if os(tvOS)
    private var quickWidth: CGFloat { 560 }
    private var quickLogo: CGFloat { 56 }
    private var quickFont: Font { .body }
    private var quickSubFont: Font { .caption }
    #else
    private var quickWidth: CGFloat { 390 }
    private var quickLogo: CGFloat { 38 }
    private var quickFont: Font { .caption }
    private var quickSubFont: Font { .caption2 }
    #endif

    var body: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("Quick Zap", systemImage: "bolt.fill")
                        .font(.headline)
                    Spacer()
                    Button { isPresented = false } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Quick Zap schließen")
                }
                .padding()
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(store.visibleChannels.prefix(150)) { channel in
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
                                        if let now = store.nowNext(for: channel).now {
                                            Text(now.title).font(quickSubFont).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if manager.currentItem?.id == channel.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(accent.primary)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Brand.panelLight.opacity(manager.currentItem?.id == channel.id ? 0.95 : 0.58), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(GuevenCardButtonStyle())
                        }
                    }
                    .padding([.horizontal, .bottom])
                }
            }
            .frame(width: quickWidth)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.9))
        }
        .ignoresSafeArea()
        .transition(.move(edge: .trailing))
    }
}

/// Schwache Referenz, damit der VLC-Callback die eigene Engine vergleichen kann, ohne sie zu halten.
private final class WeakEngineBox: @unchecked Sendable {
    weak var engine: VLCEngine?
}
