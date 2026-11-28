import Foundation

/// Woher eine Zuordnung stammt (Port von domain/model/MatchSource.kt, ohne die Beweis-Quellen, die iOS nicht hat).
enum MatchSource: Sendable, Equatable {
    case confirmed, guide, timeslot, station, epg, guideWeak, keyword, manual, eventName, conflict

    static let displayMin = 45
    static let rightsConflict = 46

    var label: String {
        switch self {
        case .confirmed: return "vom Anbieter bestätigt"
        case .guide: return "laut TV-Programm"
        case .timeslot: return "laut Zeitfenster (bewährt)"
        case .station: return "laut Sendeliste"
        case .epg: return "laut EPG des Anbieters"
        case .guideWeak: return "laut TV-Programm, unsicher"
        case .keyword: return "laut EPG-Stichwort"
        case .manual: return "von dir zugeordnet"
        case .eventName: return "laut Sendername"
        case .conflict: return "widerspricht den Senderechten"
        }
    }

    /// Geraten = nicht aus einer Quelle belegt, die beide Teams nennt.
    var guessed: Bool { [.guideWeak, .keyword, .manual, .eventName, .conflict].contains(self) }

    /// Bänder wie bei Android (Untergrenzen inklusive +1 Bonus für den aktiven Zugang).
    static func of(score: Int) -> MatchSource {
        switch score {
        case 105...: return .confirmed
        case 90...: return .guide
        case 88...: return .timeslot
        case 85...: return .station
        case 80...: return .epg
        case 70...: return .guideWeak
        case 55...: return .keyword
        case 50...: return .manual
        case displayMin...: return .conflict
        case 40...: return .eventName
        default: return .conflict
        }
    }
}

/// Rechte-Tabelle (Saison 2026/27, Stand 05.11.2026 laut Android): wer welchen Wettbewerb in welchem Land überträgt.
/// Bewusst KEIN harter Filter: Rechte sind oft geteilt und Tabellen veralten. Ein Sender gegen die Tabelle wird nur als
/// „widerspricht den Senderechten“ markiert. Länder ohne Eintrag: keine Aussage.
enum SportRights {
    struct Competition: Sendable {
        let id: String
        let espnKey: String?
        let names: [String]
    }

    struct Entry: Sendable {
        let competition: String
        let country: String
        let families: Set<String>
        let source: String
    }

    static let competitions: [Competition] = [
        .init(id: "premier-league", espnKey: "espn:soccer/eng.1", names: ["premier league"]),
        .init(id: "laliga", espnKey: "espn:soccer/esp.1", names: ["laliga", "la liga"]),
        .init(id: "bundesliga", espnKey: "espn:soccer/ger.1", names: ["bundesliga"]),
        .init(id: "serie-a", espnKey: "espn:soccer/ita.1", names: ["serie a"]),
        .init(id: "ligue-1", espnKey: "espn:soccer/fra.1", names: ["ligue 1"]),
        .init(id: "super-lig", espnKey: "espn:soccer/tur.1", names: ["super lig", "trendyol super lig"]),
        .init(id: "champions-league", espnKey: "espn:soccer/uefa.champions", names: ["champions league", "uefa champions league"]),
        .init(id: "europa-league", espnKey: "espn:soccer/uefa.europa", names: ["europa league", "uefa europa league"]),
        .init(id: "ufc", espnKey: "espn:mma/ufc", names: ["ufc"]),
    ]

