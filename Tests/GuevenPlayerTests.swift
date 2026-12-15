import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif



final class GuevenPlayerTests: XCTestCase {
    func testM3UParserReadsAttributesGroupsAndCatchup() throws {
        let playlist = """
        #EXTM3U url-tvg="https://example.com/epg.xml" catchup="default" catchup-days="3"
        #EXTINF:-1 tvg-id="ard.de" tvg-name="Das Erste" tvg-logo="https://example.com/ard.png" group-title="DE | News",Das Erste HD
        #EXTVLCOPT:http-user-agent=Agent
        #EXTHTTP:{"Referer":"https://example.com"}
        http://example.com/live/ard.ts
        """
        var headerEPG: String?
        var entries: [M3uEntry] = []
        try M3UParser.parse(data: Data(playlist.utf8), onHeaderEPG: { headerEPG = $0 }, onEntry: { entries.append($0) })
        XCTAssertEqual(headerEPG, "https://example.com/epg.xml")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "Das Erste HD")
        XCTAssertEqual(entries[0].group, "DE | News")
        XCTAssertEqual(entries[0].tvgID, "ard.de")
        XCTAssertEqual(entries[0].catchupDays, 3)
        XCTAssertEqual(entries[0].headers["User-Agent"], "Agent")
        XCTAssertEqual(entries[0].headers["Referer"], "https://example.com")
    }


    func testLargeM3UImportBuildsSnapshotWithoutIntermediateEntryList() throws {
        var playlist = "#EXTM3U\n"
        playlist.reserveCapacity(3_000_000)
        for index in 0..<20_000 {
            let kind = index % 3
            if kind == 0 {
                playlist += "#EXTINF:-1 tvg-id=\"ch\(index)\" group-title=\"Live\",Sender \(index)\nhttp://example.com/live/\(index).ts\n"
            } else if kind == 1 {
                playlist += "#EXTINF:-1 group-title=\"Filme\",Film \(index)\nhttp://example.com/movies/\(index).mp4\n"
            } else {
                playlist += "#EXTINF:-1 group-title=\"Serien\",Demo Serie S01E\(index % 40)\nhttp://example.com/series/\(index).mp4\n"
            }
        }
        let snapshot = try M3UImportWorker.snapshot(data: Data(playlist.utf8), accountID: UUID(), username: "", password: "")
        XCTAssertEqual(snapshot.channels.count, 6_667)
        XCTAssertEqual(snapshot.movies.count, 6_667)
        XCTAssertEqual(snapshot.episodes.count, 6_666)
        XCTAssertFalse(snapshot.categories.isEmpty)
    }


    func testM3UParserUsesExtgrpFallback() throws {
        let playlist = """
        #EXTINF:-1 tvg-id="zdf.de",ZDF
        #EXTGRP:DE | Unterhaltung
        https://example.com/zdf.m3u8
        """
        var entries: [M3uEntry] = []
        try M3UParser.parse(data: Data(playlist.utf8), onEntry: { entries.append($0) })
        XCTAssertEqual(entries.first?.group, "DE | Unterhaltung")
    }

    func testM3UParserRejectsCorruptInput() {
        let corrupt = String(repeating: "x", count: M3UParser.maxLineLength + 10) + "\n" + String(repeating: String(repeating: "y", count: M3UParser.maxLineLength + 10) + "\n", count: 110)
        XCTAssertThrowsError(try M3UParser.parse(data: Data(corrupt.utf8), onEntry: { _ in }))
    }

    func testPINHashVerifyAndRejectWrongPIN() throws {
        let stored = try XCTUnwrap(PINHasher.hash("1234"))
        XCTAssertTrue(PINHasher.verify("1234", stored: stored))
        XCTAssertFalse(PINHasher.verify("9999", stored: stored))
    }

    func testBackupCryptoRoundtrip() throws {
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "user")
        let payload = BackupPayload(accounts: [account], settings: AppSettings(), favorites: ["a"], passwords: [:], progress: [:], exportedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let encrypted = try BackupCrypto.encrypt(payload, password: "secret")
        XCTAssertNotEqual(encrypted, try JSONEncoder.gueven.encode(payload))
        let decrypted = try BackupCrypto.decrypt(encrypted, password: "secret")
        XCTAssertEqual(decrypted.accounts.first?.username, "user")
        XCTAssertEqual(decrypted.favorites, ["a"])
    }

    func testBackupCryptoRejectsWrongPassword() throws {
        let payload = BackupPayload(accounts: [], settings: AppSettings(), favorites: [], passwords: [:], progress: [:], exportedAt: Date())
        let encrypted = try BackupCrypto.encrypt(payload, password: "secret")
        XCTAssertThrowsError(try BackupCrypto.decrypt(encrypted, password: "wrong"))
    }

    func testCatchupURLContainsUTCAndDuration() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let url = catchupURL(streamURL: "http://example.com/live/1.ts", start: date, end: date.addingTimeInterval(3600))
        XCTAssertTrue(url.contains("duration=60"))
        XCTAssertTrue(url.contains("utc="))
    }

    func testNormalizedSearchHandlesUmlautsAndCase() {
        XCTAssertEqual("ÄÖÜß".normalizedSearchText, "aouss")
        XCTAssertTrue("ZDFneo HD".normalizedSearchText.contains("zdfneo"))
    }

    func testQualityBadges() {
        XCTAssertTrue("DE - Sender UHD HEVC".qualityBadges.contains("UHD"))
        XCTAssertTrue("Movie FULLHD".qualityBadges.contains("FHD"))
    }

    func testCountryHint() {
        XCTAssertEqual("DE | Sport".countryHint, "DE")
        XCTAssertEqual("TR: Ulusal".countryHint, "TR")
        XCTAssertNil("Sender ohne Land".countryHint)
    }


    func testGzipDecoder() throws {
        let bytes: [UInt8] = [0x1f,0x8b,0x08,0x00,0x15,0x3d,0x07,0x6b,0x02,0xff,0xf3,0x48,0xcc,0xc9,0xc9,0x57,0x70,0x8f,0xca,0x2c,0x00,0x00,0x1b,0xd1,0x1c,0x55,0x0a,0x00,0x00,0x00]
        let decoded = try GzipDecoder.decompress(Data(bytes))
        XCTAssertEqual(String(data: decoded, encoding: .utf8), "Hallo GZip")
    }



    func testStreamedJSONArrayPersistenceRoundtrips() throws {
        let rows = [
            PlaybackProgress(contentKey: "a", position: 1, duration: 10, watched: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            PlaybackProgress(contentKey: "b", position: 2, duration: 10, watched: true, updatedAt: Date(timeIntervalSince1970: 1_700_000_100))
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeJSONArrayFile(rows, url: url)
        let decoded = try JSONDecoder.gueven.decode([PlaybackProgress].self, from: Data(contentsOf: url))
        XCTAssertEqual(decoded, rows)
    }

    func testGzipFileDecompressionStreamsToDisk() throws {
        let compressed = Data(base64Encoded: "H4sIAPviCWsC/7MpKbOzSc5IzMtLzVHITLFVqlCys0nJLC7ISazUzUvMTbWLsNFH4dvoQ5UDWUDNAGhFPkNBAAAA")!
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
        try compressed.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let output = try GzipDecoder.decompressFileIfNeeded(input)
        defer { if output != input { try? FileManager.default.removeItem(at: output) } }
        let text = try String(contentsOf: output)
        XCTAssertTrue(text.contains("<channel id=\"x\">"))
    }

    func testXMLTVParser() {
        let xml = """
        <tv>
          <channel id="ard.de"><display-name>Das Erste</display-name></channel>
          <programme start="20261125200000 +0000" stop="20261125210000 +0000" channel="ard.de">
            <title>Tagesschau</title><desc>Nachrichten</desc>
          </programme>
        </tv>
        """
        let result = XMLTVParser().parse(data: Data(xml.utf8))
        XCTAssertEqual(result.channels["ard.de"], "Das Erste")
        XCTAssertEqual(result.programs.count, 1)
        XCTAssertEqual(result.programs[0].title, "Tagesschau")
        XCTAssertEqual(result.programs[0].description, "Nachrichten")
    }

    func testXMLTVProgramIDsAreStableAcrossParserInstances() {
        let xml = """
        <tv><programme start="20261125200000 +0000" stop="20261125210000 +0000" channel="ard.de"><title>Tagesschau</title></programme></tv>
        """
        let first = XMLTVParser().parse(data: Data(xml.utf8)).programs.first?.id
        let second = XMLTVParser().parse(data: Data(xml.utf8)).programs.first?.id
        XCTAssertEqual(first, second)
    }

    func testM3UParserHandlesLargePlaylist() throws {
        let entry = "#EXTINF:-1 tvg-id=\"x\" group-title=\"DE\",Sender\nhttps://example.com/live/1.m3u8\n"
        let playlist = "#EXTM3U\n" + String(repeating: entry, count: 5_000)
        var count = 0
        try M3UParser.parse(data: Data(playlist.utf8), onEntry: { _ in count += 1 })
        XCTAssertEqual(count, 5_000)
    }


    func testChannelGroupKeyStripsQualityAndCountryTokens() {
        XCTAssertEqual("ZDF HD".normalizedChannelGroupKey, "ZDF UHD".normalizedChannelGroupKey)
        XCTAssertEqual("DE | Sky Sport FHD".normalizedChannelGroupKey, "Sky Sport HD".normalizedChannelGroupKey)
    }

    func testMediaDurationTextHandlesShortContent() {
        XCTAssertEqual(mediaDurationText(seconds: 10), "10 Sek.")
        XCTAssertEqual(mediaDurationText(seconds: 600), "10 Min.")
    }

    func testSanitizeBaseURL() throws {
        XCTAssertEqual(try sanitizeBaseURL("example.com:8080/"), "http://example.com:8080")
        XCTAssertEqual(try sanitizeBaseURL("https://example.com/"), "https://example.com")
        XCTAssertThrowsError(try sanitizeBaseURL(""))
    }
}

final class ClassifierAndCredentialTests: XCTestCase {
    func testSeriesInfoDetectsStandardPattern() {
        let info = M3uClassifier.seriesInfo("Example Series S01E02 1080p")
        XCTAssertEqual(info?.seriesName, "Example Series")
        XCTAssertEqual(info?.season, 1)
        XCTAssertEqual(info?.episode, 2)
    }

    func testSeriesInfoDetectsAlternativePattern() {
        let info = M3uClassifier.seriesInfo("Example Series 2x03")
        XCTAssertEqual(info?.season, 2)
        XCTAssertEqual(info?.episode, 3)
    }

    func testClassifierUsesURLAndVideoExtension() {
        let entry = M3uEntry(name: "Film", url: "https://x/movie/a.mp4", logo: nil, group: "Filme", tvgID: "", tvgName: nil, catchupType: nil, catchupDays: 0, catchupSource: nil, headers: [:])
        XCTAssertEqual(M3uClassifier.classify(entry: entry, extension: "mp4"), .movie)
    }

    func testCredentialMaskRoundtrip() {
        let masked = maskCredentials(in: "http://x/live/user/pass/1.ts", username: "user", password: "pass")
        XCTAssertEqual(masked, "http://x/live/{u}/{p}/1.ts")
        XCTAssertEqual(revealCredentials(in: masked, username: "user", password: "pass"), "http://x/live/user/pass/1.ts")
    }

    func testClassifierExtractsYear() {
        XCTAssertEqual(M3uClassifier.year("Demo Film (2024) HD"), "2024")
        XCTAssertEqual(M3uClassifier.year("Demo Film [2023]"), "2023")
        XCTAssertNil(M3uClassifier.year("Demo Film HD"))
    }

    func testCredentialRevealPercentEncodesSpecialCharacters() {
        let masked = "http://x/live/{u}/{p}/1.ts"
        XCTAssertEqual(revealCredentials(in: masked, username: "user name", password: "p/a?&"), "http://x/live/user%20name/p%2Fa%3F%26/1.ts")
    }

    func testTMDBKeyIsNotPersistedInSettingsJSON() throws {
        var settings = AppSettings()
        settings.tmdbAPIKey = "secret-key"
        let data = try JSONEncoder.gueven.encode(settings)
        XCTAssertFalse(String(data: data, encoding: .utf8)?.contains("secret-key") == true)
    }

    func testCredentialsFromM3U() {
        let credentials = credentialsFromM3U("http://example.com:8080/get.php?username=u&password=p&type=m3u")
        XCTAssertEqual(credentials?.baseURL, "http://example.com:8080")
        XCTAssertEqual(credentials?.username, "u")
        XCTAssertEqual(credentials?.password, "p")
    }
}



final class StreamingImportTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        URLProtocol.registerClass(ChunkedM3UURLProtocol.self)
    }

    override class func tearDown() {
        URLProtocol.unregisterClass(ChunkedM3UURLProtocol.self)
        super.tearDown()
    }

    func testStreamingM3UImportOverURLLoadingSystem() async throws {
        var playlist = "#EXTM3U\n"
        for index in 0..<10_000 {
            playlist += "#EXTINF:-1 group-title=\"DE\",Sender \(index)\nhttp://example.com/live/\(index).m3u8\n"
        }
        ChunkedM3UURLProtocol.playlistData = Data(playlist.utf8)
        let snapshot = try await M3UImportWorker.stream(url: URL(string: "http://streaming.test/large.m3u")!, accountID: UUID(), username: "", password: "")
        XCTAssertEqual(snapshot.channels.count, 10_000)
    }
}


