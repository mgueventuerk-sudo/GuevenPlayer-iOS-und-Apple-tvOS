import Foundation

// Port von data/combined/Clusterer.kt und CombinedRows.kt (EpgPrints/EpgFingerprints ohne Datenbank).

/// Ein zusammengeführter Eintrag: stabiler Schlüssel (daraus die ID) und seine Originale.
struct Cluster<T> {
    let key: String
    let members: [T]
}

/// Quelle eines Senders für die Zusammenführung. `playlistId` ist hier die Zugangs-ID (String).
struct ChannelSourceRow: Hashable, Sendable {
    var id: String
    var playlistId: String
    var categoryId: String
    var name: String
    var logoUrl: String?
    var epgChannelId: String
    var epgKey: String
    /// Android-Format „DE:zdf“ (Land + bereinigter Name) – siehe `MediaTitle.groupKey`.
    var groupKey: String
    var qualityRank: Int
    var sortIndex: Int
    var catchupDays: Int

    /// Berechnet den Gruppenschlüssel und den Qualitätsrang wie beim Android-Import.
    static func make(
        id: String, playlistId: String, categoryId: String, name: String, logoUrl: String?,
        epgChannelId: String, epgKey: String? = nil, categoryCountry: String? = nil, sortIndex: Int, catchupDays: Int
    ) -> ChannelSourceRow {
        let grouping = ChannelGrouping.of(name, categoryCountry: categoryCountry)
        return ChannelSourceRow(
            id: id, playlistId: playlistId, categoryId: categoryId, name: name, logoUrl: logoUrl,
            epgChannelId: epgChannelId, epgKey: epgKey ?? NameNormalizer.normalize(name),
            groupKey: grouping.key, qualityRank: grouping.rank, sortIndex: sortIndex, catchupDays: catchupDays
        )
    }
}

struct VodSourceRow: Hashable, Sendable {
    var id: String
    var playlistId: String
    var categoryId: String
    var name: String
    var year: String?
    var tmdbId: String?
    var sortIndex: Int
    var posterUrl: String?
    var rating: Double?
    var durationSec: Int?
}

/// Eigene Korrekturen: Paare von Vergleichsschlüsseln, die zusammengehören bzw. ausdrücklich nicht.
struct MatchRules: Sendable {
    private let mergeList: [Pair]
    private let splitSet: Set<Pair>

    struct Pair: Hashable, Sendable {
        let a: String
        let b: String
        init(_ x: String, _ y: String) { if x <= y { a = x; b = y } else { a = y; b = x } }
    }

    init(merge: [(String, String)] = [], split: [(String, String)] = []) {
        mergeList = merge.map { Pair($0.0, $0.1) }
        splitSet = Set(split.map { Pair($0.0, $0.1) })
    }

    func merges() -> [(String, String)] { mergeList.map { ($0.a, $0.b) } }

    func forbids(_ a: [String], _ b: [String]) -> Bool {
        if splitSet.isEmpty { return false }
        for x in a { for y in b where splitSet.contains(Pair(x, y)) { return true } }
        return false
    }
}

/// Was die automatische Zuordnung getan hat (für Protokoll und Einstellungen).
struct MatchStats: Sendable {
    /// Verbindungen, die nicht zustande kamen, weil etwas dagegen sprach.
    var refused = 0
    /// Quellen, die der Senderkatalog eindeutig einem echten Sender zuordnen konnte.
    var identified = 0
    var catalogSize = 0
    /// Alle Quellen – Bezugsgröße für `identified`.
    var sources = 0
    /// Einträge mit Quellen aus mindestens zwei Zugängen …
    var merged = 0
    /// … davon durch gleiches laufendes Programm bestätigt.
    var confirmed = 0
}

/// Programmdaten für die Zuordnung: Fingerabdrücke zum Verbinden und Sendungstitel zum Gegenprüfen.
struct EpgPrints: Sendable {
    /// Sender ohne Partner über Namen/EPG-ID: die nächsten drei Sendungen (zum Verbinden).
    var link: [String: String] = [:]
    /// Sender mit möglichen Partnern: Titel der nächsten Sendungen als sortierte Hashwerte.
    var titles: [String: [Int32]] = [:]
}

/// Union-Find mit Schutz: Zwei Gruppen werden nur verbunden, wenn nichts dagegen spricht – verschiedene
/// Katalog-Sender bzw. TMDB-IDs, verschiedene Länder, widersprüchliche Namen oder Programme ohne gemeinsamen Sendungstitel.
final class GuardedUnion {
    private var parent: [Int]
    private var rootIdentity: [String?]
    private var rootStrong: [Bool]
    private var rootNames: [Set<String>?]
    private var rootCountry: [String?]
    private var rootTitles: [[Int32]?]
    private(set) var refused = 0

