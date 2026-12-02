import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Regressionstests für die Review-Funde (Segmentierer-Zeitsprünge, PIN-Bremse, Backup-Import, Filter).
final class PINThrottleTests: XCTestCase {
    private func suite() -> UserDefaults {
        let name = "pinthrottle.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testNoLockBeforeThirdFailure() {
        var t = PINThrottle(defaults: suite())
        let now = Date()
        t.recordFailure(at: now); t.recordFailure(at: now)
        XCTAssertEqual(t.remaining(at: now), 0)
    }

    func testLockGrowsAndIsCapped() {
        var t = PINThrottle(defaults: suite())
        let now = Date()
        for _ in 0..<3 { t.recordFailure(at: now) }
        XCTAssertEqual(t.remaining(at: now), 15, accuracy: 0.5)
        t.recordFailure(at: now)
        XCTAssertEqual(t.remaining(at: now), 30, accuracy: 0.5)
        for _ in 0..<10 { t.recordFailure(at: now) }
        XCTAssertEqual(t.remaining(at: now), 240, accuracy: 0.5)
        XCTAssertLessThanOrEqual(t.remaining(at: now), 300)
    }

    func testLockExpiresAndResetClears() {
        var t = PINThrottle(defaults: suite())
        let now = Date()
        for _ in 0..<3 { t.recordFailure(at: now) }
        XCTAssertEqual(t.remaining(at: now.addingTimeInterval(16)), 0)
        t.reset()
        XCTAssertEqual(t.attempts, 0)
        XCTAssertNil(t.lockedUntil)
    }

    func testStateSurvivesRestart() {
        let d = suite()
        var t = PINThrottle(defaults: d)
        let now = Date()
        for _ in 0..<3 { t.recordFailure(at: now) }
        let again = PINThrottle(defaults: d)
        XCTAssertEqual(again.attempts, 3)
        XCTAssertGreaterThan(again.remaining(at: now), 0)
    }
}

final class SegmenterTimeJumpTests: XCTestCase {
    private func packet(pid: Int, pusi: Bool, payload: [UInt8], randomAccess: Bool = false) -> [UInt8] {
        var p: [UInt8] = [0x47, UInt8((pusi ? 0x40 : 0) | ((pid >> 8) & 0x1F)), UInt8(pid & 0xFF)]
        if randomAccess {
            p.append(0x30); p.append(7); p.append(0x40); p.append(contentsOf: [UInt8](repeating: 0xFF, count: 6))
        } else { p.append(0x10) }
        p.append(contentsOf: payload)
        while p.count < 188 { p.append(0xFF) }
        return Array(p.prefix(188))
    }
    private var tables: [UInt8] {
        packet(pid: 0, pusi: true, payload: [0, 0x00, 0xB0, 0x0D, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00, 0, 0, 0, 0])
        + packet(pid: 0x100, pusi: true, payload: [0, 0x02, 0xB0, 0x12, 0, 1, 0xC1, 0, 0, 0xE1, 0x01, 0xF0, 0, 0x1B, 0xE1, 0x01, 0xF0, 0, 0, 0, 0, 0])
    }
    private func video(pts: Int64?, key: Bool) -> [UInt8] {
        var pes: [UInt8] = [0, 0, 1, 0xE0, 0, 0]
        if let pts {
            pes += [0x80, 0x80, 5, UInt8(0x21 | ((pts >> 29) & 0x0E)), UInt8((pts >> 22) & 0xFF), UInt8(((pts >> 14) & 0xFE) | 1), UInt8((pts >> 7) & 0xFF), UInt8(((pts << 1) & 0xFE) | 1)]
        } else {
            pes += [0x80, 0x00, 0]
        }
        return packet(pid: 0x101, pusi: true, payload: pes, randomAccess: key)
    }
    private func stream(_ frames: [(Int64?, Bool)]) -> Data {
        var d = Data(tables)
        for f in frames { d.append(contentsOf: video(pts: f.0, key: f.1)) }
        return d
    }

