import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Lücken aus dem Audit: XMLTV-Zeitzonen, XMLTV-Filter, M3U-Randfälle, EPG-Namenszuordnung, Fortschritt.
final class AuditCoverageTests: XCTestCase {
    private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
        var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)!
    }

    // MARK: XMLTV-Zeit

    func testXMLTVPositiveOffsetConvertsToUTC() {
        XCTAssertEqual(Date.fromXMLTV("20260610200000 +0200"), utc(2026, 6, 10, 18, 0))
    }

    func testXMLTVNegativeOffsetConvertsToUTC() {
        XCTAssertEqual(Date.fromXMLTV("20260610200000 -0530"), utc(2026, 6, 11, 1, 30))
    }

    func testXMLTVZeroOffsetAndZ() {
        XCTAssertEqual(Date.fromXMLTV("20260610200000 +0000"), utc(2026, 6, 10, 20, 0))
        XCTAssertEqual(Date.fromXMLTV("20260610200000Z"), utc(2026, 6, 10, 20, 0))
    }

    func testXMLTVOffsetWithoutSpace() {
        XCTAssertEqual(Date.fromXMLTV("20260610200000+0100"), utc(2026, 6, 10, 19, 0))
    }

    func testXMLTVGarbageIsNil() {
        XCTAssertNil(Date.fromXMLTV("kein Datum"))
        XCTAssertNil(Date.fromXMLTV("20261340250000 +0000"))
    }

    // MARK: XMLTV-Filter

    func testXMLTVParserKeepsOnlyWantedChannelsInWindow() {
        let xml = """
        <tv>
          <channel id="a.de"><display-name>A</display-name></channel>
          <channel id="b.de"><display-name>B</display-name></channel>
          <programme start="20260610200000 +0000" stop="20260610210000 +0000" channel="a.de"><title>In Fenster</title></programme>
          <programme start="20260610200000 +0000" stop="20260610210000 +0000" channel="b.de"><title>Anderer Sender</title></programme>
          <programme start="20250101200000 +0000" stop="20250101210000 +0000" channel="a.de"><title>Zu alt</title></programme>
        </tv>
        """
        let window = utc(2026, 6, 10, 0, 0)...utc(2026, 6, 12, 0, 0)
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), wantedChannels: ["a.de"], window: window)
        XCTAssertEqual(result.programs.map(\.title), ["In Fenster"])
    }

    func testXMLTVParserMatchesNormalizedChannelId() {
        let xml = """
        <tv><programme start="20260610200000 +0000" stop="20260610210000 +0000" channel="ARD.de"><title>Tagesschau</title></programme></tv>
        """
        let wanted: Set<String> = ["ARD.de".normalizedMatchKey]
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), wantedChannels: wanted)
        XCTAssertEqual(result.programs.count, 1)
    }

    func testXMLTVParserSkipsProgrammeWithoutTitle() {
        let xml = """
        <tv><programme start="20260610200000 +0000" stop="20260610210000 +0000" channel="a.de"></programme></tv>
        """
        XCTAssertTrue(XMLTVParser().parse(data: Data(xml.utf8)).programs.isEmpty)
    }

    // MARK: M3U

    func testM3UWithBOMUmlautsAndBrokenLines() throws {
        let text = "\u{FEFF}#EXTM3U\r\n#EXTINF:-1 tvg-id=\"zdf.de\" group-title=\"Nachrichten\",Über Größe\r\nhttp://example.com/1.ts\r\nGANZ KAPUTTE ZEILE\r\n#EXTINF:-1 tvg-id=\"ard.de\",Das Erste\r\nhttp://example.com/2.ts\r\n"
        var entries: [M3uEntry] = []
        try M3UParser.parse(data: Data(text.utf8)) { entries.append($0) }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?.name, "Über Größe")
        XCTAssertEqual(entries.first?.tvgID, "zdf.de")
        XCTAssertEqual(entries.first?.group, "Nachrichten")
        XCTAssertEqual(entries.last?.url, "http://example.com/2.ts")
    }

    func testM3ULatin1FallbackDoesNotCrash() throws {
        var data = Data("#EXTM3U\n#EXTINF:-1,Caf".utf8)
        data.append(0xE9)
        data.append(Data("\nhttp://example.com/3.ts\n".utf8))
        var count = 0
        try M3UParser.parse(data: data) { _ in count += 1 }
        XCTAssertEqual(count, 1)
    }

    func testM3UEmptyInputYieldsNoEntries() throws {
        var count = 0
        try M3UParser.parse(data: Data()) { _ in count += 1 }
        XCTAssertEqual(count, 0)
    }

    // MARK: EPG-Namenszuordnung

    func testNormalizeEpgIdIgnoresCaseAndCountrySuffix() {
        XCTAssertEqual(NameNormalizer.normalizeEpgId("ARD.de"), NameNormalizer.normalizeEpgId("ard.DE"))
        XCTAssertEqual(NameNormalizer.normalizeEpgId("DasErste.de"), "daserste")
    }

    func testFallbackMatchByNameIgnoringQualityTokens() {
        let map = FallbackEpg.match(unmatched: [(id: "c1", name: "ZDF HD")], xmltv: ["zdf.de": "ZDF"])
        XCTAssertEqual(map["c1"], "zdf.de")
    }

    func testFallbackMatchRejectsAmbiguousNames() {
        let map = FallbackEpg.match(unmatched: [(id: "c1", name: "ZDF")], xmltv: ["a": "ZDF", "b": "ZDF"])
        XCTAssertNil(map["c1"])
    }

    func testFallbackMatchIgnoresUnknownChannel() {
        let map = FallbackEpg.match(unmatched: [(id: "c1", name: "Gibt es nicht")], xmltv: ["zdf.de": "ZDF"])
        XCTAssertTrue(map.isEmpty)
    }

    // MARK: Jetzt / Danach

    func testEpgProgramIsLiveOnlyInsideItsInterval() {
        let now = Date()
        let running = EpgProgram(id: "1", channelKey: "x", title: "Läuft", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        let future = EpgProgram(id: "2", channelKey: "x", title: "Später", start: now.addingTimeInterval(60), end: now.addingTimeInterval(3600))
        let past = EpgProgram(id: "3", channelKey: "x", title: "Vorbei", start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-60))
        XCTAssertTrue(running.isLive)
        XCTAssertFalse(future.isLive)
        XCTAssertFalse(past.isLive)
    }
}
