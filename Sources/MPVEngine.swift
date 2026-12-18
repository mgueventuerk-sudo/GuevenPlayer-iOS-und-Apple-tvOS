import Foundation
import UIKit

#if canImport(Libmpv)
import Libmpv

/// CAMetalLayer-Variante aus dem MPVKit-Demo: MoltenVK setzt drawableSize kurz auf 1x1 (Flackern) – das wird ignoriert.
private final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
}

/// Trägerview: hält den Metal-Layer in voller Größe.
private final class MPVHostView: UIView {
    let metalLayer = MPVMetalLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(metalLayer)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        metalLayer.frame = bounds
        metalLayer.contentsScale = window?.screen.nativeScale ?? 1
    }
}

/// Brücke vom mpv-Wakeup-Thread zum Hauptthread. Wird einmal übergeben und erst nach `mpv_terminate_destroy` freigegeben.
private final class MPVWakeBox: @unchecked Sendable {
    weak var engine: MPVEngine?
    func fire() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.engine?.drainEvents() }
        }
    }
}

/// C-Rückruf von libmpv, läuft auf dem mpv-Kernthread. Bewusst eine freie Funktion: Ein Closure innerhalb der
/// @MainActor-Klasse erbt die Hauptthread-Isolation und bricht hier mit SIGTRAP ab (dispatch_assert_queue).
private func mpvWakeup(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    Unmanaged<MPVWakeBox>.fromOpaque(raw).takeUnretainedValue().fire()
}

/// mpv (libmpv + FFmpeg über MPVKit, Metal/MoltenVK) als Zusatz-Engine: spielt MPEG-TS, MKV & Co. ohne Umpackung.
@MainActor
final class MPVEngine: NSObject, ExternalPlayerEngine {
    nonisolated static let isAvailable = true
    private let host = MPVHostView()
    var view: UIView { host }
    private let onEvent: @Sendable (VLCEvent) -> Void
    private var handle: OpaquePointer?
    private var wake: MPVWakeBox?
    private var metalLayerRef: MPVMetalLayer?   // stabile Adresse für die Option `wid`
    private var started = false
    private var position: TimeInterval = 0
    private var duration: TimeInterval = 0
    private var lastTrackSignature = ""

