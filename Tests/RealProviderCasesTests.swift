import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Port von RealProviderCasesTest und AutoMatchTest (Android): echte Anbieternamen mit falschen EPG-IDs.
// Das Android-Verhalten ist das Orakel; scheitert ein Fall, ist das eine echte Lücke der Swift-Portierung.
final class RealProviderCasesTests: XCTestCase {

    private static let catalog: ChannelCatalog = {
        guard let raw = Bundle(for: RealProviderCasesTests.self).url(forResource: "channel-catalog", withExtension: "dat")
                ?? Bundle.main.url(forResource: "channel-catalog", withExtension: "dat"),
              let data = try? Data(contentsOf: raw), let text = Gzip.decompress(data) else { return .empty }
        return ChannelCatalog.parse(text)
    }()

    private var n = 0

    private func ch(_ playlist: String, _ name: String, _ epg: String = "", _ group: String = "DE | Vollprogramm") -> ChannelSourceRow {
        n += 1
        return ChannelSourceRow.make(
            id: "\(playlist):L:\(n)", playlistId: playlist, categoryId: "\(playlist):c", name: name, logoUrl: nil,
            epgChannelId: epg, epgKey: epg.lowercased(), categoryCountry: CountryDetector.detect(group), sortIndex: n, catchupDays: 0
        )
    }

    private func groups(_ rows: [ChannelSourceRow], prints: EpgPrints = EpgPrints(), rules: MatchRules = MatchRules()) -> Int {
        let withCatalog = ChannelClusterer.cluster(rows, rules: rules, prints: prints, catalog: Self.catalog).count
        let without = ChannelClusterer.cluster(rows, rules: rules, prints: prints, catalog: .empty).count
        // Ohne Katalog darf nie mehr zusammenlaufen als mit (der Katalog verhindert Fehler, er erzeugt keine).
        XCTAssertTrue(without >= withCatalog || without == rows.count, "Katalog erzeugt Fehler: \(rows.map(\.name))")
        return withCatalog
    }

    private func apart(_ rows: [ChannelSourceRow], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(groups(rows), rows.count, "\(rows.map(\.name))", file: file, line: line)
    }

    private func together(_ rows: [ChannelSourceRow], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(groups(rows), 1, "\(rows.map(\.name))", file: file, line: line)
    }

    private func plain(_ rows: [ChannelSourceRow]) -> Int { ChannelClusterer.cluster(rows, catalog: .empty).count }

    // MARK: RealProviderCasesTest

    func testWrongEpgIdsOfTheProviderDoNotJoinDifferentChannels() {
        apart([ch("1", "BEIN SPORTS 9 HEVC", "BeinSportsPremium3.qa", "|AR| BEIN"), ch("1", "BEIN SPORTS XTRA 3 4k", "BeinSportsPremium3.qa", "|AR| BEIN")])
        apart([ch("1", "ES - LALIGA123 HEVC", "MLaLiga.es", "|ES| DEPORTES"), ch("1", "ES - M. LALIGA FHD", "MLaLiga.es", "|ES| DEPORTES")])
        apart([ch("1", "DE: Pro 7 UHD", "ProSiebenMaxx.de", "DE | Vollprogramm"), ch("2", "DE - PROSIEBEN MAXX HD", "ProSiebenMaxx.de", "|DE| ALLGEMEINES")])
        apart([ch("1", "NL - ZIGGO SPORT SELECT 4K", "ZiggoSportSelect.nl", "|NL| NEDERLAND"), ch("1", "NL - ZIGGO SPORT VOETBAL 4K", "ZiggoSportSelect.nl", "|NL| NEDERLAND")])
    }

    func testAddedWordMeansAnotherChannel() {
        apart([ch("1", "USA - HBO FAMILY (EAST) HD", "HBOFamily.us", "|NA| USA GENERAL"), ch("1", "USA - HBO FAMILY (WEST) HD", "HBOFamily.us", "|NA| USA GENERAL")])
        apart([ch("1", "USA - DISCOVERY WEST HD", "DiscoveryWest.us", "|NA| USA GENERAL"), ch("1", "USA - DISCOVERY ID WEST HD", "DiscoveryWest.us", "|NA| USA GENERAL")])
        apart([ch("1", "FR - TELETOON+", "TeleToonPlus.fr", "|EU| FRANCE GÉNÉRAL"), ch("1", "FR - TÉLÉTOON +1 HEVC", "TeleToonPlus.fr", "|EU| FRANCE GÉNÉRAL")])
        apart([ch("1", "MT - TVM 1", "TVM.mt", "|EU| MALTA"), ch("1", "MT - TVM SPORT+", "TVM.mt", "|EU| MALTA")])
        apart([ch("1", "TR - POWER TV 4K", "PowerTV.tr", "|TR| ULUSAL"), ch("1", "TR - POWER TURK", "PowerTV.tr", "|TR| ULUSAL")])
        apart([ch("1", "ES - TELEVISIÓN DE GALICIA AMÉRICA", "TVG.es", "|ES| AUTONOMICAS"), ch("1", "ES - TELEVISIÓN DE GALICIA EUROPA", "TVG.es", "|ES| AUTONOMICAS")])
    }

