import XCTest
@testable import GuevenPlayer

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


final class StoreLogicTests: XCTestCase {
    @MainActor
    func testVariantsGroupQualityVersions() {
        let store = AppStore()
        let account = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [account]
        store.settings.activePlaylistID = account.id
        store.categories = [MediaCategory(id: "cat", name: "DE", type: .live, accountID: account.id)]
        let hd = Channel(id: "1", accountID: account.id, name: "Sender HD", originalName: "Sender HD", streamURL: "https://x/hd", categoryID: "cat", epgKey: "x", groupKey: "sender", listPosition: 0)
        let uhd = Channel(id: "2", accountID: account.id, name: "Sender UHD", originalName: "Sender UHD", streamURL: "https://x/uhd", categoryID: "cat", epgKey: "x", groupKey: "senderuhd", listPosition: 1)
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

final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var responses: [String: (Int, Data)] = [:]
    nonisolated(unsafe) static var requests: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        MockURLProtocol.requests.append(url)
        let key = Self.key(for: url)
        let response = MockURLProtocol.responses[key] ?? (404, Data("missing".utf8))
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

    func testVerifyParsesConnectionStatus() async throws {
        MockURLProtocol.responses["base"] = (200, Data(#"{"user_info":{"auth":"1","active_cons":"1","max_connections":"2","exp_date":"1893456000"}}"#.utf8))
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(name: "Test", type: .xtream, serverURL: "https://example.com", username: "u", allowInsecureHTTP: true)
        let status = try await service.verify(account: account, password: "p")
        XCTAssertEqual(status.active, 1)
        XCTAssertEqual(status.max, 2)
        XCTAssertNotNil(status.expires)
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

    func testResolveStreamURLKeepsCredentialsOutOfStoredPlaceholder() {
        let service = XtreamService(protocolClasses: [MockURLProtocol.self])
        let account = PlaylistAccount(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Test", type: .xtream, serverURL: "https://example.com", username: "user name", allowInsecureHTTP: true)
        let resolved = service.resolveStreamURL(account: account, password: "p/ss", placeholder: "xt://11111111-1111-1111-1111-111111111111/live/10.ts")
        XCTAssertEqual(resolved, "https://example.com/live/user%20name/p%2Fss/10.ts")
    }
}
