import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class VariantUnifierTests: XCTestCase {
    private let acc = UUID()
    private func ch(_ id: String, _ raw: String, account: UUID? = nil) -> Channel {
        let cleaned = NameCleaning.clean(raw)
        var c = Channel(id: id, accountID: account ?? acc, name: cleaned.name, originalName: raw, logoURL: nil,
                        streamURL: "http://h/\(id)", categoryID: "c1", epgKey: "")
        c.groupKey = cleaned.name.normalizedChannelGroupKey
        return c
    }

    func testBeinSportsVariantsShareOneGroup() {
        // Die Schreibweise „BEINSPORT“ löst erst der Senderkatalog der App auf (nicht im Test-Bundle) – hier nur die Namensvarianten.
        let rows = [ch("1", "TR| BEIN SPORTS 1 FHD"), ch("3", "TR| BEIN SPORTS 1 HD"),
                    ch("4", "TR| BEIN SPORTS 1 4K"), ch("5", "TR| TRT 1 HD")]
        let out = VariantUnifier.unify(rows).channels
        XCTAssertEqual(Set(out[0...2].map(\.groupKey)).count, 1, "Alle beIN-Sports-1-Quellen müssen eine Gruppe bilden")
        XCTAssertNotEqual(out[3].groupKey, out[0].groupKey)
    }

    func testDifferentAccountsAreNotMixed() {
        let other = UUID()
        let out = VariantUnifier.unify([ch("1", "TR| BEIN SPORTS 1 FHD"), ch("2", "TR| BEIN SPORTS 1 HD", account: other)]).channels
        XCTAssertEqual(out.map(\.groupKey), [ch("1", "TR| BEIN SPORTS 1 FHD").groupKey, ch("2", "TR| BEIN SPORTS 1 HD").groupKey])
    }

    func testRepresentativePrefersMostFrequentThenCountry() {
        XCTAssertEqual(VariantUnifier.representative(["a", "b", "b"]), "b")
        XCTAssertEqual(VariantUnifier.representative(["x", "TR:x"]), "TR:x")
    }
}

final class CleanInstallTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "cleaninstall.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testFreshInstallWipesKeychainOnce() {
        let d = defaults()
        var wipes = 0
        XCTAssertTrue(CleanInstall.run(defaults: d, hasLocalData: { false }, wipe: { wipes += 1 }))
        XCTAssertFalse(CleanInstall.run(defaults: d, hasLocalData: { false }, wipe: { wipes += 1 }))
        XCTAssertEqual(wipes, 1)
    }

    func testUpdateWithExistingDataKeepsKeychain() {
        let d = defaults()
        var wipes = 0
        XCTAssertFalse(CleanInstall.run(defaults: d, hasLocalData: { true }, wipe: { wipes += 1 }))
        XCTAssertEqual(wipes, 0)
        XCTAssertNotNil(d.object(forKey: CleanInstall.markerKey))
    }
}

final class CleanInstallDataTests: XCTestCase {
    func testAppHasLocalDataDetectsAccountsFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertFalse(CleanInstall.appHasLocalData(folder: dir))
        try Data("[]".utf8).write(to: dir.appendingPathComponent("accounts.json"))
        XCTAssertTrue(CleanInstall.appHasLocalData(folder: dir))
    }
}
