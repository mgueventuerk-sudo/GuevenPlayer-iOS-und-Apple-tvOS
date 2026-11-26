import Foundation
import AVKit
import AVFoundation
import SwiftUI
import Combine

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

@MainActor
final class PlaybackManager: NSObject, ObservableObject {
    @Published var player: AVPlayer?
    @Published var currentItem: PlaybackItem?
    @Published var isPlaying = false
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var buffered: TimeInterval = 0
    @Published var errorMessage: String?
    @Published var isBuffering = false
    @Published var recoveryMessage: String?
    @Published var playbackRate: Float = 1.0
    @Published var sleepTimerEnd: Date?
    @Published var audioTracks: [TrackChoice] = []
    @Published var subtitleTracks: [TrackChoice] = []
    @Published var selectedAudioTrackID: String?
    @Published var selectedSubtitleTrackID: String?

    private var nextItem: PlaybackItem?
    private var autoAdvanceFired = false
    private var sleepTimerTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var cancellables = Set<AnyCancellable>()
    private var retryTask: Task<Void, Never>?
    private var playbackGeneration = 0
    private var retryCount = 0
    private var autoIntroSkippedKey: String?
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var audioOptions: [String: AVMediaSelectionOption] = [:]
    private var subtitleOptions: [String: AVMediaSelectionOption] = [:]
    private var lastProgressSave = Date.distantPast
    private var lastObservedPosition: TimeInterval = -1
    private var lastObservedProgressAt = Date()
    private var interventionCount = 0
    private var interventionTimes: [Date] = []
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
    }

    func play(_ item: PlaybackItem) {
        stop(clearItem: false)
        currentItem = item
        errorMessage = nil
        recoveryMessage = nil
        retryCount = 0
        interventionCount = 0
        interventionTimes = []
        lastObservedPosition = -1
        lastObservedProgressAt = Date()
        autoIntroSkippedKey = nil
        autoAdvanceFired = false
        audioTracks = []
        subtitleTracks = []
        selectedAudioTrackID = nil
        selectedSubtitleTrackID = nil
        audioOptions = [:]
        subtitleOptions = [:]
        audioGroup = nil
        subtitleGroup = nil
        if nextItem == nil { nextItem = store?.nextPlaybackItem(after: item) }
        activateAudioSession()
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
        var headers = source.headers
        for (key, value) in item.headers { headers[key] = value }
        let options = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: source.url, options: options)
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
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item == player?.currentItem else { return }
        switch item.status {
        case .failed:
            handleFailure(item.error?.localizedDescription ?? "Unbekannter Wiedergabefehler")
        case .readyToPlay:
            errorMessage = nil
            recoveryMessage = nil
            if let currentItem { store?.recordWorkingStream(currentItem) }
            lastObservedPosition = -1
            lastObservedProgressAt = Date()
        default:
            break
        }
    }

    private func updateBuffered(_ item: AVPlayerItem) {
        guard item == player?.currentItem, let range = item.loadedTimeRanges.first?.timeRangeValue else { return }
        buffered = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
    }

    private func tick(_ time: CMTime) {
        position = max(0, time.seconds)
        if let item = player?.currentItem {
            let itemDuration = item.duration.seconds
            duration = itemDuration.isFinite && !itemDuration.isNaN ? max(0, itemDuration) : 0
            isBuffering = item.isPlaybackBufferEmpty && item.status == .readyToPlay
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
        if currentItem?.isLive == true, isPlaying, store?.settings.playbackSupervisor == true {
            if abs(position - lastObservedPosition) > 0.15 {
                lastObservedPosition = position
                lastObservedProgressAt = Date()
            } else if Date().timeIntervalSince(lastObservedProgressAt) > 8, !isBuffering {
                lastObservedProgressAt = Date()
                recoveryMessage = "Standbild erkannt – Stream wird neu aufgebaut…"
                retryCurrent(reason: "frozen-frame")
            }
        }
        if Date().timeIntervalSince(lastProgressSave) > 5, let current = currentItem, !current.isLive {
            lastProgressSave = Date()
            store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
        }
        let queuedNext = nextItem ?? store?.nextPlaybackItem(after: currentItem)
        if let next = queuedNext,
           !autoAdvanceFired,
           store?.settings.autoPlayNext == true,
           duration > 0,
           duration - position <= TimeInterval(store?.settings.nextEpisodeTriggerSeconds ?? 30) {
            autoAdvanceFired = true
            store?.saveProgress(key: currentItem?.contentKey ?? "", position: duration, duration: duration, watched: true)
            nextItem = nil
            play(next)
        }
    }

    private func configureTrackOptions(asset: AVURLAsset, item: PlaybackItem) {
        func identifier(for option: AVMediaSelectionOption) -> String {
            let language = option.locale?.language.languageCode?.identifier ?? "und"
            return language + "|" + option.displayName
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let audioSelectionGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            let subtitleSelectionGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard self.currentItem == item else { return }
            if let group = audioSelectionGroup {
                self.audioGroup = group
                self.audioOptions = Dictionary(uniqueKeysWithValues: group.options.map { (identifier(for: $0), $0) })
                self.audioTracks = self.audioOptions.keys.sorted().map { TrackChoice(id: $0, title: $0.components(separatedBy: "|").dropFirst().joined(separator: "|")) }
                let key = item.contentKey + "|audio"
                if let remembered = self.store?.settings.trackSelections[key], self.audioOptions[remembered] != nil {
                    self.selectAudioTrack(id: remembered, persist: false)
                }
            }
            if let group = subtitleSelectionGroup {
                self.subtitleGroup = group
                self.subtitleOptions = Dictionary(uniqueKeysWithValues: group.options.map { (identifier(for: $0), $0) })
                self.subtitleTracks = self.subtitleOptions.keys.sorted().map { TrackChoice(id: $0, title: $0.components(separatedBy: "|").dropFirst().joined(separator: "|")) }
                let key = item.contentKey + "|subtitle"
                if let remembered = self.store?.settings.trackSelections[key] {
                    self.selectSubtitleTrack(id: remembered.isEmpty ? nil : remembered, persist: false)
                }
            }
        }
    }

    func selectAudioTrack(id: String, persist: Bool = true) {
        guard let group = audioGroup, let option = audioOptions[id] else { return }
        player?.currentItem?.select(option, in: group)
        selectedAudioTrackID = id
        if persist, let key = currentItem?.contentKey {
            store?.settings.trackSelections[key + "|audio"] = id
            store?.save([.settings])
        }
    }

    func selectSubtitleTrack(id: String?, persist: Bool = true) {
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
        player?.pause()
        isPlaying = false
    }

    func resume() {
        player?.play()
        player?.rate = playbackRate
        isPlaying = true
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    func seek(by seconds: TimeInterval) {
        guard let player else { return }
        let target = max(0, position + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(to seconds: TimeInterval) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying { player?.rate = rate }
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
        if let current = currentItem, !current.isLive {
            store?.saveProgress(key: current.contentKey, position: position, duration: duration, watched: duration > 0 && position / max(duration, 1) > 0.95)
        }
        playbackGeneration += 1
        retryTask?.cancel()
        retryTask = nil
        tearDownPlayer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if clearItem { currentItem = nil }
        if clearItem { nextItem = nil }
        isPlaying = false
        position = 0
        duration = 0
        buffered = 0
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func tearDownPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObserver = nil
        itemObserver = nil
        player?.pause()
        player = nil
    }

    private func handleStall() {
        guard store?.settings.playbackSupervisor == true else { return }
        recoveryMessage = "Stream stockt – Verbindung wird erneuert…"
        retryCurrent(reason: "stall")
    }

    private func handleFailure(_ message: String) {
        if retryCount < 4, store?.settings.playbackSupervisor == true {
            recoveryMessage = "Verbindung wird erneuert (\(retryCount + 1)/4)…"
            retryCurrent(reason: message)
        } else {
            errorMessage = "Der Stream konnte nicht geladen werden. Bitte Verbindung und Adresse prüfen.\n\nTechnische Details: \(message)"
        }
    }

    private func retryCurrent(reason: String) {
        guard let item = currentItem else { return }
        interventionTimes = interventionTimes.filter { Date().timeIntervalSince($0) < 60 }
        guard interventionCount < 6, interventionTimes.count < 3 else {
            errorMessage = "Der Stream bleibt trotz mehrerer automatischer Reparaturen instabil. Bitte später erneut versuchen oder eine andere Qualität wählen."
            return
        }
        interventionCount += 1
        interventionTimes.append(Date())
        retryCount += 1
        retryTask?.cancel()
        var retryItem = item
        if retryCount > 1, item.fallbackStreamURLs.count >= retryCount - 1 {
            retryItem.streamURL = item.fallbackStreamURLs[retryCount - 2]
            recoveryMessage = "Nächste Qualitätsstufe wird versucht…"
        }
        let generation = playbackGeneration
        let delay = min(8, retryCount * 2)
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.playbackGeneration == generation, self.currentItem == item else { return }
                self.tearDownPlayer()
                self.currentItem = retryItem
                self.start(retryItem)
            }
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

struct PlayerView: View {
    @ObservedObject var manager: PlaybackManager
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var fillScreen = false
    @State private var showQuickZap = false

    private var useSystemPlayer: Bool {
        let isLive = manager.currentItem?.isLive == true
        return (isLive ? store.settings.liveEngine : store.settings.vodEngine) == .system
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if useSystemPlayer {
                SystemPlayerSurface(player: manager.player)
                    .ignoresSafeArea()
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
            } else {
                PlayerSurface(player: manager.player, gravity: fillScreen ? .resizeAspectFill : .resizeAspect, pipState: manager.pipState)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { revealControls() }
                if manager.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.4)
                }
                if controlsVisible {
                    controls
                        .zIndex(10)
                        .allowsHitTesting(true)
                }
                if showQuickZap {
                    QuickZapPanel(isPresented: $showQuickZap) { channel in
                        manager.play(store.playbackItem(for: channel))
                    }
                    .zIndex(20)
                }
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #endif
        .onAppear { revealControls() }
        #if os(tvOS)
        .onExitCommand {
            if showQuickZap { showQuickZap = false }
            else if controlsVisible { controlsVisible = false }
            else { manager.stop(); dismiss() }
        }
        #endif
        .onDisappear { hideTask?.cancel() }
        .alert("Wiedergabeproblem", isPresented: Binding(get: { manager.errorMessage != nil }, set: { if !$0 { manager.errorMessage = nil } })) {
            Button("Schließen") { manager.errorMessage = nil }
            Button("Erneut versuchen") {
                if let item = manager.currentItem { manager.play(item) }
            }
        } message: {
            Text(manager.errorMessage ?? "")
        }
    }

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
                VStack(alignment: .leading) {
                    Text(manager.currentItem?.title ?? "")
                        .font(.headline)
                        .lineLimit(1)
                    if let subtitle = manager.currentItem?.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Button { fillScreen.toggle() } label: {
                        Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left.rectangle" : "arrow.up.left.and.arrow.down.right.rectangle")
                            .font(.title3)
                            .padding(12)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel(fillScreen ? "Vollbildfüllung aus" : "Vollbildfüllung ein")
                    Menu {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                            Button("\(rate, format: .number)×") { manager.setRate(Float(rate)) }
                        }
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .font(.title3)
                            .padding(12)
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
                                .font(.title3)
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
                                .font(.title3)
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
                            .font(.title3)
                            .padding(12)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Sleep-Timer")
                    Button { showQuickZap.toggle() } label: {
                        Image(systemName: "bolt.fill")
                            .font(.title3)
                            .padding(12)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Quick Zap")
                    #if os(iOS)
                    if manager.pictureInPicturePossible {
                        Button { manager.togglePictureInPicture() } label: {
                            Image(systemName: "pip.enter")
                                .font(.title3)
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
            Spacer()
            VStack(spacing: 14) {
                if let recovery = manager.recoveryMessage {
                    Text(recovery)
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.orange.opacity(0.85), in: Capsule())
                }
                if store.settings.introSkipMode == "Button einblenden", manager.currentItem?.isLive == false, manager.duration > 0, manager.position < TimeInterval(90), manager.position < 10 {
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
                    Button { manager.seek(by: -15) } label: {
                        Image(systemName: "gobackward.15")
                            .font(.title)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
                    Button { manager.toggle() } label: {
                        Image(systemName: manager.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 42, weight: .bold))
                            .frame(width: 64, height: 64)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(manager.isPlaying ? "Wiedergabe pausieren" : "Wiedergabe fortsetzen")
                    Button { manager.seek(by: 30) } label: {
                        Image(systemName: "goforward.30")
                            .font(.title)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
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
                        ProgressView(value: min(max(manager.position / max(manager.duration, 1), 0), 1))
                            .tint(accent.primary)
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
        }
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled {
                await MainActor.run { controlsVisible = false }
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
                                    LogoImage(urlString: channel.logoURL, size: 38)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(channel.name)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                        if let now = store.nowNext(for: channel).now {
                                            Text(now.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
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
            .frame(width: 390)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.9))
        }
        .ignoresSafeArea()
        .transition(.move(edge: .trailing))
    }
}
