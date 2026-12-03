import Foundation

/// Eigene Sender, auffindbar über tvg-id und Namen (Port von SportChannelIndex.kt / SportChannelFinder.kt).
struct ChannelIndexRow: Hashable, Sendable {
    let id: String
    let name: String           // Rohname des Anbieters („DE| SKY SPORT PREMIER LEAGUE UHD“)
    let epgChannelID: String
    let playlistID: String
    let categoryName: String
    let qualityRank: Int       // höher = besser
    let sortIndex: Int
}

struct SportChannelIndex: Sendable {
    private struct Entry { let row: ChannelIndexRow; let country: String?; let key: String }
    private let entries: [Entry]
    private let byTvg: [String: [Int]]
    private let byKey: [String: [Int]]
    private let byLoose: [String: [Int]]
    private let byWord: [String: [Int]]
    let rows: [ChannelIndexRow]
    var isEmpty: Bool { entries.isEmpty }

    init(rows: [ChannelIndexRow]) {
        self.rows = rows
        let es = rows.map { Entry(row: $0, country: GuideNames.countryOfName($0.name) ?? ($0.epgChannelID.isEmpty ? nil : GuideCatalog.countryOfID($0.epgChannelID)), key: GuideNames.nameKey($0.name)) }
        entries = es
        var tvg: [String: [Int]] = [:], key: [String: [Int]] = [:], loose: [String: [Int]] = [:], word: [String: [Int]] = [:]
        for (i, e) in es.enumerated() {
            if !e.row.epgChannelID.isEmpty { tvg[e.row.epgChannelID.lowercased(), default: []].append(i) }
            if e.key.count >= 2 { key[e.key, default: []].append(i) }
            let l = GuideCatalog.looseKey(e.key)
            if l.count >= 6 { loose[l, default: []].append(i) }
            for w in Set(SearchText.words(e.row.name).filter { $0.count >= 3 }) { word[w, default: []].append(i) }
        }
        byTvg = tvg; byKey = key; byLoose = loose; byWord = word
    }

    static func isSportRow(_ row: ChannelIndexRow) -> Bool {
        GuideCatalog.isSportChannel(id: row.name, names: row.categoryName.isEmpty ? [] : [row.categoryName])
    }

    /// Länder der Sportsender im Zugang – bestimmt, welche Programmdateien geladen werden.
    var sportCountries: [String] { entries.filter { Self.isSportRow($0.row) }.compactMap(\.country) }

    func forGuide(_ channel: GuideChannel) -> [ChannelIndexRow] {
        if let hit = byTvg[channel.id.lowercased()] { return best(hit) }
        var keys: [String] = []
        for k in [GuideCatalog.idKey(channel.id), GuideNames.nameKey(channel.name)] where k.count >= 2 && !keys.contains(k) { keys.append(k) }
        return forKeys(keys, country: channel.country)
    }

    func forStation(_ name: String, country: String? = nil) -> [ChannelIndexRow] {
        let key = GuideNames.nameKey(name)
        return key.count < 2 ? [] : forKeys([key], country: country ?? GuideNames.countryOfName(name))
    }

    private func forKeys(_ keys: [String], country: String?) -> [ChannelIndexRow] {
        let exact = keys.flatMap { byKey[$0] ?? [] }
        if !exact.isEmpty { return best(preferCountry(exact, country)) }
        let loose = keys.map(GuideCatalog.looseKey).flatMap { byLoose[$0] ?? [] }
        if !loose.isEmpty, Set(loose.map { entries[$0].key }).count == 1 { return best(preferCountry(loose, country)) }
        return []
    }

    /// Je Zugang: Sender aus dem Land des Programms, sonst einer ohne Länderangabe – nie aus einem anderen Land.
    private func preferCountry(_ list: [Int], _ country: String?) -> [Int] {
        guard let country else { return list }
        let groups = Dictionary(grouping: list) { entries[$0].row.playlistID }
        return groups.values.flatMap { own -> [Int] in
            let same = own.filter { entries[$0].country == country }
            return same.isEmpty ? own.filter { entries[$0].country == nil } : same
        }
    }

