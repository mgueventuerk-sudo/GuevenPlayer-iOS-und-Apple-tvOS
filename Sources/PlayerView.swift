import Foundation
import AVKit
import AVFoundation
import SwiftUI
import Combine
import Network

struct PlayerView: View {
    @ObservedObject var manager: PlaybackManager
    @State private var progressTick = 0
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var seekHUDTask: Task<Void, Never>?
    @State private var seekHUDVisible = false
    @State private var fillScreen = false
    @State private var showQuickZap = false
    @State private var lastRemoteKey: RemoteKey?
    @State private var lastRemoteAt = Date.distantPast
    @State private var sidePanel: PlayerSidePanelKind?
    @State private var recordingChannel: Channel?
    @State private var previousChannelID: String?
    @State private var anchor = ReturnAnchor()
    @State private var anchorTask: Task<Void, Never>?
    @State private var lastTransportInteraction = Date.distantPast
    @State private var zapBanner: ZapBannerInfo?
    @State private var zapTask: Task<Void, Never>?
    @State private var showProblemDialog = false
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
                        Button { leavePlayer() } label: {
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
                    Button { surfaceSelect() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                        .buttonStyle(PlayerSurfaceButtonStyle())
                        .focused($transportFocus, equals: .surface)
                        .ignoresSafeArea()
                }
                #else
                Color.clear
                    .contentShape(Rectangle())
                    .allowsHitTesting(!controlsVisible)
                    .onTapGesture { surfaceSelect() }
                #endif
                if seekHUDVisible, !controlsVisible, manager.currentItem?.isLive == false {
                    VStack {
                        Spacer()
                        VStack(spacing: 10) {
                            Text("\(manager.position.clockText) / \(manager.duration.clockText)")
                                .font(.title2.weight(.semibold).monospacedDigit())
                            ProgressBar(fraction: min(max(manager.position / max(manager.duration, 1), 0), 1)).frame(height: 6)
                        }
                        .padding(.horizontal, 28).padding(.vertical, 18)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: 700)
                        .padding(.bottom, 80)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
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
                        // Nur Opacity + Translation: das Videobild darunter bleibt unberührt.
                        .transition(.opacity.combined(with: .offset(y: 28)))
                } else {
                    #if !os(tvOS)
                    VStack {
                        HStack {
                            Button { leavePlayer() } label: {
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
                if let message = manager.errorMessage, manager.currentItem?.isLive == true, !showProblemDialog {
                    problemCard(message)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .zIndex(8)
                }
                if showQuickZap {
                    QuickZapPanel(manager: manager, isPresented: $showQuickZap) { channel in
                        manager.play(store.playbackItem(for: channel))
                    }
                    .zIndex(20)
                }
                if let kind = sidePanel {
                    PlayerSidePanel(kind: kind, manager: manager, fillScreen: $fillScreen, anchorName: anchor.name(current: manager.currentItem?.id), returnToAnchor: returnToAnchor, switchTo: { sidePanel = $0 }) { sidePanel = nil }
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
            if useSystemPlayer { leavePlayer() }
            else if sidePanel != nil { sidePanel = nil }
            else if showQuickZap { showQuickZap = false }
            else if controlsVisible { controlsVisible = false }
            else { leavePlayer() }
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
            scheduleAnchor()
        }
        .onAppear { scheduleAnchor() }
        .appSheet(item: $recordingChannel) { channel in
            RecordingScheduleView(channel: channel)
                .environmentObject(store)
        }
        .onDisappear { anchorTask?.cancel(); hideTask?.cancel(); zapTask?.cancel(); bannerHideTask?.cancel(); seekHUDTask?.cancel() }
        .onChange(of: manager.errorMessage == nil) { _, cleared in if cleared { showProblemDialog = false } }
        .animation(.easeInOut(duration: 0.25), value: manager.errorMessage == nil)
        .motion(.smooth, value: controlsVisible)
        // Live: Fehler blockiert nicht (Hoch/Runter zappt weiter); der Dialog erscheint erst mit OK. Film/Serie: sofort.
        .alert("Wiedergabeproblem", isPresented: Binding(get: { manager.errorMessage != nil && (manager.currentItem?.isLive != true || showProblemDialog) },
                                                         set: { if !$0 { manager.errorMessage = nil; showProblemDialog = false } })) {
            Button("Schließen") { manager.errorMessage = nil; showProblemDialog = false }
            Button("Erneut versuchen") {
                if let item = manager.currentItem { manager.play(item) }
            }
            if manager.sourceLabels.count > 1 {
                Button("Andere Quelle") {
                    manager.errorMessage = nil
                    manager.selectVariant((manager.activeVariant + 1) % manager.sourceLabels.count)
                }
            }
            if manager.currentItem?.isLive == true {
                Button("Anderer Sender") {
                    manager.errorMessage = nil
                    showQuickZap = true
                }
            }
        } message: {
            Text(manager.errorMessage ?? "")
        }
    }


    /// OK auf der Bildfläche: bei einem Live-Fehler die Optionen, sonst die Bedienleiste.
    private func surfaceSelect() {
        if manager.currentItem?.isLive == true, manager.errorMessage != nil { showProblemDialog = true } else { revealControls() }
    }

    /// Nicht blockierende Fehlerkarte für Live-TV: Zappen bleibt möglich, OK öffnet die Optionen.
    private func problemCard(_ message: String) -> some View {
        VStack {
            HStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill").font(controlHeadline).foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sender nicht erreichbar").font(controlEpgTitleFont)
                    Text(message.components(separatedBy: "\n").first ?? message)
                        .font(controlBodyFont).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                    Text("OK: Optionen  ·  Hoch/Runter: anderer Sender").font(controlBodyFont).foregroundStyle(.white.opacity(0.6))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 36).padding(.vertical, 24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .padding(.top, 60)
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    /// UIKit-Press und SwiftUI-Move können dieselbe Taste doppelt melden; innerhalb von 150 ms zählt sie einmal.
    private func remoteKey(_ key: RemoteKey) {
        let now = Date()
        if key == lastRemoteKey, now.timeIntervalSince(lastRemoteAt) < 0.15 { return }
        lastRemoteKey = key
        lastRemoteAt = now
        guard !controlsVisible, !showQuickZap, sidePanel == nil else { return }
        switch key {
        case .select: surfaceSelect()
        case .left: handleMove(.left)
        case .right: handleMove(.right)
        case .up: handleMove(.up)
        case .down: handleMove(.down)
        }
    }

    private func handleMove(_ direction: RemoteKey) {
        guard manager.currentItem?.isLive == true else {
            switch direction {
            // Spulen ohne Leiste: jeder Tipp zählt sofort, der Fokus bleibt auf der Fläche (sonst wandert der nächste Tipp in die Leiste).
            case .left: manager.seek(by: -10); showSeekHUD()
            case .right: manager.seek(by: 10); showSeekHUD()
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
            try? await Task.sleep(nanoseconds: 300_000_000)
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

    /// Verlassen gewinnt immer: ein noch wartender Zap darf nach dem Stopp nichts mehr starten.
    private func leavePlayer() {
        zapTask?.cancel()
        bannerHideTask?.cancel()
        // Aus der Live-Vorschau geöffnet: Der Stream läuft in der Vorschau nahtlos weiter, ohne Stopp und Neuverbindung.
        if !manager.returnToPreviewIfPossible() { manager.stop() }
        dismiss()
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

    /// Läuft ein Live-Sender 3 s, gilt er als Ankerpunkt für „Zurück zu …“ im Mehr-Menü.
    private func scheduleAnchor() {
        anchorTask?.cancel()
        guard let item = manager.currentItem, item.isLive else { return }
        let id = item.id, name = item.title
        anchorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(ReturnAnchor.settleSeconds * 1_000_000_000))
            guard !Task.isCancelled, manager.currentItem?.id == id else { return }
            anchor.settled(id: id, name: name)
        }
    }

    private func returnToAnchor() {
        guard let id = anchor.target(current: manager.currentItem?.id), let channel = store.channel(withID: id) else { return }
        store.markChannelWatched(channel)
        manager.play(store.playbackItem(for: channel))
        sidePanel = nil
        revealControls()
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
            Button { leavePlayer() } label: { toolIcon("arrow.left") }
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
                LiveBadge(font: controlActionFont.weight(.bold), dotSize: 16)
            }
            if let end = manager.sleepTimerEnd {
                Label(end.formatted(date: .omitted, time: .shortened), systemImage: "moon.fill")
                    .font(.tvSmall)
                    .foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 12)
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened)).font(controlClockFont).tabularNumbers()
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
            if manager.upcomingEpisode != nil {
                PlayerTransportButton(systemImage: "forward.end.fill", label: "Nächste Folge", size: controlTransportSmall) {
                    manager.playNextEpisode()
                    revealControls()
                }
                .focused($transportFocus, equals: .nextEpisode)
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
                        Text(current.start.formatted(date: .omitted, time: .shortened)).tabularNumbers()
                        ProgressBar(fraction: now.timeIntervalSince(current.start) / max(current.end.timeIntervalSince(current.start), 1))
                            .frame(height: 6)
                        Text(current.end.formatted(date: .omitted, time: .shortened)).tabularNumbers()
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
                    Text(manager.position.clockText).tabularNumbers()
                    #if os(tvOS)
                    ProgressBar(fraction: min(max(manager.position / max(manager.duration, 1), 0), 1)).frame(height: 6)
                    #else
                    Slider(value: Binding(get: { manager.position }, set: { manager.seek(to: $0) }), in: 0...max(manager.duration, 1))
                        .tint(.white)
                    #endif
                    Text(manager.duration.clockText).tabularNumbers()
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

    private func showSeekHUD() {
        seekHUDVisible = true
        seekHUDTask?.cancel()
        seekHUDTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { await MainActor.run { seekHUDVisible = false } }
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

#if os(tvOS)
/// Unsichtbarer Vollbild-Button: kein Fokusrahmen, keine Skalierung.
private struct PlayerSurfaceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
#endif
