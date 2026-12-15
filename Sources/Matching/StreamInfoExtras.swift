import Foundation

/// Zusatzzeilen der Streaminfo wie auf Android: laufende Quelle und Player-Engine (rein, ohne Gerät testbar).
enum StreamInfoExtras {
    /// „2 von 3 · Zugang Nord“; nil bei nur einer Quelle.
    static func source(index: Int, count: Int, name: String?) -> (String, String)? {
        guard count >= 2, (0..<count).contains(index) else { return nil }
        let base = "\(index + 1) von \(count)"
        guard let name, !name.isEmpty else { return ("Quelle", base) }
        return ("Quelle", "\(base) · \(name)")
    }

    /// Anzeigename der laufenden Engine aus dem Typnamen; nil = AVPlayer.
    static func engineName(typeName: String?) -> String {
        switch typeName {
        case "VLCEngine": "VLC"
        case "MPVEngine": "mpv"
        case "KSEngine": "KSPlayer"
        case .some: "Zusatz-Engine"
        case nil: "AVPlayer"
        }
    }
}