    /// Je Zugang der beste Sender (Qualität, dann Listenposition, dann Reihenfolge der Liste – deterministisch).
    private func best(_ list: [Int]) -> [ChannelIndexRow] {
        var seen = Set<String>()
        return list.sorted {
            let a = entries[$0].row, b = entries[$1].row
            if a.qualityRank != b.qualityRank { return a.qualityRank > b.qualityRank }
            if a.sortIndex != b.sortIndex { return a.sortIndex < b.sortIndex }
            return $0 < $1
        }.map { entries[$0].row }.filter { seen.insert($0.playlistID).inserted }
    }

    /// Event-Sender des Anbieters, deren Name alle Gruppen nennt („PPV 2: UFC Fight Night Moicano vs Nolan“).
    func eventChannels(groups: [Set<String>]) -> [ChannelIndexRow] {
        guard !groups.isEmpty, !groups.contains(where: \.isEmpty) else { return [] }
        let sets = groups.map { tokens in Set(tokens.flatMap { byWord[$0] ?? [] }) }
        guard let first = sets.first else { return [] }
        let hits = sets.dropFirst().reduce(first) { $0.intersection($1) }
        return best(hits.sorted())
    }
}

/// Ergebnis der Suche für ein Event-Set (Port von SportChannelFinder.Analysis).
struct SportAnalysis: Sendable {
    static let eventChannelScore = 40   // nur Kandidat, unter MatchSource.displayMin: ein Name ist kein Beweis
    static let stationScore = 85
    let index: SportChannelIndex
    let guide: SportGuide
    let hits: [String: [GuideMatching.Hit]]

    static func analyze(events: [SportEvent], index: SportChannelIndex, guide: SportGuide) -> SportAnalysis {
        var hits: [String: [GuideMatching.Hit]] = [:]
        for e in events { let h = GuideMatching.find(event: e, guide: guide); if !h.isEmpty { hits[e.id] = h } }
        return SportAnalysis(index: index, guide: guide, hits: hits)
    }

    /// Sender laut Programm – auch wenn der Zugang ihn nicht hat (Hinweis „läuft auf … – nicht in deinem Zugang“).
    func broadcasters(eventID: String) -> [String] {
        var seen = Set<String>()
        return (hits[eventID] ?? []).sorted { $0.score > $1.score }.compactMap { guide.channels[$0.program.channelID]?.name }.filter { seen.insert($0).inserted }
    }

    func matches(_ event: SportEvent) -> [(row: ChannelIndexRow, score: Int)] {
        var out: [(ChannelIndexRow, Int)] = []
        if let groups = eventChannelGroups(event) { for r in index.eventChannels(groups: groups) { out.append((r, Self.eventChannelScore)) } }
        for hit in hits[event.id] ?? [] {
            guard let ch = guide.channels[hit.program.channelID] else { continue }
            for r in index.forGuide(ch) { out.append((r, hit.score)) }
        }
        for station in Self.stations(event) { for r in index.forStation(station) { out.append((r, Self.stationScore)) } }
        return out
    }

    static func stations(_ event: SportEvent) -> [String] {
        (event.channelHint ?? "").split(whereSeparator: { ",/|+•·".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
    }

    func hasStation(_ station: String) -> Bool { !index.forStation(station).isEmpty }

    private func eventChannelGroups(_ event: SportEvent) -> [Set<String>]? {
        if event.id.hasPrefix(GuideSeries.keyPrefix) { return nil }
        let home = event.homeTeam.isEmpty ? Set<String>() : SportMatching.teamTokens(event.homeTeam)
        let away = event.awayTeam.isEmpty ? Set<String>() : SportMatching.teamTokens(event.awayTeam)
        if !home.isEmpty && !away.isEmpty { return [home, away] }
        let series = Set(GuideMatching.seriesPhrases(event).filter { $0.count == 1 }.map { $0[0] })
        let specific = GuideMatching.specificTokens(event)
        return !series.isEmpty && !specific.isEmpty ? [series, specific] : nil
    }
}
