import Foundation

/// Verbindungen eines Zugangs laut Anbieter (Port von ConnectionStatus.kt): `active` von `max` Streams belegt, 0 = unbegrenzt.
struct ConnectionStatus: Equatable, Sendable {
    var active: Int
    var max: Int
    var expiresAt: Date?

    init(active: Int, max: Int, expiresAt: Date? = nil) {
        self.active = Swift.max(0, active)
        self.max = max
        self.expiresAt = expiresAt
    }

    /// nil, solange der Anbieter keine Verbindungszahl gemeldet hat.
    init?(account: PlaylistAccount) {
        guard let max = account.maxConnections else { return nil }
        self.init(active: account.activeConnections ?? 0, max: max, expiresAt: account.expiresAt)
    }

    var inUse: Bool { active > 0 }
    var full: Bool { max >= 1 && max <= active }
    var label: String { max > 0 ? "\(active)/\(max)" : "\(active)/∞" }

    var description: String {
        switch true {
        case max <= 0: return "\(active) \(Self.word(active)) aktiv"
        case active == 0: return "Frei – 0 von \(max) \(Self.word(max)) belegt"
        case full: return "In Nutzung – \(active) von \(max) \(Self.word(max)) belegt (voll)"
        default: return "In Nutzung – \(active) von \(max) \(Self.word(max)) belegt"
        }
    }

    private static func word(_ n: Int) -> String { n == 1 ? "Verbindung" : "Verbindungen" }

    struct Notice: Equatable, Sendable { var text: String; var warning: Bool; var expired: Bool }

    /// „Abo bis 12.11.2026“, gelb ab 7 Tage vorher, rot wenn abgelaufen.
    func subscriptionNotice(now: Date, calendar: Calendar = .current) -> Notice? {
        guard let end = expiresAt else { return nil }
        let days = Int(((end.timeIntervalSince(now)) / 86_400).rounded(.down))
        switch true {
        case end <= now: return Notice(text: "Abo abgelaufen", warning: false, expired: true)
        case days == 0: return Notice(text: "Abo läuft heute ab", warning: true, expired: false)
        case days < 7: return Notice(text: "Abo läuft in \(days) \(days == 1 ? "Tag" : "Tagen") ab", warning: true, expired: false)
        default: return Notice(text: "Abo bis \(Self.date(end))", warning: false, expired: false)
        }
    }

    /// Genauere Meldung bei „Zugriff verweigert“ (401/403); `usedHere` = dieses Gerät hat den Zugang gerade selbst genutzt.
    func accessDeniedReason(now: Date, usedHere: Bool = false) -> String? {
        if let end = expiresAt, end <= now { return "Zugriff verweigert – das Abo ist am \(Self.date(end)) abgelaufen." }
        if full && usedHere {
            return "Der Anbieter hat deine vorige Verbindung noch nicht freigegeben. Bitte ein paar Sekunden warten und erneut versuchen."
        }
        if full {
            return "Zugriff verweigert – \(max == 1 ? "die einzige Verbindung dieses Zugangs ist" : "alle \(max) Verbindungen dieses Zugangs sind") belegt. Auf einem anderen Gerät die Wiedergabe beenden und erneut versuchen."
        }
        return nil
    }

    private static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE"); f.dateFormat = "dd.MM.yyyy"
        return f.string(from: d)
    }
}

/// Abfrage-Takt der Verbindungsanzeige (Port von ConnectionMonitor.backoffMs/refreshOne): 15 s Mindestabstand,
/// nach Fehlschlägen 30 s, 1, 2, 4, höchstens 5 min.
struct ConnectionBackoff {
    static let minInterval: TimeInterval = 15
    static let poll: TimeInterval = 30
    static let maxBackoff: TimeInterval = 300
    private static let maxDoublings = 4

    private var lastFetch: [UUID: Date] = [:]
    private var failures: [UUID: Int] = [:]

    static func interval(failures: Int) -> TimeInterval {
        guard failures > 0 else { return minInterval }
        return min(poll * Double(1 << min(failures - 1, maxDoublings)), maxBackoff)
    }

    /// Darf jetzt abgefragt werden? Markiert die Abfrage dabei als gestartet.
    mutating func shouldFetch(_ id: UUID, now: Date, force: Bool = false) -> Bool {
        if !force, let last = lastFetch[id], now.timeIntervalSince(last) < Self.interval(failures: failures[id] ?? 0) { return false }
        lastFetch[id] = now
        return true
    }

    mutating func record(_ id: UUID, success: Bool) {
        if success { failures[id] = nil } else { failures[id, default: 0] += 1 }
    }
}
