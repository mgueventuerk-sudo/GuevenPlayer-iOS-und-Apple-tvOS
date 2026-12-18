import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class TSSegmenterTests: XCTestCase {
    private func packet(pid: Int, pusi: Bool, payload: [UInt8], randomAccess: Bool = false) -> [UInt8] {
        var p: [UInt8] = [0x47, UInt8((pusi ? 0x40 : 0) | ((pid >> 8) & 0x1F)), UInt8(pid & 0xFF)]
        if randomAccess {
            p.append(0x30); p.append(7); p.append(0x40); p.append(contentsOf: [UInt8](repeating: 0xFF, count: 6))
        } else { p.append(0x10) }
        p.append(contentsOf: payload)
        while p.count < 188 { p.append(0xFF) }
        return Array(p.prefix(188))
    }
    private func pat() -> [UInt8] {
        packet(pid: 0, pusi: true, payload: [0, 0x00, 0xB0, 0x0D, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00, 0, 0, 0, 0])
    }
    private func pmt() -> [UInt8] {
        packet(pid: 0x100, pusi: true, payload: [0, 0x02, 0xB0, 0x12, 0, 1, 0xC1, 0, 0, 0xE1, 0x01, 0xF0, 0, 0x1B, 0xE1, 0x01, 0xF0, 0, 0, 0, 0, 0])
    }
    private func video(pts: Int64, key: Bool) -> [UInt8] {
        var pes: [UInt8] = [0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5]
        pes += [UInt8(0x21 | ((pts >> 29) & 0x0E)), UInt8((pts >> 22) & 0xFF), UInt8(((pts >> 14) & 0xFE) | 1), UInt8((pts >> 7) & 0xFF), UInt8(((pts << 1) & 0xFE) | 1)]
        return packet(pid: 0x101, pusi: true, payload: pes, randomAccess: key)
    }
    private func stream(frames: [(Int64, Bool)]) -> Data {
        var d = Data(pat() + pmt())
        for f in frames { d.append(contentsOf: video(pts: f.0, key: f.1)) }
        return d
    }

    func testCutsAtKeyframeAfterTargetDuration() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let out = seg.feed(stream(frames: [(0, true), (90_000, false), (180_000, true), (270_000, false), (360_000, true)]))
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].duration, 2, accuracy: 0.01)
        XCTAssertEqual(out[0].data.count % 188, 0)
        XCTAssertEqual(out[0].data.first, 0x47)
    }

    func testNoCutWithoutKeyframeBeforeMax() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let out = seg.feed(stream(frames: [(0, true), (200_000, false), (400_000, false)]))
        XCTAssertTrue(out.isEmpty)
    }

    func testForcedCutAtMaxDuration() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 4)
        let out = seg.feed(stream(frames: [(0, true), (400_000, false)]))
        XCTAssertEqual(out.count, 1)
    }

    func testChunkedInputAndGarbageResync() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        var data = Data([0x00, 0x11, 0x22])
        data.append(stream(frames: [(0, true), (180_000, true), (360_000, true)]))
        var total = 0
        for chunk in stride(from: 0, to: data.count, by: 100) {
            total += seg.feed(data.subdata(in: chunk..<min(chunk + 100, data.count))).count
        }
        XCTAssertEqual(total, 2)
    }

    func testPTSWrapAround() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        let start = TSSegmenter.ptsWrap - 90_000
        let out = seg.feed(stream(frames: [(start, true), (90_000, true), (180_000, true)]))
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].duration, 2, accuracy: 0.01)
    }

    func testRestartMarksDiscontinuity() {
        var seg = TSSegmenter(targetDuration: 2, maxDuration: 8)
        _ = seg.feed(stream(frames: [(0, true), (180_000, true)]))
        seg.restart()
        let out = seg.feed(stream(frames: [(5_000_000, true), (5_180_000, true), (5_360_000, true)]))
        XCTAssertEqual(out.first?.discontinuity, true)
    }
}

final class StreamPlanTests: XCTestCase {
    func testDashManifestGoesToExternalEnginesOnly() {
        StreamPlan.externalEngines = [.vlc, .mpv]
        defer { StreamPlan.externalEngines = [] }
        let mpd = URL(string: "http://h/live/stream/manifest.mpd")!
        XCTAssertEqual(StreamPlan.candidates(for: mpd, isLive: true), [.vlc(mpd), .mpv(mpd)])
        StreamPlan.externalEngines = []
        XCTAssertTrue(StreamPlan.candidates(for: mpd, isLive: true).isEmpty)
    }