    init(
        n: Int, identity: [String?], country: [String?], titles: [[Int32]?],
        names: [String?] = [], strongIdentity: [Bool] = []
    ) {
        parent = Array(0..<n)
        rootIdentity = identity
        rootStrong = (0..<n).map { $0 < strongIdentity.count ? strongIdentity[$0] : true }
        rootNames = (0..<n).map { i in (i < names.count ? names[i] : nil).map { Set([$0]) } }
        rootCountry = country.map { ($0?.isEmpty ?? true) ? nil : $0 }
        rootTitles = titles.map { ($0?.isEmpty ?? true) ? nil : $0 }
    }

    func find(_ i: Int) -> Int {
        var x = i
        while parent[x] != x {
            parent[x] = parent[parent[x]]
            x = parent[x]
        }
        return x
    }

    /// `force`: eigene „Zusammenlegen“-Regel – gilt auch gegen die Schutzregeln.
    func union(_ a: Int, _ b: Int, force: Bool = false) {
        let ra = find(a)
        let rb = find(b)
        if ra == rb { return }
        if !force && conflict(ra, rb) {
            refused += 1
            return
        }
        let keep = min(ra, rb)
        let drop = max(ra, rb)
        parent[drop] = keep
        rootIdentity[keep] = rootIdentity[keep] ?? rootIdentity[drop]
        rootCountry[keep] = rootCountry[keep] ?? rootCountry[drop]
        rootTitles[keep] = Self.mergeSorted(rootTitles[keep], rootTitles[drop])
        rootNames[keep] = NameRules.merge(rootNames[keep], rootNames[drop])
        rootStrong[keep] = rootStrong[keep] && rootStrong[drop]
    }

    /// Verbindung verweigert, ohne `union` aufzurufen (z. B. EPG-ID passt, Namen nicht) – zählt mit.
    func refuse() { refused += 1 }

    private func conflict(_ a: Int, _ b: Int) -> Bool {
        let ia = rootIdentity[a]
        let ib = rootIdentity[b]
        let known = ia != nil && ib != nil
        // Katalog sagt aus beiden Namen „derselbe Sender“ (Zweitnamen wie Chérie 25 = RMC Life): gilt.
        let catalogSame = known && ia == ib && rootStrong[a] && rootStrong[b]
        if catalogSame { return false }
        return (known && ia != ib) || NameRules.clash(rootNames[a], rootNames[b]) || otherCountry(a, b) || otherProgramme(a, b)
    }

    private func otherCountry(_ a: Int, _ b: Int) -> Bool {
        guard let ca = rootCountry[a], let cb = rootCountry[b] else { return false }
        return ca != cb
    }

    private func otherProgramme(_ a: Int, _ b: Int) -> Bool {
        guard let ta = rootTitles[a], let tb = rootTitles[b] else { return false }
        return !Self.intersects(ta, tb)
    }

    private static func intersects(_ a: [Int32], _ b: [Int32]) -> Bool {
        var i = 0
        var j = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { return true }
            if a[i] < b[j] { i += 1 } else { j += 1 }
        }
        return false
    }

    private static func mergeSorted(_ a: [Int32]?, _ b: [Int32]?) -> [Int32]? {
        guard let a else { return b }
        guard let b else { return a }
        return Array(Set(a + b)).sorted()
    }
}

// MARK: - Gemeinsame Verbindungshelfer

private typealias Linker = (Int, Int) -> Void

/// Alle mit gleichem Schlüssel verbinden – reihenfolgeunabhängig: Je Schlüssel wird gegen **jede** bisherige Gruppe versucht.
private func linkByKeys(_ keys: [[String]], find: (Int) -> Int, link: Linker) {
    var groups: [String: [Int]] = [:]
    for (i, ks) in keys.enumerated() {
        for k in ks { linkInto(&groups[k, default: []], i, find, link) }
    }
}

private func linkByKey(_ keys: [String?], find: (Int) -> Int, link: Linker) {
    var groups: [String: [Int]] = [:]
    for (i, k) in keys.enumerated() {
        if let k { linkInto(&groups[k, default: []], i, find, link) }
    }
}

