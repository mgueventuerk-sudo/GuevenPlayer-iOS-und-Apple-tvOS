import Foundation

/// Ergebnis des letzten Aufbaus von „Alle Zugänge“ (Android `CombinedStats`) für die Karte „Automatische Zuordnung“.
struct CombinedStats: Equatable, Sendable {
    var accounts = 0
    var channels = 0
    var movies = 0
    var series = 0
    var identified = 0
    var refused = 0
    var merged = 0
    var confirmed = 0
    var catalogSize = 0
    var sources = 0
    var at = Date.distantPast

    /// Kurzfassung wie `matchSummary` auf Android.
    var summary: String {
        func n(_ v: Int) -> String { v.formatted(.number.locale(Locale(identifier: "de_DE"))) }
        return "\(n(channels)) Sender, \(n(movies)) Filme, \(n(series)) Serien · "
            + "\(n(identified)) von \(n(sources)) Senderquellen im Katalog erkannt · "
            + "\(n(refused)) Verwechslungen verhindert · Katalog \(n(catalogSize)) Sender"
    }

    static let idleText = "Senderkatalog, EPG-ID, Name und laufendes Programm werden verglichen"

    /// Fußzeile: Stand des Senderkatalogs.
    static func catalogLine(_ lastUpdate: Date?) -> String {
        guard let lastUpdate else { return "Stand: mitgelieferter Katalog." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM.yyyy"
        return "Zuletzt abgeglichen: \(f.string(from: lastUpdate))."
    }
}

/// Thread-sicher: der Aufbau läuft im Hintergrund, die Einstellungen lesen von der Oberfläche.
enum CombinedStatsBox {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: CombinedStats?

    static var latest: CombinedStats? { lock.lock(); defer { lock.unlock() }; return value }

    static func update(_ change: (inout CombinedStats) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var s = value ?? CombinedStats()
        change(&s)
        s.at = Date()
        value = s
    }
}
