import Foundation

/// Sportmonks v3 (Fußball) mit eigenem Schlüssel (Android: SportmonksSource). Der Schlüssel geht nur im Kopf
/// „Authorization“ an api.sportmonks.com, nie in die Adresse; Folgeseiten nur bei gleichem Host.
enum Sportmonks {
    static let base = "https://api.sportmonks.com/v3/football"
    static let maxPages = 6

    /// Zustände laut Doku v3: 1/13 kommend, 5/7/8 beendet, Spielphasen = läuft; sonst unbekannt (nil).
    static func statusText(_ stateID: Int) -> String? {
        switch stateID {
        case 1, 13: return "scheduled"
        case 5, 7, 8: return "final"
        case 2, 3, 4, 6, 9, 21, 22, 25: return "in progress"
        default: return nil
        }
    }

    /// api_token=… aus einer vom Server gelieferten Adresse entfernen.
    static func withoutToken(_ url: String) -> String {
        let re = NSRegularExpression.make("([?&])api_token=[^&#]*&?")
        var s = re.replace(in: url) { m, ns in re.group(m, 1, in: ns) ?? "" }
        while s.hasSuffix("&") || s.hasSuffix("?") { s.removeLast() }
        return s
    }

    /// Nächste Seite, nur wenn sie zu Sportmonks gehört (mit „/“ abgeschlossen: nicht „….sportmonks.com.fremd.example“).
    static func nextPage(_ json: [String: Any]) -> String? {
        guard let p = json["pagination"] as? [String: Any], (p["has_more"] as? Bool) == true,
              let next = p["next_page"] as? String, next.hasPrefix("https://api.sportmonks.com/") else { return nil }
        return withoutToken(next)
    }

    static func parse(_ json: [String: Any], leagueName: String) -> [SportEvent] {
        guard let data = json["data"] as? [[String: Any]] else { return [] }
        return data.compactMap { f in
            guard let ts = (f["starting_at_timestamp"] as? Double) ?? (f["starting_at_timestamp"] as? Int).map(Double.init), ts > 0,
                  let id = f["id"] as? Int else { return nil }
            var home = "", away = ""
            for p in (f["participants"] as? [[String: Any]]) ?? [] {
                let name = (p["name"] as? String) ?? ""
                if ((p["meta"] as? [String: Any])?["location"] as? String) == "home" { home = name } else { away = name }
            }
            let leagueID = (f["league_id"] as? Int) ?? 0
            return SportEvent(id: "sm:\(leagueID)#\(id)", league: leagueName, sport: "soccer",
                              title: (!home.isEmpty && !away.isEmpty) ? "\(home) – \(away)" : ((f["name"] as? String) ?? "Spiel"),
                              homeTeam: home, awayTeam: away, start: Date(timeIntervalSince1970: ts),
                              status: statusText((f["state_id"] as? Int) ?? 0) ?? "scheduled", channelHint: nil)
        }
    }
}

final class SportmonksService: @unchecked Sendable {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    /// Spiele der angegebenen Liga-Kennungen für die nächsten `days` Tage; leer bei Fehler.
    func fixtures(leagueIDs: [Int], key: String, days: Int = 3, now: Date = Date()) async -> [SportEvent] {
        guard !key.isEmpty, !leagueIDs.isEmpty else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        let from = f.string(from: now), to = f.string(from: now.addingTimeInterval(Double(days) * 86400))
        var out: [SportEvent] = []
        for id in leagueIDs.prefix(10) {
            var next: String? = "\(Sportmonks.base)/fixtures/between/\(from)/\(to)?include=participants&filters=fixtureLeagues:\(id)&per_page=50"
            var pages = 0
            while let urlString = next, pages < Sportmonks.maxPages, let url = URL(string: urlString) {
                pages += 1
                var request = URLRequest(url: url)
                request.setValue(key, forHTTPHeaderField: "Authorization")
                guard let (data, response) = try? await session.data(for: request, delegate: NoRedirect()),
                      (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { break }
                out += Sportmonks.parse(json, leagueName: "Fußball").filter { $0.id.hasPrefix("sm:\(id)#") }
                next = Sportmonks.nextPage(json)
            }
        }
        return out
    }
}
