import Foundation

/// Wechselreihenfolge der Quellen (Port von Android `playlistOrder`): Die erste Quelle bleibt; danach je Runde eine Quelle
/// jedes Zugangs (Zugang A Quelle 1, Zugang B Quelle 1, Zugang A Quelle 2, …). Der Zugang der ersten Quelle kommt je Runde zuletzt.
enum PlaylistSources {
    static func order<T>(_ items: [T], account: (T) -> UUID, rank: (UUID) -> Int) -> [T] {
        guard let first = items.first else { return items }
        let own = account(first)
        var groups: [UUID: [T]] = [:]
        for item in items.dropFirst() { groups[account(item), default: []].append(item) }
        let accounts = groups.keys.sorted { lhs, rhs in
            let l = lhs == own, r = rhs == own
            if l != r { return !l }
            let lr = rank(lhs), rr = rank(rhs)
            return lr != rr ? lr < rr : lhs.uuidString < rhs.uuidString
        }
        var result = [first]
        let rounds = groups.values.map(\.count).max() ?? 0
        for round in 0..<rounds {
            for id in accounts {
                if let list = groups[id], round < list.count { result.append(list[round]) }
            }
        }
        return result
    }
}
