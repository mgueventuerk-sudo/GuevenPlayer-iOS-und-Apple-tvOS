import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Port von SportGuideLogicTest/StationCountryTest/StationKeyTest (Android) – ohne Netz, mit festen Zeiten.
final class SportGuideTests: XCTestCase {
    let kickoff = Date(timeIntervalSince1970: 1_793_200_000)
    let min: TimeInterval = 60

    func game(_ home: String, _ away: String, league: String = "Premier League", start: Date? = nil, id: String = "espn:soccer/eng.1#1") -> SportEvent {
        SportEvent(id: id, league: league, sport: "soccer", title: "\(home) – \(away)", homeTeam: home, awayTeam: away, start: start ?? kickoff, status: "scheduled")
    }
    func series(_ id: String, _ sport: String, _ league: String, _ title: String) -> SportEvent {
        SportEvent(id: id, league: league, sport: sport, title: title, homeTeam: "", awayTeam: "", start: kickoff, status: "scheduled")
    }
    func program(_ ch: String, _ start: Date, _ title: String, _ desc: String = "") -> GuideProgram {
        GuideProgram(channelID: ch, start: start, end: start.addingTimeInterval(120 * min), title: title, text: "\(title) \(desc)")
    }
    let channels: [String: GuideChannel] = [
        "Sky.Sport.Premier.League.de": GuideChannel(id: "Sky.Sport.Premier.League.de", name: "Sky Sport Premier League", country: "de"),
        "Beinsports.tr": GuideChannel(id: "Beinsports.tr", name: "beIN SPORTS 1", country: "tr"),
        "Sky.Sport.Top.Event.de": GuideChannel(id: "Sky.Sport.Top.Event.de", name: "Sky Sport Top Event", country: "de"),
        "DAZN.1.de": GuideChannel(id: "DAZN.1.de", name: "DAZN 1", country: "de"),
    ]
    func row(_ id: String, _ name: String, _ pl: String, _ tvg: String = "", pos: Int = 0) -> ChannelIndexRow {
        ChannelIndexRow(id: id, name: name, epgChannelID: tvg, playlistID: pl, categoryName: "", qualityRank: 0, sortIndex: pos)
    }

    func testNameKeysIgnoreCountryQualityAndFancyLetters() {
        let key = GuideNames.nameKey("DE| SKY SPORT BUNDESLIGA 1 UHD")
        XCTAssertEqual(key, "skysportbundesliga1")
        XCTAssertEqual(GuideCatalog.idKey("Sky.Sport.Bundesliga.1.de"), key)
        XCTAssertEqual(GuideNames.nameKey("ᴅᴇ ┃ ꜱᴋʏ ꜱᴘᴏʀᴛ ʙᴜɴᴅᴇꜱʟɪɢᴀ 1 ʜᴅ"), key)
        XCTAssertEqual(GuideNames.nameKey("TR| BEIN SPORTS 1 4K"), "beinsports1")
        XCTAssertEqual(GuideCatalog.idKey("beIN.SPORTS.1.tr"), "beinsports1")
        XCTAssertEqual(GuideNames.countryOfName("DE: ZDF HD"), "de")
        XCTAssertEqual(GuideNames.countryOfName("[TR] TRT Spor"), "tr")
        XCTAssertEqual(GuideNames.countryOfName("UK| Sky Sports Main Event"), "uk")
        XCTAssertNil(GuideNames.countryOfName("BBC: One"))
        XCTAssertNil(GuideNames.countryOfName("TV8 HD"))
        XCTAssertEqual(GuideCatalog.countryOfID("TRT.SPOR.HD.tr"), "tr")
    }

    func testCountriesFollowOwnSportChannels() {
        XCTAssertEqual(GuideCatalog.countriesToLoad(["de", "de", "tr", "de", "xx", "tr"]), ["de", "tr"])
        XCTAssertEqual(GuideCatalog.files(for: "tr"), ["TR1", "TR3"])
        XCTAssertTrue(GuideCatalog.isSportChannel(id: "Sky.Sport.Premier.League.de", names: []))
        XCTAssertTrue(GuideCatalog.isSportChannel(id: "TRT.SPOR.HD.tr", names: []))
        XCTAssertFalse(GuideCatalog.isSportChannel(id: "ZDF.de", names: ["ZDF"]))
        XCTAssertTrue(GuideCatalog.isSportProgram("Fußball: Länderspiel – Deutschland – Türkei"))
    }

