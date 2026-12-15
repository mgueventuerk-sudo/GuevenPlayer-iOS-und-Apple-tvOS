import Foundation

/// Eine Sendung mit Beginn (Android: EpgShow).
struct EpgShow: Sendable, Equatable {
    let title: String
    let start: Date
}

/// `hours` = Verschiebung, die das gespeicherte EPG auf die Zeiten des Anbieter-Kurz-EPG bringt; `agreeing` von `channels` Sendern stimmen darin überein.
struct EpgOffsetFinding: Sendable, Equatable {
    let hours: Int
    let channels: Int
    let agreeing: Int
}

/// Erkennt einen systematischen Zeitversatz ganzer Stunden zwischen XMLTV-Import und Kurz-EPG (`get_short_epg`) desselben Anbieters.
/// Nur erkennen und vorschlagen – ändert nichts selbst (Android: EpgOffsetDetector).
enum EpgOffsetDetector {
    static let minChannels = 5
    static let minShare = 0.7
    static let sampleChannels = 12
    static let windowSeconds: TimeInterval = 12 * 3600
    private static let wholeHourTolerance: TimeInterval = 5 * 60

    /// Je Sender höchstens eine Stimme: der ganzstündige Abstand, in dem die meisten gleichnamigen Sendungen liegen.
    static func vote(stored: [EpgShow], live: [EpgShow], maxHours: Int) -> Int? {
        let byTitle = Dictionary(grouping: stored, by: { normalize($0.title) }).filter { !$0.key.isEmpty }
        var counts: [Int: Int] = [:]
        for show in live {
            guard let candidates = byTitle[normalize(show.title)],
                  let nearest = candidates.min(by: { abs(show.start.timeIntervalSince($0.start)) < abs(show.start.timeIntervalSince($1.start)) }) else { continue }
            let delta = show.start.timeIntervalSince(nearest.start)
            let hours = Int((delta / 3600).rounded())
            if abs(delta - Double(hours) * 3600) <= wholeHourTolerance && abs(hours) <= maxHours { counts[hours, default: 0] += 1 }
        }
        // Bei Gleichstand der kleinere Wert, damit das Ergebnis deterministisch bleibt.
        return counts.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key
    }

    /// Aus den Stimmen (eine je Sender) einen Vorschlag; nil = nichts Auffälliges oder zu wenig Belege.
    static func suggest(votes: [Int]) -> EpgOffsetFinding? {
        guard votes.count >= minChannels else { return nil }
        var counts: [Int: Int] = [:]
        for v in votes { counts[v, default: 0] += 1 }
        guard let top = counts.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }) else { return nil }
        guard top.key != 0, Double(top.value) >= Double(votes.count) * minShare else { return nil }
        return EpgOffsetFinding(hours: top.key, channels: votes.count, agreeing: top.value)
    }

    private static func normalize(_ title: String) -> String {
        String(title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
