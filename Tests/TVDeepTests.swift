import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Tiefere Prüfungen für die Apple-TV-Pfade: unabhängiges Orakel (Calendar) gegen den Schnellparser, Fuzzing gegen Abstürze
/// und Lastfälle in der Größenordnung großer IPTV-Anbieter (Zeitgrenzen bewusst großzügig für den CI-Simulator).
final class TVDeepTests: XCTestCase {
    /// Deterministischer Zufall: gleiche Eingaben bei jedem Lauf, Fehlschläge sind reproduzierbar.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    // MARK: XMLTV-Zeit gegen unabhängiges Orakel

    func testXMLTVTimeMatchesCalendarOracleForRandomInputs() {
        var rng = SplitMix(state: 42)
        let cal = utcCalendar
        for i in 0..<3000 {
            let y = Int.random(in: 2024...2032, using: &rng)
            let mo = Int.random(in: 1...12, using: &rng)
            let d = Int.random(in: 1...28, using: &rng)
            let h = Int.random(in: 0...23, using: &rng)
            let mi = Int.random(in: 0...59, using: &rng)
            let s = Int.random(in: 0...59, using: &rng)
            let offsetMinutes = Int.random(in: -47...56, using: &rng) * 15   // −11:45 … +14:00
            let sign = offsetMinutes < 0 ? "-" : "+"
            let abs = Swift.abs(offsetMinutes)
            let raw = String(format: "%04d%02d%02d%02d%02d%02d %@%02d%02d", y, mo, d, h, mi, s, sign, abs / 60, abs % 60)
            var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
            let local = cal.date(from: c)!
            let expected = local.addingTimeInterval(-TimeInterval(offsetMinutes * 60))
            XCTAssertEqual(Date.fromXMLTV(raw), expected, "Fall \(i): \(raw)")
        }
    }

    func testXMLTVTimeAroundDSTBoundariesIsLinear() {
        // Der Parser rechnet rein in UTC: 02:30 mit +0100 und +0200 liegt genau eine Stunde auseinander, egal welche Systemzone gilt.
        let a = Date.fromXMLTV("20260329023000 +0100")
        let b = Date.fromXMLTV("20260329023000 +0200")
        XCTAssertNotNil(a); XCTAssertNotNil(b)
        XCTAssertEqual(a!.timeIntervalSince(b!), 3600, accuracy: 0.001)
    }

    func testXMLTVTimeFuzzNeverCrashes() {
        var rng = SplitMix(state: 7)
        let alphabet = Array("0123456789 +-:TZ.UTCGM/abc\u{00E4}")
        for _ in 0..<5000 {
            let length = Int.random(in: 0...24, using: &rng)
            let text = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
            _ = Date.fromXMLTV(text)
        }
    }

    // MARK: M3U

