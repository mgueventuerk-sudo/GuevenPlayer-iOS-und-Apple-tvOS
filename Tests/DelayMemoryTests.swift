import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class DelayMemoryTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "DelayMemoryTests.\(UUID().uuidString)")! }

    func testLabels() {
        XCTAssertEqual(DelayKind.audio.label(0), "Aus (0 ms)")
        XCTAssertEqual(DelayKind.audio.label(200), "Ton später (+200 ms)")
        XCTAssertEqual(DelayKind.audio.label(-100), "Ton früher (-100 ms)")
        XCTAssertEqual(DelayKind.subtitle.label(500), "Untertitel später (+500 ms)")
        XCTAssertEqual(DelayKind.subtitle.label(-250), "Untertitel früher (-250 ms)")
    }

    func testParseOnlyKnownSteps() {
        XCTAssertEqual(DelayKind.audio.parse("300"), 300)
        XCTAssertNil(DelayKind.audio.parse("301"))
        XCTAssertNil(DelayKind.audio.parse("abc"))
        XCTAssertNil(DelayKind.audio.parse(nil))
        XCTAssertNil(DelayKind.audio.parse("5000"))
        XCTAssertEqual(DelayKind.subtitle.parse("5000"), 5000)
    }

    func testNextWrapsAndRecovers() {
        XCTAssertEqual(DelayKind.audio.next(after: 0), 50)
        XCTAssertEqual(DelayKind.audio.next(after: 1000), -1000)
        XCTAssertEqual(DelayKind.audio.next(after: 123), 0)
    }

    func testPresetsAreSortedAndContainZero() {
        for kind in [DelayKind.audio, .subtitle] {
            XCTAssertEqual(kind.presets, kind.presets.sorted())
            XCTAssertTrue(kind.presets.contains(0))
        }
    }

    func testPersistenceAndZeroClears() {
        let d = defaults()
        let memory = DelayMemory(kind: .audio, defaults: d)
        XCTAssertNil(memory.get("k"))
        memory.save("k", ms: -200)
        XCTAssertEqual(DelayMemory(kind: .audio, defaults: d).get("k"), -200)
        XCTAssertNil(DelayMemory(kind: .subtitle, defaults: d).get("k"))
        memory.save("k", ms: 0)
        XCTAssertNil(memory.get("k"))
    }
}

final class DelayBackupTests: XCTestCase {
    func testSnapshotKeepsOnlyDelayKeysWithIntegerValues() {
        let all: [String: Any] = ["delay.audio.ch:1": "500", "delay.sub.x": "kaputt", "andere": "1", "delay.audio.ch:2": 3]
        XCTAssertEqual(DelayBackup.snapshot(all), ["delay.audio.ch:1": "500"])
    }

    func testRestoreReplacesOldAndRejectsForeignKeys() {
        let suite = UserDefaults(suiteName: "DelayBackupTests")!
        suite.removePersistentDomain(forName: "DelayBackupTests")
        suite.set("250", forKey: "delay.audio.alt")
        DelayBackup.restore(["delay.audio.neu": "500", "fremd": "7", "delay.audio.bad": "x"], into: suite)
        XCTAssertNil(suite.string(forKey: "delay.audio.alt"))
        XCTAssertEqual(suite.string(forKey: "delay.audio.neu"), "500")
        XCTAssertNil(suite.string(forKey: "fremd"))
        XCTAssertNil(suite.string(forKey: "delay.audio.bad"))
    }
}
