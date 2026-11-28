import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// 1:1-Übernahme der Android-Unit-Tests (MediaTitleTest, CountryDetectorTest, TextFoldTest, NameNormalizerTest,
// TitleCleanerTest, NameMatchingTest). Sie sind das Orakel: Die Swift-Portierung muss dieselben Ergebnisse liefern.
final class MatchingTests: XCTestCase {

    // MARK: MediaTitle

    func testFilmTagsAndYear() {
        let info = MediaTitle.parse("|DE| Avatar (2009) [4K] [HEVC]")
        XCTAssertEqual(info.title, "Avatar")
        XCTAssertEqual(info.year, "2009")
        XCTAssertEqual(info.badges, ["4K", "HEVC"])
    }

    func testChannelNamesWithoutCountryAndQuality() {
        XCTAssertEqual(MediaTitle.parse("DE: ZDF UHD").title, "ZDF")
        XCTAssertEqual(MediaTitle.parse("DE: ZDF UHD").resolution, "4K")
        XCTAssertEqual(MediaTitle.parse("GE - Sky Bundesliga 1 FHD").title, "Sky Bundesliga 1")
        XCTAssertEqual(MediaTitle.parse("[DE] Das Erste HD").title, "Das Erste")
        XCTAssertEqual(MediaTitle.parse("ProSieben (RAW)").title, "ProSieben")
    }

    func testRegionalNamesAndNumbersStay() {
        XCTAssertEqual(MediaTitle.parse("WDR (Köln) HD").title, "WDR (Köln)")
        XCTAssertEqual(MediaTitle.parse("Blade Runner 2049").title, "Blade Runner 2049")
        XCTAssertEqual(MediaTitle.parse("Raw").title, "Raw")
    }

    func testVariantsShareGroupKey() {
        XCTAssertEqual(MediaTitle.groupKey(MediaTitle.parse("DE: ZDF UHD").title, country: "DE"),
                       MediaTitle.groupKey(MediaTitle.parse("DE: ZDF HD").title, country: "DE"))
        XCTAssertNotEqual(MediaTitle.groupKey(MediaTitle.parse("Sky Bundesliga 1 HD").title, country: "DE"),
                          MediaTitle.groupKey(MediaTitle.parse("Sky Bundesliga 2 HD").title, country: "DE"))
        XCTAssertNotEqual(MediaTitle.groupKey(MediaTitle.parse("WDR Köln").title, country: "DE"),
                          MediaTitle.groupKey(MediaTitle.parse("WDR Essen").title, country: "DE"))
    }

    func testQualityRankOrder() {
        func rank(_ n: String) -> Int { MediaTitle.qualityRank(MediaTitle.parse(n).badges) }
        let order = ["ZDF UHD", "ZDF RAW", "ZDF FHD HEVC", "ZDF FHD", "ZDF HD", "ZDF SD"].map(rank)
        XCTAssertEqual(order, order.sorted())
        XCTAssertLessThan(rank("ZDF HD"), rank("ZDF HD [Backup]"))
    }

    func testNoTagsStaysAsIs() {
        let info = MediaTitle.parse("Der Pate")
        XCTAssertEqual(info.title, "Der Pate")
        XCTAssertNil(info.year)
        XCTAssertTrue(info.badges.isEmpty)
    }

    func testGEIsGerman() {
        XCTAssertEqual(CountryDetector.detect("|GE| Sport"), "DE")
        XCTAssertEqual(CountryDetector.codeFor("GE"), "DE")
    }

    func testSuperscriptQualityAndFancyFonts() {
        XCTAssertEqual(MediaTitle.parse("DE: ZDF ᵁᴴᴰ").resolution, "4K")
        XCTAssertEqual(MediaTitle.parse("DE: ZDF ᵁᴴᴰ").title, "ZDF")
        XCTAssertEqual(MediaTitle.parse("DE: ZDF ᶠᴴᴰ").resolution, "FHD")
        XCTAssertEqual(MediaTitle.parse("DE: 𝗣𝗿𝗼𝗦𝗶𝗲𝗯𝗲𝗻 HD").title, "ProSieben")
        XCTAssertEqual(MediaTitle.parse("ＺＤＦ").title, "ZDF")
    }

    // MARK: CountryDetector