    func testBackwardJumpClosesSegmentWithBoundedDurationAndDiscontinuity() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let out = seg.feed(stream([(9_000_000, true), (9_090_000, false), (100_000, true), (280_000, true), (460_000, true)]))
        XCTAssertGreaterThanOrEqual(out.count, 2)
        XCTAssertLessThanOrEqual(out[0].duration, 8)
        XCTAssertEqual(out[1].discontinuity, true)
    }

    func testSegmentStartedWithoutPTSStillCloses() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let out = seg.feed(stream([(nil, true), (0, false), (190_000, true), (380_000, true)]))
        XCTAssertFalse(out.isEmpty)
    }

    func testForwardJumpOver30SecondsIsDiscontinuity() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let out = seg.feed(stream([(0, true), (90_000, false), (9_000_000, true), (9_180_000, true), (9_360_000, true)]))
        XCTAssertGreaterThanOrEqual(out.count, 2)
        XCTAssertLessThanOrEqual(out[0].duration, 8)
        XCTAssertEqual(out[1].discontinuity, true)
    }
}

final class BackupImportTests: XCTestCase {
    @MainActor
    func testImportDropsContentOfAccountsMissingInBackupAndReappliesFavorites() throws {
        let store = AppStore()
        let keep = PlaylistAccount(name: "Keep", type: .m3u, m3uURL: "https://example.com/k.m3u", allowInsecureHTTP: true)
        let gone = PlaylistAccount(name: "Gone", type: .m3u, m3uURL: "https://example.com/g.m3u", allowInsecureHTTP: true)
        store.accounts = [keep, gone]
        store.settings.activePlaylistID = gone.id
        store.channels = [
            Channel(id: "k1", accountID: keep.id, name: "K1", originalName: "K1", streamURL: "https://x/1", categoryID: "c", epgKey: "k"),
            Channel(id: "g1", accountID: gone.id, name: "G1", originalName: "G1", streamURL: "https://x/2", categoryID: "c", epgKey: "g"),
        ]
        let payload = BackupPayload(accounts: [keep], settings: store.settings, favorites: ["k1"], passwords: [:], progress: [:], exportedAt: Date())
        let blob = try BackupCrypto.encrypt(payload, password: "geheim123")
        try store.importBackup(data: blob, password: "geheim123")
        XCTAssertEqual(store.channels.map(\.id), ["k1"])
        XCTAssertEqual(store.channels.first?.favorite, true)
        XCTAssertEqual(store.settings.activePlaylistID, keep.id)
    }
}

final class LargePlaylistTests: XCTestCase {
    func testSortedByFoldedNameIgnoresCaseAndAccents() {
        let sorted = ["zebra", "Äpfel", "apfel", "Banane"].sortedByFoldedName { $0 }
        XCTAssertEqual(sorted.last, "zebra")
        XCTAssertEqual(sorted[2], "Banane")
        XCTAssertEqual(Set(sorted.prefix(2)), ["Äpfel", "apfel"])
    }

    func testSortingHundredThousandNamesIsFast() {
        let rows = (0..<150_000).map { "Film \($0 * 7919 % 150_000) Äö" }
        measure { _ = rows.sortedByFoldedName { $0 } }
    }

    func testXMLTVFilterKeepsOnlyWantedChannelsInWindow() {
        let now = Date()
        func stamp(_ d: Date) -> String {
            let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss Z"; f.locale = Locale(identifier: "en_US_POSIX"); return f.string(from: d)
        }
        func prog(_ ch: String, _ start: Date, _ title: String, _ desc: String = "") -> String {
            "<programme start=\"\(stamp(start))\" stop=\"\(stamp(start.addingTimeInterval(3600)))\" channel=\"\(ch)\"><title>\(title)</title><desc>\(desc)</desc></programme>"
        }
        let xml = "<tv>" + prog("ard", now, "Jetzt") + prog("zdf", now, "Fremder Sender")
            + prog("ard", now.addingTimeInterval(-30 * 86_400), "Uralt") + prog("ard", now.addingTimeInterval(30 * 86_400), "Zu weit")
            + prog("ard", now.addingTimeInterval(3600), "Lang", String(repeating: "x", count: 2000)) + "</tv>"
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), wantedChannels: ["ard"], window: now.addingTimeInterval(-86_400)...now.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(result.programs.map(\.title).sorted(), ["Jetzt", "Lang"])
        XCTAssertLessThanOrEqual(result.programs.first(where: { $0.title == "Lang" })?.description?.count ?? 0, XMLTVParser.maxDescriptionLength + 1)
    }

    func testXMLTVCapAppliesAfterFilter() {
        let now = Date()
        func stamp(_ d: Date) -> String {
            let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss Z"; f.locale = Locale(identifier: "en_US_POSIX"); return f.string(from: d)
        }
        var xml = "<tv>"
        for i in 0..<50 { xml += "<programme start=\"\(stamp(now))\" stop=\"\(stamp(now.addingTimeInterval(60)))\" channel=\"fremd\(i)\"><title>X</title></programme>" }
        xml += "<programme start=\"\(stamp(now))\" stop=\"\(stamp(now.addingTimeInterval(60)))\" channel=\"ard\"><title>Mein</title></programme></tv>"
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), maxPrograms: 5, wantedChannels: ["ard"])
        XCTAssertEqual(result.programs.map(\.title), ["Mein"])
    }
}

