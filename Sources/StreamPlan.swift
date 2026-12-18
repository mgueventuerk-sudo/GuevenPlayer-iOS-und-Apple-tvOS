import Foundation

/// Abspielweg für eine Stream-Adresse. AVPlayer spielt weder rohes MPEG-TS über HTTP noch MKV/AVI.
enum StreamTransport: Equatable, Sendable {
    /// Adresse direkt an AVPlayer (HLS, MP4, MOV).
    case direct(URL)
    /// Rohes TS wird lokal in HLS-Segmente verpackt (LocalHLSProxy).
    case repackaged(URL)
    /// MKV/AVI & Co. über die VLC-Engine (nur, wenn VLCKit eingebunden ist).
    case vlc(URL)
    /// Dasselbe über KSPlayer (FFmpeg + Metal), falls im Build.
    case ksplayer(URL)
    /// Dasselbe über mpv (MPVKit: libmpv + FFmpeg, Metal), falls im Build.
    case mpv(URL)

    var label: String {
        switch self {
        case .direct: return "direkt"
        case .repackaged: return "HLS-Umpackung"
        case .vlc: return "VLC-Engine"
        case .ksplayer: return "KSPlayer-Engine"
        case .mpv: return "mpv-Engine"
        }
    }
}

/// Zusatz-Engines neben AVPlayer (Verfügbarkeit: VLCEngine.swift).
enum ExternalEngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case vlc, ksplayer, mpv
    var id: String { rawValue }
    var label: String {
        switch self {
        case .vlc: "VLC"
        case .ksplayer: "KSPlayer"
        case .mpv: "mpv"
        }
    }
}

enum StreamPlan {
    static let unsupportedContainers: Set<String> = ["mkv", "avi", "wmv", "flv", "webm", "divx", "mpg", "mpeg", "rmvb", "mpd"]
    static let nativeContainers: Set<String> = ["m3u8", "mp4", "m4v", "mov", "m4a", "mp3", "aac"]

    /// Von der App beim Start gesetzt (Einstellung + Verfügbarkeit, Reihenfolge = Versuche); in Tests standardmäßig leer.
    nonisolated(unsafe) static var externalEngines: [ExternalEngineKind] = []
    static var vlcAvailable: Bool { !externalEngines.isEmpty }

    private static func external(_ url: URL) -> [StreamTransport] {
        externalEngines.map {
            switch $0 {
            case .vlc: .vlc(url)
            case .ksplayer: .ksplayer(url)
            case .mpv: .mpv(url)
            }
        }
    }

    /// Letzter Ausweg bei Live-TS: die zweite Engine (VLC/KSPlayer), falls im Build vorhanden.
    private static func engineFallback(_ url: URL) -> [StreamTransport] { external(url) }

    /// Gewählte Zusatz-Engine für Live bzw. Film/Serie (Einstellung „Live-Player“ / „Film/Serien-Player“); nil = AVPlayer zuerst. Der Aufrufer setzt nur Engines, die im Build enthalten sind (StreamPlan bleibt ohne Engine-Dateien übersetzbar, siehe Tools/LogicCheck).
    nonisolated(unsafe) static var preferredEngine: ExternalEngineKind? = nil

    /// Reihenfolge der Versuche. Leer = Container nicht abspielbar. Eine gewählte Engine kommt zuerst, der übliche Weg bleibt als Rückfall.
    static func candidates(for url: URL, isLive: Bool) -> [StreamTransport] {
        let base = defaultCandidates(for: url, isLive: isLive)
        guard let kind = preferredEngine else { return base }
        let first: StreamTransport
        switch kind {
        case .vlc: first = .vlc(url)
        case .ksplayer: first = .ksplayer(url)
        case .mpv: first = .mpv(url)
        }
        return [first] + base.filter { $0 != first }
    }

    private static func defaultCandidates(for url: URL, isLive: Bool) -> [StreamTransport] {
        let ext = url.pathExtension.lowercased()
        if nativeContainers.contains(ext) { return [.direct(url)] + engineFallback(url) }  // Codec, den AVPlayer ablehnt → VLC/KSPlayer
        if unsupportedContainers.contains(ext) { return external(url) }
        if ext == "ts" {
            guard isLive else { return [.direct(url)] }
            // Xtream: gleicher Sender als HLS-Liste zuerst (AVPlayer-tauglich), sonst Umpackung.
            if url.path.contains("/live/"), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.path = (parts.path as NSString).deletingPathExtension + ".m3u8"
                if let hls = parts.url { return [.direct(hls), .repackaged(url)] + engineFallback(url) }
            }
            return [.repackaged(url), .direct(url)] + engineFallback(url)
        }
        if isLive, ext.isEmpty { return [.repackaged(url), .direct(url)] + engineFallback(url) }
        return [.direct(url)] + engineFallback(url)
    }
}
