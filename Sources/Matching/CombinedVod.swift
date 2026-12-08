import Foundation

/// „Alle Zugänge“ für Filme und Serien: dasselbe Werk (TMDB-ID, sonst bereinigter Titel + Jahr) aus mehreren Zugängen
/// wird zu einem Eintrag. Vorne steht der Eintrag des vordersten Zugangs; die übrigen sind Ausweichquellen.
enum CombinedVod {
    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var movies: [String: [Movie]] = [:]
        func set(_ v: [String: [Movie]]) { lock.lock(); movies = v; lock.unlock() }
        func get(_ id: String) -> [Movie] { lock.lock(); defer { lock.unlock() }; return movies[id] ?? [] }
    }
    private static let lastMovieAlternates = Store()

    private final class SeriesStore: @unchecked Sendable {
        private let lock = NSLock()
        private var series: [String: [Series]] = [:]
        func set(_ v: [String: [Series]]) { lock.lock(); series = v; lock.unlock() }
        func get(_ id: String) -> [Series] { lock.lock(); defer { lock.unlock() }; return series[id] ?? [] }
    }
    private static let lastSeriesAlternates = SeriesStore()

    /// Dieselbe Serie in anderen Zugängen (nur für den Kopf eines Clusters).
    static func alternates(forSeries id: String) -> [Series] { lastSeriesAlternates.get(id) }

    /// Filmquellen anderer Zugänge für denselben Film.
    static func alternates(forMovie id: String) -> [Movie] { lastMovieAlternates.get(id) }

    static func mergeMovies(_ movies: [Movie], accountOrder: [UUID] = []) -> [Movie] {
        guard Set(movies.map(\.accountID)).count > 1 else {
            lastMovieAlternates.set([:])
            return movies
        }
        let rows = movies.enumerated().map { i, m in
            VodSourceRow(id: "\(i)", playlistId: m.accountID.uuidString, categoryId: m.categoryID, name: m.name, year: m.year, tmdbId: nil, sortIndex: i, posterUrl: m.posterURL, rating: m.rating, durationSec: m.durationSec)
        }
        let clusters = VodClusterer.cluster(rows, isSeries: false)
        var alternates: [String: [Movie]] = [:]
        let merged = pick(clusters, movies, account: \.accountID, accountOrder: accountOrder) { head, others in
            if !others.isEmpty { alternates[head.id] = others }
        }
        lastMovieAlternates.set(alternates)
        CombinedStatsBox.update { $0.movies = merged.count }
        return merged
    }

    static func mergeSeries(_ series: [Series], accountOrder: [UUID] = []) -> [Series] {
        guard Set(series.map(\.accountID)).count > 1 else {
            lastSeriesAlternates.set([:])
            return series
        }
        let rows = series.enumerated().map { i, s in
            VodSourceRow(id: "\(i)", playlistId: s.accountID.uuidString, categoryId: s.categoryID, name: s.name, year: s.year, tmdbId: nil, sortIndex: i, posterUrl: s.posterURL, rating: s.rating, durationSec: nil)
        }
        var alternates: [String: [Series]] = [:]
        let merged = pick(VodClusterer.cluster(rows, isSeries: true), series, account: \.accountID, accountOrder: accountOrder) { head, others in
            if !others.isEmpty { alternates[head.id] = others }
        }
        lastSeriesAlternates.set(alternates)
        CombinedStatsBox.update { $0.series = merged.count }
        return merged
    }

    /// Je Cluster der Eintrag des vordersten Zugangs (Reihenfolge des ersten Auftretens), bei Gleichstand der frühere.
    private static func pick<T>(_ clusters: [Cluster<VodSourceRow>], _ items: [T], account: (T) -> UUID, accountOrder: [UUID], _ onHead: (T, [T]) -> Void) -> [T] {
        let order = CombinedConfig.ranks(order: accountOrder, present: items.map(account))
        var out: [(Int, T)] = []
        for cluster in clusters {
            let idx = cluster.members.compactMap { Int($0.id) }.sorted { a, b in
                let oa = order[account(items[a])] ?? 0, ob = order[account(items[b])] ?? 0
                return oa != ob ? oa < ob : a < b
            }
            guard let first = idx.first else { continue }
            onHead(items[first], idx.dropFirst().map { items[$0] })
            out.append((first, items[first]))
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