final class StressTests: XCTestCase {
    /// Messwerte für CI-Log: 180 000 synthetische Namen sortieren und als JSON kodieren/dekodieren.
    func testLargeListSortAndCodecTimes() throws {
        let names = (0..<180_000).map { "Kanal \(($0 * 7919) % 180_000) Ärger" }
        let t0 = Date()
        let sorted = names.sortedByFoldedName { $0 }
        let sortTime = Date().timeIntervalSince(t0)
        XCTAssertEqual(sorted.count, names.count)
        let data = try JSONEncoder().encode(names)
        let t1 = Date()
        let back = try JSONDecoder().decode([String].self, from: data)
        let decodeTime = Date().timeIntervalSince(t1)
        XCTAssertEqual(back.count, names.count)
        print("STRESS sort180k=\(sortTime)s decode180k=\(decodeTime)s bytes=\(data.count)")
        XCTAssertLessThan(sortTime, 10)
        XCTAssertLessThan(decodeTime, 10)
    }
}

final class BigDataTests: XCTestCase {
    /// 180 000 M3U-Einträge (Live, Film, Serie) streamen: Zeit und Speicherzuwachs ins CI-Log.
    func testM3UParser180kEntries() throws {
        var text = "#EXTM3U\n"
        text.reserveCapacity(180_000 * 160)
        for i in 0..<180_000 {
            let group = i % 3 == 0 ? "Live" : (i % 3 == 1 ? "Filme" : "Serien")
            text += "#EXTINF:-1 tvg-id=\"k\(i)\" tvg-name=\"Kanal \(i)\" group-title=\"\(group) \(i % 40)\",Kanal \(i)\nhttp://example.invalid/\(i % 3 == 1 ? "movie" : "live")/u/p/\(i).ts\n"
        }
        var count = 0
        let t0 = Date()
        try M3UParser.parse(data: Data(text.utf8)) { _ in count += 1 }
        let time = Date().timeIntervalSince(t0)
        print("STRESS m3u180k count=\(count) time=\(time)s")
        XCTAssertEqual(count, 180_000)
        XCTAssertLessThan(time, 60)
    }

    /// 150 000 Sendungen, davon ~1 % für eigene Sender: Filter muss Speicher begrenzen und schnell bleiben.
    func testXMLTV150kProgrammesFiltered() {
        let now = Date()
        let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss Z"; f.locale = Locale(identifier: "en_US_POSIX")
        let start = f.string(from: now), stop = f.string(from: now.addingTimeInterval(3600))
        var xml = "<tv>"
        xml.reserveCapacity(150_000 * 190)
        for i in 0..<150_000 {
            xml += "<programme start=\"\(start)\" stop=\"\(stop)\" channel=\"c\(i % 1500)\"><title>Sendung \(i)</title><desc>Beschreibung</desc></programme>"
        }
        xml += "</tv>"
        let wanted = Set((0..<15).map { "c\($0)" })
        let t0 = Date()
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), wantedChannels: wanted, window: now.addingTimeInterval(-86_400)...now.addingTimeInterval(3 * 86_400))
        let time = Date().timeIntervalSince(t0)
        print("STRESS xmltv150k kept=\(result.programs.count) time=\(time)s")
        XCTAssertEqual(result.programs.count, 1500)
        XCTAssertLessThan(time, 60)
    }
}

@MainActor
final class ProgressGuardTests: XCTestCase {
    func testZeroPositionDoesNotOverwriteSavedProgressOrWatched() {
        let store = AppStore()
        store.settings.noHistory = false
        store.saveProgress(key: "m|x", position: 120, duration: 600)
        store.saveProgress(key: "m|x", position: 0, duration: 600)
        XCTAssertEqual(store.progress["m|x"]?.position, 120)
        store.saveProgress(key: "m|y", position: 590, duration: 600, watched: true)
        store.saveProgress(key: "m|y", position: 0, duration: 0)
        XCTAssertEqual(store.progress["m|y"]?.watched, true)
    }
}

