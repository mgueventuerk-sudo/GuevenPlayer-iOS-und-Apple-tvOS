import Foundation

// Port von data/sport/ChannelEventMatcher.kt (reine Logik), ChannelFamily.kt, StationNames.kt und den
// Namensfunktionen aus guide/GuideCatalog.kt. Ohne Datenbank: Eingaben sind Arrays, Ausgaben Zuordnungen mit Score.

/// Länder-Vorsatz und Vergleichsschlüssel von Sendernamen (GuideCatalog).
enum GuideNames {
    static let countries: Set<String> = [
        "de", "at", "ch", "tr", "uk", "nl", "fr", "it", "es", "pl", "pt", "us", "ar",
        "gb", "en", "ger", "tur", "be", "dk", "se", "no", "gr", "ro", "al", "rs", "hr", "ba",
    ]
    private static let quality: Set<String> = [
        "hd", "fhd", "uhd", "sd", "hq", "lq", "4k", "8k", "hevc", "h265", "h264", "raw", "50fps", "60fps", "1080p",
        "1080i", "720p", "2160p", "hdr", "backup", "orig", "vip", "live", "tv",
    ]
    private static let prefix = NSRegularExpression.make("^\\W*([a-z]{2,3})\\s*[|:\\]\\-┃▎│¦/]+\\s*")

    static func canonicalCountry(_ code: String) -> String {
        switch code.lowercased() {
        case "gb", "en": return "uk"
        case "ger": return "de"
        case "tur": return "tr"
        case let c: return c
        }
    }

    private static func plain(_ s: String) -> String { TextFold.plain(s).lowercased() }

    /// Land aus dem Vorsatz des Sendernamens („DE| SKY SPORT“ → de), sonst nil.
    static func countryOfName(_ name: String) -> String? {
        let p = plain(name)
        guard let m = prefix.firstMatch(in: p) else { return nil }
        let code = prefix.group(m, 1, in: p as NSString) ?? ""
        return countries.contains(code) ? canonicalCountry(code) : nil
    }

    /// Vergleichsschlüssel: ohne Länder-Vorsatz, Qualitätsangaben und Satzzeichen.
    static func nameKey(_ raw: String) -> String {
        var s = plain(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if countryOfName(s) != nil { s = prefix.replace(in: s, with: "") }
        let text = s.replacingOccurrences(of: "+", with: " plus ").replacingOccurrences(of: "&amp;", with: "&")
        return SearchText.words(text).filter { !quality.contains($0) }.joined()
    }
}

/// Sendernamen aus Online-Sendelisten an die Namen der Anbieter angleichen („beIN SPORTS 2 Türkiye“ ↔ „|TR| BEIN SPORTS 2 FHD“).
enum StationNames {
    private static let nonWord = NSRegularExpression.make("[^\\p{L}\\p{N}+]+")

    /// Normalisierter Name ohne Länderwörter (Türkiye, Turkey, Deutschland, TR, DE …); die Sendernummer bleibt.
    static func withoutCountry(_ name: String) -> String {
        let words = nonWord.split(name).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && CountryDetector.codeFor($0) == nil }
        let joined = words.joined(separator: " ")
        return NameNormalizer.normalize(joined.trimmingCharacters(in: .whitespaces).isEmpty ? name : joined)
    }

    /// Ohne Land beim Sender passt jeder Kanal; sonst nur dasselbe Land oder ein Kanal ohne Länderangabe.
    static func sameCountry(station: String, channel: String) -> Bool {
        guard let wanted = GuideNames.countryOfName(station) else { return true }
        guard let actual = GuideNames.countryOfName(channel) else { return true }
        return wanted == actual
    }
}

/// Senderfamilien („beIN SPORTS 1“, „… 2“ …) für den von Hand gewählten Ersatzsender einer Liga.
enum ChannelFamily {
    /// So lange gilt ein Sender als belegt (Spiel inkl. Vor- und Nachbericht).
    static let slot: TimeInterval = 2 * 3600 + 15 * 60
    static let maxNumber = 10

    private static let number = NSRegularExpression.make("(?<![\\p{L}\\p{N}])(\\d{1,2})(?![\\p{L}\\p{N}])")

    private static func lastNumber(_ name: String) -> NSTextCheckingResult? {
        number.matches(in: name, range: NSRange(location: 0, length: (name as NSString).length)).last
    }

    /// Nummer des Senders in seiner Familie; nil = keine Nummer im Namen.
    static func numberOf(_ name: String) -> Int? {
        guard let m = lastNumber(name) else { return nil }
        return Int((name as NSString).substring(with: m.range))
    }

    /// Namen der Geschwister (Nummer → Name) bis `maxNumber`; leer ohne Nummer.
    static func siblingNames(_ name: String) -> [(Int, String)] {
        guard let m = lastNumber(name) else { return [] }
        let ns = name as NSString
        return (1...maxNumber).map { n in (n, ns.replacingCharacters(in: m.range, with: String(n))) }
    }