    func testCountryPrefixes() {
        let d = CountryDetector.detect
        XCTAssertEqual(d("DE | Sport"), "DE")
        XCTAssertEqual(d("TR: Ulusal"), "TR")
        XCTAssertEqual(d("|AR| News"), "AR")
        XCTAssertEqual(d("VOD - FR"), "FR")
        XCTAssertEqual(d("4K | DE"), "DE")
        XCTAssertEqual(d("UK | Sky Sports"), "UK")
        XCTAssertEqual(d("USA NEWS"), "US")
        XCTAssertEqual(d("DE/AT/CH"), "DE")
    }

    func testCountrySuffixAndBrackets() {
        let d = CountryDetector.detect
        XCTAssertEqual(d("Filme [TR]"), "TR")
        XCTAssertEqual(d("NEWS DE"), "DE")
        XCTAssertEqual(d("SERIEN | NETFLIX DE"), "DE")
        XCTAssertEqual(d("BEIN SPORTS AR"), "AR")
    }

    func testCountryWordsAndScripts() {
        let d = CountryDetector.detect
        XCTAssertEqual(d("GERMANY HD"), "DE")
        XCTAssertEqual(d("Deutschland Sport"), "DE")
        XCTAssertEqual(d("TÜRKİYE ULUSAL"), "TR")
        XCTAssertEqual(d("ARABIC MOVIES"), "AR")
        XCTAssertEqual(d("قنوات عربية"), "AR")
        XCTAssertEqual(d("EX-YU Filmovi"), "BALKAN")
        XCTAssertEqual(d("SA | MBC"), "AR")
        XCTAssertEqual(d("EG: Nile"), "AR")
        XCTAssertEqual(d("🇸🇦 Rotana"), "AR")
        XCTAssertEqual(d("🇩🇪 Bundesliga"), "DE")
        for n in ["Egypt Movies", "Maroc TV", "Algerie Series", "Kuwait", "Iraq HD", "Lebanon", "Syrian Drama", "Gulf Channels", "Ägypten Filme", "Saudi Sports"] {
            XCTAssertEqual(d(n), "AR", n)
        }
        XCTAssertEqual(d("TURKISH SERIES ARABIC DUBBED"), "TR")
    }

    func testAmbiguousCodesNeedDelimiter() {
        let d = CountryDetector.detect
        XCTAssertNil(d("IT CROWD"))
        XCTAssertEqual(d("IT | Serie A"), "IT")
        XCTAssertNil(d("Al Jazeera"))
        XCTAssertNil(d("IN CINEMA"))
        XCTAssertEqual(d("IN | Hindi"), "IN")
        XCTAssertNil(d("Sport"))
        XCTAssertNil(d("Kinder"))
        XCTAssertNil(d("LIGA DE CAMPEONES"))
        XCTAssertNil(d("beIN Sports"))
    }

    // MARK: TextFold / NameNormalizer / TitleCleaner

    func testTextFold() {
        XCTAssertEqual(TextFold.plain("ᴅᴇ ┃ ᴢᴅꜰ ʜᴅ"), "DE ┃ ZDF HD")
        XCTAssertEqual(TextFold.plain("𝗣𝗿𝗼𝗦𝗶𝗲𝗯𝗲𝗻"), "ProSieben")
        XCTAssertEqual(TextFold.plain("ＺＤＦ"), "ZDF")
        XCTAssertEqual(TextFold.plain("🆉🅳🅵"), "ZDF")
        XCTAssertEqual(TextFold.plain("🅐🅡🅓"), "ARD")
        XCTAssertEqual(TextFold.plain("DE: Das Erste HD"), "DE: Das Erste HD")
        XCTAssertEqual(TextFold.plain("Café Münster"), "Café Münster")
        XCTAssertEqual(CountryDetector.detect("ᴅᴇ ┃ ɴᴀᴄʜʀɪᴄʜᴛᴇɴ"), "DE")
        XCTAssertEqual(NameNormalizer.normalize("DE: ZDF HD"), NameNormalizer.normalize("ᴅᴇ: ᴢᴅꜰ ʜᴅ"))
    }

    func testNameNormalizer() {
        XCTAssertEqual(NameNormalizer.normalize("DE: Das Erste HD"), "daserste")
        XCTAssertEqual(NameNormalizer.normalize("|UK| BBC One FHD"), "bbcone")
        XCTAssertEqual(NameNormalizer.normalize("ProSieben (RAW)"), "prosieben")
        XCTAssertEqual(NameNormalizer.normalize("Phönix"), "phoenix")
        XCTAssertEqual(NameNormalizer.normalizeEpgId("DasErste.de"), "daserste")
    }