@MainActor
final class CountryImportDropTests: XCTestCase {
    private func make() -> (AppStore, UUID, [MediaCategory], [Channel]) {
        let store = AppStore()
        // AppStore() lädt den geteilten Speicher; Reste anderer Tests (z. B. Sender "k1") dürfen hier nicht zählen.
        store.channels = []; store.categories = []; store.movies = []; store.series = []
        let acc = UUID()
        let cats = [MediaCategory(id: "de", name: "DE | Filme", type: .live, accountID: acc),
                    MediaCategory(id: "tr", name: "TR | Filme", type: .live, accountID: acc)]
        let chans = [Channel(id: "a", accountID: acc, name: "Das Erste", originalName: "Das Erste", streamURL: "https://x/1", categoryID: "de", epgKey: "a"),
                     Channel(id: "b", accountID: acc, name: "TRT 1", originalName: "TRT 1", streamURL: "https://x/2", categoryID: "tr", epgKey: "b")]
        return (store, acc, cats, chans)
    }

    func testHiddenCountryDroppedOnlyWhenOptionIsOn() async {
        var (store, acc, cats, chans) = make()
        store.settings.hiddenCountries = ["TR"]
        await store.replaceContent(accountID: acc, categories: cats, channels: chans, movies: [], series: [])
        XCTAssertEqual(store.channels.count, 2, "Standard: alles laden, Filter wirkt nur bei der Anzeige")
        (store, acc, cats, chans) = make()
        store.settings.hiddenCountries = ["TR"]
        store.settings.dropHiddenCountriesOnImport = true
        await store.replaceContent(accountID: acc, categories: cats, channels: chans, movies: [], series: [])
        XCTAssertEqual(store.channels.map(\.id), ["a"])
        XCTAssertEqual(store.categories.map(\.id), ["de"])
    }
}

final class TrailerTests: XCTestCase {
    private func key(_ videos: String) -> String? {
        TMDBService.pickTrailerKey(from: Data("{\"results\":[\(videos)]}".utf8))
    }

