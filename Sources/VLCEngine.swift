import Foundation
import UIKit
import SwiftUI

/// Ereignisse der VLC-Engine für MKV/AVI & Co. (Android: libVLC-Weg). Gleiche Schnittstelle mit und ohne VLCKit,
/// damit der Rest der App nicht vom Paket abhängt.
enum VLCEvent {
    case playing
    case paused
    case buffering(Bool)
    case ended
    case failed
    case time(position: TimeInterval, duration: TimeInterval)
    case tracks(audio: [TrackChoice], subtitles: [TrackChoice])
}


/// Gemeinsame Schnittstelle der Zusatz-Engines (VLC, KSPlayer, mpv); AVPlayer bleibt die Standard-Engine.
@MainActor
protocol ExternalPlayerEngine: AnyObject {
    var view: UIView { get }
    func open(url: URL, headers: [String: String], startAt: TimeInterval, cacheMs: Int)
    func play()
    func pause()
    func stop()
    func seek(to seconds: TimeInterval)
    func setRate(_ rate: Float)
    func selectAudio(id: String)
    func selectSubtitle(id: String?)
    /// Nur VLC und mpv können Ton bzw. Untertitel verschieben.
    var supportsDelay: Bool { get }
    func setAudioDelay(ms: Int)
    func setSubtitleDelay(ms: Int)
}

extension ExternalPlayerEngine {
    var supportsDelay: Bool { false }
    func setAudioDelay(ms: Int) {}
    func setSubtitleDelay(ms: Int) {}
}

extension ExternalEngineKind {
    nonisolated var isAvailable: Bool {
        switch self {
        case .vlc: VLCEngine.isAvailable
        case .ksplayer: KSEngine.isAvailable
        case .mpv: MPVEngine.isAvailable
        }
    }
}

/// Auswahl in den Einstellungen: Automatisch = VLC zuerst, bei Fehler KSPlayer, dann mpv.
enum ExternalEnginePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, vlc, ksplayer, mpv
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Automatisch (" + order.map { $0 == .vlc ? "VLC" : $0 == .ksplayer ? "KSPlayer" : "mpv" }.joined(separator: ", ") + ")"
        case .vlc: "Nur VLC"
        case .ksplayer: "Nur KSPlayer"
        case .mpv: "Nur mpv"
        }
    }
    /// Verfügbare Engines in Versuchsreihenfolge.
    nonisolated var order: [ExternalEngineKind] {
        let wanted: [ExternalEngineKind]
        switch self {
        case .auto: wanted = [.vlc, .ksplayer, .mpv]
        case .vlc: wanted = [.vlc]
        case .ksplayer: wanted = [.ksplayer]
        case .mpv: wanted = [.mpv]
        }
        return wanted.filter(\.isAvailable)
    }
}

#if canImport(TVVLCKit) || canImport(MobileVLCKit)
#if canImport(TVVLCKit)
import TVVLCKit
#else
import MobileVLCKit
#endif

@MainActor
final class VLCEngine: NSObject, VLCMediaPlayerDelegate, ExternalPlayerEngine {
    nonisolated static let isAvailable = true
    let view: UIView = {
        let v = UIView()
        v.backgroundColor = .black
        return v
    }()
    private let mediaPlayer = VLCMediaPlayer()
    private let onEvent: @Sendable (VLCEvent) -> Void
    private var duration: TimeInterval = 0
    private var lastTrackSignature = ""

    init(onEvent: @escaping @Sendable (VLCEvent) -> Void) {
        self.onEvent = onEvent
        super.init()
        mediaPlayer.delegate = self
        mediaPlayer.drawable = view
    }

    func open(url: URL, headers: [String: String], startAt: TimeInterval, cacheMs: Int) {
        let media = VLCMedia(url: url)
        var options: [String: Any] = ["network-caching": cacheMs]
        if let ua = headers.first(where: { $0.key.lowercased() == "user-agent" })?.value { options["http-user-agent"] = ua }
        if let ref = headers.first(where: { $0.key.lowercased() == "referer" })?.value { options["http-referrer"] = ref }
        media.addOptions(options)
        mediaPlayer.media = media
        mediaPlayer.play()
        if startAt > 1 { mediaPlayer.time = VLCTime(int: Int32(min(startAt * 1000, Double(Int32.max)))) }
    }