    func testTitleCleaner() {
        XCTAssertEqual(TitleCleaner.clean("DE: Der Pate (1972) FHD"), .init(title: "Der Pate", year: "1972"))
        XCTAssertEqual(TitleCleaner.clean("|EN| The Matrix 4K"), .init(title: "The Matrix", year: nil))
        XCTAssertEqual(TitleCleaner.clean("Dune.Part.Two.2024.MULTI.1080p"), .init(title: "Dune Part Two", year: "2024"))
        XCTAssertEqual(TitleCleaner.clean("Blade Runner 2049"), .init(title: "Blade Runner 2049", year: nil))
        XCTAssertEqual(TitleCleaner.clean("2001: Odyssee im Weltraum (1968)"), .init(title: "2001: Odyssee im Weltraum", year: "1968"))
        XCTAssertEqual(TitleCleaner.normalize("Die fabelhafte Welt!"), "diefabelhaftewelt")
        XCTAssertEqual(TitleCleaner.normalize("München"), "muenchen")
    }

    // MARK: SearchText

    func testSearchText() {
        XCTAssertEqual(SearchText.ftsQuery("ZDF HD"), "zdf* hd*")
        XCTAssertEqual(SearchText.ftsQuery("\"Tatort\" - Münster*"), "tatort* munster*")
        XCTAssertEqual(SearchText.ftsQuery("Sky OR Sport"), "sky* or* sport*")
        XCTAssertNil(SearchText.ftsQuery(" -*\" "))
        XCTAssertEqual(SearchText.words("𝗭𝗗𝗙"), ["zdf"])
        XCTAssertEqual(SearchText.words("ZDF ᵁᴴᴰ"), ["zdf", "uhd"])
        XCTAssertEqual(SearchText.words("Café Straße İstanbul"), ["cafe", "strasse", "istanbul"])
        XCTAssertEqual(SearchText.words("ılk Sevgi"), ["ilk", "sevgi"])
        let terms = SearchText.indexTerms("DE: Die Känguru-Chroniken").split(separator: " ").map(String.init)
        XCTAssertTrue(terms.contains("kanguru") && terms.contains("kaenguru") && terms.contains("dediekanguruchroniken"))
        XCTAssertEqual(SearchText.compact("Z D F"), "zdf")
        XCTAssertEqual(SearchText.compact("n-tv"), "ntv")
        XCTAssertEqual(SearchText.compact("SAT.1"), "sat1")
        XCTAssertTrue(SearchText.indexTerms("DE ▎SAT.1 HD").contains("sat1"))
        let words = ["formel", "1", "live", "aus", "monza"]
        XCTAssertTrue(SearchText.containsPhrase(words, ["formel", "1"]))
        XCTAssertFalse(SearchText.containsPhrase(words, ["formel", "live"]))
        XCTAssertFalse(SearchText.containsPhrase(words, []))
        XCTAssertFalse(SearchText.containsPhrase([], ["formel"]))
        XCTAssertFalse(SearchText.containsPhrase(["monza"], ["aus", "monza"]))
    }

    // MARK: EPG-IDs

    func testEpgIdsNormalized() {
        XCTAssertEqual(MatchKeys.epg("ZDFHD.de"), "zdf.de")
        XCTAssertEqual(MatchKeys.epg("DasErste.de"), "ard.de")
        XCTAssertNil(MatchKeys.epg("none"))
        XCTAssertNil(MatchKeys.epg("12345"))
    }

    // MARK: Zusammenführung (NameMatchingTest)

    private var n = 0

    private func ch(_ playlist: String, _ name: String, _ epg: String = "", group: String = "DE | Vollprogramm") -> ChannelSourceRow {
        n += 1
        return ChannelSourceRow.make(
            id: "\(playlist):L:\(n)", playlistId: playlist, categoryId: "\(playlist):cat", name: name, logoUrl: nil,
            epgChannelId: epg, epgKey: epg.lowercased(), categoryCountry: CountryDetector.detect(group), sortIndex: n, catchupDays: 0
        )
    }

    private func together(_ rows: [ChannelSourceRow], prints: [String: String] = [:], rules: MatchRules = MatchRules()) -> Bool {
        ChannelClusterer.cluster(rows, rules: rules, prints: EpgPrints(link: prints)).count == 1
    }

