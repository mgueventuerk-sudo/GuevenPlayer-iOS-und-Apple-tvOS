import Foundation

// Port von data/sport/guide/{GuideCatalog,SportGuide,GuideMatching,GuideSeries}.kt (öffentliches Sport-Programm, epgshare01).

struct GuideChannel: Hashable, Sendable { let id: String; let name: String; let country: String }
struct GuideProgram: Hashable, Sendable {
    let channelID: String
    let start: Date
    let end: Date
    let title: String
    let text: String
}

/// Geladenes Sport-Programm, nach Beginn sortiert (Binärsuche).
struct SportGuide: Sendable {
    let channels: [String: GuideChannel]
    let programs: [GuideProgram]
    private let starts: [Date]
    static let empty = SportGuide(channels: [:], programs: [])
    var isEmpty: Bool { programs.isEmpty }

    init(channels: [String: GuideChannel], programs: [GuideProgram]) {
        self.channels = channels
        self.programs = programs.sorted { $0.start < $1.start }
        self.starts = self.programs.map(\.start)
    }

    func startingBetween(_ from: Date, _ to: Date) -> [GuideProgram] {
        guard from <= to, !starts.isEmpty else { return [] }
        var lo = 0, hi = starts.count
        while lo < hi { let mid = (lo + hi) / 2; if starts[mid] < from { lo = mid + 1 } else { hi = mid } }
        var out: [GuideProgram] = []
        var i = lo
        while i < starts.count, starts[i] <= to { out.append(programs[i]); i += 1 }
        return out
    }

    static func merge(_ parts: [SportGuide]) -> SportGuide {
        parts.count == 1 ? parts[0] : SportGuide(channels: parts.reduce(into: [:]) { $0.merge($1.channels) { a, _ in a } }, programs: parts.flatMap(\.programs))
    }
}

enum GuideCatalog {
    nonisolated(unsafe) static var baseURL = "https://epgshare01.online/epgshare01"
    private static let files: [String: [String]] = [
        "de": ["DE1"], "at": ["AT1"], "ch": ["CH1"], "tr": ["TR1", "TR3"], "uk": ["UK1"], "nl": ["NL1"], "fr": ["FR1"],
        "it": ["IT1"], "es": ["ES1"], "pl": ["PL1"], "pt": ["PT1"], "us": ["US_SPORTS1"], "ar": ["BEIN1"],
    ]
    static let maxCountries = 4

    static func url(for file: String) -> URL? { URL(string: "\(baseURL)/epg_ripper_\(file).xml.gz") }
    static func files(for country: String) -> [String] { files[GuideNames.canonicalCountry(country)] ?? [] }