    func play() { mediaPlayer.play() }
    func pause() { if mediaPlayer.isPlaying { mediaPlayer.pause() } }
    /// `libvlc_media_player_destroy` (beim Freigeben) und `stop()` warten auf VLC-Threads und blockierten den Hauptthread bis 15 s (Watchdog-Neustart).
    /// Darum hält ein Hintergrund-Block die letzte Referenz: Beenden und Zerstören laufen dort, nicht im Hauptthread.
    private static let teardownQueue = DispatchQueue(label: "guevenplayer.vlc.teardown", qos: .utility)
    func stop() {
        mediaPlayer.delegate = nil
        mediaPlayer.drawable = nil
        nonisolated(unsafe) let player = mediaPlayer
        Self.teardownQueue.async { player.stop() }
    }
    func seek(to seconds: TimeInterval) { mediaPlayer.time = VLCTime(int: Int32(min(max(seconds, 0) * 1000, Double(Int32.max)))) }
    func setRate(_ rate: Float) { mediaPlayer.rate = rate }

    func selectAudio(id: String) { if let index = Int32(id) { mediaPlayer.currentAudioTrackIndex = index } }
    func selectSubtitle(id: String?) { mediaPlayer.currentVideoSubTitleIndex = id.flatMap { Int32($0) } ?? -1 }
    var supportsDelay: Bool { true }
    /// VLC rechnet in Mikrosekunden und setzt den Ton-Versatz bei jedem neuen Medium zurück: Der Player setzt ihn beim Start erneut.
    func setAudioDelay(ms: Int) { mediaPlayer.currentAudioPlaybackDelay = ms * 1000 }
    func setSubtitleDelay(ms: Int) { mediaPlayer.currentVideoSubTitleDelay = ms * 1000 }

    // MARK: VLCMediaPlayerDelegate

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        MainActor.assumeIsolated { handleState() }
    }

    private func handleState() {
        switch mediaPlayer.state {
        case .playing: onEvent(.buffering(false)); onEvent(.playing); publishTracks()
        case .paused: onEvent(.paused)
        case .buffering, .opening: onEvent(.buffering(true))
        case .ended: onEvent(.ended)
        case .error: onEvent(.failed)
        default: break
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        MainActor.assumeIsolated { handleTime() }
    }

    private func handleTime() {
        let position = TimeInterval(mediaPlayer.time.intValue) / 1000
        let length = TimeInterval(mediaPlayer.media?.length.intValue ?? 0) / 1000
        onEvent(.time(position: max(position, 0), duration: max(length, 0)))
        if mediaPlayer.isPlaying { onEvent(.buffering(false)) }
    }

    private func publishTracks() {
        let audioNames = (mediaPlayer.audioTrackNames as? [String]) ?? []
        let audioIDs = (mediaPlayer.audioTrackIndexes as? [NSNumber]) ?? []
        let subNames = (mediaPlayer.videoSubTitlesNames as? [String]) ?? []
        let subIDs = (mediaPlayer.videoSubTitlesIndexes as? [NSNumber]) ?? []
        let audio = zip(audioIDs, audioNames).filter { $0.0.intValue >= 0 }.map { TrackChoice(id: "\($0.0)", title: $0.1) }
        let subs = zip(subIDs, subNames).filter { $0.0.intValue >= 0 }.map { TrackChoice(id: "\($0.0)", title: $0.1) }
        let signature = "\(audio.map(\.id))|\(subs.map(\.id))"
        guard signature != lastTrackSignature else { return }
        lastTrackSignature = signature
        onEvent(.tracks(audio: audio, subtitles: subs))
    }
}

#else

/// Ohne VLCKit (Standard-Build): Engine nicht verfügbar, MKV/AVI zeigen die Fehlermeldung.
@MainActor
final class VLCEngine: NSObject, ExternalPlayerEngine {
    nonisolated static let isAvailable = false
    let view = UIView()
    init(onEvent: @escaping @Sendable (VLCEvent) -> Void) { super.init() }
    func open(url: URL, headers: [String: String], startAt: TimeInterval, cacheMs: Int) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(to seconds: TimeInterval) {}
    func setRate(_ rate: Float) {}
    func selectAudio(id: String) {}
    func selectSubtitle(id: String?) {}
}

#endif

@MainActor
struct VLCSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
