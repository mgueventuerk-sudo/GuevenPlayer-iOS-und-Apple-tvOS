import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class PreloadStorageTests: XCTestCase {
    func testDefaultIsMemory() {
        XCTAssertEqual(AppSettings().preloadStorage, .memory)
    }

    func testSettingRoundTrip() throws {
        var settings = AppSettings()
        settings.preloadStorage = .disk
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).preloadStorage, .disk)
    }

    func testOldSettingsWithoutKeyDecodeAsMemory() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.preloadStorage, .memory)
    }

    func testDiskKeyStableAndSizeSpecific() {
        XCTAssertEqual(ImageCache.diskKey("http://a/b.png", 500), ImageCache.diskKey("http://a/b.png", 500))
        XCTAssertNotEqual(ImageCache.diskKey("http://a/b.png", 500), ImageCache.diskKey("http://a/b.png", 180))
        XCTAssertNotEqual(ImageCache.diskKey("http://a/b.png", 500), ImageCache.diskKey("http://a/c.png", 500))
    }

    func testDuplicateM3UEntriesGetUniqueIDs() throws {
        let m3u = "#EXTM3U\n#EXTINF:-1,Das Erste HD\nhttp://h/live/u/p/1.ts\n#EXTINF:-1,Das Erste HD\nhttp://h/live/u/p/1.ts\n"
        let snapshot = try M3UImportWorker.snapshot(data: Data(m3u.utf8), accountID: UUID(), username: "u", password: "p")
        let ids = snapshot.channels.map(\.id)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
    }
}
