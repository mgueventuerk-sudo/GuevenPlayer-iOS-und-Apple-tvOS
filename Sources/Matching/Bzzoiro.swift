import Foundation

/// Bzzoiro Sports Data (sports.bzzoiro.com), Fußball kostenlos mit eigenem Schlüssel (Android: BzzoiroSource).
/// Liefert die TV-Sender je Spiel und Land. Der Schlüssel geht nur im Kopf „Authorization: Token …“ an diesen Dienst.
enum Bzzoiro {
    static let base = "https://sports.bzzoiro.com/api"
    static let defaultCountries = ["DE", "AT", "CH", "TR"]
    static let sharedLimit = 3
    static let sameTime: TimeInterval = 30 * 60
    static let pageSize = 200
    static let maxPages = 5

    struct Broadcast: Equatable, Sendable {
        var eventID: Int
        var channel: String
        var start: Date?
    }

    struct Game: Equatable, Sendable {
        var id: Int
        var home: String
        var away: String
        var start: Date
    }

    private static let notTVExact: Set<String> = ["sky go", "wow", "rtl+", "joyn", "prime video", "amazon prime video", "magentatv", "dazn app"]
    private static let notTVParts = ["onefootball", "mediathek", "livestream", "live stream", "news", ".de", ".com", " app", " connect"]

    /// „2026-10-02T01:00:00+00:00“, „…Z“, mit Sekundenbruchteilen; Zone „+02:00“, „+0200“, „+02“.
    static func parseTime(_ value: String) -> Date? {
        guard value.count >= 19 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let utc = f.date(from: String(value.prefix(19))) else { return nil }
        let rest = String(value.dropFirst(19)).drop(while: { $0 == "." || $0.isNumber })
        if rest.isEmpty || rest == "Z" { return utc }
        let sign: Double = rest.hasPrefix("-") ? -1 : 1
        let digits = rest.dropFirst().filter { $0 != ":" }
        guard (2...4).contains(digits.count), digits.allSatisfy(\.isNumber) else { return utc }
        let hours = Double(digits.prefix(2)) ?? 0
        let minutes = Double(digits.dropFirst(2)) ?? 0
        return utc.addingTimeInterval(-sign * (hours * 60 + minutes) * 60)
    }

    /// Feldnamen tolerant lesen: channel_name / channel.name / channel / name; event_id / event.id / event.
    static func parseBroadcast(_ b: [String: Any]) -> Broadcast? {
        func text(_ any: Any?) -> String? {
            guard let s = any as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t == "null" ? nil : t
        }
        func number(_ any: Any?) -> Int? {
            if let i = any as? Int, i > 0 { return i }
            if let d = any as? Double, d > 0 { return Int(d) }
            return nil
        }
        let channelObject = b["channel"] as? [String: Any]
        guard let name = text(b["channel_name"]) ?? text(channelObject?["name"]) ?? (channelObject == nil ? text(b["channel"]) : nil) ?? text(b["name"]) else { return nil }
        guard let id = number(b["event_id"]) ?? number((b["event"] as? [String: Any])?["id"]) ?? number(b["event"]) else { return nil }
        return Broadcast(eventID: id, channel: name, start: (b["event_date"] as? String).flatMap(parseTime))
    }

    static func parseGame(_ o: [String: Any]) -> Game? {
        guard let id = o["id"] as? Int, id > 0, let start = (o["event_date"] as? String).flatMap(parseTime) else { return nil }
        func team(_ k: String) -> String { let s = (o[k] as? String) ?? ""; return s == "null" ? "" : s }
        let home = team("home_team"), away = team("away_team")
        guard !home.isEmpty, !away.isEmpty else { return nil }
        return Game(id: id, home: home, away: away, start: start)
    }

    /// Apps/Streaming-Angebote und Sammelsender („Top Event“, „Mix“: ≥ 3 Spiele zur selben Zeit) entfallen – im Zweifel lieber kein Sender.
    static func cleanStations(_ rows: [Broadcast]) -> [Int: [String]] {
        let tv = rows.filter { b in
            let n = b.channel.trimmingCharacters(in: .whitespaces).lowercased()
            return !notTVExact.contains(n) && !notTVParts.contains(where: { n.contains($0) })
        }
        let byName = Dictionary(grouping: tv) { $0.channel.trimmingCharacters(in: .whitespaces).lowercased() }
        let kept = tv.filter { b in
            guard let start = b.start else { return true }
            let same = (byName[b.channel.trimmingCharacters(in: .whitespaces).lowercased()] ?? [])
                .filter { o in o.start.map { abs($0.timeIntervalSince(start)) <= sameTime } ?? false }
                .map(\.eventID)
            return Set(same).count < sharedLimit
        }
        var out: [Int: [String]] = [:]
        for b in kept {
            let name = b.channel.trimmingCharacters(in: .whitespaces)
            if !(out[b.eventID] ?? []).contains(where: { $0.lowercased() == name.lowercased() }) { out[b.eventID, default: []].append(name) }
        }
        return out
    }

