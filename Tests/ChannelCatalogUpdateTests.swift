import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

/// Port der Prüfungen von ChannelCatalogUpdate (Android): kaputte Downloads dürfen den bisherigen Katalog nie ersetzen.
final class ChannelCatalogUpdateTests: XCTestCase {
    private let tiny = ChannelCatalogUpdate.Check(minChannels: 2, mustContain: ["DasErste.de", "TRT1.tr"], maxChannels: 10)
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "catalog-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func json(_ items: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: items) }
    private var good: Data {
        json([["id": "DasErste.de", "name": "Das Erste", "country": "de", "alt_names": ["ARD", "Das Erste HD"]],
              ["id": "TRT1.tr", "name": "TRT 1", "country": "TR"]])
    }

    func testConvertWritesCatalogLines() throws {
        let r = try ChannelCatalogUpdate.convert(good, check: tiny)
        XCTAssertEqual(r.count, 2)
        XCTAssertTrue(r.text.contains("DasErste.de\tDE\tDas Erste;ARD;Das Erste HD\n"))
        XCTAssertTrue(r.text.contains("TRT1.tr\tTR\tTRT 1\n"))
    }

    func testConvertedTextIsReadableByTheCatalog() throws {
        let c = ChannelCatalog.parse(Data(try ChannelCatalogUpdate.convert(good, check: tiny).text.utf8))
        XCTAssertEqual(c.byEpgId("daserste.de"), "DasErste.de")
        XCTAssertEqual(c.byNameKey(ChannelCatalog.keyFor("ARD", "DE")), "DasErste.de")
    }

    func testClosedAndIncompleteChannelsAreDropped() throws {
        let data = json([
            ["id": "DasErste.de", "name": "Das Erste", "country": "DE"], ["id": "TRT1.tr", "name": "TRT 1", "country": "TR"],
            ["id": "Old.de", "name": "Old", "country": "DE", "closed": "2020-01-01"],
            ["id": "NoCountry", "name": "X"], ["id": "", "name": "Y", "country": "DE"],
        ])
        XCTAssertEqual(try ChannelCatalogUpdate.convert(data, check: tiny).count, 2)
    }

    func testTabsAndSemicolonsInNamesAreCleaned() throws {
        let data = json([["id": "DasErste.de", "name": "A\tB;C", "country": "DE"], ["id": "TRT1.tr", "name": "T", "country": "TR"]])
        XCTAssertTrue(try ChannelCatalogUpdate.convert(data, check: tiny).text.contains("DasErste.de\tDE\tA B,C\n"))
    }

    func testTooFewChannelsIsRejected() {
        XCTAssertThrowsError(try ChannelCatalogUpdate.convert(json([["id": "DasErste.de", "name": "D", "country": "DE"]]), check: tiny))
    }

    func testMissingKnownChannelIsRejected() {
        let data = json([["id": "A.de", "name": "A", "country": "DE"], ["id": "B.de", "name": "B", "country": "DE"]])
        XCTAssertThrowsError(try ChannelCatalogUpdate.convert(data, check: tiny))
    }

    func testTooManyEntriesAndGarbageAreRejected() {
        let many = json((0..<11).map { ["id": "c\($0)", "name": "n", "country": "DE"] })
        XCTAssertThrowsError(try ChannelCatalogUpdate.convert(many, check: tiny))
        XCTAssertThrowsError(try ChannelCatalogUpdate.convert(Data("kein json".utf8), check: tiny))
        XCTAssertThrowsError(try ChannelCatalogUpdate.convert(Data("{\"a\":1}".utf8), check: tiny))
    }

    func testRefreshWritesFileAndStamps() async throws {
        let r = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { self.t0 }, fetch: { _ in self.good })
        XCTAssertEqual(r, .updated(2))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(ChannelCatalogUpdate.fileName).path))
        XCTAssertEqual(ChannelCatalogUpdate.lastUpdate(defaults), t0)
    }

    func testNotDueWithinAWeekButForceRuns() async {
        _ = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { self.t0 }, fetch: { _ in self.good })
        let later = t0.addingTimeInterval(3 * 86400)
        let skipped = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { later }, fetch: { _ in XCTFail("kein Abruf erwartet"); return Data() })
        XCTAssertEqual(skipped, .notDue)
        let forced = await ChannelCatalogUpdate.refresh(force: true, directory: dir, defaults: defaults, check: tiny, clock: { later }, fetch: { _ in self.good })
        XCTAssertEqual(forced, .updated(2))
    }

    func testFailedDownloadKeepsOldFileAndWaitsBeforeRetry() async throws {
        _ = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { self.t0 }, fetch: { _ in self.good })
        let file = dir.appendingPathComponent(ChannelCatalogUpdate.fileName)
        let before = try Data(contentsOf: file)
        let due = t0.addingTimeInterval(8 * 86400)
        let bad = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { due }, fetch: { _ in Data("kaputt".utf8) })
        guard case .failed = bad else { return XCTFail("Fehler erwartet: \(bad)") }
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".part"))
        let soon = due.addingTimeInterval(3600)
        let again = await ChannelCatalogUpdate.refresh(directory: dir, defaults: defaults, check: tiny, clock: { soon }, fetch: { _ in XCTFail("Wartezeit missachtet"); return Data() })
        XCTAssertEqual(again, .notDue)
    }

    func testLoadBestFallsBackWhenOnlineFileMissingOrTooSmall() throws {
        let bundled = ChannelCatalog.loadBundled(bundle: Bundle(for: ChannelCatalogUpdateTests.self))
        let none = ChannelCatalog.loadBest(bundle: Bundle(for: ChannelCatalogUpdateTests.self), directory: dir)
        XCTAssertEqual(none.size, bundled.size)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("DasErste.de\tDE\tDas Erste\n".utf8).write(to: dir.appendingPathComponent(ChannelCatalogUpdate.fileName))
        XCTAssertEqual(ChannelCatalog.loadBest(bundle: Bundle(for: ChannelCatalogUpdateTests.self), directory: dir).size, bundled.size)
        XCTAssertEqual(ChannelCatalog.loadBest(bundle: Bundle(for: ChannelCatalogUpdateTests.self), directory: dir, minChannels: 1).size, 1)
    }
}