/// `reps` = je eine Quelle jeder getrennten Gruppe mit diesem Schlüssel.
private func linkInto(_ reps: inout [Int], _ i: Int, _ find: (Int) -> Int, _ link: Linker) {
    for r in reps where find(r) != find(i) { link(r, i) }
    var roots = Set<Int>()
    reps.removeAll { !roots.insert(find($0)).inserted }
    if roots.insert(find(i)).inserted { reps.append(i) }
}

private func linkRules(_ keys: [[String]], _ rules: MatchRules, _ link: Linker) {
    let merges = rules.merges()
    if merges.isEmpty { return }
    var byKey: [String: Int] = [:]
    for (i, ks) in keys.enumerated() { for k in ks where byKey[k] == nil { byKey[k] = i } }
    for (a, b) in merges {
        if let i = byKey[a], let j = byKey[b] { link(i, j) }
    }
}

/// Gruppen einsammeln und jeder einen **eindeutigen** Schlüssel geben (daraus wird die ID in „Alle Zugänge“):
/// erster Kandidat, der nur zu dieser Gruppe gehört; sonst Kandidat + erste Quelle; immer eindeutig.
private func collect<T>(
    _ rows: [T], find: (Int) -> Int, candidates: ([Int]) -> [String], fallback: ([Int]) -> String
) -> [Cluster<T>] {
    var order: [Int] = []
    var groups: [Int: [Int]] = [:]
    for i in rows.indices {
        let r = find(i)
        if groups[r] == nil { order.append(r) }
        groups[r, default: []].append(i)
    }
    let lists = order.map { groups[$0]! }
    let keyLists = lists.map(candidates)
    var owners: [String: Int] = [:]
    for ks in keyLists { for k in ks { owners[k, default: 0] += 1 } }
    var used = Set<String>()
    var out: [Cluster<T>] = []
    for (n, idx) in lists.enumerated() {
        let ks = keyLists[n]
        let preferred: String
        if let unique = ks.first(where: { owners[$0] == 1 }) {
            preferred = unique
        } else if let first = ks.first {
            preferred = "\(first)#\(fallback(idx))"
        } else {
            preferred = fallback(idx)
        }
        var key = preferred
        var suffix = 1
        while !used.insert(key).inserted {
            key = "\(preferred)#\(suffix)"
            suffix += 1
        }
        out.append(Cluster(key: key, members: idx.map { rows[$0] }))
    }
    return out
}

// MARK: - Sender

/// Sender über alle Zugänge vollautomatisch zusammenführen (sicherste Merkmale zuerst):
/// 1. derselbe echte Sender laut Senderkatalog, 2. gleiche EPG-ID (nur bei passendem Namen), 3. gleicher Name im
/// selben Land, 4. Name ohne Land, wenn es ihn nur in einem Land gibt, 5. gleicher Programm-Fingerabdruck,
/// 6. eigene „Zusammenlegen“-Regeln. Jede Verbindung läuft durch `GuardedUnion`.
enum ChannelClusterer {
    static func cluster(
        _ rows: [ChannelSourceRow],
        rules: MatchRules = MatchRules(),
        prints: EpgPrints = EpgPrints(),
        catalog: ChannelCatalog = .empty
    ) -> [Cluster<ChannelSourceRow>] {
        clusterWithStats(rows, rules: rules, prints: prints, catalog: catalog).clusters
    }

    static func clusterWithStats(
        _ rows: [ChannelSourceRow],
        rules: MatchRules = MatchRules(),
        prints: EpgPrints = EpgPrints(),
        catalog: ChannelCatalog = .empty
    ) -> (clusters: [Cluster<ChannelSourceRow>], stats: MatchStats) {
        var stats = MatchStats()
        let epg = rows.map { MatchKeys.epgKeys($0.epgChannelId) }
        let name: [String?] = rows.map { MatchKeys.channelName($0.groupKey, rawName: $0.name) }
        let (identity, strong) = identities(rows, name, catalog)
        stats.identified = identity.filter { $0 != nil }.count
        stats.sources = rows.count
        let keys: [[String]] = rows.indices.map { i in epg[i].map { "e:\($0)" } + (name[i].map { ["n:\($0)"] } ?? []) }
        let bare: [String?] = name.map { $0.map(MatchKeys.withoutCountry) }
        let uf = GuardedUnion(
            n: rows.count, identity: identity, country: name.map { $0.map(MatchKeys.countryOf) },
            titles: rows.map { prints.titles[$0.id] }, names: bare, strongIdentity: strong
        )
        func sameStrongIdentity(_ a: Int, _ b: Int) -> Bool { strong[a] && strong[b] && identity[a] == identity[b] }
        let link: Linker = { a, b in
            // Varianten desselben Zugangs (ZDF HD/FHD) trennt keine Regel – die betrifft nur verschiedene Zugänge.
            if rows[a].playlistId == rows[b].playlistId || !rules.forbids(keys[a], keys[b]) { uf.union(a, b) }
        }
        linkByKey(identity, find: uf.find, link: link)
        // Gleiche EPG-ID allein reicht nicht: Anbieter kopieren sie falsch. Die Namen müssen dazu passen.
        linkByKeys(epg, find: uf.find) { a, b in
            if NameRules.compatible(bare[a], bare[b]) || sameStrongIdentity(a, b) { link(a, b) } else { uf.refuse() }
        }
        linkByKey(name, find: uf.find, link: link)
        linkBareNames(name, link)
        linkFingerprints(rows, prints.link, link)
        linkRules(keys, rules) { a, b in uf.union(a, b, force: true) }
        stats.refused = uf.refused
        stats.catalogSize = catalog.size
        let clusters = collect(rows, find: uf.find, candidates: { idx in Array(Set(idx.flatMap { keys[$0] })).sorted() }) { idx in
            "id:\(rows[idx[0]].id)"
        }
        countConfirmed(clusters, prints, &stats)
        return (clusters, stats)
    }

