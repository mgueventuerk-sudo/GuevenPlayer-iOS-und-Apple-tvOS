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
