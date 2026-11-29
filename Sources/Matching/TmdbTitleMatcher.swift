import Foundation

/// Vergleicht TMDB-Namen mit IPTV-Anbieternamen nach Entfernen von Ländern, Jahren und Qualitäts-Tags
/// (Port von TmdbTitleMatcher.kt). Verhindert, dass ein falscher erster Treffer Plakat und Handlung setzt.
enum TmdbTitleMatcher {
    enum Match: Sendable { case exact, approximate }

    private static let minFuzzyChars = 7
    private static let minLengthRatio = 0.82
    private static let minFuzzyWord = 6
    private static let ignored: Set<String> = [
        "the", "a", "an", "of", "and", "to", "in", "on", "der", "die", "das", "den", "dem", "ein", "eine", "einer", "und",
        "de", "at", "ch", "tr", "uk", "fr", "es", "nl", "pl", "en", "ger", "eng",
    ]

    /// Vorbereitete Bibliothekstitel: Das Zerlegen ist teuer und passiert so einmal je Titel statt je Vergleich.
    struct Prepared: Sendable {
        let tokens: [String]
        let forms: Set<String>
    }

    /// Vorbereitete Katalogtitel (Titel + Originaltitel).
    struct CatalogSide: Sendable {
        let forms: Set<String>
        let tokens: [[String]]
    }

    static func prepare(library title: String) -> Prepared? {
        let t = tokens(title)
        return t.isEmpty ? nil : Prepared(tokens: t, forms: forms(title))
    }

    static func prepare(catalog titles: [String]) -> CatalogSide {
        CatalogSide(forms: Set(titles.flatMap(forms)), tokens: titles.map(tokens))
    }

    static func compare(_ catalog: CatalogSide, _ library: Prepared) -> Match? {
        if library.forms.contains(where: catalog.forms.contains) { return .exact }
        return catalog.tokens.contains { similar($0, library.tokens) } ? .approximate : nil
    }

    static func compare(catalogTitles: [String], libraryTitle: String) -> Match? {
        guard let library = prepare(library: libraryTitle) else { return nil }
        return compare(prepare(catalog: catalogTitles), library)
    }

    private static func similar(_ catalog: [String], _ library: [String]) -> Bool {
        let catalogTokens = catalog.filter { !ignored.contains($0) }
        if catalogTokens.isEmpty { return false }
        let catalogCompact = catalogTokens.joined(), libraryCompact = library.joined()
        let shorter = min(catalogCompact.count, libraryCompact.count)
        let longer = max(catalogCompact.count, libraryCompact.count)
        if shorter >= minFuzzyChars, Double(shorter) / Double(longer) >= minLengthRatio, editDistanceAtMost(catalogCompact, libraryCompact, 1) {
            return true
        }
        let (shortT, longT) = catalogTokens.count <= library.count ? (catalogTokens, library) : (library, catalogTokens)
        let shortLen = shortT.reduce(0) { $0 + $1.count }, longLen = longT.reduce(0) { $0 + $1.count }
        guard shortLen >= minFuzzyChars, longLen > 0, Double(shortLen) / Double(longLen) >= minLengthRatio else { return false }
        var used = Set<Int>()
        for word in shortT {
            guard let index = longT.indices.first(where: { i in
                !used.contains(i) && (longT[i] == word || (word.count >= minFuzzyWord && editDistanceAtMost(word, longT[i], 1)))
            }) else { return false }
            used.insert(index)
        }
        return true
    }

    private static func forms(_ raw: String) -> Set<String> {
        let cleaned = TitleCleaner.clean(MediaTitle.parse(raw).title).title
        let words = SearchText.words(cleaned)
        if words.isEmpty { return [] }
        return Set([words.joined(), TitleCleaner.normalize(cleaned).replacingOccurrences(of: " ", with: "")].filter { $0.count >= 2 })
    }

    private static func tokens(_ raw: String) -> [String] {
        SearchText.words(TitleCleaner.clean(MediaTitle.parse(raw).title).title).filter { !ignored.contains($0) }
    }

    /// Begrenzte Levenshtein-Distanz: lehnt schnell ab, wenn die Namen nicht in `limit` Änderungen passen.
    static func editDistanceAtMost(_ left: String, _ right: String, _ limit: Int) -> Bool {
        let l = Array(left), r = Array(right)
        if abs(l.count - r.count) > limit { return false }
        var previous = Array(0...r.count)
        for i in l.indices {
            var current = [Int](repeating: 0, count: r.count + 1)
            current[0] = i + 1
            var rowMin = current[0]
            for j in r.indices {
                current[j + 1] = min(current[j] + 1, previous[j + 1] + 1, previous[j] + (l[i] == r[j] ? 0 : 1))
                rowMin = min(rowMin, current[j + 1])
            }
            if rowMin > limit { return false }
            previous = current
        }
        return previous[r.count] <= limit
    }
}