    func testSpellingVariantsOfTheSameChannelStayTogether() {
        together([ch("1", "FR - 13ÈME RUE HEVC", "13Rue.fr", "|EU| FRANCE HEVC"), ch("2", "FR - 13 EME RUE", "13Rue.fr", "|EU| FRANCE GÉNÉRAL"), ch("3", "FR - 13EME RUE", "", "|EU| FRANCE GÉNÉRAL")])
        together([ch("1", "FR - TÉVA HEVC", "Teva.fr", "|EU| FRANCE HEVC"), ch("2", "FR - TEVA 4K", "Teva.fr", "|EU| FRANCE 4K")])
        together([ch("1", "FR - COMEDY CENTRAL FRANCE HEVC", "ComedyCentral.fr", "|EU| FRANCE HEVC"), ch("2", "FR - COMEDY CENTRAL FHD", "ComedyCentral.fr", "|EU| FRANCE GÉNÉRAL")])
        together([ch("1", "FR - USHUAIA FHD", "UshuaiaTV.fr", "|EU| FRANCE GÉNÉRAL"), ch("2", "FR - USHUAIA TV HD", "", "|EU| FRANCE GÉNÉRAL")])
        together([ch("1", "AR - AL JAZEERA LQ", "AlJazeera.qa", "|AR| NEWS"), ch("2", "AR - AL JAZERA HD", "AlJazeera.qa", "|AR| NEWS")])
        together([ch("1", "PSL - STAR SPORTS 1 HINDI HD", "StarSports1Hindi.in", "|AS| INDIA"), ch("2", "PSL - STAR SPORTS HINDI 1", "StarSports1Hindi.in", "|AS| INDIA")])
        together([ch("1", "DE - SKY CINEMA PREMIEREN HD", "SkyCinemaPremieren.de", "|DE| SKY"), ch("2", "DE - SKY CINEMA PREMIERE 4K", "SkyCinemaPremieren.de", "|DE| 4K+ PAKET")])
        together([ch("1", "LATAM: TNT Sports 2 HD", "TNTSports2.cl", "LATAM | TV"), ch("2", "|LATAM| TNT Sports 2", "", "LATAM | TV")])
    }

    func testBrandWithUhdIsItsOwnChannel() {
        apart([ch("1", "|4K| TRT UHD", "", "|4K|"), ch("1", "TR - TRT 1 UHD", "TRT1.tr", "|TR| ULUSAL")])
        apart([ch("1", "TR: TRT 4K", "TRT4K.tr", "TR | Ulusal"), ch("2", "TR: TRT 1 HD", "TRT1.tr", "TR | Ulusal"), ch("2", "TR: TRT 2 HD", "TRT2.tr", "TR | Ulusal")])
        together([ch("1", "TR - TRT 1 UHD", "TRT1.tr", "|TR| ULUSAL"), ch("2", "TR: TRT 1 HD", "TRT1.tr", "TR | Ulusal")])
        together([ch("1", "DE: ZDF UHD", "ZDF.de", "DE | Vollprogramm"), ch("2", "DE: ZDF HD", "ZDF.de", "DE | Vollprogramm")])
        together([ch("1", "DE - PROSIEBEN UHD", "Pro7.de", "|DE| ALLGEMEINES"), ch("2", "DE: ProSieben HD", "Pro7.de", "DE | Vollprogramm")])
    }

    // MARK: AutoMatchTest

    func testCatalogIsComplete() {
        let c = Self.catalog
        XCTAssertGreaterThan(c.size, 25_000)
        XCTAssertEqual(c.byNameKey(ChannelCatalog.keyFor("Das Erste", "DE")), "DasErste.de")
        XCTAssertEqual(c.byNameKey(ChannelCatalog.keyFor("ARD", "DE")), "DasErste.de")
        XCTAssertEqual(c.byEpgId("daserste.de@HD"), "DasErste.de")
    }

    func testQualityVariantsOfThreeProvidersBecomeOne() {
        XCTAssertEqual(groups([
            ch("1", "DE: n-tv HD", "ntv.de"), ch("1", "DE: n-tv FHD"), ch("2", "|DE| NTV ᴴᴰ"),
            ch("3", "n-tv RAW", "", "Deutschland"), ch("3", "TR: NTV", "", "TR | Haber"),
        ]), 2)
    }

    func testWrongEpgIdDoesNotPullZdfneoIntoZdf() {
        XCTAssertEqual(groups([ch("1", "DE: ZDF HD", "ZDF.de"), ch("2", "DE: ZDFneo", "ZDF.de"), ch("3", "ZDF neo HD", "", "Germany")]), 2)
    }

    func testChainCannotJoinTwoDifferentChannels() {
        let rows = [ch("1", "ZDF", "ZDF.de"), ch("2", "ZDFneo", "ZDF.de"), ch("3", "ZDFneo", "ZDFneo.de")]
        let r = ChannelClusterer.clusterWithStats(rows, catalog: Self.catalog)
        XCTAssertEqual(r.clusters.count, 2)
        XCTAssertGreaterThan(r.stats.refused, 0)
        XCTAssertEqual(r.stats.identified, 3)
    }

