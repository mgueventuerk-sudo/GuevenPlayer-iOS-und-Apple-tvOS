import Foundation

/// Wann das EPG von selbst neu geladen wird (Port von EpgSchedule.kt; reine Logik).
/// - Kein EPG: höchstens alle 12 h ein Versuch.
/// - EPG vorhanden: nach 24 h veraltet; ist die Quelle ausgefallen, frühestens nach 6 h erneut.
enum EpgSchedule {
    static let hour: TimeInterval = 3600
    static let retryEmpty = 12 * hour
    static let maxAge = 24 * hour
    static let retryFailed = 6 * hour
    /// Version des EPG-Imports; erhöhen, wenn neue Importe andere Daten liefern.
    static let format = 2

    static func shouldLoad(hasPrograms: Bool, lastAttempt: Date?, lastSuccess: Date?, now: Date, attemptedFormat: Int = format) -> Bool {
        if hasPrograms && attemptedFormat < format { return true }
        let sinceAttempt = lastAttempt.map { now.timeIntervalSince($0) } ?? .infinity
        if !hasPrograms { return sinceAttempt > retryEmpty }
        // Ohne gespeicherten Erfolgszeitpunkt zählt der letzte Versuch.
        let success = lastSuccess ?? lastAttempt
        let sinceSuccess = success.map { now.timeIntervalSince($0) } ?? .infinity
        return sinceSuccess > maxAge && sinceAttempt > retryFailed
    }
}

/// Vom Nutzer gewählte Programmdaten je Sender (Sender-ID → EPG-Schlüssel des gewählten Senders; Port von EpgOverrides.kt).
struct EpgOverrides {
    struct Entry: Equatable { var key: String; var original: String }

    private let defaults: UserDefaults
    private let prefix = "epg_override."

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func get(_ channelID: String) -> Entry? { defaults.string(forKey: prefix + channelID).flatMap(Self.parse) }

    func set(_ channelID: String, _ entry: Entry) { defaults.set("\(entry.key)\n\(entry.original)", forKey: prefix + channelID) }

    func clear(_ channelID: String) { defaults.removeObject(forKey: prefix + channelID) }

    static func parse(_ raw: String) -> Entry? {
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        return Entry(key: String(parts[0]), original: String(parts[1]))
    }
}

/// Warum zu einem Sender keine Sendung zu sehen ist (Port von EpgGap.kt).
func epgGapText(loadFailed: Bool, short: Bool = false) -> String {
    switch (loadFailed, short) {
    case (true, true): return "Programm nicht ladbar – neuer Versuch folgt"
    case (true, false): return "Das Programm konnte gerade nicht geladen werden. Prüfe die Verbindung und wähle den Sender danach erneut."
    case (false, true): return "Keine Programmdaten – im Menü lassen sich andere wählen"
    case (false, false): return "Der Anbieter liefert für diesen Sender keine Programmdaten. Beim Ansehen kannst du im Menü die eines ähnlichen Senders wählen."
    }
}