    func testIndexFindsOwnChannelByTvgIdNameAndCountry() {
        let index = SportChannelIndex(rows: [
            row("1:L:1", "DE| SKY SPORT PREMIER LEAGUE UHD", "1"), row("1:L:2", "DE| SKY SPORT PREMIER LEAGUE HD", "1"),
            row("1:L:3", "TR| BEIN SPORTS 1 4K", "1"), row("1:L:4", "CH| Sky Sport 1 HD", "1"), row("1:L:5", "Some Name", "1", "DAZN.1.de"),
            row("1:L:6", "DE| SKY BUNDESLIGA 3", "1"), row("2:L:7", "Sky Sport Premier League", "2"),
        ])
        XCTAssertEqual(index.forGuide(channels["Sky.Sport.Premier.League.de"]!).map(\.id), ["1:L:1", "2:L:7"])
        XCTAssertEqual(index.forGuide(channels["DAZN.1.de"]!).map(\.id), ["1:L:5"])
        XCTAssertEqual(index.forGuide(GuideChannel(id: "beIN.SPORTS.1.tr", name: "beIN SPORTS 1", country: "tr")).map(\.id), ["1:L:3"])
        XCTAssertTrue(index.forGuide(GuideChannel(id: "Sky.Sport.1.de", name: "Sky Sport 1", country: "de")).isEmpty)   // Negativ: Schweizer Sender ≠ deutscher
        XCTAssertEqual(index.forGuide(GuideChannel(id: "Sky.Sport.Bundesliga.3.de", name: "Sky Sport Bundesliga 3", country: "de")).map(\.id), ["1:L:6"])
        XCTAssertEqual(index.forStation("beIN Sports 1").map(\.id), ["1:L:3"])
    }

    func testEventChannelsNameTheGame() {
        let index = SportChannelIndex(rows: [
            row("1:L:1", "DE| DAZN EVENT 3: Galatasaray – Fenerbahçe 20:00", "1"), row("1:L:2", "TR| Galatasaray TV", "1"),
            row("1:L:3", "PPV 2: UFC Fight Night Moicano vs Nolan", "1"),
        ])
        XCTAssertEqual(index.eventChannels(groups: [["galatasaray"], ["fenerbahce"]]).map(\.id), ["1:L:1"])
        XCTAssertEqual(index.eventChannels(groups: [["ufc"], ["moicano", "nolan"]]).map(\.id), ["1:L:3"])
        XCTAssertTrue(index.eventChannels(groups: [["galatasaray"], ["besiktas"]]).isEmpty)   // Negativ
    }

    func testGameFoundAtKickoffButNotInReplaysOrHighlights() {
        let title = "Fußball: Premier League – FC Liverpool – Brighton & Hove Albion, 8. Spieltag"
        let guide = SportGuide(channels: channels, programs: [
            program("Sky.Sport.Premier.League.de", kickoff - 30 * min, title),
            program("Sky.Sport.Premier.League.de", kickoff + 26 * 60 * min, title),
            program("Sky.Sport.Top.Event.de", kickoff, "Fußball: League Cup – Highlights XXL: FC Liverpool – FC Brighton"),
        ])
        let hits = GuideMatching.find(event: game("Liverpool", "Brighton & Hove Albion"), guide: guide)
        XCTAssertEqual(hits.map(\.program.channelID), ["Sky.Sport.Premier.League.de"])
        XCTAssertEqual(hits.first?.score, GuideMatching.bothTeams)
        XCTAssertTrue(GuideMatching.find(event: game("Chelsea", "Arsenal"), guide: guide).isEmpty)   // Negativ
    }

    func testNewsChannelsRankBelowMatchChannel() {
        var ch = channels
        ch["Sky.Sport.News.de"] = GuideChannel(id: "Sky.Sport.News.de", name: "Sky Sport News", country: "de")
        let title = "Fußball: Bundesliga – SV 07 Elversberg – 1. FSV Mainz 05"
        let guide = SportGuide(channels: ch, programs: [program("Sky.Sport.Top.Event.de", kickoff - 65 * min, title), program("Sky.Sport.News.de", kickoff - 65 * min, title)])
        let hits = GuideMatching.find(event: game("SV Elversberg", "Mainz", league: "Bundesliga"), guide: guide).sorted { $0.score > $1.score }
        XCTAssertEqual(hits.first?.program.channelID, "Sky.Sport.Top.Event.de")
        XCTAssertLessThan(hits.last?.score ?? 100, GuideMatching.bothTeams)
    }

