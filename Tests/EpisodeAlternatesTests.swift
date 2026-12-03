import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Folgen aus anderen Zugängen als Ersatzquelle: abschaltbar, Standard aus.
@MainActor
final class EpisodeAlternatesTests: XCTestCase {
    private let a = UUID(), b = UUID()

    private func ep(_ id: String, _ account: UUID, _ series: String, s: Int, e: Int) -> Episode {
        Episode(id: id, accountID: account, seriesID: series, season: s, episode: e, title: "Folge \(e)", streamURL: "https://x/\(id)", imageURL: nil, plot: nil, durationSec: nil)
    }

    func testMatchFindsSameSeasonAndEpisodeOncePerList() {
        let l1 = [ep("a1", a, "sa", s: 1, e: 1), ep("a2", a, "sa", s: 1, e: 2)]
        let l2 = [ep("b1", b, "sb", s: 1, e: 2), ep("b2", b, "sb", s: 2, e: 2)]
        XCTAssertEqual(EpisodeAlternates.match(season: 1, episode: 2, in: [l1, l2]).map(\.id), ["a2", "b1"])
        XCTAssertEqual(EpisodeAlternates.match(season: 9, episode: 9, in: [l1, l2]), [])
        XCTAssertEqual(EpisodeAlternates.match(season: 1, episode: 1, in: []), [])
    }

    func testDefaultIsOffAndSurvivesEncodeDecode() throws {
        XCTAssertFalse(AppSettings().episodeAlternates)
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).episodeAlternates)
        var s = AppSettings(); s.episodeAlternates = true
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).episodeAlternates)
    }

    private func store(on: Bool) -> (AppStore, Series, Series) {
        let store = AppStore()
        store.episodes = []
        store.settings.episodeAlternates = on
        let head = Series(id: "sa", accountID: a, name: "Stargate SG-1", posterURL: nil, backdropURL: nil, rating: nil, year: "1997", plot: nil, remoteID: "1", categoryID: "c")
        let other = Series(id: "sb", accountID: b, name: "Stargate SG-1", posterURL: nil, backdropURL: nil, rating: nil, year: "1997", plot: nil, remoteID: "2", categoryID: "c")
        _ = CombinedVod.mergeSeries([head, other])
        store.episodes = [ep("a1", a, "sa", s: 1, e: 1), ep("b1", b, "sb", s: 1, e: 1)]
        return (store, head, other)
    }

    func testOffUsesOnlyOwnEpisode() throws {
        let (store, _, _) = store(on: false)
        let own = store.episodes.first { $0.id == "a1" }!
        XCTAssertEqual(store.rankedSources(for: own).map(\.id), ["a1"])
        XCTAssertTrue(store.playbackItem(for: own).fallbackStreamURLs.isEmpty)
    }

    func testOnAddsOtherAccountAsFallback() throws {
        let (store, _, _) = store(on: true)
        XCTAssertFalse(CombinedVod.alternates(forSeries: "sa").isEmpty, "Serien müssen zusammengeführt sein")
        let own = store.episodes.first { $0.id == "a1" }!
        let item = store.playbackItem(for: own)
        XCTAssertEqual(Set([item.streamURL] + item.fallbackStreamURLs), ["https://x/a1", "https://x/b1"])
    }

    func testOnKeepsAccountOfPreviousEpisodeFirst() throws {
        let (store, _, _) = store(on: true)
        let own = store.episodes.first { $0.id == "a1" }!
        XCTAssertEqual(store.playbackItem(for: own, preferredAccount: b).streamURL, "https://x/b1")
        XCTAssertEqual(store.playbackItem(for: own, preferredAccount: a).streamURL, "https://x/a1")
    }
}