    static let entries: [Entry] = [
        .init(competition: "bundesliga", country: "DE", families: ["sky", "dazn", "sat1"], source: "tvmovie.de/ran.de 2025: Sky Fr 20:30 + Sa 15:30/18:30, DAZN Sa-Konferenz + So, Sat.1 9 Spiele (gilt bis 2028/29)"),
        .init(competition: "champions-league", country: "DE", families: ["dazn", "prime"], source: "test.de/tvmovie.de 2025/26: DAZN 186 Spiele, Prime 17 (bis 2026/27)"),
        .init(competition: "europa-league", country: "DE", families: ["rtl", "sky"], source: "sportbusiness.com, ran.de 2026/27: RTL/Nitro/RTL+, Sky bis zu 10 Spiele je Spieltag"),
        .init(competition: "premier-league", country: "DE", families: ["sky", "dazn"], source: "fussball.tv, tv-angebote.de: Sky (große Auswahl) und DAZN"),
        .init(competition: "laliga", country: "DE", families: ["dazn"], source: "fussball.tv, tv-angebote.de: DAZN"),
        .init(competition: "serie-a", country: "DE", families: ["dazn"], source: "fussball.tv: DAZN"),
        .init(competition: "ufc", country: "DE", families: ["dazn"], source: "sportcal.com: DAZN verlängert UFC-Rechte für Deutschland bis 2027"),
        .init(competition: "ufc", country: "AT", families: ["dazn"], source: "advanced-television.com: DAZN verlängert UFC in DACH"),
        .init(competition: "super-lig", country: "TR", families: ["bein"], source: "beinsports.com.tr / gzt.com 2026/27: beIN Sports"),
        .init(competition: "premier-league", country: "TR", families: ["bein"], source: "gzt.com 2026/27: beIN verlängert bis 2027/28"),
        .init(competition: "laliga", country: "TR", families: ["ssport"], source: "gzt.com/teknoblog 2026/27: S Sport / S Sport Plus"),
        .init(competition: "serie-a", country: "TR", families: ["ssport"], source: "gzt.com/teknoblog 2026/27: S Sport / S Sport Plus"),
        .init(competition: "bundesliga", country: "TR", families: ["ssport"], source: "gzt.com/teknoblog 2026/27: S Sport / S Sport Plus"),
        .init(competition: "champions-league", country: "TR", families: ["trt", "tabii"], source: "gzt.com 2026/27: TRT und tabii"),
    ]

    /// Senderfamilien und die Wörter, an denen man sie im Kanalnamen erkennt (gefaltet, als Wortfolge). Reihenfolge wie Android.
    static let families: [(key: String, phrases: [[String]])] = [
        ("sky", [["sky"]]), ("dazn", [["dazn"]]), ("sat1", [["sat", "1"], ["sat1"]]),
        ("prime", [["prime"], ["amazon"]]), ("rtl", [["rtl"], ["nitro"], ["rtlplus"]]), ("magenta", [["magenta"]]),
        ("ard", [["ard"], ["das", "erste"]]), ("zdf", [["zdf"]]), ("bein", [["bein"]]), ("ssport", [["s", "sport"]]),
        ("trt", [["trt"]]), ("tabii", [["tabii"]]), ("tod", [["tod"]]), ("exxen", [["exxen"]]),
    ]

    enum Verdict: Sendable { case allowed, conflict, unknown }

    /// Wettbewerb eines Spiels: über den ESPN-Schlüssel, sonst über den Liganamen (ohne Akzente, klein).
    static func competition(of event: SportEvent) -> Competition? {
        if let key = event.leagueKey, let c = competitions.first(where: { $0.espnKey == key }) { return c }
        let name = SearchText.words(event.league).joined(separator: " ")
        return competitions.first { $0.names.contains(name) }
    }

    /// Senderfamilie eines Kanalnamens, nil = keine bekannte Familie.
    static func family(of channelName: String) -> String? {
        let words = SearchText.words(channelName)
        return families.first { f in f.phrases.contains { SearchText.containsPhrase(words, $0) } }?.key
    }

    /// Passt der Sender (Land z. B. „de“) zu den Rechten des Spiels? `.unknown`, wenn Wettbewerb, Land oder Familie fehlen.
    static func verdict(event: SportEvent, channelName: String, country: String?) -> Verdict {
        guard let entry = entry(for: event, country: country), let family = family(of: channelName) else { return .unknown }
        return entry.families.contains(family) ? .allowed : .conflict
    }

    private static func entry(for event: SportEvent, country: String?) -> Entry? {
        guard let competition = competition(of: event), var code = country?.uppercased() else { return nil }
        if code == "UK" { code = "GB" }
        return entries.first { $0.competition == competition.id && $0.country == code }
    }

    /// Senderfamilien mit Rechten für das Spiel in diesen Ländern.
    static func families(for event: SportEvent, countries: Set<String>) -> Set<String> {
        guard let competition = competition(of: event) else { return [] }
        return Set(entries.filter { $0.competition == competition.id && countries.contains($0.country) }.flatMap(\.families))
    }
}
