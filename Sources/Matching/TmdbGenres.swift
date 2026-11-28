import Foundation

/// TMDB-Genre-Kennungen (fest, deutsch) und lokale Genre-Sortierung (Android: TmdbGenreNames, GenreRanking).
enum TmdbGenreNames {
    private static let names: [Int: String] = [
        28: "Action", 12: "Abenteuer", 16: "Animation", 35: "Komödie", 80: "Krimi", 99: "Dokumentarfilm",
        18: "Drama", 10751: "Familie", 14: "Fantasy", 36: "Historie", 27: "Horror", 10402: "Musik",
        9648: "Mystery", 10749: "Liebesfilm", 878: "Science Fiction", 10770: "TV-Film", 53: "Thriller",
        10752: "Kriegsfilm", 37: "Western", 10759: "Action & Abenteuer", 10762: "Kinder", 10763: "Nachrichten",
        10764: "Reality-TV", 10765: "Science-Fiction & Fantasy", 10766: "Soap", 10767: "Talk", 10768: "Krieg & Politik",
    ]

    /// Unbekannte Kennungen fallen weg, statt die Einordnung zu verfälschen.
    static func of(_ ids: [Int]) -> [String] { ids.compactMap { names[$0] } }
}

enum GenreRanking {
    /// Häufigste Genres; bei Gleichstand bleibt die Reihenfolge des ersten Auftretens.
    static func preferredGenres(_ perTitle: [[String]], max: Int = 2) -> [String] {
        var order: [String] = [], counts: [String: Int] = [:]
        for g in perTitle.joined() { if counts[g] == nil { order.append(g) }; counts[g, default: 0] += 1 }
        let ranked = order.enumerated().sorted { a, b in
            let ca = counts[a.element] ?? 0, cb = counts[b.element] ?? 0
            return ca != cb ? ca > cb : a.offset < b.offset
        }
        return ranked.prefix(max).map(\.element)
    }

    /// Stabil: Treffer mit bevorzugtem Genre zuerst, sonst Originalreihenfolge.
    static func rank<T>(_ items: [T], preferred: [String], genres: (T) -> [String]) -> [T] {
        guard !preferred.isEmpty else { return items }
        let set = Set(preferred)
        let hits = items.filter { genres($0).contains(where: set.contains) }
        let rest = items.filter { !genres($0).contains(where: set.contains) }
        return hits + rest
    }
}
