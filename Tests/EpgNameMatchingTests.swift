import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// EPG-Zuordnung über Anzeigename/bereinigte ID (Audit F1) und Parser-Aufnahme per Name.
final class EpgNameMatchingTests: XCTestCase {
    private typealias Row = EpgNameMatcher.Row

    func testEmptyKeyMatchesByDisplayName() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "ZDF HD", epgKey: "")],
                                       displayNames: ["zdf.de": ["ZDF"]], keysWithPrograms: ["zdf.de"])
        XCTAssertEqual(out["c1"], "zdf.de")
    }

    func testWrongKeyMatchesByNormalizedId() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "Irgendwas", epgKey: "ZDF.de")],
                                       displayNames: ["zdf": ["ZDF"]], keysWithPrograms: ["zdf"])
        XCTAssertEqual(out["c1"], "zdf")
    }

    func testAlreadyCoveredChannelIsSkipped() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "ZDF", epgKey: "zdf.de")],
                                       displayNames: ["zdf.de": ["ZDF"]], keysWithPrograms: ["zdf.de"])
        XCTAssertTrue(out.isEmpty)
    }

    func testCandidateWithoutProgramsIsRejected() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "ZDF", epgKey: "")],
                                       displayNames: ["zdf.de": ["ZDF"]], keysWithPrograms: [])
        XCTAssertTrue(out.isEmpty)
    }

    func testUnknownNameStaysUnmatched() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "Völlig Unbekannt", epgKey: "")],
                                       displayNames: ["zdf.de": ["ZDF"]], keysWithPrograms: ["zdf.de"])
        XCTAssertTrue(out.isEmpty)
    }

    func testSimilarNamesDoNotCollide() {
        let names = ["rtl.de": ["RTL"], "rtl2.de": ["RTL2"]]
        let out = EpgNameMatcher.match(rows: [Row(id: "a", name: "RTL", epgKey: ""), Row(id: "b", name: "RTL2", epgKey: "")],
                                       displayNames: names, keysWithPrograms: ["rtl.de", "rtl2.de"])
        XCTAssertEqual(out["a"], "rtl.de")
        XCTAssertEqual(out["b"], "rtl2.de")
    }

    func testSecondDisplayNameMatches() {
        let out = EpgNameMatcher.match(rows: [Row(id: "c1", name: "Das Erste", epgKey: "")],
                                       displayNames: ["ard.de": ["ARD", "Das Erste"]], keysWithPrograms: ["ard.de"])
        XCTAssertEqual(out["c1"], "ard.de")
    }

    func testEmptyInputs() {
        XCTAssertTrue(EpgNameMatcher.match(rows: [], displayNames: [:], keysWithPrograms: []).isEmpty)
        XCTAssertTrue(EpgNameMatcher.match(rows: [Row(id: "c", name: "", epgKey: "")], displayNames: ["x": ["X"]], keysWithPrograms: ["x"]).isEmpty)
    }

    // MARK: Parser

    private func feed(channelID: String, display: [String]) -> Data {
        let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss"; f.timeZone = TimeZone(identifier: "UTC")
        let start = f.string(from: Date().addingTimeInterval(600)) + " +0000"
        let stop = f.string(from: Date().addingTimeInterval(3600)) + " +0000"
        let names = display.map { "<display-name>\($0)</display-name>" }.joined()
        return Data("""
        <?xml version="1.0"?><tv><channel id="\(channelID)">\(names)</channel>
        <programme start="\(start)" stop="\(stop)" channel="\(channelID)"><title>Test</title></programme></tv>
        """.utf8)
    }

    func testParserAcceptsChannelByDisplayName() {
        let parser = XMLTVParser()
        let result = parser.parse(stream: InputStream(data: feed(channelID: "x.de", display: ["ZDF HD"])),
                                  wantedChannels: ["nichts"], wantedNames: ["zdf"])
        XCTAssertEqual(result.programs.count, 1)
        XCTAssertEqual(parser.displayNames["x.de"], ["ZDF HD"])
    }

    func testParserRejectsUnwantedChannel() {
        let parser = XMLTVParser()
        let result = parser.parse(stream: InputStream(data: feed(channelID: "x.de", display: ["Kochkanal"])),
                                  wantedChannels: ["nichts"], wantedNames: ["zdf"])
        XCTAssertTrue(result.programs.isEmpty)
    }

    func testParserKeepsMultipleDisplayNames() {
        let parser = XMLTVParser()
        _ = parser.parse(stream: InputStream(data: feed(channelID: "a", display: ["ARD", "Das Erste"])))
        XCTAssertEqual(parser.displayNames["a"], ["ARD", "Das Erste"])
    }
}