    func testSameChannelDifferentSpellings() {
        XCTAssertTrue(together([ch("1", "DE: ZDF HD", "ZDF.de"), ch("2", "|DE| ZDF FHD ⭐", "ZDFHD.de")]))
        XCTAssertTrue(together([ch("1", "DE: Das Erste HD"), ch("2", "DE | ARD ᴴᴰ")]))
        XCTAssertTrue(together([ch("1", "DE: RTL II"), ch("2", "RTL ZWEI HD", group: "Germany")]))
        XCTAssertTrue(together([ch("1", "DE: Pro7 FHD"), ch("2", "DE: ProSieben")]))
        XCTAssertTrue(together([ch("1", "DE: tagesschau24"), ch("2", "tagesschau24", group: "News")]))
    }

    func testSimilarButDifferentChannelsStaySeparate() {
        XCTAssertFalse(together([ch("1", "DE: ZDF HD", "zdf.de"), ch("2", "DE: ZDFneo", "zdfneo.de")]))
        XCTAssertFalse(together([ch("1", "DE: WDR (Köln)"), ch("2", "DE: WDR (Aachen)")]))
        XCTAssertFalse(together([ch("1", "DE: Sky Sport 1"), ch("2", "DE: Sky Sport 2")]))
        XCTAssertFalse(together([ch("1", "DE: RTL"), ch("2", "DE: RTL +1")]))
        XCTAssertFalse(together([ch("1", "DE: Sport 1"), ch("2", "PL: Sport 1", group: "PL | Sport")]))
        let ambiguous = [ch("1", "DE: Sport 1"), ch("1", "PL: Sport 1", group: "PL | Sport"), ch("2", "Sport 1", group: "Sport")]
        XCTAssertEqual(ChannelClusterer.cluster(ambiguous).count, 3)
    }

    func testProgramFingerprintOnlyWhenUnique() {
        let a = ch("1", "DE: Erstes Programm Spezial")
        let b = ch("2", "Kanal Eins Deutschland")
        XCTAssertTrue(together([a, b], prints: [a.id: "p1", b.id: "p1"]))
        let k = ch("1", "DE: WDR (Köln)")
        let aa = ch("1", "DE: WDR (Aachen)")
        let x = ch("2", "WDR Lokal")
        let prints = [k.id: "w", aa.id: "w", x.id: "w"]
        XCTAssertEqual(ChannelClusterer.cluster([k, aa, x], rules: MatchRules(), prints: EpgPrints(link: prints)).count, 3)
    }

    func testOwnRulesWin() {
        let a = ch("1", "DE: ZDF HD", "zdf.de")
        let b = ch("2", "DE: ZDF", "zdf.de")
        XCTAssertFalse(together([a, b], rules: MatchRules(split: [("e:zdf.de", "e:zdf.de")])))
        let c = ch("1", "DE: Hauptsender Eins")
        let d = ch("2", "DE: HSE")
        XCTAssertTrue(together([c, d], rules: MatchRules(merge: [("n:DE:hauptsendereins", "n:DE:hse")])))
    }

    private func vod(_ playlist: String, _ name: String, year: String? = nil, tmdb: String? = nil) -> VodSourceRow {
        n += 1
        return VodSourceRow(id: "\(playlist):M:\(n)", playlistId: playlist, categoryId: "\(playlist):cat", name: name,
                            year: year, tmdbId: tmdb, sortIndex: n, posterUrl: nil, rating: nil, durationSec: nil)
    }

    func testMoviesBySameWorkNotSameTitle() {
        func groups(_ rows: [VodSourceRow], series: Bool = false) -> Int { VodClusterer.cluster(rows, isSeries: series).count }
        XCTAssertEqual(groups([vod("1", "DE: Der Pate (1972)", tmdb: "238"), vod("2", "The.Godfather.1972.MULTI.1080p", tmdb: "238")]), 1)
        XCTAssertEqual(groups([vod("1", "|DE| Inception (2010) [4K]"), vod("2", "Inception 2010"), vod("3", "Inception 2010 [FHD]")]), 1)
        XCTAssertEqual(groups([vod("1", "Dune (1984)"), vod("2", "Dune (2021)")]), 2)
        XCTAssertEqual(groups([vod("1", "Heat (1995)", tmdb: "949"), vod("2", "Heat (1995)", tmdb: "999"), vod("3", "Heat (1995)")]), 3)
        XCTAssertEqual(groups([vod("1", "Der Kaiser von Kalifornien"), vod("2", "Der Kaiser von Kalifornien")]), 2)
        XCTAssertEqual(groups([vod("1", "Dark (2017)"), vod("2", "DE: Dark")], series: true), 1)
    }

