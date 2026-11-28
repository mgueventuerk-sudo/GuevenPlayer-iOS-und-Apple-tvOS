import Foundation

/// Abspielweg für eine Stream-Adresse. AVPlayer spielt weder rohes MPEG-TS über HTTP noch MKV/AVI.
enum StreamTransport: Equatable, Sendable {
    /// Adresse direkt an AVPlayer (HLS, MP4, MOV).
    case direct(URL)
    /// Rohes TS wird lokal in HLS-Segmente verpackt (LocalHLSProxy).
    case repackaged(URL)

    var label: String {
        switch self {
        case .direct: return "direkt"
        case .repackaged: return "HLS-Umpackung"
        }
    }
}

enum StreamPlan {
    static let unsupportedContainers: Set<String> = ["mkv", "avi", "wmv", "flv", "webm", "divx", "mpg", "mpeg", "rmvb"]
    static let nativeContainers: Set<String> = ["m3u8", "mp4", "m4v", "mov", "m4a", "mp3", "aac"]

    /// Reihenfolge der Versuche. Leer = Container nicht abspielbar.
    static func candidates(for url: URL, isLive: Bool) -> [StreamTransport] {
        let ext = url.pathExtension.lowercased()
        if nativeContainers.contains(ext) { return [.direct(url)] }
        if unsupportedContainers.contains(ext) { return [] }
        if ext == "ts" {
            guard isLive else { return [.direct(url)] }
            // Xtream: gleicher Sender als HLS-Liste zuerst (AVPlayer-tauglich), sonst Umpackung.
            if url.path.contains("/live/"), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.path = (parts.path as NSString).deletingPathExtension + ".m3u8"
                if let hls = parts.url { return [.direct(hls), .repackaged(url)] }
            }
            return [.repackaged(url), .direct(url)]
        }
        if isLive, ext.isEmpty { return [.repackaged(url), .direct(url)] }
        return [.direct(url)]
    }
}