final class PlaybackPresentationTests: XCTestCase {
    /// Der AVPlayer entsteht erst nach dem Abspielweg-Task; darauf warten, statt synchron zu prüfen.
    @MainActor
    private func waitForPlayer(_ playback: PlaybackManager) async {
        for _ in 0..<100 {
            if playback.player != nil { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @MainActor
    func testPreviewDoesNotOpenFullscreenPresentation() async {
        let playback = PlaybackManager()
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        playback.store = store
        let item = PlaybackItem(id: "preview", title: "Preview", streamURL: "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4", accountID: account.id, contentKey: "preview", isLive: true)
        playback.playPreview(item)
        await waitForPlayer(playback)
        XCTAssertTrue(playback.isPreviewing)
        XCTAssertNil(playback.presentationItem)
        XCTAssertEqual(playback.currentItem, item)
        XCTAssertTrue(playback.player?.isMuted == false)   // Vorschau mit Ton (Nutzerwunsch)
        playback.stop()
    }

    @MainActor
    func testFullscreenPresentationReusesPreviewPlayer() async {
        let playback = PlaybackManager()
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        playback.store = store
        let item = PlaybackItem(id: "preview", title: "Preview", streamURL: "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4", accountID: account.id, contentKey: "preview", isLive: true)
        playback.playPreview(item)
        await waitForPlayer(playback)
        let previewPlayer = playback.player
        XCTAssertNotNil(previewPlayer)
        playback.presentCurrentPlayback()
        XCTAssertFalse(playback.isPreviewing)
        XCTAssertEqual(playback.presentationItem, item)
        XCTAssertTrue(playback.player === previewPlayer)
        XCTAssertFalse(playback.player?.isMuted ?? true)
        playback.stop()
    }
}

final class StoreLogicTests: XCTestCase {
    @MainActor
    func testVariantsGroupQualityVersions() {
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        store.settings.activePlaylistID = account.id
        store.categories = [MediaCategory(id: "cat", name: "DE", type: .live, accountID: account.id)]
        let hd = Channel(id: "1", accountID: account.id, name: "Sender HD", originalName: "Sender HD", streamURL: "https://x/hd", categoryID: "cat", epgKey: "x", groupKey: "sender", listPosition: 0)
        let uhd = Channel(id: "2", accountID: account.id, name: "Sender UHD", originalName: "Sender UHD", streamURL: "https://x/uhd", categoryID: "cat", epgKey: "x", groupKey: "sender", listPosition: 1)
        store.channels = [hd, uhd]
        XCTAssertEqual(store.variants(for: hd).count, 2)
        XCTAssertEqual(store.visibleChannels.count, 1)
        XCTAssertEqual(store.visibleChannels.first?.name, "Sender UHD")
    }


    @MainActor
    func testGroupedChannelFavoriteCanBeRemoved() {
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        store.settings.activePlaylistID = account.id
        store.categories = [MediaCategory(id: "cat", name: "DE", type: .live, accountID: account.id)]
        let hd = Channel(id: "1", accountID: account.id, name: "Sender HD", originalName: "Sender HD", streamURL: "https://x/hd", categoryID: "cat", epgKey: "x", favorite: true)
        let uhd = Channel(id: "2", accountID: account.id, name: "Sender UHD", originalName: "Sender UHD", streamURL: "https://x/uhd", categoryID: "cat", epgKey: "x")
        store.channels = [hd, uhd]
        store.favoriteKeys = ["1"]
        guard let visible = store.visibleChannels.first else { return XCTFail("visible sender missing") }
        XCTAssertTrue(visible.favorite)
        store.toggleFavorite(channel: visible)
        XCTAssertFalse(store.visibleChannels.first?.favorite ?? true)
        XCTAssertTrue(store.favoriteKeys.isEmpty)
    }


    @MainActor
    func testCountryFilterAppliesToLiveMoviesAndSeries() {
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        store.settings.activePlaylistID = account.id
        store.settings.hiddenCountries = ["US"]
        store.categories = [
            MediaCategory(id: "live-de", name: "DE | News", type: .live, accountID: account.id),
            MediaCategory(id: "live-us", name: "US | News", type: .live, accountID: account.id),
            MediaCategory(id: "movie-de", name: "DE | Filme", type: .movie, accountID: account.id),
            MediaCategory(id: "movie-us", name: "US | Filme", type: .movie, accountID: account.id),
            MediaCategory(id: "series-de", name: "DE | Serien", type: .series, accountID: account.id),
            MediaCategory(id: "series-us", name: "US | Serien", type: .series, accountID: account.id)
        ]
        store.channels = [
            Channel(id: "de", accountID: account.id, name: "DE Sender", originalName: "DE Sender", streamURL: "https://x/de", categoryID: "live-de", epgKey: "de"),
            Channel(id: "us", accountID: account.id, name: "US Sender", originalName: "US Sender", streamURL: "https://x/us", categoryID: "live-us", epgKey: "us")
        ]
        store.movies = [
            Movie(id: "de-m", accountID: account.id, name: " deutscher Film", posterURL: nil, backdropURL: nil, rating: nil, year: nil, streamURL: "https://x/mde", plot: nil, durationSec: nil, remoteID: "", categoryID: "movie-de"),
            Movie(id: "us-m", accountID: account.id, name: "US Film", posterURL: nil, backdropURL: nil, rating: nil, year: nil, streamURL: "https://x/mus", plot: nil, durationSec: nil, remoteID: "", categoryID: "movie-us")
        ]
        store.series = [
            Series(id: "de-s", accountID: account.id, name: "deutsche Serie", posterURL: nil, backdropURL: nil, rating: nil, year: nil, plot: nil, remoteID: "", categoryID: "series-de"),
            Series(id: "us-s", accountID: account.id, name: "US Serie", posterURL: nil, backdropURL: nil, rating: nil, year: nil, plot: nil, remoteID: "", categoryID: "series-us")
        ]
        XCTAssertEqual(store.visibleChannels.map(\.id), ["de"])
        XCTAssertEqual(store.visibleMovies.map(\.id), ["de-m"])
        XCTAssertEqual(store.visibleSeries.map(\.id), ["de-s"])
        XCTAssertEqual(store.liveCategories.map(\.id), ["live-de"])
        XCTAssertEqual(store.movieCategories.map(\.id), ["movie-de"])
        XCTAssertEqual(store.seriesCategories.map(\.id), ["series-de"])
    }


    @MainActor
    func testLargeMultiAccountChannelAggregationStaysLinear() {
        let store = AppStore()
        let first = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        let second = PlaylistAccount(name: "B", type: .m3u, m3uURL: "https://example.com/b.m3u", allowInsecureHTTP: true)
        store.accounts = [first, second]
        store.settings.showAllAccounts = true
        store.categories = [
            MediaCategory(id: "cat-a", name: "DE", type: .live, accountID: first.id),
            MediaCategory(id: "cat-b", name: "DE", type: .live, accountID: second.id)
        ]
        var rows: [Channel] = []
        rows.reserveCapacity(10_000)
        for index in 0..<10_000 {
            let account = index.isMultiple(of: 2) ? first : second
            let category = index.isMultiple(of: 2) ? "cat-a" : "cat-b"
            rows.append(Channel(id: "\(index)", accountID: account.id, name: "Sender \(index % 2_500) HD", originalName: "Sender \(index % 2_500) HD", streamURL: "https://x/\(index)", categoryID: category, epgKey: "x", listPosition: index))
        }
        store.channels = rows
        let visible = store.visibleChannels
        XCTAssertFalse(visible.isEmpty)
        XCTAssertLessThan(visible.count, rows.count)
    }

    @MainActor
    func testVisibleChannelAggregationHandles150kEntries() {
        let store = AppStore()
        let account = PlaylistAccount(name: "Stress", type: .m3u, m3uURL: "https://example.com/stress.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        store.settings.showAllAccounts = true
        store.categories = [MediaCategory(id: "stress-cat", name: "DE", type: .live, accountID: account.id)]
        var rows: [Channel] = []
        rows.reserveCapacity(150_000)
        for index in 0..<150_000 {
            rows.append(Channel(
                id: "stress-\(index)",
                accountID: account.id,
                name: "DE | Stress Sender \(index % 7_500) HD",
                originalName: "DE | Stress Sender \(index % 7_500) HD",
                streamURL: "https://example.com/\(index)",
                categoryID: "stress-cat",
                epgKey: "stress",
                listPosition: index
            ))
        }
        store.channels = rows
        let started = Date()
        let visible = store.visibleChannels
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertFalse(visible.isEmpty)
        XCTAssertLessThan(elapsed, 0.001)
    }

    @MainActor
    func testEPGProgramsAreScopedByAccount() {
        let store = AppStore()
        let first = UUID()
        let second = UUID()
        let channel = Channel(id: "1", accountID: first, name: "Sender", originalName: "Sender", streamURL: "https://x", categoryID: "cat", epgKey: "epg")
        let date = Date()
        store.epgPrograms = [
            EpgProgram(id: "a", accountID: first, channelKey: "epg", title: "A", start: date, end: date.addingTimeInterval(60)),
            EpgProgram(id: "b", accountID: second, channelKey: "epg", title: "B", start: date, end: date.addingTimeInterval(60))
        ]
        XCTAssertEqual(store.programs(for: channel).map(\.title), ["A"])
    }
}

final class ChunkedM3UURLProtocol: URLProtocol {
    nonisolated(unsafe) static var playlistData = Data()

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.absoluteString == "http://streaming.test/large.m3u"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = Self.playlistData
        let chunkSize = 4096
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var responses: [String: (Int, Data)] = [:]
    nonisolated(unsafe) static var requests: [String] = []
    /// Optionale Antwortfolge je Schlüssel (wird von vorn verbraucht, danach gilt `responses`).
    nonisolated(unsafe) static var sequences: [String: [(Int, Data)]] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        MockURLProtocol.requests.append(url)
        let key = Self.key(for: url)
        var response = MockURLProtocol.responses[key] ?? (404, Data("missing".utf8))
        if var queued = MockURLProtocol.sequences[key], !queued.isEmpty {
            response = queued.removeFirst()
            MockURLProtocol.sequences[key] = queued
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.0, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func key(for url: String) -> String {
        guard let components = URLComponents(string: url), let items = components.queryItems else { return "base" }
        if let action = items.first(where: { $0.name == "action" })?.value { return action }
        return "base"
    }
}

final class XtreamServiceTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.responses = [:]
        MockURLProtocol.requests = []
    }

    func testSportCatalogFollowedDefaultsAndCustom() {
        XCTAssertEqual(SportCatalog.followed(["soccer", "tennis"]), SportCatalog.defaultKeys)
        XCTAssertTrue(SportCatalog.defaultKeys.contains("espn:soccer/ger.1"))
        XCTAssertEqual(SportCatalog.followed(SportCatalog.stored([])), [])
        XCTAssertEqual(SportCatalog.followed(SportCatalog.stored(["espn:mma/ufc"])), ["espn:mma/ufc"])
        XCTAssertEqual(SportCatalog.all.first { $0.slug == "ufc" }?.group, "fighting")
        XCTAssertEqual(SportCatalog.all.first { $0.slug == "ger.1" }?.group, "soccer")
    }

    func testEspnDateParsesMinutePrecisionAndFullISO() {
        XCTAssertEqual(SportService.espnDate("2026-12-04T19:30Z")?.timeIntervalSince1970, 1796412600)
        XCTAssertEqual(SportService.espnDate("2026-12-04T19:30:00Z")?.timeIntervalSince1970, 1796412600)
        XCTAssertNil(SportService.espnDate("morgen"))
    }

    func testVerifyParsesConnectionStatus() async throws {
        MockURLProtocol.responses["base"] = (200, Data(#"{"user_info":{"auth":"1","active_cons":"1","max_connections":"2","exp_date":"1893456000"}}"#.utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let status = try await service.verify(account: account, password: "p")
        XCTAssertEqual(status.active, 1)
        XCTAssertEqual(status.max, 2)
        XCTAssertNotNil(status.expires)
    }

    func testRequestRetriesOnServerErrorThenSucceeds() async throws {
        MockURLProtocol.requests = []
        MockURLProtocol.sequences["base"] = [(503, Data("busy".utf8)), (429, Data("slow".utf8))]
        MockURLProtocol.responses["base"] = (200, Data(#"{"user_info":{"auth":"1","active_cons":"0","max_connections":"1"}}"#.utf8))
        defer { MockURLProtocol.sequences["base"] = nil }
        let service = XtreamService(protocolClasses: [MockURLProtocol.self], retryDelays: [0.01, 0.01])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let status = try await service.verify(account: account, password: "p")
        XCTAssertEqual(status.max, 1)
        XCTAssertEqual(MockURLProtocol.requests.count, 3)
    }

    func testRequestGivesUpAfterRetryLimitAndNeverRetriesAuthErrors() async {
        MockURLProtocol.requests = []
        MockURLProtocol.responses["base"] = (500, Data("down".utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self], retryDelays: [0.01, 0.01])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        do { _ = try await service.verify(account: account, password: "p"); XCTFail("expected error") } catch {}
        XCTAssertEqual(MockURLProtocol.requests.count, 3)   // 1 Versuch + 2 Wiederholungen
        MockURLProtocol.requests = []
        MockURLProtocol.responses["base"] = (403, Data("no".utf8))
        do { _ = try await service.verify(account: account, password: "p"); XCTFail("expected rejection") } catch {}
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testRetryWaitHonorsRetryAfterWithCap() {
        func response(_ code: Int, _ retryAfter: String?) -> URLResponse {
            HTTPURLResponse(url: URL(string: "https://x")!, statusCode: code, httpVersion: nil, headerFields: retryAfter.map { ["Retry-After": $0] })!
        }
        XCTAssertEqual(XtreamService.retryWait(response: response(503, nil), attempt: 0, delays: [1, 3]), 1)
        XCTAssertEqual(XtreamService.retryWait(response: response(429, "5"), attempt: 1, delays: [1, 3]), 5)
        XCTAssertEqual(XtreamService.retryWait(response: response(429, "999"), attempt: 0, delays: [1, 3]), 10)
        XCTAssertNil(XtreamService.retryWait(response: response(503, nil), attempt: 2, delays: [1, 3]))
        XCTAssertNil(XtreamService.retryWait(response: response(404, nil), attempt: 0, delays: [1, 3]))
        XCTAssertNil(XtreamService.retryWait(response: response(403, nil), attempt: 0, delays: [1, 3]))
    }

    func testVerifyRejectsAuthFailure() async {
        MockURLProtocol.responses["base"] = (200, Data(#"{"user_info":{"auth":"0"}}"#.utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        do {
            _ = try await service.verify(account: account, password: "wrong")
            XCTFail("expected rejection")
        } catch {
            guard case AppError.credentialsRejected = error else {
                return XCTFail("wrong error: \(error)")
            }
        }
    }


    func testResolveStreamURLRejectsMalformedPlaceholder() {
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        XCTAssertNil(service.resolveStreamURL(account: account, password: "p", placeholder: "xt://"))
        XCTAssertNil(service.resolveStreamURL(account: account, password: "p", placeholder: "xt://wrong/live/10.ts"))
    }

    func testResolveStreamURLSupportsTimeshift() {
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let resolved = service.resolveStreamURL(account: account, password: "p", placeholder: "xt://11111111-1111-1111-1111-111111111111/timeshift/60/2026-11-27:20-00/10.ts")
        XCTAssertEqual(resolved, "https://example.com/timeshift/u/p/60/2026-11-27:20-00/10.ts")
    }

    func testImportContentParsesLiveMoviesAndSeries() async throws {
        MockURLProtocol.responses["get_live_categories"] = (200, Data(#"[{"category_id":"1","category_name":"DE"}]"#.utf8))
        MockURLProtocol.responses["get_live_streams"] = (200, Data(#"[{"stream_id":10,"name":"ARD HD","stream_icon":"icon","category_id":"1","epg_channel_id":"ard.de","tv_archive_duration":3}]"#.utf8))
        MockURLProtocol.responses["get_vod_categories"] = (200, Data(#"[{"category_id":"2","category_name":"Filme"}]"#.utf8))
        MockURLProtocol.responses["get_vod_streams"] = (200, Data(#"[{"stream_id":20,"name":"Film","stream_icon":"poster","category_id":"2","container_extension":"mp4","rating":"7.5","year":"2024"}]"#.utf8))
        MockURLProtocol.responses["get_series_categories"] = (200, Data(#"[{"category_id":"3","category_name":"Serien"}]"#.utf8))
        MockURLProtocol.responses["get_series"] = (200, Data(#"[{"series_id":30,"name":"Serie","cover":"cover","category_id":"3","rating":"8","year":"2023"}]"#.utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let result = try await service.importContent(account: account, password: "p")
        XCTAssertEqual(result.categories.count, 3)
        XCTAssertEqual(result.channels.count, 1)
        XCTAssertEqual(result.channels[0].catchupDays, 3)
        XCTAssertEqual(result.movies.count, 1)
        XCTAssertEqual(result.series.count, 1)
        XCTAssertTrue(result.warnings.isEmpty)
    }

    func testImportContentSkipsHiddenCountriesBeforeBuildingRows() async throws {
        MockURLProtocol.responses["get_live_categories"] = (200, Data(#"[{"category_id":"1","category_name":"DE | Sender"},{"category_id":"2","category_name":"TR | Ulusal"}]"#.utf8))
        MockURLProtocol.responses["get_live_streams"] = (200, Data(#"[{"stream_id":10,"name":"ARD","category_id":"1"},{"stream_id":11,"name":"TRT","category_id":"2"}]"#.utf8))
        MockURLProtocol.responses["get_vod_categories"] = (200, Data(#"[{"category_id":"5","category_name":"TR | Film"}]"#.utf8))
        MockURLProtocol.responses["get_vod_streams"] = (200, Data(#"[{"stream_id":20,"name":"Film","category_id":"5"}]"#.utf8))
        MockURLProtocol.responses["get_series_categories"] = (200, Data(#"[{"category_id":"7","category_name":"DE | Serien"}]"#.utf8))
        MockURLProtocol.responses["get_series"] = (200, Data(#"[{"series_id":30,"name":"Serie","category_id":"7"}]"#.utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let result = try await service.importContent(account: account, password: "p", hiddenCountries: ["TR"])
        XCTAssertEqual(result.channels.map(\.originalName), ["ARD"])
        XCTAssertTrue(result.movies.isEmpty)
        XCTAssertEqual(result.series.count, 1)
        XCTAssertEqual(result.categories.map(\.name).sorted(), ["DE | Sender", "DE | Serien"])
        // Ohne ausgeblendete Länder bleibt alles erhalten.
        let all = try await service.importContent(account: account, password: "p")
        XCTAssertEqual(all.channels.count, 2)
        XCTAssertEqual(all.movies.count, 1)
    }

    func testResolveStreamURLKeepsCredentialsOutOfStoredPlaceholder() {
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Test", type: .xtream, serverURL: "https://example.com", username: "user name", allowInsecureHTTP: true)
        let resolved = service.resolveStreamURL(account: account, password: "p/ss", placeholder: "xt://11111111-1111-1111-1111-111111111111/live/10.ts")
        XCTAssertEqual(resolved, "https://example.com/live/user%20name/p%2Fss/10.ts")
    }
}