    func testFormulaOneNeedsRightGrandPrix() {
        let guide = SportGuide(channels: channels, programs: [
            program("Beinsports.tr", kickoff, "Formula 1 Azerbaycan GP"),
            program("Sky.Sport.Top.Event.de", kickoff + 10 * min, "Formel 1 – Warm Up – Das Motorsport Spezial"),
        ])
        let f1 = series("espn:racing/f1#1", "racing", "Formel 1", "Mexico City Grand Prix")
        XCTAssertTrue(GuideMatching.find(event: f1, guide: guide).isEmpty)   // Negativ: anderer Grand Prix
    }

    func testTurkishShortNamesMatch() {
        let guide = SportGuide(channels: channels, programs: [
            program("Beinsports.tr", kickoff, "Ç. Rizespor - Trabzonspor"),
            program("Beinsports.tr", kickoff + 3 * 60 * min, "Konyaspor - Galatasaray"),
        ])
        XCTAssertEqual(GuideMatching.find(event: game("Caykur Rizespor", "Trabzonspor", league: "Süper Lig"), guide: guide).count, 1)
        XCTAssertTrue(GuideMatching.find(event: game("Konyaspor", "Galatasaray", league: "Süper Lig"), guide: guide).isEmpty)   // 3 h später
    }

    func testSeriesUseKeywordPlusFightersOrSession() {
        let guide = SportGuide(channels: channels, programs: [
            program("DAZN.1.de", kickoff + 60 * min, "UFC Fight Night: Moicano vs. Nolan", "Hauptkarte live"),
            program("Sky.Sport.Top.Event.de", kickoff - 20 * min, "Formel 1: Großer Preis von Mexiko – 2. Freies Training"),
        ])
        let ufc = series("espn:mma/ufc#1", "mma", "UFC", "UFC Fight Night: Moicano vs. Nolan")
        XCTAssertEqual(GuideMatching.find(event: ufc, guide: guide).first?.score, GuideMatching.seriesSpecific + 2)
        let f1 = series("espn:racing/f1#1", "racing", "Formel 1", "Mexico City Grand Prix")
        XCTAssertEqual(GuideMatching.find(event: f1, guide: guide).first?.program.channelID, "Sky.Sport.Top.Event.de")
    }

    func testSeriesFromGuideCountFirstAiringsAndLiveOnes() {
        let ch = ["Sky.Sport.1.de": GuideChannel(id: "Sky.Sport.1.de", name: "Sky Sport 1", country: "de"), "Sport1.de": GuideChannel(id: "Sport1.de", name: "SPORT1", country: "de")]
        let guide = SportGuide(channels: ch, programs: [
            program("Sport1.de", kickoff, "Darts: PDC World Series – Finale"),
            program("Sport1.de", kickoff + 20 * 60 * min, "Darts: PDC World Series – Finale"),     // Wiederholung
            program("Sport1.de", kickoff + 22 * 60 * min, "Darts: Highlights der Woche"),          // Zusammenfassung
            program("Sky.Sport.1.de", kickoff + 30 * 60 * min, "Live: MotoGP"),
            program("Sky.Sport.1.de", kickoff + 54 * 60 * min, "Live: MotoGP"),
        ])
        let to = kickoff + 4 * 24 * 60 * min
        let darts = GuideSeries.events(series: GuideSeries.all.first { $0.slug == "darts" }!, guide: guide, from: kickoff - min, to: to)
        XCTAssertEqual(darts.map(\.title), ["Darts: PDC World Series – Finale"])
        XCTAssertEqual(darts.first?.channelHint, "SPORT1")
        let moto = GuideSeries.events(series: GuideSeries.all.first { $0.slug == "motogp" }!, guide: guide, from: kickoff - min, to: to)
        XCTAssertEqual(moto.count, 2)
        XCTAssertEqual(moto.first?.title, "MotoGP")
        XCTAssertEqual(GuideMatching.find(event: moto[0], guide: guide).first?.program.channelID, "Sky.Sport.1.de")
    }

    func testPastYearAndRunningSeason() {
        XCTAssertTrue(GuideSeries.mentionsPastYear("Finale 2019", year: 2026))
        XCTAssertFalse(GuideSeries.mentionsPastYear("LaLiga 2026/27", year: 2026))
        XCTAssertTrue(GuideSeries.mentionsPastYear("Saison 2019/20", year: 2026))
        XCTAssertFalse(GuideSeries.mentionsPastYear("Finale 2026", year: 2026))
    }

