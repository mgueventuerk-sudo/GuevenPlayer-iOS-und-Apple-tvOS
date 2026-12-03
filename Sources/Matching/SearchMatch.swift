import Foundation

/// Suche wie in anderen IPTV-Apps: jedes Suchwort muss vorkommen, Reihenfolge egal („sport sky“ findet „Sky Sport 1“),
/// „skysport“ findet „Sky Sport“. Treffer werden nach Relevanz geordnet (kleinere Zahl = besser).
enum SearchMatch {
    static func tokens(_ query: String) -> [String] {
        query.normalizedSearchText.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// `haystack` muss bereits normalisiert sein (`NameIndex.key`). nil = kein Treffer.
    static func score(_ tokens: [String], in haystack: String) -> Int? {
        guard !tokens.isEmpty else { return 0 }
        if tokens.allSatisfy({ haystack.contains($0) }) {
            if haystack == tokens.joined(separator: " ") { return 0 }
            if haystack.hasPrefix(tokens.joined(separator: " ")) { return 1 }
            let words = haystack.split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            if tokens.allSatisfy({ t in words.contains { $0.hasPrefix(t) } }) { return 2 }
            return 3
        }
        guard tokens.count > 1 else { return nil }
        let compact = tokens.joined()
        return haystack.replacingOccurrences(of: " ", with: "").contains(compact) ? 4 : nil
    }

    /// Filtert und ordnet nach Relevanz; bei gleicher Relevanz bleibt die Eingabereihenfolge.
    static func filter<T>(_ rows: [T], query: String, haystacks: (T) -> [String]) -> [T] {
        let tokens = tokens(query)
        guard !tokens.isEmpty else { return rows }
        var scored: [(score: Int, index: Int, row: T)] = []
        for (index, row) in rows.enumerated() {
            if Task.isCancelled { break }
            if let best = haystacks(row).compactMap({ score(tokens, in: $0) }).min() { scored.append((best, index, row)) }
        }
        scored.sort { $0.score != $1.score ? $0.score < $1.score : $0.index < $1.index }
        return scored.map(\.row)
    }
}