    init(onEvent: @escaping @Sendable (VLCEvent) -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    func open(url: URL, headers: [String: String], startAt: TimeInterval, cacheMs: Int) {
        guard handle == nil, let ctx = mpv_create() else { onEvent(.failed); return }
        metalLayerRef = host.metalLayer
        let seconds = max(Double(cacheMs) / 1000, 2)
        var extra: [String] = []
        for (key, value) in headers {
            switch key.lowercased() {
            case "user-agent": option(ctx, "user-agent", value)
            case "referer": option(ctx, "referrer", value)
            case DRMProps.clearKeyHeader.lowercased():
                // DASH-Demuxer: cenc_decryption_key, MP4: decryption_key (ffmpeg-Optionen, über mpv durchgereicht).
                option(ctx, "demuxer-lavf-o", "cenc_decryption_key=\(value),decryption_key=\(value)")
            default: extra.append("\(key): \(value)")
            }
        }
        if !extra.isEmpty { option(ctx, "http-header-fields", extra.joined(separator: ",")) }
        if mpv_set_option(ctx, "wid", MPV_FORMAT_INT64, &metalLayerRef) < 0 { mpv_terminate_destroy(ctx); onEvent(.failed); return }
        option(ctx, "vo", "gpu-next")
        option(ctx, "gpu-api", "vulkan")
        option(ctx, "gpu-context", "moltenvk")
        option(ctx, "hwdec", "videotoolbox")
        option(ctx, "video-rotate", "no")
        option(ctx, "cache", "yes")
        option(ctx, "cache-secs", String(Int(seconds)))
        option(ctx, "demuxer-readahead-secs", String(Int(seconds)))
        option(ctx, "network-timeout", "10")
        option(ctx, "keep-open", "no")
        if startAt > 1 { option(ctx, "start", String(Int(startAt))) }
        guard mpv_initialize(ctx) >= 0 else { mpv_terminate_destroy(ctx); onEvent(.failed); return }
        handle = ctx
        let box = MPVWakeBox()
        box.engine = self
        wake = box
        mpv_observe_property(ctx, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(ctx, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(ctx, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(ctx, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_set_wakeup_callback(ctx, mpvWakeup, Unmanaged.passRetained(box).toOpaque())
        onEvent(.buffering(true))
        run(["loadfile", url.absoluteString, "replace"])
    }

    func play() { setFlag("pause", false) }
    func pause() { setFlag("pause", true) }
    func seek(to seconds: TimeInterval) { run(["seek", String(max(seconds, 0)), "absolute"]) }
    func setRate(_ rate: Float) { if let handle { mpv_set_property_string(handle, "speed", String(rate)) } }
    func selectAudio(id: String) { if let handle { mpv_set_property_string(handle, "aid", id) } }
    func selectSubtitle(id: String?) { if let handle { mpv_set_property_string(handle, "sid", id ?? "no") } }
    var supportsDelay: Bool { true }
    func setAudioDelay(ms: Int) { if let handle { mpv_set_property_string(handle, "audio-delay", String(Double(ms) / 1000)) } }
    func setSubtitleDelay(ms: Int) { if let handle { mpv_set_property_string(handle, "sub-delay", String(Double(ms) / 1000)) } }

    /// `mpv_terminate_destroy` wartet auf mpv-Threads (wie bei VLC) und läuft darum nicht im Hauptthread.
    private static let teardownQueue = DispatchQueue(label: "guevenplayer.mpv.teardown", qos: .utility)
    private struct Teardown: @unchecked Sendable { let handle: OpaquePointer; let box: MPVWakeBox? }
    func stop() {
        guard let ctx = handle else { return }
        handle = nil
        let job = Teardown(handle: ctx, box: wake)
        wake = nil
        mpv_set_wakeup_callback(ctx, nil, nil)
        Self.teardownQueue.async {
            mpv_terminate_destroy(job.handle)
            if let box = job.box { Unmanaged.passUnretained(box).release() }   // Gegenstück zu passRetained
        }
    }

    // MARK: Ereignisse

    fileprivate func drainEvents() {
        while let ctx = handle, let event = mpv_wait_event(ctx, 0), event.pointee.event_id != MPV_EVENT_NONE {
            switch event.pointee.event_id {
            case MPV_EVENT_FILE_LOADED:
                publishTracks()
            case MPV_EVENT_PLAYBACK_RESTART:
                started = true
                onEvent(.buffering(false)); onEvent(.playing)
                publishTracks()
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { break }
                let reason = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason
                if reason == MPV_END_FILE_REASON_EOF { onEvent(.ended) }
                else if reason == MPV_END_FILE_REASON_ERROR { onEvent(.failed) }
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.pointee.data else { break }
                handleProperty(data.assumingMemoryBound(to: mpv_event_property.self).pointee)
            default: break
            }
        }
    }

    private func handleProperty(_ property: mpv_event_property) {
        guard property.format != MPV_FORMAT_NONE, let raw = property.data else { return }
        switch String(cString: property.name) {
        case "paused-for-cache": onEvent(.buffering(raw.load(as: Int32.self) != 0))
        case "pause": if started { onEvent(raw.load(as: Int32.self) != 0 ? .paused : .playing) }
        case "time-pos":
            position = raw.load(as: Double.self)
            onEvent(.time(position: max(position, 0), duration: max(duration, 0)))
        case "duration": duration = raw.load(as: Double.self)
        default: break
        }
    }

    private func publishTracks() {
        guard let ctx = handle, let count = text(ctx, "track-list/count").flatMap({ Int($0) }) else { return }
        var audio: [TrackChoice] = [], subs: [TrackChoice] = []
        for index in 0..<count {
            let base = "track-list/\(index)/"
            guard let type = text(ctx, base + "type"), let id = text(ctx, base + "id") else { continue }
            let title = text(ctx, base + "title") ?? text(ctx, base + "lang") ?? "Spur \(id)"
            if type == "audio" { audio.append(TrackChoice(id: id, title: title)) }
            else if type == "sub" { subs.append(TrackChoice(id: id, title: title)) }
        }
        let signature = "\(audio.map(\.id))|\(subs.map(\.id))"
        guard signature != lastTrackSignature else { return }
        lastTrackSignature = signature
        onEvent(.tracks(audio: audio, subtitles: subs))
    }

    // MARK: libmpv-Helfer

    private func option(_ ctx: OpaquePointer, _ name: String, _ value: String) {
        _ = mpv_set_option_string(ctx, name, value)
    }

    private func text(_ ctx: OpaquePointer, _ name: String) -> String? {
        guard let raw = mpv_get_property_string(ctx, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }

    private func setFlag(_ name: String, _ on: Bool) {
        guard let handle else { return }
        var value: Int32 = on ? 1 : 0
        mpv_set_property(handle, name, MPV_FORMAT_FLAG, &value)
    }

    private func run(_ args: [String]) {
        guard let handle else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { cargs.compactMap { $0 }.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        _ = mpv_command(handle, &cargs)
    }
}

#else

/// Ohne MPVKit-Paket (Standard-/Simulator-Build): Engine nicht verfügbar.
@MainActor
final class MPVEngine: NSObject, ExternalPlayerEngine {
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