    func testExternalEnginesFollowOrderForMkvAndLiveFallback() {
        StreamPlan.externalEngines = [.vlc, .ksplayer]
        defer { StreamPlan.externalEngines = [] }
        let mkv = URL(string: "http://h/movie/u/p/1.mkv")!
        XCTAssertEqual(StreamPlan.candidates(for: mkv, isLive: false), [.vlc(mkv), .ksplayer(mkv)])
        let ts = URL(string: "http://h/live/u/p/1.ts")!
        XCTAssertEqual(StreamPlan.candidates(for: ts, isLive: true).suffix(2), [.vlc(ts), .ksplayer(ts)])
        StreamPlan.externalEngines = [.ksplayer]
        XCTAssertEqual(StreamPlan.candidates(for: mkv, isLive: false), [.ksplayer(mkv)])
        StreamPlan.externalEngines = [.vlc, .mpv]
        XCTAssertEqual(StreamPlan.candidates(for: mkv, isLive: false), [.vlc(mkv), .mpv(mkv)])
        XCTAssertEqual(ExternalEnginePreference.auto.order.contains(.mpv), MPVEngine.isAvailable)
    }

    func testXtreamLiveTsTriesHlsFirst() {
        let url = URL(string: "http://h:80/live/u/p/12.ts")!
        let c = StreamPlan.candidates(for: url, isLive: true)
        XCTAssertEqual(c, [.direct(URL(string: "http://h:80/live/u/p/12.m3u8")!), .repackaged(url)])
    }
    func testMkvUnsupported() {
        XCTAssertTrue(StreamPlan.candidates(for: URL(string: "http://h/movie/u/p/1.mkv")!, isLive: false).isEmpty)
    }
    func testMp4AndHlsDirect() {
        let mp4 = URL(string: "http://h/movie/u/p/1.mp4")!
        XCTAssertEqual(StreamPlan.candidates(for: mp4, isLive: false), [.direct(mp4)])
        let hls = URL(string: "http://h/a.m3u8")!
        XCTAssertEqual(StreamPlan.candidates(for: hls, isLive: true), [.direct(hls)])
    }
    func testVodTsDirect() {
        let u = URL(string: "http://h/series/u/p/1.ts")!
        XCTAssertEqual(StreamPlan.candidates(for: u, isLive: false), [.direct(u)])
    }
    func testGenericLiveTsRepackagedFirst() {
        let u = URL(string: "http://h/stream/abc.ts")!
        XCTAssertEqual(StreamPlan.candidates(for: u, isLive: true).first, .repackaged(u))
    }
}

final class PreferredEngineTests: XCTestCase {
    private let hls = URL(string: "https://example.com/live/a.m3u8")!

    func testNoPreferenceKeepsDefaultOrder() {
        StreamPlan.preferredEngine = nil
        XCTAssertEqual(StreamPlan.candidates(for: hls, isLive: true).first, .direct(hls))
    }

    func testPreferredEngineComesFirstAndKeepsFallback() {
        defer { StreamPlan.preferredEngine = nil }
        StreamPlan.preferredEngine = .mpv
        let list = StreamPlan.candidates(for: hls, isLive: true)
        XCTAssertEqual(list.first, .mpv(hls))
        XCTAssertTrue(list.contains(.direct(hls)))
        XCTAssertEqual(list.filter { $0 == .mpv(hls) }.count, 1)
    }

    func testChoiceMapsToEngineKind() {
        XCTAssertNil(PlayerEngineChoice.avplayer.externalKind)
        XCTAssertNil(PlayerEngineChoice.system.externalKind)
        XCTAssertEqual(PlayerEngineChoice.vlc.externalKind, .vlc)
        XCTAssertEqual(PlayerEngineChoice.mpv.externalKind, .mpv)
    }

    func testSelectableAlwaysContainsBuiltInPlayers() {
        XCTAssertTrue(PlayerEngineChoice.selectable.contains(.avplayer))
        XCTAssertTrue(PlayerEngineChoice.selectable.contains(.system))
    }

    func testOldSettingsValuesStillDecode() throws {
        let value = try JSONDecoder().decode(PlayerEngineChoice.self, from: Data("\"system\"".utf8))
        XCTAssertEqual(value, .system)
    }
}
