import Foundation
import AVKit
import AVFoundation
import SwiftUI
import Combine
import Network

enum PlayerSidePanelKind { case more, sources, info, audio }

/// Seitenpanel im Player wie auf Android: „Mehr“ (Engine, Bildformat, Quelle, Streaminfo …), Quellenwahl, Streaminfo, Ton & Untertitel.
struct PlayerSidePanel: View {
    @EnvironmentObject private var store: AppStore
    let kind: PlayerSidePanelKind
    @ObservedObject var manager: PlaybackManager
    @Binding var fillScreen: Bool
    var anchorName: String? = nil
    var returnToAnchor: () -> Void = {}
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
            if manager.currentItem?.isLive == true, let channel = store.channels.first(where: { $0.id == manager.currentItem?.id }) {
                let isFavorite = channel.favorite || store.favoriteKeys.contains(channel.id)
                row(isFavorite ? "heart.slash" : "heart.fill", isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen") {
                    store.toggleFavorite(channel: channel)
                }
            }
            sectionTitle("Bild & Ton")
            row("cpu", "Player-Engine: \(manager.vlcEngine != nil ? "VLC" : "AVPlayer") · \(manager.transportLabel ?? "Standard")", enabled: false) {}
            row("square.stack.3d.up", "Bildformat: \(fillScreen ? "Füllen" : "Anpassen (Standard)")") { fillScreen.toggle() }
            if manager.vlcEngine?.supportsDelay == true {
                row("clock", "Ton-Versatz: \(DelayKind.audio.label(manager.audioDelayMs))") { manager.cycleDelay(.audio) }
                row("captions.bubble", "Untertitel-Versatz: \(DelayKind.subtitle.label(manager.subtitleDelayMs))") { manager.cycleDelay(.subtitle) }
            } else {
                row("clock", "Ton-/Untertitel-Versatz (nur mit VLC oder mpv)", enabled: false) {}
            }
            if let anchorName {
                row("arrow.uturn.backward", "Zurück zu \(anchorName)") { returnToAnchor() }
            }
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
        let windowChannels = Self.window(store.quickZapChannels(current: currentID), around: currentID)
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