    /// Verteilt offene Spiele (ID, Anstoß) auf die Familie. `busy`: Anstoß → schon sicher belegter Sender.
    /// Je Spiel der erste Sender, der zur Anstoßzeit frei ist; sind alle belegt, bekommt das Spiel keinen.
    static func allocate<C: Equatable>(open: [(id: String, start: Date)], family: [C], busy: [(start: Date, channel: C)] = []) -> [String: C] {
        if family.isEmpty { return [:] }
        var taken = busy
        var result: [String: C] = [:]
        let ordered = open.sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
        for (id, start) in ordered {
            guard let free = family.first(where: { c in !taken.contains { $0.channel == c && overlaps($0.start, start) } }) else { continue }
            result[id] = free
            taken.append((start, free))
        }
        return result
    }

    private static func overlaps(_ a: Date, _ b: Date) -> Bool {
        a < b.addingTimeInterval(slot) && b < a.addingTimeInterval(slot)
    }
}

/// Quellen-Scores (MatchSource): höher = sicherer.
enum SportScore {
    static let station = 85
    static let epgBothTeams = 80
    static let epgSeries = 60
    static let manual = 50
}

enum SportMatching {
    /// EPG-Fenster um den Anstoß.
    static let window: TimeInterval = 45 * 60

    /// Englische Namen der Quelle → Schreibweise im deutschen EPG (gefaltet, ohne Akzente).
    private static let aliases: [String: [String]] = [
        "munich": ["munchen"], "cologne": ["koln"], "nuremberg": ["nurnberg"], "hanover": ["hannover"],
        "monchengladbach": ["monchengladbach", "gladbach"], "athens": ["athen"], "turin": ["turin"],
        "milan": ["mailand", "milan"], "rome": ["rom", "roma"], "lisbon": ["lissabon"], "prague": ["prag"],
        "vienna": ["wien"], "copenhagen": ["kopenhagen"], "belgrade": ["belgrad"], "seville": ["sevilla"],
        "dortmund": ["dortmund", "bvb"], "schalke": ["schalke", "s04"], "hamburger": ["hamburger", "hamburg", "hsv"],
        "hamburg": ["hamburg", "hsv"], "leverkusen": ["leverkusen", "b04"], "gladbach": ["gladbach", "bmg"],
        "karlsruher": ["karlsruher", "ksc"], "galatasaray": ["galatasaray", "gs"], "fenerbahce": ["fenerbahce", "fb"],
        "besiktas": ["besiktas", "bjk"],
    ]
    private static let aliasValues: Set<String> = Set(aliases.values.flatMap { $0 })

    /// Wörter, die viele Vereine tragen – sie sagen nichts darüber, welches Team gemeint ist.
    private static let generic: Set<String> = [
        "fc", "sc", "sv", "vfb", "vfl", "tsg", "fsv", "ssv", "rb", "bsc", "ac", "as", "ss", "cf", "cd", "ud", "sd", "rc",
        "afc", "fk", "sk", "bk", "if", "kv", "club", "borussia", "eintracht", "bayer", "real", "city", "united", "athletic",
        "sporting", "sport", "olympique", "racing", "de", "la", "del", "of", "the", "and", "und", "1",
    ]

    /// Markante Wörter eines Teams: „Borussia Dortmund“ → [dortmund, bvb]; eines davon muss im EPG-Titel stehen.
    static func teamTokens(_ team: String) -> Set<String> {
        var out = Set<String>()
        for w in SearchText.words(team) {
            guard w.unicodeScalars.contains(where: { $0.isLetterChar }), !generic.contains(w) else { continue }
            for t in aliases[w] ?? [w] where t.count >= 4 || aliasValues.contains(t) { out.insert(t) }
        }
        return out
    }

    /// Wort genau gleich, oder bei langen Namen als Wortanfang („hamburg“ in „Hamburger SV“).
    static func mentions(_ words: [String], _ tokens: Set<String>) -> Bool {
        words.contains { w in tokens.contains { t in w == t || (t.count >= 6 && w.hasPrefix(t)) } }
    }

    /// Stichwörter für Serien ohne Teams (gefaltet, als Wortfolge).
    static func seriesKeywords(sport: String) -> [[String]] {
        switch sport {
        case "racing": return [["formel", "1"], ["f1"], ["formula", "1"]]
        case "mma": return [["ufc"]]
        default: return []
        }
    }

    /// Sendungen, die das Spiel nennen: ±45 min um den Anstoß; beide Teams → 80, Serie ohne Teams → 60.
    static func epgMatches(event: SportEvent, programs: [EpgProgram]) -> [(program: EpgProgram, score: Int)] {
        let home = teamTokens(event.homeTeam)
        let away = teamTokens(event.awayTeam)
        let score: Int
        let accepts: ([String]) -> Bool
        if !home.isEmpty && !away.isEmpty {
            score = SportScore.epgBothTeams
            accepts = { mentions($0, home) && mentions($0, away) }
        } else if event.homeTeam.isEmpty && event.awayTeam.isEmpty {
            let keys = seriesKeywords(sport: event.sport)
            if keys.isEmpty { return [] }
            score = SportScore.epgSeries
            accepts = { w in keys.contains { SearchText.containsPhrase(w, $0) } }
        } else {
            return []
        }
        let from = event.start.addingTimeInterval(-window)
        let to = event.start.addingTimeInterval(window)
        return programs.filter { $0.start >= from && $0.start <= to && accepts(SearchText.words($0.title)) }.map { ($0, score) }
    }

