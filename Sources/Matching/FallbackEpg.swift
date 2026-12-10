import Foundation

/// Öffentliche XMLTV-Ersatzquelle für Sender ohne Programm (Android: FallbackEpgGate / EpgImporter.importFallback).
enum FallbackEpg {
    /// Ersatzquelle, solange weniger als 95 % der Sender Programm haben (Android: 60 %); das 24-h-Gate begrenzt die Downloads.
    static let threshold = 0.95
    static let base = "https://epgshare01.online/epgshare01"
    static let minInterval: TimeInterval = 24 * 3600
    static let noMatchPause: TimeInterval = 7 * 24 * 3600

    /// Quelle nach Region/Sprache: DE/AT/CH → DE1, GB/IE → UK1, FR, IT, sonst US1.
    static func sourceURL(country: String, language: String) -> String {
        let c = country.uppercased(), l = language.lowercased()
        let code: String
        switch true {
        case ["DE", "AT", "CH"].contains(c) || l == "de": code = "DE1"
        case c == "GB" || c == "IE": code = "UK1"
        case c == "FR" || l == "fr": code = "FR1"
        case c == "IT" || l == "it": code = "IT1"
        default: code = "US1"
        }
        return "\(base)/epg_ripper_\(code).xml.gz"
    }

    /// Reihenfolge-unabhängiger Fingerabdruck (FNV-1a über die sortierten IDs).
    static func signature(_ ids: [String]) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for id in ids.sorted() { for b in id.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }; h = (h ^ 0x1F) &* 1099511628211 }
        return h
    }

    /// Sender (id → Name) ↔ XMLTV-Kanal (id → Anzeigename) über bereinigte Namen. Nur eindeutige Treffer.
    static func match(unmatched: [(id: String, name: String)], xmltv: [String: String]) -> [String: String] {
        var byName: [String: String?] = [:]
        for (key, display) in xmltv {
            let n = NameNormalizer.normalize(display)
            guard !n.isEmpty else { continue }
            if byName[n] != nil { byName[n] = .some(nil) } else { byName[n] = key }
        }
        var out: [String: String] = [:]
        for c in unmatched {
            let n = NameNormalizer.normalize(c.name)
            if let hit = byName[n], let key = hit { out[c.id] = key }
        }
        return out
    }
}

/// Drosselung: höchstens alle 24 h; ohne Treffer 7 Tage; geänderte Menge fehlender Sender erlaubt sofort.
struct FallbackEpgGate {
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ account: String, _ part: String) -> String { "epgfallback.\(account).\(part)" }

    func allowed(account: String, signature: UInt64, now: Date) -> Bool {
        guard let last = defaults.object(forKey: key(account, "tried")) as? Double else { return true }
        guard (defaults.object(forKey: key(account, "sig")) as? String) == String(signature) else { return true }
        let hits = defaults.object(forKey: key(account, "hits")) as? Int
        let pause = hits == 0 ? FallbackEpg.noMatchPause : FallbackEpg.minInterval
        return now.timeIntervalSince1970 - last > pause
    }

    /// matched == nil: Quelle nicht erreichbar → nur die 24-Stunden-Pause.
    func record(account: String, signature: UInt64, now: Date, matched: Int?) {
        defaults.set(now.timeIntervalSince1970, forKey: key(account, "tried"))
        defaults.set(String(signature), forKey: key(account, "sig"))
        defaults.set(matched ?? -1, forKey: key(account, "hits"))
    }
}