    /// Länder mit den meisten Sportsendern im Zugang zuerst (nur solche mit Programmdatei).
    static func countriesToLoad(_ sportChannelCountries: [String]) -> [String] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for c in sportChannelCountries.map(GuideNames.canonicalCountry) where files[c] != nil {
            if counts[c] == nil { order.append(c) }
            counts[c, default: 0] += 1
        }
        return Array(order.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }.prefix(maxCountries))
    }

    private static let sportChannelWords = [
        "sport", "spor", "dazn", "bein", "eurosport", "mysports", "blue sport", "sportdigital", "setanta", "arena",
        "tnt sports", "premier sports", "espn", "ziggo", "viaplay", "eleven", "tivibu", "exxen", "tabii", "ppv", "event",
        "laliga", "movistar", "canal+ sport", "sky sport", "sky bundesliga", "nfl", "nba", "ufc", "motorvision",
    ]
    static func isSportChannel(id: String, names: [String]) -> Bool {
        let text = TextFold.plain(([id.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")] + names).joined(separator: " ")).lowercased()
        return sportChannelWords.contains { text.contains($0) }
    }

    private static let sportProgramWords = [
        "fußball", "fussball", "futbol", "football", "soccer", "bundesliga", "süper lig", "super lig", "champions league",
        "şampiyonlar", "europa league", "länderspiel", "milli takım", "formel 1", "formula 1", "motogp", "ufc", "boxen",
        "boks", "darts", "handball", "hentbol", "euroleague", "olympia", "olimpiyat", "nfl", "nba", "nhl", "tennis",
        "wimbledon", "kupası", "pokal", "live:", "canlı",
    ]
    static func isSportProgram(_ title: String) -> Bool {
        let t = title.lowercased()
        return sportProgramWords.contains { t.contains($0) }
    }

    /// Land aus der Kennung („Sky.Sport.1.de“ → de).
    static func countryOfID(_ id: String) -> String? {
        guard let dot = id.lastIndex(of: ".") else { return nil }
        let ext = id[id.index(after: dot)...].lowercased()
        return (2...3).contains(ext.count) && GuideNames.countries.contains(ext) ? GuideNames.canonicalCountry(ext) : nil
    }

    static func idKey(_ id: String) -> String {
        let base = countryOfID(id) != nil ? String(id[..<id.lastIndex(of: ".")!]) : id
        return GuideNames.nameKey(base.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " "))
    }

    /// „Sky Bundesliga 1“ = „Sky Sport Bundesliga 1“; nur eindeutig und ab 6 Zeichen benutzt.
    static func looseKey(_ key: String) -> String { key.replacingOccurrences(of: "sports", with: "").replacingOccurrences(of: "sport", with: "") }
}

enum GuideMatching {
    struct Hit: Sendable { let program: GuideProgram; let score: Int }
    static let bothTeams = 95, oneTeam = 72, seriesSpecific = 92, seriesOnly = 70, sameProgram = 96
    private static let notLive: Set<String> = [
        "highlights", "zusammenfassung", "zusammenfassungen", "ozet", "ozetler", "ozetleri", "goller", "golleri", "rewind",
        "replay", "wiederholung", "vorschau", "preview", "magazin", "magazine", "kompakt", "90in30", "classics", "klassiker",
        "reloaded", "recap", "tekrar", "best",
    ]

    static func isNotLive(_ words: [String]) -> Bool { words.contains { notLive.contains($0) } }

    static func find(event: SportEvent, guide: SportGuide) -> [Hit] {
        if guide.isEmpty { return [] }
        if event.id.hasPrefix(GuideSeries.keyPrefix) { return sameProgramHits(event, guide) }
        let (before, after) = window(event)
        let candidates = guide.startingBetween(event.start.addingTimeInterval(-before), event.start.addingTimeInterval(after))
            .map { ($0, SearchText.words($0.text)) }.filter { !isNotLive($0.1) }
        guard let score = scorer(event) else { return [] }
        var best: [String: Hit] = [:]
        for (p, words) in candidates {
            guard let s = score(words) else { continue }
            let hit = Hit(program: p, score: s + adjustment(p, words, guide))
            if let cur = best[p.channelID], cur.score >= hit.score { continue }
            best[p.channelID] = hit
        }
        return Array(best.values)
    }

    private static func adjustment(_ p: GuideProgram, _ words: [String], _ guide: SportGuide) -> Int {
        let name = (guide.channels[p.channelID]?.name ?? "").lowercased()
        if name.contains("news") || name.contains("haber") || name.contains("nachrichten") { return -15 }
        if words.contains("live") || words.contains("canli") { return 2 }
        return 0
    }

    static func scorer(_ event: SportEvent) -> (([String]) -> Int?)? {
        let home = event.homeTeam.isEmpty ? Set<String>() : SportMatching.teamTokens(event.homeTeam)
        let away = event.awayTeam.isEmpty ? Set<String>() : SportMatching.teamTokens(event.awayTeam)
        if !home.isEmpty && !away.isEmpty {
            let league = leagueTokens(event.league)
            return { words in
                let h = SportMatching.mentions(words, home), a = SportMatching.mentions(words, away)
                if h && a { return bothTeams }
                if (h || a) && !league.isEmpty && SportMatching.mentions(words, league) && words.count < 40 { return oneTeam }
                return nil
            }
        }
        if !event.homeTeam.isEmpty || !event.awayTeam.isEmpty { return nil }
        let series = seriesPhrases(event)
        if series.isEmpty { return nil }
        let specific = specificTokens(event)
        return { words in
            if !series.contains(where: { SearchText.containsPhrase(words, $0) }) { return nil }
            if specific.isEmpty { return seriesOnly }
            return SportMatching.mentions(words, specific) ? seriesSpecific : nil
        }
    }

    private static func sameProgramHits(_ event: SportEvent, _ guide: SportGuide) -> [Hit] {
        guide.startingBetween(event.start.addingTimeInterval(-300), event.start.addingTimeInterval(300))
            .filter { GuideSeries.cleanTitle($0.title) == event.title }.map { Hit(program: $0, score: sameProgram) }
    }

    static func window(_ event: SportEvent) -> (before: TimeInterval, after: TimeInterval) {
        switch event.kind {
        case "mma": return (90 * 60, 240 * 60)
        case "racing": return (60 * 60, 30 * 60)
        case "tennis": return (60 * 60, min(max((event.end ?? event.start).timeIntervalSince(event.start), 0), 14 * 86400))
        default: return (75 * 60, 20 * 60)
        }
    }

    static func seriesPhrases(_ event: SportEvent) -> [[String]] {
        switch event.kind {
        case "racing": return [["formel", "1"], ["f1"], ["formula", "1"]]
        case "mma": return [["ufc"]]
        case "tennis": return majorTennis(event.title)
        default: return []
        }
    }

    private static func majorTennis(_ title: String) -> [[String]] {
        let w = SearchText.words(title)
        if w.contains("wimbledon") { return [["wimbledon"]] }
        if w.contains("australian") { return [["australian", "open"]] }
        if w.contains("garros") || w.contains("french") { return [["roland", "garros"], ["french", "open"]] }
        if w.contains("us") && w.contains("open") { return [["us", "open"]] }
        if w.contains("finals") { return [["atp", "finals"], ["wta", "finals"]] }
        return []
    }

    static func specificTokens(_ event: SportEvent) -> Set<String> {
        var out = Set<String>()
        for w in SearchText.words(event.title) where w.count >= 4 && !genericEventWords.contains(w) && w.contains(where: \.isLetter) {
            for t in places[w] ?? [w] { out.insert(t) }
        }
        return out
    }

    private static let places: [String: [String]] = [
        "mexico": ["mexico", "mexiko", "meksika"], "brazil": ["brazil", "brasilien", "brezilya"], "paulo": ["paulo", "brasilien", "brezilya"],
        "qatar": ["qatar", "katar"], "abu": ["abu"], "dhabi": ["dhabi"], "vegas": ["vegas"], "japan": ["japan", "japonya"],
        "spain": ["spain", "spanien", "ispanya"], "italy": ["italy", "italien", "italya"], "austria": ["austria", "osterreich", "avusturya"],
        "britain": ["britain", "grossbritannien", "silverstone"], "belgium": ["belgium", "belgien", "belcika"],
        "netherlands": ["netherlands", "niederlande", "hollanda"], "hungary": ["hungary", "ungarn", "macaristan"], "monaco": ["monaco"],
        "canada": ["canada", "kanada"], "china": ["china", "cin"], "australia": ["australia", "australien", "avustralya"],
        "bahrain": ["bahrain", "bahreyn"], "saudi": ["saudi", "saudi-arabien", "suudi"], "azerbaijan": ["azerbaijan", "aserbaidschan", "azerbaycan"],
        "singapore": ["singapore", "singapur"], "miami": ["miami"], "imola": ["imola"], "emilia": ["emilia"],
    ]
    private static let genericEventWords: Set<String> = [
        "fight", "night", "grand", "prix", "formula", "formel", "open", "championship", "finals", "final", "race", "rennen",
        "qualifying", "practice", "sprint", "tennis", "event", "main", "card", "prelims", "city", "united", "states", "arabian",
    ]

    private static func leagueTokens(_ league: String) -> Set<String> {
        Set(SearchText.words(league).filter { $0.count >= 5 && $0 != "league" && $0 != "liga" })
    }
}

/// Sportarten ohne Spielplan-Quelle: Events kommen direkt aus dem Programm (MotoGP, Boxen, Darts, Handball, EuroLeague, Olympia, Türkiye Kupası).
enum GuideSeries {
    static let keyPrefix = "tv:"
    struct Series { let slug: String; let label: String; let sport: String; let phrases: [[String]]; var key: String { keyPrefix + slug } }
    static let all: [Series] = [
        Series(slug: "motogp", label: "MotoGP", sport: "motogp", phrases: [["motogp"], ["moto", "gp"]]),
        Series(slug: "boxing", label: "Boxen (große Kämpfe)", sport: "boxing", phrases: [["boxen"], ["boxing"], ["boks"]]),
        Series(slug: "darts", label: "Darts", sport: "darts", phrases: [["darts"]]),
        Series(slug: "handball", label: "Handball", sport: "handball", phrases: [["handball"], ["hentbol"]]),
        Series(slug: "euroleague", label: "Basketball: EuroLeague", sport: "basketball-eu", phrases: [["euroleague"], ["euroliga"]]),
        Series(slug: "olympia", label: "Olympische Spiele", sport: "olympics", phrases: [["olympia"], ["olympische"], ["olympics"], ["olimpiyat"]]),
        Series(slug: "tur.cup", label: "Türkiye Kupası", sport: "soccer", phrases: [["turkiye", "kupasi"], ["ztk"]]),
    ]
    private static let notEvent: Set<String> = [
        "highlights", "zusammenfassung", "ozet", "ozetler", "ozetleri", "goller", "golleri", "magazin", "news", "nachrichten",
        "vorschau", "preview", "replay", "wiederholung", "tekrar", "rewind", "best", "classics", "doku", "dokumentation",
    ]
    private static let season = NSRegularExpression.make("(?<!\\d)((?:19|20)\\d{2})\\s*[/-]\\s*((?:19|20)?\\d{2})(?!\\d)")
    private static let pairing = NSRegularExpression.make("\\S\\s+(–|-|vs\\.?|v)\\s+\\S", ignoreCase: true)

    static func cleanTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["Live:", "LIVE:", "Canlı:"] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isMarkedLive(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces).lowercased()
        return t.hasPrefix("live") || t.hasPrefix("canlı")
    }

    /// Nennt der Text ein Jahr der Vergangenheit (Archiv)? Laufende Saison „2026/27“ zählt nicht.
    static func mentionsPastYear(_ text: String, year: Int) -> Bool {
        let ns = text as NSString
        var stripped = text
        for m in season.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let start = Int(ns.substring(with: m.range(at: 1))), let endText = Optional(ns.substring(with: m.range(at: 2))) else { continue }
            let end = endText.count == 2 ? start / 100 * 100 + (Int(endText) ?? 0) : (Int(endText) ?? 0)
            if end >= year, let r = Range(m.range, in: stripped) { stripped.replaceSubrange(r, with: " ") }
        }
        return SearchText.words(stripped).contains { $0.count == 4 && (Int($0).map { (1950..<year).contains($0) } ?? false) }
    }

    static func events(series: Series, guide: SportGuide, from: Date, to: Date, calendar: Calendar = .current) -> [SportEvent] {
        var seen = Set<String>()
        var result: [SportEvent] = []
        let year = calendar.component(.year, from: from)
        for p in guide.startingBetween(from.addingTimeInterval(-2 * 86400), to) {
            guard let channel = guide.channels[p.channelID], GuideCatalog.isSportChannel(id: channel.id, names: [channel.name]) else { continue }
            let titleWords = SearchText.words(p.title)
            guard series.phrases.contains(where: { SearchText.containsPhrase(titleWords, $0) }) else { continue }
            let words = SearchText.words(p.text)
            if words.contains(where: { notEvent.contains($0) }) || p.end.timeIntervalSince(p.start) < 25 * 60 { continue }
            if mentionsPastYear(p.text, year: year) { continue }
            let title = cleanTitle(p.title)
            let identity = words.joined(separator: " ")
            if result.contains(where: { $0.title == title && abs($0.start.timeIntervalSince(p.start)) <= 600 }) { continue }
            let live = isMarkedLive(p.title) || words.contains("live") || words.contains("canli")
            let range = NSRange(location: 0, length: (p.text as NSString).length)
            let paired = pairing.firstMatch(in: p.text, range: range) != nil
            if !live && !(paired && seen.insert(identity).inserted) { continue }
            seen.insert(identity)
            guard p.start >= from && p.start <= to else { continue }
            result.append(SportEvent(id: "\(series.key)#\(Int(p.start.timeIntervalSince1970 / 60))-\(stableHash(identity))", league: series.label, sport: series.sport,
                                     title: title, homeTeam: "", awayTeam: "", start: p.start, status: "", channelHint: channel.name, end: p.end))
        }
        return result
    }
}