    /// Katalog-ID je Quelle. Der Name zählt vor der EPG-ID: Anbieter kopieren EPG-IDs gern falsch.
    /// Zweiter Wert: aus dem Namen erkannt (sicher) statt nur aus der EPG-ID.
    private static func identities(_ rows: [ChannelSourceRow], _ name: [String?], _ catalog: ChannelCatalog) -> ([String?], [Bool]) {
        let byName = name.map { catalog.byNameKey($0) }
        let identity: [String?] = rows.indices.map { i in
            byName[i] ?? catalog.byEpgId(rows[i].epgChannelId, bareName: name[i].map(MatchKeys.withoutCountry), rawName: rows[i].name)
        }
        return (identity, byName.map { $0 != nil })
    }

    /// Selbstkontrolle: Wie viele Einträge mit Quellen aus mehreren Zugängen das laufende Programm bestätigt.
    private static func countConfirmed(_ clusters: [Cluster<ChannelSourceRow>], _ prints: EpgPrints, _ stats: inout MatchStats) {
        for c in clusters {
            if Set(c.members.map(\.playlistId)).count < 2 { continue }
            stats.merged += 1
            var perAccountOrder: [String] = []
            var perAccount: [String: [ChannelSourceRow]] = [:]
            for m in c.members {
                if perAccount[m.playlistId] == nil { perAccountOrder.append(m.playlistId) }
                perAccount[m.playlistId, default: []].append(m)
            }
            let sets: [Set<Int32>] = perAccountOrder.compactMap { pid in
                let s = Set((perAccount[pid] ?? []).compactMap { prints.titles[$0.id] }.flatMap { $0 })
                return s.isEmpty ? nil : s
            }
            if sets.count >= 2, let first = sets.first, sets.dropFirst().allSatisfy({ !$0.isDisjoint(with: first) }) { stats.confirmed += 1 }
        }
    }

    /// Name ohne Land („:zdf“) zu dem einen Land, in dem es ihn gibt („DE:zdf“). In mehreren Ländern: unsicher.
    private static func linkBareNames(_ name: [String?], _ link: Linker) {
        var countriesByBare: [String: Set<String>] = [:]
        for k in name.compactMap({ $0 }) {
            let c = MatchKeys.countryOf(k)
            if !c.isEmpty { countriesByBare[MatchKeys.withoutCountry(k), default: []].insert(c) }
        }
        var firstWithKey: [String: Int] = [:]
        for (i, k) in name.enumerated() { if let k, firstWithKey[k] == nil { firstWithKey[k] = i } }
        for (i, k) in name.enumerated() {
            guard let k, MatchKeys.countryOf(k).isEmpty else { continue }
            let bare = MatchKeys.withoutCountry(k)
            guard let set = countriesByBare[bare], set.count == 1, let only = set.first else { continue }
            if let j = firstWithKey["\(only):\(bare)"] { link(i, j) }
        }
    }