    /// ESPN-Liga → (Name, Land) bei Bzzoiro; verglichen ohne Akzente, klein.
    static let leagueNames: [String: [(String, String)]] = [
        "espn:soccer/ger.1": [("bundesliga", "germany")],
        "espn:soccer/ger.2": [("2. bundesliga", "germany"), ("2.bundesliga", "germany")],
        "espn:soccer/uefa.champions": [("uefa champions league", ""), ("champions league", "")],
        "espn:soccer/eng.1": [("premier league", "england")],
    ]

    static func leagueID(for espnKey: String, leagues: [(id: Int, name: String, country: String)]) -> Int? {
        guard let wanted = leagueNames[espnKey] else { return nil }
        for (name, country) in wanted {
            if let l = leagues.first(where: {
                TextFold.plain($0.name).lowercased() == name && (country.isEmpty || TextFold.plain($0.country).lowercased() == country)
            }) { return l.id }
        }
        return nil
    }

    /// Bzzoiro-Spiel zu einem ESPN-Spiel: beide Teams erkannt, Anstoß höchstens 3 h auseinander.
    static func game(for event: SportEvent, in games: [Game]) -> Game? {
        let home = SportMatching.teamTokens(event.homeTeam), away = SportMatching.teamTokens(event.awayTeam)
        guard !home.isEmpty, !away.isEmpty else { return nil }
        return games.first { g in
            abs(g.start.timeIntervalSince(event.start)) <= 3 * 3600
                && SportMatching.mentions(SearchText.words(g.home), home) && SportMatching.mentions(SearchText.words(g.away), away)
        }
    }
}

final class BzzoiroService: @unchecked Sendable {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c)
    }()

    /// Alle Seiten (limit/next), höchstens 5; „next“ nur, wenn es auf denselben Host zeigt. Redirects werden nicht gefolgt.
    private func pages(_ first: String, key: String) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var next: String? = first
        var n = 0
        let host = URL(string: Bzzoiro.base)?.host
        while let urlString = next, n < Bzzoiro.maxPages, let url = URL(string: urlString), url.host == host, url.scheme == "https" {
            n += 1
            var request = URLRequest(url: url)
            request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request, delegate: NoRedirect())
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw AppError.network("Bzzoiro antwortet nicht") }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { break }
            out += (json["results"] as? [[String: Any]]) ?? []
            let link = json["next"] as? String
            next = (link?.isEmpty == false && link != "null") ? link : nil
        }
        return out
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    /// Sender je ESPN-Spiel (id → Sendernamen); leer bei fehlendem Schlüssel oder Fehler (dann zählen EPG/Handzuordnung).
    func stations(for events: [SportEvent], key: String, countries: [String] = Bzzoiro.defaultCountries) async -> [String: [String]] {
        let keys = Set(events.compactMap(\.leagueKey)).filter { Bzzoiro.leagueNames[$0] != nil }
        guard !key.isEmpty, !keys.isEmpty,
              let from = events.map(\.start).min(), let to = events.map(\.start).max() else { return [:] }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        let range = "date_from=\(day.string(from: from.addingTimeInterval(-86400)))&date_to=\(day.string(from: to.addingTimeInterval(86400)))"
        guard let leagueRows = try? await pages("\(Bzzoiro.base)/leagues/?limit=\(Bzzoiro.pageSize)", key: key) else { return [:] }
        let leagues = leagueRows.compactMap { o -> (id: Int, name: String, country: String)? in
            guard let id = o["id"] as? Int, id > 0 else { return nil }
            return (id, (o["name"] as? String) ?? "", (o["country"] as? String) ?? "")
        }
        var result: [String: [String]] = [:]
        for espnKey in keys {
            guard let leagueID = Bzzoiro.leagueID(for: espnKey, leagues: leagues),
                  let gameRows = try? await pages("\(Bzzoiro.base)/events/?league_id=\(leagueID)&\(range)&limit=\(Bzzoiro.pageSize)", key: key) else { continue }
            let games = gameRows.compactMap(Bzzoiro.parseGame)
            var rows: [Bzzoiro.Broadcast] = []
            for country in countries {
                if let b = try? await pages("\(Bzzoiro.base)/broadcasts/?league_id=\(leagueID)&country_code=\(country)&\(range)&limit=\(Bzzoiro.pageSize)", key: key) {
                    rows += b.compactMap(Bzzoiro.parseBroadcast)
                }
            }
            let stations = Bzzoiro.cleanStations(rows)
            for event in events where event.leagueKey == espnKey {
                if let g = Bzzoiro.game(for: event, in: games), let s = stations[g.id], !s.isEmpty { result[event.id] = s }
            }
        }
        return result
    }
}
