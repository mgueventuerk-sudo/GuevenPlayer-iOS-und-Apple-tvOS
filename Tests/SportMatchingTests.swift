import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SportMatchingTests: XCTestCase {
    private func event(_ home: String, _ away: String, sport: String = "soccer", hint: String? = nil, at: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> SportEvent {
        SportEvent(id: "e", league: "L", sport: sport, title: "t", homeTeam: home, awayTeam: away, start: at, status: "", channelHint: hint, homeScore: nil, awayScore: nil)
    }
    private func channel(_ id: String, _ name: String, epg: String = "", pos: Int = 0) -> Channel {
        var c = Channel(id: id, accountID: UUID(), name: name, originalName: name, logoURL: nil, streamURL: "http://x/\(id)", categoryID: "1", epgKey: epg)
        c.listPosition = pos
        return c
    }

    func testTeamTokensAliasAndGeneric() {
        XCTAssertEqual(SportMatching.teamTokens("Borussia Dortmund"), ["dortmund", "bvb"])
        XCTAssertEqual(SportMatching.teamTokens("Bayern Munich"), ["bayern", "munchen"])
        XCTAssertTrue(SportMatching.teamTokens("FC").isEmpty)
    }

    func testMentionsPrefixOnlyForLongTokens() {
        XCTAssertTrue(SportMatching.mentions(["hamburger", "sv"], ["hamburg"]))
        XCTAssertFalse(SportMatching.mentions(["bayerisch"], ["bayer"]))
        XCTAssertTrue(SportMatching.mentions(["bvb"], ["bvb"]))
    }

    func testSeriesKeywords() {
        XCTAssertEqual(SportMatching.seriesKeywords(sport: "mma"), [["ufc"]])
        XCTAssertTrue(SportMatching.seriesKeywords(sport: "soccer").isEmpty)
    }

    func testEpgNeedsBothTeamsWithinWindow() {
        let e = event("Bayern Munich", "Borussia Dortmund")
        let ok = EpgProgram(id: "1", channelKey: "k", title: "Bayern München - BVB", description: nil, start: e.start.addingTimeInterval(600), end: e.start.addingTimeInterval(7000))
        let one = EpgProgram(id: "2", channelKey: "k", title: "FC Bayern Magazin", description: nil, start: e.start, end: e.start.addingTimeInterval(1000))
        let late = EpgProgram(id: "3", channelKey: "k", title: "Bayern München - BVB", description: nil, start: e.start.addingTimeInterval(3600), end: e.start.addingTimeInterval(9000))
        let hits = SportMatching.epgMatches(event: e, programs: [ok, one, late])
        XCTAssertEqual(hits.map { $0.program.id }, ["1"])
        XCTAssertEqual(hits.first?.score, 80)
    }

    func testSeriesEventWithoutTeams() {
        let e = event("", "", sport: "mma")
        let p = EpgProgram(id: "1", channelKey: "k", title: "UFC 300 live", description: nil, start: e.start, end: e.start.addingTimeInterval(3600))
        XCTAssertEqual(SportMatching.epgMatches(event: e, programs: [p]).first?.score, 60)
        XCTAssertTrue(SportMatching.epgMatches(event: event("", "", sport: "tennis"), programs: [p]).isEmpty)
    }

    func testStationNamesIgnoreCountryWordsButKeepNumber() {
        let chans = [channel("1", "|TR| BEIN SPORTS 2 FHD"), channel("2", "|TR| BEIN SPORTS 1 FHD"), channel("3", "|AR| BEIN SPORTS 2 FHD")]
        let found = SportMatching.stationChannels("TR| beIN SPORTS 2", in: chans)
        XCTAssertEqual(found.map(\.id), ["1"])
    }

    func testCountryOfNameAndNameKey() {
        XCTAssertEqual(GuideNames.countryOfName("DE| SKY SPORT"), "de")
        XCTAssertNil(GuideNames.countryOfName("SKY SPORT"))
        XCTAssertEqual(GuideNames.nameKey("DE| SKY SPORT BUNDESLIGA 1 UHD"), "skysportbundesliga1")
    }

    func testFamilyNumbers() {
        XCTAssertEqual(ChannelFamily.numberOf("|TR| BEIN SPORTS 1 FHD"), 1)
        XCTAssertNil(ChannelFamily.numberOf("Sky Sport Bundesliga"))
        XCTAssertNil(ChannelFamily.numberOf("Foo 4K"))
        let s = ChannelFamily.siblingNames("BEIN SPORTS 1 HD")
        XCTAssertEqual(s.count, 10)
        XCTAssertEqual(s[2].1, "BEIN SPORTS 3 HD")
    }

    func testAllocateSimultaneousGamesAndBusy() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let open = [(id: "b", start: t), (id: "a", start: t), (id: "c", start: t)]
        XCTAssertEqual(ChannelFamily.allocate(open: open, family: ["1", "2"]), ["a": "1", "b": "2"])
        XCTAssertEqual(ChannelFamily.allocate(open: [(id: "a", start: t)], family: ["1", "2"], busy: [(start: t.addingTimeInterval(3600), channel: "1")]), ["a": "2"])
        XCTAssertEqual(ChannelFamily.allocate(open: [(id: "a", start: t.addingTimeInterval(3 * 3600))], family: ["1"], busy: [(start: t, channel: "1")]), ["a": "1"])
    }

    func testMatchCombinesStationAndEpg() {
        let e = event("Bayern Munich", "Borussia Dortmund", hint: "Sky Sport Bundesliga 1")
        let sky = channel("s", "DE| Sky Sport Bundesliga 1 HD")
        var zdf = channel("z", "ZDF", epg: "zdf.de")
        zdf.listPosition = 5
        let p = EpgProgram(id: "1", accountID: zdf.accountID, channelKey: "zdf.de", title: "Bayern - Dortmund", description: nil, start: e.start, end: e.start.addingTimeInterval(6000))
        let r = SportMatching.match(event: e, channels: [sky, zdf], programs: [p])
        XCTAssertEqual(r.map(\.channel.id), ["s", "z"])
        XCTAssertEqual(r.map(\.score), [85, 80])
    }

    // Länder: Spiel der Süper Lig → türkische Sender zuerst; Land steht im Rohnamen, nicht im sauberen Namen.
    func testTurkishLeagueCountryAndClubs() {
        var e = event("Galatasaray", "Beşiktaş")
        XCTAssertEqual(SportMatching.eventCountry(e), "tr")
        e = event("Borussia Dortmund", "Bayern Munich")
        XCTAssertNil(SportMatching.eventCountry(e))
        e.leagueKey = "espn:soccer/ger.1"
        XCTAssertEqual(SportMatching.eventCountry(e), "de")
        e.leagueKey = "espn:soccer/uefa.champions"
        XCTAssertNil(SportMatching.eventCountry(e))
    }

    func testCountryRankPrefersTurkishChannelsForTurkishGame() {
        var e = event("Galatasaray", "Fenerbahce")
        e.leagueKey = "espn:soccer/tur.1"
        func ch(_ id: String, raw: String, clean: String) -> Channel {
            Channel(id: id, accountID: UUID(), name: clean, originalName: raw, logoURL: nil, streamURL: "http://x/\(id)", categoryID: "1", epgKey: "")
        }
        XCTAssertEqual(SportMatching.countryRank(event: e, channel: ch("a", raw: "TR| BEIN SPORTS 1 FHD", clean: "beIN SPORTS 1")), 0)
        XCTAssertEqual(SportMatching.countryRank(event: e, channel: ch("b", raw: "DE| SKY SPORT 1 HD", clean: "Sky Sport 1")), 2)
        XCTAssertEqual(SportMatching.countryRank(event: e, channel: ch("c", raw: "beIN SPORTS 3", clean: "beIN SPORTS 3")), 1)
    }

    func testStationFilterUsesRawNameCountry() {
        let tr = Channel(id: "t", accountID: UUID(), name: "beIN SPORTS 2", originalName: "TR| BEIN SPORTS 2 FHD", logoURL: nil, streamURL: "http://x/t", categoryID: "1", epgKey: "")
        let de = Channel(id: "d", accountID: UUID(), name: "beIN SPORTS 2", originalName: "DE| BEIN SPORTS 2 HD", logoURL: nil, streamURL: "http://x/d", categoryID: "1", epgKey: "")
        let found = SportMatching.stationChannels("TR| beIN SPORTS 2", in: [tr, de])
        XCTAssertEqual(found.map(\.id), ["t"])
    }
}