    /// Kanäle zu einem Sendernamen der Online-Quelle: erst exakt, dann ohne Länderzusatz; nur passendes Land.
    static func stationChannels(_ station: String, in channels: [Channel]) -> [Channel] {
        let exact = NameNormalizer.normalize(station)
        let loose = StationNames.withoutCountry(station)
        var byExact: [Channel] = []
        var byLoose: [Channel] = []
        for c in channels {
            let n = NameNormalizer.normalize(c.name)
            if n == exact { byExact.append(c) } else if n == loose { byLoose.append(c) }
        }
        let rows = byExact.isEmpty ? byLoose : byExact
        // Land steht im Rohnamen („TR| BEIN SPORTS 2 FHD“); der saubere Anzeigename trägt es nicht mehr.
        return rows.filter { StationNames.sameCountry(station: station, channel: $0.rawName) }
    }

    /// Land des Wettbewerbs aus dem Schlüssel der Quelle („espn:soccer/tur.1“ → tr); Europapokal/WM/UFC haben keins.
    private static let leagueCountries: [String: String] = [
        "ger": "de", "tur": "tr", "eng": "uk", "sco": "uk", "esp": "es", "ita": "it", "fra": "fr", "ned": "nl",
        "aut": "at", "sui": "ch", "por": "pt", "bel": "be", "gre": "gr", "usa": "us",
    ]
    /// Große türkische Vereine: Spiele zweier davon sind türkische Liga/Pokal, auch ohne Ligaschlüssel.
    private static let turkishClubs: Set<String> = ["galatasaray", "fenerbahce", "besiktas", "trabzonspor", "basaksehir", "konyaspor", "antalyaspor", "alanyaspor", "sivasspor", "kasimpasa", "rizespor", "gaziantep", "samsunspor", "eyupspor", "kayserispor", "hatayspor"]

    static func eventCountry(_ event: SportEvent) -> String? {
        if let key = event.leagueKey, let slash = key.lastIndex(of: "/") {
            let slug = key[key.index(after: slash)...]
            if let code = slug.split(separator: ".").first.map(String.init), let country = leagueCountries[code] { return country }
        }
        let teams = [event.homeTeam, event.awayTeam].map { Set(SearchText.words($0)) }
        if teams.count == 2, teams.allSatisfy({ !$0.isDisjoint(with: turkishClubs) }) { return "tr" }
        return nil
    }

    static func channelCountry(_ channel: Channel) -> String? {
        GuideNames.countryOfName(channel.rawName) ?? CountryDetector.detect(channel.rawName).map(GuideNames.canonicalCountry)
    }

    /// 0 = Sender des Wettbewerbs-Landes, 1 = ohne Länderangabe, 2 = anderes Land; ohne Land des Spiels immer 0.
    static func countryRank(event: SportEvent, channel: Channel) -> Int {
        guard let wanted = eventCountry(event) else { return 0 }
        guard let actual = channelCountry(channel) else { return 1 }
        return actual == wanted ? 0 : 2
    }

    /// Alle Funde eines Spiels, bester Score je Kanal zuerst. Im Zweifel keine Zuordnung.
    static func match(event: SportEvent, channels: [Channel], programs: [EpgProgram]) -> [(channel: Channel, score: Int)] {
        var best: [String: (channel: Channel, score: Int)] = [:]
        func add(_ c: Channel, _ s: Int) {
            if let cur = best[c.id], cur.score >= s { return }
            best[c.id] = (c, s)
        }
        let stations = (event.channelHint ?? "").split(whereSeparator: { ",/|+•·".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        for station in stations { for c in stationChannels(station, in: channels) { add(c, SportScore.station) } }
        let hits = epgMatches(event: event, programs: programs)
        if !hits.isEmpty {
            let score = hits[0].score
            for h in hits {
                if let c = channels.first(where: { $0.accountID == h.program.accountID && $0.epgKey == h.program.channelKey }) ?? channels.first(where: { $0.epgKey == h.program.channelKey }) {
                    add(c, score)
                }
            }
        }
        let checked = best.values.map { (channel: $0.channel, score: rightsChecked(event, $0.channel, $0.score)) }
        return checked.sorted { $0.score != $1.score ? $0.score > $1.score : $0.channel.listPosition < $1.channel.listPosition }
    }

    /// Rechte-Tabelle: Überträgt die Senderfamilie den Wettbewerb in diesem Land laut Tabelle nicht, bleibt der Sender
    /// sichtbar, aber als „widerspricht den Senderechten“. Handzuordnungen bleiben unangetastet.
    static func rightsChecked(_ event: SportEvent, _ channel: Channel, _ score: Int) -> Int {
        if score >= 105 || score == SportScore.manual || score < MatchSource.displayMin { return score }
        let verdict = SportRights.verdict(event: event, channelName: channel.name, country: channelCountry(channel))
        return verdict == .conflict ? MatchSource.rightsConflict : score
    }
}
