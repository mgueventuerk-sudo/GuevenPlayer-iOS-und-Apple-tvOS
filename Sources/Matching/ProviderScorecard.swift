import Foundation

/// Bewertung je Zugang: Wie oft lief der Anbieter sauber, wie oft hing oder scheiterte er – und hielt er, was er als „4K“ anpreist?
/// Nur Zähler je Zugangs-ID, keine Adressen oder Namen (Android: ProviderScorecard). Schwellen sind geschätzt, nicht gemessen.
final class ProviderScorecard: @unchecked Sendable {
    struct Card: Equatable, Sendable {
        var plays = 0, hiccups = 0, stalls = 0, failures = 0, claimed4k = 0, fake4k = 0

        private var ratio: Double { Double(hiccups + stalls * 2 + failures * 3) / Double(max(plays, 1)) }

        /// 0–100 (100 = nie ein Problem); nil, solange zu wenige Wiedergaben vorliegen.
        var score: Int? { plays < ProviderScorecard.minPlays ? nil : Int((100.0 / (1.0 + ratio)).rounded()) }

        /// Anteil der „4K“-Sender ohne echtes 4K; nil bei zu wenigen Stichproben.
        var fakeShare: Double? { claimed4k < ProviderScorecard.minClaims ? nil : Double(fake4k) / Double(claimed4k) }

        func summary() -> String {
            let quality: String? = fakeShare.map { "4K-Angaben: \(Int(($0 * 100).rounded())) % ohne echtes 4K (\(fake4k) von \(claimed4k))" }
                ?? (claimed4k > 0 ? "4K-Angaben: erst \(claimed4k) geprüft" : nil)
            let stability = score.map { "Stabilität \($0)/100 nach \(plays) Wiedergaben" } ?? "Stabilität: erst \(plays) Wiedergaben, zu wenig für eine Bewertung"
            return [stability, quality].compactMap { $0 }.joined(separator: " · ")
        }

        var encoded: String { "\(plays),\(hiccups),\(stalls),\(failures),\(claimed4k),\(fake4k)" }

        static func decode(_ text: String) -> Card? {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count == 6, !parts.contains(where: { $0 == nil }) else { return nil }
            let v = parts.compactMap { $0 }
            return Card(plays: v[0], hiccups: v[1], stalls: v[2], failures: v[3], claimed4k: v[4], fake4k: v[5])
        }
    }

    /// Strafpunkte wie Android `SourceHealth`: kurzer Hänger 1, langer 2, gescheitert 3.
    static let shortStall = 1.0, longStall = 2.0, failed = 3.0
    static let minPlays = 5, minClaims = 3
    /// Ab so vielen Wiedergaben werden alle Zähler halbiert: Neueres zählt mehr als Uraltes.
    static let halveAt = 200

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let prefix = "providerscore."
    private var map: [String: Card] = [:]

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let defaults else { return }
        for (full, value) in defaults.dictionaryRepresentation() where full.hasPrefix(prefix) {
            if let text = value as? String, let card = Card.decode(text) { map[String(full.dropFirst(prefix.count))] = card }
        }
    }

    func card(_ accountID: String) -> Card { lock.lock(); defer { lock.unlock() }; return map[accountID] ?? Card() }

    func recordPlay(_ accountID: String) { update(accountID) { $0.plays += 1 } }

    func recordProblem(_ accountID: String, points: Double) {
        update(accountID) {
            if points >= Self.failed { $0.failures += 1 } else if points >= Self.longStall { $0.stalls += 1 } else { $0.hiccups += 1 }
        }
    }

    func recordClaim4k(_ accountID: String, real: Bool) { update(accountID) { $0.claimed4k += 1; if !real { $0.fake4k += 1 } } }

    func forget(_ accountID: String) {
        lock.lock(); defer { lock.unlock() }
        if map.removeValue(forKey: accountID) != nil { defaults?.removeObject(forKey: prefix + accountID) }
    }

    private func update(_ accountID: String, _ change: (inout Card) -> Void) {
        guard !accountID.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var next = map[accountID] ?? Card()
        change(&next)
        if next.plays >= Self.halveAt {
            next = Card(plays: next.plays / 2, hiccups: next.hiccups / 2, stalls: next.stalls / 2, failures: next.failures / 2, claimed4k: next.claimed4k / 2, fake4k: next.fake4k / 2)
        }
        map[accountID] = next
        defaults?.set(next.encoded, forKey: prefix + accountID)
    }

    /// Echtes 4K: Höhe ≥ 2000 oder Breite ≥ 3800.
    static func isReal4k(width: Int?, height: Int?) -> Bool { (height ?? 0) >= 2000 || (width ?? 0) >= 3800 }

    /// Sender wirbt mit 4K/8K (Abzeichen aus dem Namen).
    static func claims4k(_ quality: String?) -> Bool { quality == "4K" || quality == "8K" }
}