    func testSynonymsComeFromTheCatalog() {
        XCTAssertEqual(groups([ch("1", "DE: Das Erste HD"), ch("2", "DE | ARD ᴴᴰ"), ch("3", "ARD Das Erste FHD", "DasErste.de")]), 1)
        XCTAssertEqual(groups([ch("1", "DE: RTL II"), ch("2", "RTL ZWEI HD", "", "Germany")]), 1)
    }

    func testProgrammeDecidesWhenNamesAreEqualButContentIsNot() {
        let a = ch("1", "DE: Sky Cinema Event 1"), b = ch("2", "DE: Sky Cinema Event 1")
        let apartPrints = EpgPrints(titles: [a.id: [1, 2, 3], b.id: [7, 8, 9]])
        let sharedPrints = EpgPrints(titles: [a.id: [1, 2, 3], b.id: [3, 8, 9]])
        XCTAssertEqual(groups([a, b], prints: apartPrints), 2)
        XCTAssertEqual(groups([a, b], prints: sharedPrints), 1)
    }

    func testOwnMergeRuleWinsOverGuards() {
        let a = ch("1", "DE: ZDF", "ZDF.de"), b = ch("2", "DE: ZDFneo", "ZDFneo.de")
        XCTAssertEqual(ChannelClusterer.cluster([a, b], catalog: Self.catalog).count, 2)
        XCTAssertEqual(ChannelClusterer.cluster([a, b], rules: MatchRules(merge: [("e:zdf.de", "e:zdfneo.de")]), catalog: Self.catalog).count, 1)
    }

    func testNumbersKeepSiblingChannelsApart() {
        XCTAssertEqual(groups([ch("1", "TR: TRT 1 HD", "TRT1.tr", "TR | Ulusal"), ch("2", "TR: TRT 2", "TRT1.tr", "TR | Ulusal")]), 2)
        XCTAssertEqual(Self.catalog.byNameKey(ChannelCatalog.keyFor("TRT 1", "TR")), "TRT1.tr")
        XCTAssertEqual(plain([ch("1", "DE: Sky Sport 1", "SkySport.de"), ch("2", "DE: Sky Sport 2", "SkySport.de")]), 2)
        XCTAssertEqual(plain([ch("1", "DE: RTL", "RTL.de"), ch("2", "DE: RTL 2", "RTL.de")]), 2)
        XCTAssertEqual(plain([ch("1", "UK: Channel 4", "Channel4.uk", "UK | TV"), ch("2", "UK: Channel 4 +1", "Channel4.uk", "UK | TV")]), 2)
        XCTAssertEqual(plain([ch("1", "DE: 3sat", "Sat1.de"), ch("2", "DE: Sat.1", "Sat1.de")]), 2)
        XCTAssertEqual(plain([ch("1", "DE: Sky Sport 1 HD", "SkySport1.de"), ch("2", "|DE| SKY SPORT 1 FHD", "")]), 1)
    }

    func testWrongEpgIdAloneNeverJoinsDifferentNames() {
        XCTAssertEqual(plain([ch("1", "DE: Sky Cinema Action", "SkyCinema.de"), ch("2", "DE: Sky Cinema Family", "SkyCinema.de")]), 2)
        XCTAssertEqual(plain([ch("1", "DE: Sky Cinema Premieren", "SkyCinemaPremieren.de"), ch("2", "DE: Sky Cinema Premiere", "SkyCinemaPremieren.de")]), 1)
    }

    func testSeparatedGroupsNeverShareAnId() {
        let rows = [
            ch("1", "TR: TRT 1 HD", "TRT1.tr", "TR | Ulusal"), ch("1", "TR: TRT 2 HD", "TRT2.tr", "TR | Ulusal"),
            ch("2", "TR: TRT 1", "TRT1.tr", "TR | Ulusal"), ch("2", "TR: TRT 2", "TRT1.tr", "TR | Ulusal"),
            ch("1", "DE: ProSieben HD", "Pro7.de"), ch("2", "DE: ProSieben MAXX", "Pro7.de"),
        ]
        for cat in [Self.catalog, ChannelCatalog.empty] {
            let clusters = ChannelClusterer.cluster(rows, catalog: cat)
            XCTAssertEqual(clusters.count, 4)
            XCTAssertEqual(Set(clusters.map(\.key)).count, clusters.count)
        }
    }

    func testTwoLetterCodesDoNotFormNeutralWords() {
        XCTAssertEqual(plain([ch("1", "US: FanDuel Sports Network Florida HD", "FSFlorida.us", "US | TV"), ch("2", "US: FanDuel Sports Network Florida Plus HD", "FSFlorida.us", "US | TV")]), 2)
        XCTAssertEqual(plain([ch("1", "USA - TASTEMADE HD", "Tastemade.us", "US | TV"), ch("2", "USA - TASTEMADE+ HD", "Tastemade.us", "US | TV")]), 2)
    }
}