    func testCategoriesByCountryAndTopic() {
        let a = CategoryTopics.classify("LIVE", "DE | Sport")
        let b = CategoryTopics.classify("LIVE", "GERMANY SPORTS HD")
        XCTAssertEqual(a.key, b.key)
        XCTAssertEqual(a.label, "Deutschland · Sport")
        XCTAssertNotEqual(a.key, CategoryTopics.classify("LIVE", "DE | Vollprogramm").key)
        XCTAssertNotEqual(a.key, CategoryTopics.classify("MOVIE", "DE | Sport").key)
        XCTAssertNil(CategoryTopics.classify("LIVE", "DE | Transport").topic)
        XCTAssertEqual(CategoryTopics.classify("LIVE", "TR: Spor").key, CategoryTopics.classify("LIVE", "TURKEY SPORTS").key)
        XCTAssertEqual(CategoryTopics.classify("LIVE", "DE | Eigene").key, CategoryTopics.classify("LIVE", "DE: Eigene").key)
    }

    // MARK: Katalog

    func testBundledCatalogIdentifiesZdfAndNotZdfneo() throws {
        let raw = try XCTUnwrap(Bundle(for: MatchingTests.self).url(forResource: "channel-catalog", withExtension: "dat")
            ?? Bundle.main.url(forResource: "channel-catalog", withExtension: "dat"))
        let catalog = ChannelCatalog.parse(try XCTUnwrap(Gzip.decompress(Data(contentsOf: raw))))
        XCTAssertGreaterThan(catalog.size, 20_000)
        let zdf = catalog.byNameKey(MatchKeys.channelName("DE:zdf"))
        let neo = catalog.byNameKey(MatchKeys.channelName("DE:zdfneo"))
        XCTAssertNotNil(zdf)
        XCTAssertNotEqual(zdf, neo)
    }

    func testCombinedChannelsMergeAcrossAccounts() {
        let a = UUID(), b = UUID()
        func c(_ acc: UUID, _ id: String, _ name: String, fav: Bool = false) -> Channel {
            Channel(id: id, accountID: acc, name: name, originalName: name, logoURL: nil, streamURL: "http://x/\(id)",
                    categoryID: "cat", epgKey: "", favorite: fav)
        }
        let result = CombinedChannels.merge([c(a, "1", "DE: ZDF HD"), c(b, "2", "|DE| ZDF FHD", fav: true), c(a, "3", "DE: ZDFneo")])
        XCTAssertEqual(result.channels.count, 2)
        XCTAssertTrue(result.channels.first { $0.id == "1" }?.favorite ?? false)
        XCTAssertEqual(result.alternates["1"]?.map(\.id), ["2"])
    }
}

final class CombinedVodTests: XCTestCase {
    private func movie(_ id: String, _ acc: UUID, _ name: String, year: String? = nil, url: String) -> Movie {
        Movie(id: id, accountID: acc, name: name, posterURL: nil, backdropURL: nil, rating: nil, year: year, streamURL: url, plot: nil, durationSec: nil, remoteID: id, categoryID: "c")
    }

    func testSameMovieAcrossAccountsMergesAndKeepsAlternate() {
        let a = UUID(), b = UUID()
        let merged = CombinedVod.mergeMovies([
            movie("1", a, "DE: Inception (2010)", year: "2010", url: "http://a/1"),
            movie("2", b, "Inception (2010)", year: "2010", url: "http://b/2"),
            movie("3", b, "Interstellar (2014)", year: "2014", url: "http://b/3"),
        ])
        XCTAssertEqual(merged.map(\.id), ["1", "3"])
        XCTAssertEqual(CombinedVod.alternates(forMovie: "1").map(\.id), ["2"])
    }

    func testSingleAccountIsUntouched() {
        let a = UUID()
        let list = [movie("1", a, "Inception (2010)", year: "2010", url: "u1"), movie("2", a, "Inception (2010)", year: "2010", url: "u2")]
        XCTAssertEqual(CombinedVod.mergeMovies(list).count, 2)
    }
}
