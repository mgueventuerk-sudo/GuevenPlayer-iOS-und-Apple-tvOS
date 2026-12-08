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


/// Reine Suche über Schnappschüsse der Listen: läuft ohne Store-Zugriff und damit auch abseits des Main-Threads.
enum SearchEngine {
    struct Output: Sendable {
        var hits: [SearchHit]
        var added: [String: String]   // neu normalisierte Namen für den Cache des Stores
    }

    static func run(query: String, channels: [Channel], movies: [Movie], series: [Series],
                    names: [UUID: String], cache: [String: String]) -> Output {
        let tokens = SearchMatch.tokens(query)
        guard tokens.joined().count >= 2 else { return Output(hits: [], added: [:]) }
        let limit = 100
        var added: [String: String] = [:]
        func normalized(_ value: String) -> String {
            if let hit = cache[value] ?? added[value] { return hit }
            let result = value.normalizedSearchText
            added[value] = result
            return result
        }
        func top<T>(_ rows: [T], _ name: (T) -> String, _ raw: (T) -> String) -> [T] {
            var scored: [(score: Int, index: Int, row: T)] = []
            for (index, row) in rows.enumerated() {
                if Task.isCancelled { break }
                let haystacks = [normalized(name(row)), normalized(raw(row))]
                if let best = haystacks.compactMap({ SearchMatch.score(tokens, in: $0) }).min() { scored.append((best, index, row)) }
            }
            scored.sort { $0.score != $1.score ? $0.score < $1.score : $0.index < $1.index }
            return scored.prefix(limit).map(\.row)
        }
        var hits: [SearchHit] = []
        hits.reserveCapacity(300)
        for channel in top(channels, { $0.name }, { $0.rawName }) {
            hits.append(SearchHit(id: channel.id, type: .live, title: channel.name, imageURL: channel.logoURL, subtitle: names[channel.accountID], badges: channel.qualityBadges, rating: nil, accountID: channel.accountID, source: names[channel.accountID]))
        }
        for movie in top(movies, { $0.name }, { $0.rawName }) {
            hits.append(SearchHit(id: movie.id, type: .movie, title: movie.name, imageURL: movie.posterURL, subtitle: [movie.year, names[movie.accountID]].compactMap { $0 }.joined(separator: " · "), badges: movie.badges, rating: movie.rating, accountID: movie.accountID, source: names[movie.accountID]))
        }
        for show in top(series, { $0.name }, { $0.rawName }) {
            hits.append(SearchHit(id: show.id, type: .series, title: show.name, imageURL: show.posterURL, subtitle: [show.year, names[show.accountID]].compactMap { $0 }.joined(separator: " · "), badges: show.badges, rating: show.rating, accountID: show.accountID, source: names[show.accountID]))
        }
        return Output(hits: hits, added: added)
    }
}