    func testTeaserIsNoTrailer() {
        XCTAssertNil(key(#"{"site":"YouTube","type":"Teaser","key":"teaser123","iso_639_1":"de"}"#))
    }

    func testPrefersGermanThenAnyTrailer() {
        XCTAssertEqual(key(#"{"site":"YouTube","type":"Trailer","key":"en-trailer","iso_639_1":"en"},{"site":"YouTube","type":"Trailer","key":"de-trailer","iso_639_1":"de"}"#), "de-trailer")
        XCTAssertEqual(key(#"{"site":"YouTube","type":"Trailer","key":"en-trailer","iso_639_1":"en"}"#), "en-trailer")
    }

    func testNonYouTubeAndMalformedKeysAreIgnored() {
        XCTAssertNil(key(#"{"site":"Vimeo","type":"Trailer","key":"vimeo123","iso_639_1":"de"}"#))
        XCTAssertNil(key(#"{"site":"YouTube","type":"Trailer","key":"../../etc","iso_639_1":"de"}"#))
    }

    func testInstanceMustBeHTTPS() {
        XCTAssertNil(TrailerResolver.normalizedInstance("http://inv.example"))
        XCTAssertNil(TrailerResolver.normalizedInstance("javascript:alert(1)"))
        XCTAssertEqual(TrailerResolver.normalizedInstance(" https://inv.example/some/path/ ")?.absoluteString, "https://inv.example")
    }

    func testPicksBestMuxedMP4AndRejectsInsecureURLs() {
        let json = #"{"formatStreams":[{"url":"https://i/360","container":"mp4","resolution":"360p"},{"url":"https://i/720","container":"mp4","resolution":"720p"},{"url":"https://i/webm","container":"webm","resolution":"1080p"},{"url":"http://i/1080","container":"mp4","resolution":"1080p"}]}"#
        XCTAssertEqual(TrailerResolver.pickStream(from: Data(json.utf8))?.absoluteString, "https://i/720")
        XCTAssertNil(TrailerResolver.pickStream(from: Data("{}".utf8)))
    }
}

final class FastXMLTVDateTests: XCTestCase {
    func testMatchesDateFormatterForCommonForms() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        let samples: [(String, String)] = [
            ("20260315203000 +0100", "yyyyMMddHHmmss Z"),
            ("20260315203000 -0530", "yyyyMMddHHmmss Z"),
            ("20240229235959 +0000", "yyyyMMddHHmmss Z"),
            ("19991231000000 +0200", "yyyyMMddHHmmss Z"),
        ]
        for (text, format) in samples {
            f.dateFormat = format
            XCTAssertEqual(Date.fastXMLTV(text), f.date(from: text), text)
        }
        XCTAssertEqual(Date.fastXMLTV("20260315203000")?.timeIntervalSince1970, 1_773_606_600)
        XCTAssertEqual(Date.fastXMLTV("2026-03-15T20:30:00Z")?.timeIntervalSince1970, 1_773_606_600)
        XCTAssertNil(Date.fastXMLTV("kaputt"))
        XCTAssertNil(Date.fastXMLTV("20261315203000 +0100"))
    }
}

final class MemoryFootprintTests: XCTestCase {
    private func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }

    /// Echter Speicherbedarf von 180 000 Sendern (3 Playlists = Faktor 3) – Messwert fürs CI-Log.
    func testChannelArrayFootprint() {
        let account = UUID()
        let before = residentBytes()
        var rows: [Channel] = []
        rows.reserveCapacity(180_000)
        for i in 0..<180_000 {
            rows.append(Channel(id: "ch\(i)", accountID: account, name: "Kanal \(i) HD", originalName: "DE | Kanal \(i) HD",
                                streamURL: "http://example.invalid/live/user/pass/\(i).ts", categoryID: "cat\(i % 40)", epgKey: "kanal\(i)"))
        }
        let after = residentBytes()
        let mb = Double(after &- before) / 1_048_576
        print("STRESS mem channels180k=\(Int(mb)) MB (Zähler \(rows.count))")
        XCTAssertEqual(rows.count, 180_000)
    }
}

final class CountryDetectorTests: XCTestCase {
    func testDetectsTypicalProviderGroupNames() {
        let cases: [(String, String?)] = [
            ("DE | Sport", "DE"), ("TR: Ulusal", "TR"), ("|AR| News", "AR"), ("Filme [TR]", "TR"), ("GERMANY HD", "DE"),
            ("[DE] Kinder", "DE"), ("(AT) Serien", "AT"), ("DEUTSCHLAND ★ Filme", "DE"), ("🇩🇪 Sport", "DE"),
            ("ᴅᴇ ┃ ꜱᴘᴏʀᴛ", "DE"), ("GB | Movies", "UK"), ("USA Network", "US"), ("VOD - FR", "FR"), ("Türkiye Filmleri", "TR"),
            ("EX-YU | Filmovi", "BALKAN"), ("نيوز", "AR"),
            ("LIGA DE CAMPEONES", nil), ("Sport", nil), ("Kids", nil), ("Watch it now", nil),
        ]
        for (text, expected) in cases { XCTAssertEqual(CountryDetector.detect(text), expected, text) }
    }

    func testHiddenCountryFiltersGroupsChannelsMoviesAndSeriesEvenWithBracketNames() {
        let acc = UUID()
        let cats = [MediaCategory(id: "de", name: "[DE] Filme", type: .live, accountID: acc),
                    MediaCategory(id: "tr", name: "[TR] Filme", type: .live, accountID: acc)]
        let chans = [Channel(id: "a", accountID: acc, name: "Das Erste", originalName: "Das Erste", streamURL: "https://x/1", categoryID: "de", epgKey: "a"),
                     Channel(id: "b", accountID: acc, name: "TRT 1", originalName: "TRT 1", streamURL: "https://x/2", categoryID: "tr", epgKey: "b")]
        var settings = AppSettings()
        settings.showAllAccounts = true
        settings.hiddenCountries = ["TR"]
        let visible = DerivedLibraryComputer.visibleChannels(channels: chans, categories: cats, settings: settings, activeAccount: nil, unlockedCategoryIDs: [], favoriteKeys: [])
        XCTAssertEqual(visible.map(\.id), ["a"])
        let groups = DerivedLibraryComputer.categories(cats, type: .live, settings: settings, activeAccount: nil, unlockedCategoryIDs: [], accountCount: 1)
        XCTAssertEqual(groups.map(\.id), ["de"])
    }
}

final class CountryDetectPerfTests: XCTestCase {
    func testDetect180kNames() {
        let names = (0..<180_000).map { i in i % 2 == 0 ? "Kanal \(i) HD Sport" : "DE | Kanal \(i)" }
        let t0 = Date()
        var hits = 0
        for n in names where CountryDetector.detect(n) != nil { hits += 1 }
        print("STRESS detect180k=\(Date().timeIntervalSince(t0))s hits=\(hits)")
        XCTAssertEqual(hits, 90_000)
    }
}

@MainActor
final class EmptyListActionTests: XCTestCase {
    func testOffersCountryFilterResetBeforeRefresh() {
        let store = AppStore()
        store.settings.hiddenCountries = ["TR"]
        XCTAssertEqual(store.emptyListAction?.title, "Länderfilter zurücksetzen")
        store.emptyListAction?.run()
        XCTAssertTrue(store.settings.hiddenCountries.isEmpty)
    }

    func testNoActionWithoutAccountAndOfferRefreshWithAccount() {
        let store = AppStore()
        store.accounts = []   // geteilter Speicher: Konten anderer Tests ausblenden
        store.settings.hiddenCountries = []
        XCTAssertNil(store.emptyListAction)
        let acc = PlaylistAccount(name: "A", type: .m3u, m3uURL: "https://example.com/a.m3u", allowInsecureHTTP: true)
        store.accounts = [acc]
        store.settings.activePlaylistID = acc.id
        XCTAssertEqual(store.emptyListAction?.title, "Zugang aktualisieren")
    }
}

final class ZapAndOtherCountryTests: XCTestCase {
    func testZapWrapsBothWays() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(ZapOrder.target(ids: ids, current: "c", delta: 1), 0)
        XCTAssertEqual(ZapOrder.target(ids: ids, current: "a", delta: -1), 2)
        XCTAssertEqual(ZapOrder.target(ids: ids, current: "b", delta: 1), 2)
    }

    func testZapRejectsDegenerateLists() {
        XCTAssertNil(ZapOrder.target(ids: [], current: "a", delta: 1))
        XCTAssertNil(ZapOrder.target(ids: ["a"], current: "a", delta: 1))
        XCTAssertNil(ZapOrder.target(ids: ["a", "b"], current: "x", delta: 1))
    }

    func testOtherCodeIsNotARealCountry() {
        XCTAssertNil("Irgendwas Unbekanntes XYZ".countryHint)
        XCTAssertEqual(CountryFilter.other, "OTHER")
    }
}

final class NameCleaningTests: XCTestCase {
    func testChannelQualityTagsRemovedAndResolutionKept() {
        for (raw, name, res) in [("TRT 1 FHD", "TRT 1", "FHD"), ("TRT 1 HD", "TRT 1", "HD"), ("TRT 1 4K", "TRT 1", "4K"), ("DE: ZDF UHD", "ZDF", "4K"), ("Das Erste SD", "Das Erste", "SD")] {
            let r = NameCleaning.clean(raw)
            XCTAssertEqual(r.name, name, raw)
            XCTAssertEqual(r.resolution, res, raw)
        }
    }

    func testMovieTitleKeepsRealWordsAndYearIsNotInName() {
        let r = NameCleaning.clean("Avatar (2009) [4K] [HEVC]")
        XCTAssertEqual(r.name, "Avatar")
        XCTAssertEqual(r.resolution, "4K")
        XCTAssertEqual(NameCleaning.clean("Rawhide").name, "Rawhide")
        XCTAssertNil(NameCleaning.clean("Rawhide").resolution)
    }

    func testChannelBadgesShowOnlyNativeResolution() {
        let c = Channel(id: "1", accountID: UUID(), name: "TRT 1", originalName: "TRT 1 FHD HEVC", logoURL: nil, streamURL: "", categoryID: "c", epgKey: "")
        XCTAssertEqual(c.qualityBadges, ["FHD"])
        XCTAssertEqual(c.rawName, "TRT 1 FHD HEVC")
    }

    func testOriginalKeptOnlyWhenDifferent() {
        XCTAssertNil(NameCleaning.clean("Tatort").original)
        XCTAssertEqual(NameCleaning.clean("Tatort HD").original, "Tatort HD")
    }
}

final class SourceFailoverTests: XCTestCase {
    func testNextIndexWalksListOnceWithoutWrap() {
        XCTAssertEqual(SourceFailover.nextIndex(current: 0, count: 3), 1)
        XCTAssertEqual(SourceFailover.nextIndex(current: 1, count: 3), 2)
        XCTAssertNil(SourceFailover.nextIndex(current: 2, count: 3))
        XCTAssertNil(SourceFailover.nextIndex(current: 0, count: 1))
    }

    func testTimeoutsMatchAndroid() {
        XCTAssertEqual(SourceFailover.startTimeout(isLive: true), 3)
        XCTAssertEqual(SourceFailover.stallTimeout(isLive: true), 3)
        XCTAssertEqual(SourceFailover.startTimeout(isLive: false), 8)
        XCTAssertEqual(SourceFailover.stallTimeout(isLive: false), 8)
    }
}
