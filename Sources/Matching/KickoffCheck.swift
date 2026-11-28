import Foundation

/// Kontrolle kurz vor Anstoß (Android: KickoffCheck). Reine Logik: Was meldet der Anbieter jetzt für den Sender?
/// Nennt die Sendung zur Anstoßzeit das Spiel → bestätigt (105). Nennt sie deutlich ein anderes Spiel oder „Kein Event“ → 30.
enum KickoffCheck {
    enum Verdict: Equatable, Sendable { case confirmed, otherMatch, unknown }

    static let confirmed = 105
    static let other = 30
    /// So lange vor Anstoß werden Event-/Sport-Gruppen neu abgefragt.
    static let groupsBefore: TimeInterval = 15 * 60
    static let recheck: TimeInterval = 10 * 60
    static let maxPerEvent = 3
    static let maxRequests = 9

    private static let noEvent = NSRegularExpression.make("\\b(no|kein|keine)\\s+events?\\b", ignoreCase: true)
    private static let pairing = NSRegularExpression.make("\\S\\s+(–|-|vs\\.?|v)\\s+\\S")

    static func verdict(event: SportEvent, programs: [EpgProgram]) -> Verdict {
        let kickoff = event.start
        let running = programs.filter { $0.start <= kickoff.addingTimeInterval(20 * 60) && $0.end > kickoff }
        if running.isEmpty { return .unknown }
        let home = SportMatching.teamTokens(event.homeTeam)
        let away = SportMatching.teamTokens(event.awayTeam)
        guard !home.isEmpty, !away.isEmpty else { return .unknown }
        var other = false
        for p in running {
            let text = [p.title, p.description].compactMap { $0 }.joined(separator: " ")
            let words = SearchText.words(text)
            let placeholder = noEvent.firstMatch(in: text) != nil
            if !placeholder, SportMatching.mentions(words, home), SportMatching.mentions(words, away) { return .confirmed }
            if placeholder || pairing.firstMatch(in: p.title) != nil { other = true }
        }
        return other ? .otherMatch : .unknown
    }

    /// Neuer Score nach Prüfung; nil = unverändert. Nur angezeigte, noch nicht bestätigte Treffer werden angefasst.
    static func adjusted(score: Int, verdict: Verdict) -> Int? {
        switch verdict {
        case .confirmed: return score == confirmed ? nil : confirmed
        case .otherMatch: return score > other ? other : nil
        case .unknown: return nil
        }
    }

    /// Kandidaten für die Abfrage: angezeigt (≥45), noch nicht bestätigt, höchstens 3, beste zuerst.
    static func candidates<T>(_ items: [(item: T, score: Int)]) -> [(item: T, score: Int)] {
        Array(items.filter { $0.score >= MatchSource.displayMin && $0.score < confirmed }
            .sorted { $0.score > $1.score }.prefix(maxPerEvent))
    }
}
