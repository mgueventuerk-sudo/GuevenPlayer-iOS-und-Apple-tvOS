import Foundation

/// Port von Android `SourceRanker` (Rangfolge der Quellen eines Inhalts über alle Zugänge). Rein funktional.
/// Reihenfolge der Kriterien: Gerät (4K/8K nur mit Unterstützung) → Zugang nicht voll → Sprache → Gesundheit →
/// zuletzt bewährte Quelle → derselbe Zugang wie die vorige Folge → Qualität → Zuverlässigkeit → freiester Zugang →
/// eigene Rangfolge der Zugänge → bisherige Reihenfolge.
enum SourceRanker {
    struct Candidate<T> {
        let item: T
        let id: String
        let account: UUID
        let quality: String?
        /// Kleiner = besser.
        let qualityRank: Int
        let language: String?
    }

    struct Context {
        var rememberedID: String?
        var supports4K = true
        var isFull: (UUID) -> Bool = { _ in false }
        /// Freie Verbindungen; nil = unbekannt (zählt 1), unbegrenzt meldet der Aufrufer als 1000 (wie Android).
        var freeSlots: (UUID) -> Int? = { _ in nil }
        var languageRank: (String?) -> Int = { _ in 0 }
        var unreliable: (UUID) -> Bool = { _ in false }
        var accountRank: (UUID) -> Int = { _ in 0 }
        var health: (String) -> Int = { _ in 0 }
        var preferredAccount: UUID?
    }

    private static let beyondFullHD: Set<String> = ["4K", "8K"]
    private static let unknownFree = 1

    static func rank<T>(_ candidates: [Candidate<T>], _ ctx: Context) -> [T] {
        // Gesundheit einmal je Quelle abfragen: Der Rang verfällt mit der Uhr und darf sich beim Sortieren nicht ändern.
        let healthOf = Dictionary(candidates.map { ($0.id, ctx.health($0.id)) }, uniquingKeysWith: { a, _ in a })
        func free(_ account: UUID) -> Int { ctx.freeSlots(account) ?? unknownFree }
        let keyed = candidates.enumerated().map { entry -> (key: [Int], index: Int, item: T) in
            let c = entry.element
            let key: [Int] = [
                !ctx.supports4K && (c.quality.map(beyondFullHD.contains) ?? false) ? 1 : 0,
                ctx.isFull(c.account) ? 1 : 0,
                ctx.languageRank(c.language),
                healthOf[c.id] ?? 0,
                c.id == ctx.rememberedID ? 0 : 1,
                ctx.preferredAccount != nil && c.account == ctx.preferredAccount ? 0 : 1,
                c.qualityRank,
                ctx.unreliable(c.account) ? 1 : 0,
                -free(c.account),
                ctx.accountRank(c.account),
            ]
            return (key, entry.offset, c.item)
        }
        return keyed.sorted { lhs, rhs in
            for (l, r) in zip(lhs.key, rhs.key) where l != r { return l < r }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    /// „Nur diese Sprachen“: erkannt fremde Fassungen weglassen – aber nur, wenn danach noch eine übrig bleibt.
    static func onlyLanguages<T>(_ candidates: [Candidate<T>], isForeign: (String?) -> Bool) -> [Candidate<T>] {
        let kept = candidates.filter { !isForeign($0.language) }
        return kept.isEmpty ? candidates : kept
    }
}
