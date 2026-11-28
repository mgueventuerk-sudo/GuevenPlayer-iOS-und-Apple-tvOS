import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class ChannelCheckTests: XCTestCase {
    private func channel(_ n: Int) -> Channel {
        Channel(id: "c\(n)", accountID: UUID(), name: "Sender \(n)", originalName: "Sender \(n)", logoURL: nil, streamURL: "http://x/\(n)", categoryID: "", epgKey: "")
    }
    private func check(_ answers: [ProbeAnswer], free: Bool? = true, resolvable: Bool = true) -> ChannelCheck {
        let box = Box(answers)
        return ChannelCheck(resolve: { resolvable ? URL(string: $0.streamURL) : nil },
                            probe: { _ in box.next() }, accountFree: { free }, pause: 0)
    }
    private final class Box: @unchecked Sendable {
        var items: [ProbeAnswer]; init(_ i: [ProbeAnswer]) { items = i }
        func next() -> ProbeAnswer { items.removeFirst() }
    }

    func testFromHTTP() {
        XCTAssertEqual(ProbeAnswer.fromHTTP(code: 200, bytes: 5), .ok)
        XCTAssertEqual(ProbeAnswer.fromHTTP(code: 200, bytes: 0), .noAnswer)
        XCTAssertEqual(ProbeAnswer.fromHTTP(code: 404, bytes: 0), .dead)
        XCTAssertEqual(ProbeAnswer.fromHTTP(code: 500, bytes: 0), .dead)
        for c in [401, 403, 429, 458, 509] { XCTAssertEqual(ProbeAnswer.fromHTTP(code: c, bytes: 0), .refused) }
    }
    func testNothingAndBusy() async {
        let none = await check([]).run(targets: [])
        XCTAssertEqual(none.stop, .nothing)
        let busy = await check([], free: false).run(targets: [channel(1)])
        XCTAssertEqual(busy.stop, .accountBusy)
    }
    func testTally() async {
        let r = await check([.ok, .dead, .noAnswer, .ok]).run(targets: (1...4).map(channel))
        XCTAssertEqual(r.ok, 2); XCTAssertEqual(r.dead, ["Sender 2"]); XCTAssertEqual(r.silent, ["Sender 3"]); XCTAssertNil(r.stop)
        XCTAssertTrue(r.summary().contains("tot: 1"))
    }
    func testRefusedStopsImmediately() async {
        let r = await check([.ok, .refused, .ok]).run(targets: (1...3).map(channel))
        XCTAssertEqual(r.stop, .refused); XCTAssertEqual(r.checked, 1)
    }
    func testThreeSilentWithoutOkMeansNoNetwork() async {
        let r = await check([.noAnswer, .noAnswer, .noAnswer, .ok]).run(targets: (1...4).map(channel))
        XCTAssertEqual(r.stop, .noNetwork)
    }
    func testSilentAfterOkDoesNotStop() async {
        let r = await check([.ok, .noAnswer, .noAnswer, .noAnswer]).run(targets: (1...4).map(channel))
        XCTAssertNil(r.stop)
    }
    func testUnresolvableSkipped() async {
        let r = await check([], resolvable: false).run(targets: [channel(1)])
        XCTAssertEqual(r.skipped, 1); XCTAssertEqual(r.checked, 0)
    }
    func testLimit100() async {
        let r = await check(Array(repeating: .ok, count: 100)).run(targets: (1...150).map(channel))
        XCTAssertEqual(r.total, 100)
    }
}
