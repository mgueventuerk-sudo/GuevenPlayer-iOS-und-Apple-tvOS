import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class CombinedFingerprintTests: XCTestCase {
    private let a = UUID(), b = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func channel(_ id: String, _ account: UUID, _ name: String, epg: String = "", pos: Int, logo: String? = nil, catchup: Int = 0) -> Channel {
        Channel(id: id, accountID: account, name: name, originalName: name, logoURL: logo, streamURL: "http://x/\(id)", categoryID: "c", epgKey: epg, catchupDays: catchup, listPosition: pos)
    }

    private func program(_ account: UUID, _ key: String, _ title: String, minutes: Int) -> EpgProgram {
        let start = now.addingTimeInterval(Double(minutes) * 60)
        return EpgProgram(id: "\(key)-\(minutes)", accountID: account, channelKey: key, title: title, description: nil, start: start, end: start.addingTimeInterval(1800))
    }

    func testJvmHashMatchesJavaStringHashCode() {
        XCTAssertEqual(EpgFingerprints.jvmHash("abc"), 96354)
        XCTAssertEqual(EpgFingerprints.jvmHash(""), 0)
    }

    func testPrintsAreEqualForSameProgramAndDifferForOtherProgram() {
        let titles = ["Nachrichten", "Wetter", "Krimi", "Quiz"]
        func epg(_ acc: UUID, _ key: String, _ t: [String]) -> [EpgProgram] { t.enumerated().map { program(acc, key, $1, minutes: $0 * 30) } }
        let rows = [
            ChannelSourceRow.make(id: "0", playlistId: a.uuidString, categoryId: "c", name: "Alpha Eins", logoUrl: nil, epgChannelId: "k1", epgKey: "k1", sortIndex: 0, catchupDays: 0),
            ChannelSourceRow.make(id: "1", playlistId: b.uuidString, categoryId: "c", name: "Zeta Zwei", logoUrl: nil, epgChannelId: "k2", epgKey: "k2", sortIndex: 0, catchupDays: 0),
        ]
        let same = EpgFingerprints.of(rows: rows, programs: epg(a, "k1", titles) + epg(b, "k2", titles), now: now)
        XCTAssertNotNil(same.link["0"])
        XCTAssertEqual(same.link["0"], same.link["1"])
        let other = EpgFingerprints.of(rows: rows, programs: epg(a, "k1", titles) + epg(b, "k2", ["Oper", "Ballett", "Konzert", "Lesung"]), now: now)
        XCTAssertNotEqual(other.link["0"], other.link["1"])
        XCTAssertTrue(EpgFingerprints.of(rows: rows, programs: [], now: now).link.isEmpty)
    }

    func testSameNameButDisjointProgramsStayApart() {
        func epg(_ acc: UUID, _ t: [String]) -> [EpgProgram] { t.enumerated().map { program(acc, "k", $1, minutes: $0 * 30) } }
        let chans = [channel("1", a, "Sender Eins HD", epg: "k", pos: 0), channel("2", b, "Sender Eins HD", epg: "k", pos: 0)]
        let shared = epg(a, ["Nachrichten", "Wetter", "Krimi", "Quiz"]) + epg(b, ["Nachrichten", "Wetter", "Krimi", "Quiz"])
        let disjoint = epg(a, ["Nachrichten", "Wetter", "Krimi", "Quiz"]) + epg(b, ["Oper", "Ballett", "Konzert", "Lesung"])
        XCTAssertEqual(CombinedChannels.merge(chans, epg: shared, now: now).channels.count, 1)
        XCTAssertEqual(CombinedChannels.merge(chans, epg: disjoint, now: now).channels.count, 2)
    }

    func testHeadKeepsFirstAccountOrderLogoAndCatchupFallback() {
        let chans = [
            channel("a1", a, "Das Erste HD", epg: "ard.de", pos: 5),
            channel("b1", b, "Das Erste FHD", epg: "ard.de", pos: 1, logo: "http://logo", catchup: 7),
            channel("b2", b, "Beta Sender", pos: 0),
        ]
        let out = CombinedChannels.merge(chans).channels
        XCTAssertEqual(out.map(\.id), ["a1", "b2"], "vorderer Zugang zuerst")
        XCTAssertEqual(out[0].logoURL, "http://logo")
        XCTAssertEqual(out[0].catchupDays, 7)
        XCTAssertEqual(CombinedStatsBox.latest?.channels, 2)
        XCTAssertEqual(CombinedStatsBox.latest?.accounts, 2)
    }

    func testCatalogLineAndSummary() {
        XCTAssertEqual(CombinedStats.catalogLine(nil), "Stand: mitgelieferter Katalog.")
        var s = CombinedStats(); s.channels = 1200; s.sources = 3000; s.identified = 2500; s.catalogSize = 30255
        XCTAssertTrue(s.summary.contains("2.500 von 3.000"))
    }
}