    func testStationCountryOnlyHitsOwnCountry() {
        let index = SportChannelIndex(rows: [
            row("1:L:1", "|AR| BEIN SPORTS 1 FHD", "1"), row("1:L:2", "|FR| BEIN SPORTS 1 HD", "1"), row("1:L:3", "|TR| BEIN SPORTS 1 HD", "1"),
            row("2:L:4", "|AR| BEIN SPORTS 1", "2"), row("3:L:5", "BEIN SPORTS 1", "3"),
        ])
        XCTAssertEqual(index.forStation("TR| beIN SPORTS 1").map(\.id).sorted(), ["1:L:3", "3:L:5"])
        XCTAssertFalse(StationNames.sameCountry(station: "TR| beIN SPORTS 1", channel: "|AR| BEIN SPORTS 1"))
        XCTAssertTrue(StationNames.sameCountry(station: "TR| beIN SPORTS 1", channel: "BEIN SPORTS 1"))
    }

    func testBroadcastersAndAnalysis() {
        let guide = SportGuide(channels: channels, programs: [program("DAZN.1.de", kickoff, "LaLiga 26/27 FC Barcelona - Real Madrid")])
        let clasico = game("Barcelona", "Real Madrid", league: "LaLiga")
        let analysis = SportAnalysis.analyze(events: [clasico], index: SportChannelIndex(rows: []), guide: guide)
        XCTAssertEqual(analysis.broadcasters(eventID: clasico.id), ["DAZN 1"])   // Hinweis „läuft auf …“, kein Sender im Zugang
        XCTAssertTrue(analysis.matches(clasico).isEmpty)
        let own = SportAnalysis.analyze(events: [clasico], index: SportChannelIndex(rows: [row("1:L:9", "DE| DAZN 1 HD", "1")]), guide: guide)
        XCTAssertEqual(own.matches(clasico).map(\.row.id), ["1:L:9"])
    }

    func testCacheRoundTripKeepsOnlyWellFormedLines() {
        let guide = SportGuide(channels: channels, programs: [program("DAZN.1.de", kickoff, "LaLiga\tmit Tab", "x\ny")])
        let back = SportGuideStore.deserialize(SportGuideStore.serialize(guide) + "P\tkaputt\n")
        XCTAssertEqual(back.channels.count, 4)
        XCTAssertEqual(back.programs.count, 1)
        XCTAssertFalse(back.programs.first?.title.contains("\t") ?? true)
    }

    func testXMLTVParsingFiltersToSport() throws {
        let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss Z"; f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><tv>
        <channel id="DAZN.1.de"><display-name>DAZN 1</display-name></channel>
        <channel id="ZDF.de"><display-name>ZDF</display-name></channel>
        <programme start="\(f.string(from: kickoff))" stop="\(f.string(from: kickoff + 7200))" channel="DAZN.1.de"><title>LaLiga</title><desc>FC Barcelona - Real Madrid</desc></programme>
        <programme start="\(f.string(from: kickoff))" stop="\(f.string(from: kickoff + 3600))" channel="ZDF.de"><title>heute journal</title></programme>
        <programme start="\(f.string(from: kickoff))" stop="\(f.string(from: kickoff + 3600))" channel="ZDF.de"><title>Fußball: Länderspiel</title></programme>
        <programme start="\(f.string(from: kickoff - 30 * 86400))" stop="\(f.string(from: kickoff - 30 * 86400 + 3600))" channel="DAZN.1.de"><title>Alt</title></programme>
        </tv>
        """
        let guide = try SportGuideStore.parse(InputStream(data: Data(xml.utf8)), country: "de", from: kickoff - 12 * 3600, to: kickoff + 8 * 86400)
        XCTAssertEqual(Set(guide.channels.keys), ["DAZN.1.de", "ZDF.de"])
        XCTAssertEqual(guide.programs.map(\.title).sorted(), ["Fußball: Länderspiel", "LaLiga"])   // Negativ: heute journal und Altes fehlen
    }

    func testGuideBinarySearchWindow() {
        let g = SportGuide(channels: channels, programs: (0..<10).map { program("DAZN.1.de", kickoff + Double($0) * 3600, "t\($0)") })
        XCTAssertEqual(g.startingBetween(kickoff + 3600, kickoff + 3 * 3600).count, 3)
        XCTAssertTrue(g.startingBetween(kickoff + 100 * 3600, kickoff + 200 * 3600).isEmpty)
        XCTAssertTrue(g.startingBetween(kickoff + 5, kickoff).isEmpty)
    }

    func testStationLabel() {
        XCTAssertEqual(StationReport.label("TR| beIN SPORTS 1"), "beIN SPORTS 1 (TR)")
        XCTAssertEqual(StationReport.label("ZDF"), "ZDF")
    }
}
