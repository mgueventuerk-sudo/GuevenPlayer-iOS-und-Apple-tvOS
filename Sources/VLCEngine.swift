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

#if canImport(TVVLCKit) || canImport(MobileVLCKit)
#if canImport(TVVLCKit)
import TVVLCKit
#else
import MobileVLCKit
#endif

@MainActor
final class VLCEngine: NSObject, VLCMediaPlayerDelegate {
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
    func stop() {
        mediaPlayer.delegate = nil
        mediaPlayer.stop()
        mediaPlayer.drawable = nil
    }
    func seek(to seconds: TimeInterval) { mediaPlayer.time = VLCTime(int: Int32(min(max(seconds, 0) * 1000, Double(Int32.max)))) }
    func setRate(_ rate: Float) { mediaPlayer.rate = rate }

    func selectAudio(id: String) { if let index = Int32(id) { mediaPlayer.currentAudioTrackIndex = index } }
    func selectSubtitle(id: String?) { mediaPlayer.currentVideoSubTitleIndex = id.flatMap { Int32($0) } ?? -1 }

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

#elseif canImport(KSPlayer)
import AVFoundation
import KSPlayer

/// KSPlayer-Variante (FFmpeg + Metal, GPL-3.0): gleiche Schnittstelle wie die VLC-Engine, Variante "KSPlayer"-IPA.
@MainActor
final class VLCEngine: NSObject, KSPlayerLayerDelegate {
    nonisolated static let isAvailable = true
    let view: UIView = {
        let v = UIView()
        v.backgroundColor = .black
        return v
    }()
    private var layer: KSPlayerLayer?
    private let onEvent: @Sendable (VLCEvent) -> Void
    private var lastTrackSignature = ""
    private var pendingStart: TimeInterval = 0
    private var rate: Float = 1

    init(onEvent: @escaping @Sendable (VLCEvent) -> Void) {
        self.onEvent = onEvent
        super.init()
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = nil
        KSOptions.isAutoPlay = true
    }

    func open(url: URL, headers: [String: String], startAt: TimeInterval, cacheMs: Int) {
        let options = KSOptions()
        options.isSecondOpen = false
        options.isAutoPlay = true
        options.preferredForwardBufferDuration = max(Double(cacheMs) / 1000, 1)
        var extra = headers
        if let ua = extra.first(where: { $0.key.lowercased() == "user-agent" }) {
            options.userAgent = ua.value
            extra.removeValue(forKey: ua.key)
        }
        if !extra.isEmpty { options.appendHeader(extra) }
        pendingStart = startAt > 1 ? startAt : 0
        let layer = KSPlayerLayer(url: url, options: options, delegate: self)
        self.layer = layer
        let playerView = layer.player.view
        playerView.translatesAutoresizingMaskIntoConstraints = false
        view.subviews.forEach { $0.removeFromSuperview() }
        view.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: view.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        layer.play()
    }

    func play() { layer?.play() }
    func pause() { layer?.pause() }
    func stop() {
        layer?.delegate = nil
        layer?.stop()
        layer = nil
        view.subviews.forEach { $0.removeFromSuperview() }
    }
    func seek(to seconds: TimeInterval) { layer?.seek(time: max(seconds, 0), autoPlay: true) }
    func setRate(_ rate: Float) {
        self.rate = rate
        layer?.player.playbackRate = rate
    }

    func selectAudio(id: String) {
        guard let layer, let trackID = Int32(id),
              let track = layer.player.tracks(mediaType: .audio).first(where: { $0.trackID == trackID }) else { return }
        layer.player.select(track: track)
    }

    func selectSubtitle(id: String?) {
        guard let layer else { return }
        guard let id, let trackID = Int32(id) else {
            layer.player.tracks(mediaType: .subtitle).forEach { $0.isEnabled = false }
            layer.select(subtitleInfo: nil)
            return
        }
        if let track = layer.player.tracks(mediaType: .subtitle).first(where: { $0.trackID == trackID }) {
            layer.player.select(track: track)
        }
    }

    // MARK: KSPlayerLayerDelegate

    func player(layer: KSPlayerLayer, state: KSPlayerState) {
        switch state {
        case .readyToPlay, .bufferFinished:
            onEvent(.buffering(false)); onEvent(.playing)
            if pendingStart > 0 { let t = pendingStart; pendingStart = 0; layer.seek(time: t, autoPlay: true) }
            if rate != 1 { layer.player.playbackRate = rate }
            publishTracks()
        case .buffering, .preparing, .initialized: onEvent(.buffering(true))
        case .paused: onEvent(.paused)
        case .playedToTheEnd: onEvent(.ended)
        case .error: onEvent(.failed)
        }
    }

    func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        onEvent(.time(position: max(currentTime, 0), duration: max(totalTime, 0)))
    }

    func player(layer: KSPlayerLayer, finish error: (any Error)?) {
        if error != nil { onEvent(.failed) }
    }

    func player(layer: KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval) {}

    private func publishTracks() {
        guard let layer else { return }
        let audio = layer.player.tracks(mediaType: .audio).map { TrackChoice(id: "\($0.trackID)", title: $0.name) }
        let subs = layer.player.tracks(mediaType: .subtitle).map { TrackChoice(id: "\($0.trackID)", title: $0.name) }
        let signature = "\(audio.map(\.id))|\(subs.map(\.id))"
        guard signature != lastTrackSignature else { return }
        lastTrackSignature = signature
        onEvent(.tracks(audio: audio, subtitles: subs))
    }
}

#else

/// Ohne VLCKit (Standard-Build): Engine nicht verfügbar, MKV/AVI zeigen die Fehlermeldung.
@MainActor
final class VLCEngine: NSObject {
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
