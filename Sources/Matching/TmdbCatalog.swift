import Foundation

/// TMDB-Kataloge für die Startseite („neueste“, „bestbewertet“) mit Abgleich gegen die eigene Bibliothek
/// (Android: TmdbApi.homeCatalog, TmdbRepositoryImpl.homeRecommendations/libraryMatch).
struct TmdbRecommendation: Identifiable, Hashable, Sendable {
    var tmdbID: Int
    var isSeries: Bool
    var title: String
    var originalTitle: String?
    var year: String?
    var rating: Double?
    var overview: String?
    var posterURL: String?
    var genres: [String]
    var id: String { (isSeries ? "tv:" : "movie:") + String(tmdbID) }
}

enum TmdbFeed: String, Sendable { case newest, topRated }

enum TmdbCatalog {
    static let rowLimit = 18
    static let cacheTTL: TimeInterval = 6 * 3600

    static func path(series: Bool, feed: TmdbFeed, today: String) -> String {
        switch (series, feed) {
        case (false, .newest): return "discover/movie?language=de-DE&include_adult=false&include_video=false&page=1&sort_by=primary_release_date.desc&primary_release_date.lte=\(today)&vote_count.gte=10"
        case (true, .newest): return "discover/tv?language=de-DE&include_adult=false&page=1&sort_by=first_air_date.desc&first_air_date.lte=\(today)&vote_count.gte=5"
        case (false, .topRated): return "discover/movie?language=de-DE&include_adult=false&include_video=false&page=1&sort_by=vote_average.desc&vote_count.gte=500"
        case (true, .topRated): return "discover/tv?language=de-DE&include_adult=false&page=1&sort_by=vote_average.desc&vote_count.gte=100"
        }
    }

    /// Antwort von `discover` → Empfehlungen. Einträge ohne Kennung oder Titel fallen weg; doppelte Kennungen auch.
    static func parse(_ data: Data, series: Bool) -> [TmdbRecommendation] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return [] }
        var seen = Set<Int>()
        var out: [TmdbRecommendation] = []
        for item in results {
            guard let id = item["id"] as? Int, id > 0, seen.insert(id).inserted,
                  let title = (item[series ? "name" : "title"] as? String)?.trimmingCharacters(in: .whitespaces), title.count >= 2 else { continue }
            let date = (item[series ? "first_air_date" : "release_date"] as? String) ?? ""
            let year = date.count >= 4 ? String(date.prefix(4)) : nil
            let vote = (item["vote_average"] as? Double) ?? 0
            let original = (item[series ? "original_name" : "original_title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let overview = (item["overview"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let poster = (item["poster_path"] as? String).flatMap { $0.isEmpty ? nil : "https://image.tmdb.org/t/p/w500\($0)" }
            let genres = TmdbGenreNames.of((item["genre_ids"] as? [Int]) ?? [])
            out.append(TmdbRecommendation(tmdbID: id, isSeries: series, title: title, originalTitle: original, year: year,
                                          rating: vote > 0 ? vote : nil, overview: overview, posterURL: poster, genres: genres))
            if out.count >= rowLimit { break }
        }
        return out
    }

    struct Copy: Sendable {
        var movie: Movie?
        var series: Series?
        var approximate: Bool
    }

    /// Passende Kopie in der Bibliothek je Empfehlung (Schlüssel: `rec.id`): gleicher Typ, Jahr gleich (wenn beide bekannt),
    /// Titel gleich oder ähnlich; exakte zuerst. Rechenintensiv bei 100 000+ Titeln: nur abseits des Hauptthreads aufrufen.
    static func matches(_ recs: [TmdbRecommendation], movies: [Movie], series: [Series]) -> [String: Copy] {
        let needMovies = recs.contains { !$0.isSeries }, needSeries = recs.contains { $0.isSeries }
        let preparedMovies: [(Movie, TmdbTitleMatcher.Prepared)] = needMovies ? movies.compactMap { m in TmdbTitleMatcher.prepare(library: m.name).map { (m, $0) } } : []
        let preparedSeries: [(Series, TmdbTitleMatcher.Prepared)] = needSeries ? series.compactMap { s in TmdbTitleMatcher.prepare(library: s.name).map { (s, $0) } } : []
        var out: [String: Copy] = [:]
        for rec in recs {
            if Task.isCancelled { return out }
            let side = TmdbTitleMatcher.prepare(catalog: [rec.title] + (rec.originalTitle.map { [$0] } ?? []))
            func yearsFit(_ local: String?) -> Bool {
                guard let a = rec.year, let b = local?.prefix(4), b.count == 4 else { return true }
                return a == String(b)
            }
            var approx: Copy?
            if rec.isSeries {
                for (s, prepared) in preparedSeries where yearsFit(s.year) {
                    switch TmdbTitleMatcher.compare(side, prepared) {
                    case .exact?: approx = Copy(movie: nil, series: s, approximate: false)
                    case .approximate?: if approx == nil { approx = Copy(movie: nil, series: s, approximate: true) }
                    case nil: break
                    }
                    if approx?.approximate == false { break }
                }
            } else {
                for (m, prepared) in preparedMovies where yearsFit(m.year) {
                    switch TmdbTitleMatcher.compare(side, prepared) {
                    case .exact?: approx = Copy(movie: m, series: nil, approximate: false)
                    case .approximate?: if approx == nil { approx = Copy(movie: m, series: nil, approximate: true) }
                    case nil: break
                    }
                    if approx?.approximate == false { break }
                }
            }
            if let approx { out[rec.id] = approx }
        }
        return out
    }
}

actor TmdbCatalogService {
    private let session = URLSession(configuration: .ephemeral)
    private var cache: (key: Int, at: Date, rows: [String: [TmdbRecommendation]])?

    /// Vier Listen (Filme/Serien × neueste/bestbewertet), 6 h zwischengespeichert; Fehler eines Feeds leeren nur diesen.
    func load(apiKey: String, now: Date = Date()) async -> [String: [TmdbRecommendation]] {
        let key = apiKey.hashValue
        if let c = cache, c.key == key, now.timeIntervalSince(c.at) < TmdbCatalog.cacheTTL { return c.rows }
        let today = ISO8601DateFormatter().string(from: now).prefix(10)
        var rows: [String: [TmdbRecommendation]] = [:]
        for series in [false, true] {
            for feed in [TmdbFeed.newest, .topRated] {
                rows[Self.rowKey(series: series, feed: feed)] = await fetch(apiKey: apiKey, series: series, feed: feed, today: String(today))
            }
        }
        if rows.values.contains(where: { !$0.isEmpty }) {
            cache = (key, now, rows)
        }
        return rows
    }

    static func rowKey(series: Bool, feed: TmdbFeed) -> String { "\(series ? "tv" : "movie").\(feed.rawValue)" }

    private func fetch(apiKey: String, series: Bool, feed: TmdbFeed, today: String) async -> [TmdbRecommendation] {
        guard var c = URLComponents(string: "https://api.themoviedb.org/3/" + TmdbCatalog.path(series: series, feed: feed, today: today)) else { return [] }
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = c.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 8 * 1024 * 1024 else { return [] }
        return TmdbCatalog.parse(data, series: series)
    }
}
