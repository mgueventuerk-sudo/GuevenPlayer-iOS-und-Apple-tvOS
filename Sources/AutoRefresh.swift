import Foundation

/// Zeitplan der automatischen Zugangs-Aktualisierung („alle N Tage“): rein, damit testbar.
enum AutoRefreshSchedule {
    /// Prüftakt, solange die App läuft (tvOS-Apps laufen oft tagelang im Vordergrund, ohne Szenenwechsel).
    static let tick: TimeInterval = 30 * 60
    /// Nach einem Fehlschlag frühestens nach dieser Pause erneut (kein Dauerfeuer bei fehlendem Netz).
    static let retryAfterFailure: TimeInterval = 3600
    /// Läuft gerade Wiedergabe, wartet die Aktualisierung, bis sie so lange überfällig ist.
    static let playbackGrace: TimeInterval = 86_400

    static func isDue(days: Int, lastUpdated: Date?, now: Date) -> Bool {
        days > 0 && now.timeIntervalSince(lastUpdated ?? .distantPast) >= TimeInterval(days) * 86_400
    }

    static func retryAllowed(lastAttempt: Date?, now: Date) -> Bool {
        lastAttempt.map { now.timeIntervalSince($0) >= retryAfterFailure } ?? true
    }

    /// Während der Wiedergabe nicht stören (Import belastet CPU und Netz), außer die Aktualisierung ist stark überfällig.
    static func mayRun(days: Int, lastUpdated: Date?, now: Date, playbackActive: Bool) -> Bool {
        guard playbackActive else { return true }
        let overdue = now.timeIntervalSince(lastUpdated ?? .distantPast) - TimeInterval(days) * 86_400
        return overdue >= playbackGrace
    }
}
