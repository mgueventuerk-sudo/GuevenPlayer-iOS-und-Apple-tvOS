import Foundation
var failures = 0, checks = 0
func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, file: String = #file, line: Int = #line) { checks += 1; if a != b { failures += 1; print("FAIL \(line): \(a) != \(b)") } }
func XCTAssertEqual(_ a: Double, _ b: Double, accuracy: Double, line: Int = #line) { checks += 1; if abs(a - b) > accuracy { failures += 1; print("FAIL \(line): \(a) != \(b)") } }
func XCTAssertTrue(_ a: Bool, line: Int = #line) { checks += 1; if !a { failures += 1; print("FAIL \(line)") } }
class XCTestCase { required init() {} }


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

func runAll<T: XCTestCase>(_ type: T.Type, _ tests: [(String, (T) -> () -> Void)]) {
    for (name, fn) in tests { print("• \(type)." + name); fn(T())() }
}
runAll(TSSegmenterTests.self, [("cut", TSSegmenterTests.testCutsAtKeyframeAfterTargetDuration), ("noCut", TSSegmenterTests.testNoCutWithoutKeyframeBeforeMax), ("max", TSSegmenterTests.testForcedCutAtMaxDuration), ("chunked", TSSegmenterTests.testChunkedInputAndGarbageResync), ("wrap", TSSegmenterTests.testPTSWrapAround), ("restart", TSSegmenterTests.testRestartMarksDiscontinuity)])
runAll(StreamPlanTests.self, [("xtream", StreamPlanTests.testXtreamLiveTsTriesHlsFirst), ("mkv", StreamPlanTests.testMkvUnsupported), ("direct", StreamPlanTests.testMp4AndHlsDirect), ("vodts", StreamPlanTests.testVodTsDirect), ("generic", StreamPlanTests.testGenericLiveTsRepackagedFirst)])
print(failures == 0 ? "OK: \(checks) Prüfungen bestanden" : "FEHLER: \(failures) von \(checks)")
exit(failures == 0 ? 0 : 1)