    /// Programm-Fingerabdruck: Laufen auf zwei Sendern verschiedener Zugänge dieselben nächsten Sendungen, ist es
    /// derselbe Sender – aber nur, wenn der Abdruck in jedem Zugang genau zu einem Sender gehört (Regionalfenster
    /// wie WDR Köln und WDR Aachen bleiben so getrennt).
    private static func linkFingerprints(_ rows: [ChannelSourceRow], _ fingerprints: [String: String], _ link: Linker) {
        if fingerprints.isEmpty { return }
        var byPrint: [String: [Int]] = [:]
        var printOrder: [String] = []
        for (i, r) in rows.enumerated() {
            if let p = fingerprints[r.id] {
                if byPrint[p] == nil { printOrder.append(p) }
                byPrint[p, default: []].append(i)
            }
        }
        for p in printOrder {
            let indices = byPrint[p]!
            var perPlaylist: [String: [Int]] = [:]
            for i in indices { perPlaylist[rows[i].playlistId, default: []].append(i) }
            if perPlaylist.count < 2 { continue }
            let unique = perPlaylist.values.allSatisfy { Set($0.map { rows[$0].groupKey }).count == 1 }
            let countries = Set(indices.compactMap { MatchKeys.channelName(rows[$0].groupKey).map(MatchKeys.countryOf) }.filter { !$0.isEmpty })
            if unique && countries.count <= 1 { for i in indices.dropFirst() { link(indices[0], i) } }
        }
    }
}

// MARK: - Filme und Serien

/// Filme und Serien zusammenführen: gleiche TMDB-ID, sonst gleicher bereinigter Titel + Jahr. Gehören zu einem Titel
/// zwei verschiedene TMDB-IDs (Remake), wird über den Titel nicht verbunden. Serien ohne Jahr verbinden sich mit dem
/// einen Jahr, das es zu dem Titel gibt. Was keinen Schlüssel hat, bleibt ein eigener Eintrag.
enum VodClusterer {
    static func cluster(_ rows: [VodSourceRow], isSeries: Bool, rules: MatchRules = MatchRules()) -> [Cluster<VodSourceRow>] {
        let parts = rows.map { MatchKeys.title($0.name, year: $0.year, tmdbId: $0.tmdbId, yearRequired: !isSeries) }
        let keys: [[String]] = parts.map { p in [p?.tmdb, p?.title].compactMap { $0 } }
        // Zwei verschiedene TMDB-IDs sind nie dasselbe Werk – auch nicht über eine Kette gleicher Titel.
        let uf = GuardedUnion(n: rows.count, identity: parts.map { $0?.tmdb }, country: rows.map { _ in nil }, titles: rows.map { _ in nil })
        let link: Linker = { a, b in
            if rows[a].playlistId == rows[b].playlistId || !rules.forbids(keys[a], keys[b]) { uf.union(a, b) }
        }
        linkByKey(parts.map { $0?.tmdb }, find: uf.find, link: link)
        var tmdbPerTitle: [String: Set<String>] = [:]
        for p in parts { if let p, let t = p.tmdb { tmdbPerTitle[p.title, default: []].insert(t) } }
        // Titel nur verbinden, wenn er nicht zu zwei verschiedenen Werken gehört.
        linkByKey(parts.map { p in p.flatMap { (tmdbPerTitle[$0.title]?.count ?? 0) <= 1 ? $0.title : nil } }, find: uf.find, link: link)
        if isSeries { linkSeriesWithoutYear(parts, link) }
        linkRules(keys, rules) { a, b in uf.union(a, b, force: true) }
        return collect(rows, find: uf.find, candidates: { idx in
            let ks = Array(Set(idx.flatMap { keys[$0] })).sorted()
            return ks.filter { $0.hasPrefix("tmdb:") } + ks.filter { !$0.hasPrefix("tmdb:") }
        }, fallback: { idx in "id:\(rows[idx[0]].id)" })
    }

    /// Serie ohne Jahr („DE: Dark“) zu der einen Fassung mit Jahr („Dark (2017)“), sofern es nur eine gibt.
    private static func linkSeriesWithoutYear(_ parts: [MatchKeys.TitleParts?], _ link: Linker) {
        var yearsPerTitle: [String: Set<String>] = [:]
        for p in parts { if let p, p.title != p.titleOnly { yearsPerTitle[p.titleOnly, default: []].insert(p.title) } }
        var firstWithTitle: [String: Int] = [:]
        for (i, p) in parts.enumerated() { if let p, firstWithTitle[p.title] == nil { firstWithTitle[p.title] = i } }
        for (i, p) in parts.enumerated() {
            guard let p, p.title == p.titleOnly else { continue }
            guard let set = yearsPerTitle[p.titleOnly], set.count == 1, let only = set.first else { continue }
            if let j = firstWithTitle[only] { link(i, j) }
        }
    }
}
