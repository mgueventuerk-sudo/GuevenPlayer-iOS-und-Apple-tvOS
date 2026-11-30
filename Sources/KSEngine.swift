import Foundation
import UIKit

#if canImport(KSPlayer)
import AVFoundation
import KSPlayer

/// KSPlayer (FFmpeg + Metal, GPL-3.0) als dritte Engine neben AVPlayer und VLC.
@MainActor
final class KSEngine: NSObject, KSPlayerLayerDelegate, ExternalPlayerEngine {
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
        @unknown default: break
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

/// Ohne KSPlayer-Paket (Standard-/Simulator-Build): Engine nicht verfügbar.
@MainActor
final class KSEngine: NSObject, ExternalPlayerEngine {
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
