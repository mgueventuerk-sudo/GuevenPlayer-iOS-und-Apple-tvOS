import Foundation

/// Ton- bzw. Untertitel-Versatz in festen Stufen (Android: AudioDelay/SubtitleDelay). Positiv = später, negativ = früher.
enum DelayKind: String, Sendable {
    case audio, subtitle

    var presets: [Int] {
        switch self {
        case .audio: [-1000, -500, -300, -200, -100, -50, 0, 50, 100, 200, 300, 500, 1000]
        case .subtitle: [-5000, -2000, -1000, -500, -250, -100, 0, 100, 250, 500, 1000, 2000, 5000]
        }
    }

    func label(_ ms: Int) -> String {
        let noun = self == .audio ? "Ton" : "Untertitel"
        if ms == 0 { return "Aus (0 ms)" }
        return ms > 0 ? "\(noun) später (+\(ms) ms)" : "\(noun) früher (\(ms) ms)"
    }

    /// Gemerkter Wert → Stufe; alles außerhalb der Stufen (Datenmüll, neuere Version) ergibt nil.
    func parse(_ value: String?) -> Int? { value.flatMap(Int.init).flatMap { presets.contains($0) ? $0 : nil } }

    /// Nächste Stufe, nach der letzten wieder die erste.
    func next(after ms: Int) -> Int {
        guard let index = presets.firstIndex(of: ms) else { return 0 }
        return presets[(index + 1) % presets.count]
    }
}

/// Gewählter Versatz je Sender, Serie oder Film (Schlüssel = `contentKey`), auf dem Gerät gemerkt.
final class DelayMemory: @unchecked Sendable {
    private let defaults: UserDefaults
    let kind: DelayKind

    init(kind: DelayKind, defaults: UserDefaults = .standard) { self.kind = kind; self.defaults = defaults }

    private func storageKey(_ key: String) -> String { "delay.\(kind.rawValue)." + key }

    /// Gemerkter Versatz; nil = nichts gemerkt oder unlesbar (dann gilt 0).
    func get(_ key: String) -> Int? { kind.parse(defaults.string(forKey: storageKey(key))) }

    /// 0 löscht den Eintrag: ohne Versatz soll nichts liegen bleiben.
    func save(_ key: String, ms: Int) {
        if ms == 0 { defaults.removeObject(forKey: storageKey(key)) } else { defaults.set(String(ms), forKey: storageKey(key)) }
    }
}

/// Sicherung der gemerkten Ton-/Untertitel-Versätze (Schlüssel „delay.…“ in UserDefaults).
enum DelayBackup {
    static let prefix = "delay."
    static let maxEntries = 10_000

    static func snapshot(_ defaults: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in defaults where key.hasPrefix(prefix) {
            if let text = value as? String, Int(text) != nil { out[key] = text }
            if out.count >= maxEntries { break }
        }
        return out
    }

    /// Nur gültige Schlüssel und ganzzahlige Werte; alte Versätze werden ersetzt.
    static func restore(_ entries: [String: String], into defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
        for (key, value) in entries.prefix(maxEntries) where key.hasPrefix(prefix) && Int(value) != nil {
            defaults.set(value, forKey: key)
        }
    }
}