    func testM3UFuzzNeverCrashes() {
        var rng = SplitMix(state: 99)
        for _ in 0..<200 {
            let length = Int.random(in: 0...4096, using: &rng)
            let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &rng) }
            var count = 0
            _ = try? M3UParser.parse(data: Data(bytes)) { _ in count += 1 }
        }
    }

    func testM3UFuzzWithPlaylistShapedNoiseNeverCrashes() {
        var rng = SplitMix(state: 5)
        let pieces = ["#EXTM3U", "#EXTINF:-1", " tvg-id=\"", "\"", ",", "\n", "\r\n", "http://x/y.ts", "group-title=", "Ü", "#EXTVLCOPT:", "\u{FEFF}", "   ", "tvg-logo=\""]
        for _ in 0..<300 {
            let count = Int.random(in: 1...60, using: &rng)
            let text = (0..<count).map { _ in pieces.randomElement(using: &rng)! }.joined()
            _ = try? M3UParser.parse(data: Data(text.utf8)) { _ in }
        }
    }

    func testM3ULargePlaylistParsesCompletelyAndQuickly() throws {
        var text = "#EXTM3U\n"
        text.reserveCapacity(20_000 * 140)
        for i in 0..<20_000 {
            text += "#EXTINF:-1 tvg-id=\"ch\(i).de\" tvg-logo=\"http://logo/\(i).png\" group-title=\"Gruppe \(i % 40)\",Sender \(i) HD\nhttp://server/live/\(i).ts\n"
        }
        let data = Data(text.utf8)
        var count = 0
        let started = Date()
        try M3UParser.parse(data: data) { _ in count += 1 }
        XCTAssertEqual(count, 20_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "20.000 Einträge dürfen den Import nicht ausbremsen")
    }

    // MARK: XMLTV im Großformat

    private func bigXMLTV(channels: Int, perChannel: Int, base: Date) -> String {
        var xml = "<tv>\n"
        xml.reserveCapacity(channels * perChannel * 160)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMddHHmmss"
        for c in 0..<channels {
            for p in 0..<perChannel {
                let start = base.addingTimeInterval(TimeInterval(p * 1800))
                let stop = start.addingTimeInterval(1800)
                xml += "<programme start=\"\(f.string(from: start)) +0000\" stop=\"\(f.string(from: stop)) +0000\" channel=\"c\(c).de\"><title>Sendung \(p)</title></programme>\n"
            }
        }
        return xml + "</tv>"
    }

    func testXMLTVLargeFeedKeepsOnlyWantedChannels() {
        let base = Date().addingTimeInterval(-3600)
        let xml = bigXMLTV(channels: 300, perChannel: 100, base: base)   // 30.000 Sendungen
        let window = base...base.addingTimeInterval(100 * 1800 + 60)
        let wanted: Set<String> = Set((0..<50).map { "c\($0).de" })
        let started = Date()
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), wantedChannels: wanted, window: window)
        XCTAssertEqual(result.programs.count, 50 * 100)
        XCTAssertTrue(result.programs.allSatisfy { wanted.contains($0.channelKey) })
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
    }

    func testXMLTVProgramCapAbortsParsing() {
        let xml = bigXMLTV(channels: 10, perChannel: 100, base: Date())
        let result = XMLTVParser().parse(stream: InputStream(data: Data(xml.utf8)), maxPrograms: 100)
        XCTAssertLessThanOrEqual(result.programs.count, 100)
        XCTAssertGreaterThan(result.programs.count, 0)
    }

    func testXMLTVBrokenXMLKeepsProgramsParsedSoFar() {
        let xml = "<tv><programme start=\"20260610200000 +0000\" stop=\"20260610210000 +0000\" channel=\"a.de\"><title>Heil</title></programme><programme start=\"2026061"
        let result = XMLTVParser().parse(data: Data(xml.utf8))
        XCTAssertEqual(result.programs.map(\.title), ["Heil"])
    }

    func testXMLTVSpecialCharactersInTitle() {
        let xml = "<tv><programme start=\"20260610200000 +0000\" stop=\"20260610210000 +0000\" channel=\"a.de\"><title>Tom &amp; Jerry – Größe \u{00FC}ber alles</title></programme></tv>"
        XCTAssertEqual(XMLTVParser().parse(data: Data(xml.utf8)).programs.first?.title, "Tom & Jerry – Größe über alles")
    }

    // MARK: Sendernamen-Normalisierung (Grundlage der EPG-Namenszuordnung)

    func testChannelNameVariantsNormalizeToSameKey() {
        let variants = ["ZDF", "ZDF HD", "ZDF FHD", "zdf", "DE: ZDF HD", "|DE| ZDF 4K", "ZDF [HD]", "ZDF (Backup)"]
        let keys = Set(variants.map(NameNormalizer.normalize))
        XCTAssertEqual(keys, ["zdf"])
    }

    func testDifferentChannelsDoNotCollide() {
        XCTAssertNotEqual(NameNormalizer.normalize("RTL"), NameNormalizer.normalize("RTL2"))
        XCTAssertNotEqual(NameNormalizer.normalize("Sky Sport 1"), NameNormalizer.normalize("Sky Sport 2"))
        XCTAssertNotEqual(NameNormalizer.normalize("Pro7"), NameNormalizer.normalize("Pro7 Maxx"))
    }

    func testNormalizeNeverCrashesOnArbitraryText() {
        var rng = SplitMix(state: 3)
        let alphabet = Array("abcXYZ 0123|[](){}:+-_.,;\u{00E4}\u{00F6}\u{00FC}\u{00DF}\u{0130}\u{4E2D}\u{1F600}")
        for _ in 0..<3000 {
            let length = Int.random(in: 0...40, using: &rng)
            let text = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
            _ = NameNormalizer.normalize(text)
            _ = NameNormalizer.normalizeEpgId(text)
            _ = text.normalizedMatchKey
        }
    }

    // MARK: Fallback-Gate

    func testFallbackGateAllowsImmediateRetryWhenMissingSetChanges() {
        let defaults = UserDefaults(suiteName: "deep.\(UUID().uuidString)")!
        let gate = FallbackEpgGate(defaults: defaults)
        let now = Date()
        gate.record(account: "A", signature: FallbackEpg.signature(["a"]), now: now, matched: 0)
        XCTAssertFalse(gate.allowed(account: "A", signature: FallbackEpg.signature(["a"]), now: now.addingTimeInterval(86_400)))
        XCTAssertTrue(gate.allowed(account: "A", signature: FallbackEpg.signature(["a", "b"]), now: now.addingTimeInterval(60)))
    }

    func testFallbackGateUnreachableSourceOnlyPausesOneDay() {
        let defaults = UserDefaults(suiteName: "deep.\(UUID().uuidString)")!
        let gate = FallbackEpgGate(defaults: defaults)
        let now = Date(), sig = FallbackEpg.signature(["x"])
        gate.record(account: "A", signature: sig, now: now, matched: nil)
        XCTAssertFalse(gate.allowed(account: "A", signature: sig, now: now.addingTimeInterval(3600)))
        XCTAssertTrue(gate.allowed(account: "A", signature: sig, now: now.addingTimeInterval(25 * 3600)))
    }
}
