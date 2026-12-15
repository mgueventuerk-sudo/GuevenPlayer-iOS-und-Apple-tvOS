import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class ReturnAnchorTests: XCTestCase {
    func testNoAnchorNoTarget() {
        let a = ReturnAnchor()
        XCTAssertNil(a.target(current: "x"))
        XCTAssertNil(a.name(current: "x"))
    }

    func testAnchorLeadsBackFromOtherChannel() {
        var a = ReturnAnchor()
        a.settled(id: "ard", name: "Das Erste")
        XCTAssertEqual(a.target(current: "zdf"), "ard")
        XCTAssertEqual(a.name(current: "zdf"), "Das Erste")
    }

    func testStandingOnAnchorHidesEntry() {
        var a = ReturnAnchor()
        a.settled(id: "ard", name: "Das Erste")
        XCTAssertNil(a.target(current: "ard"))
        XCTAssertNil(a.name(current: "ard"))
    }

    func testNewSettleReplacesAnchor() {
        var a = ReturnAnchor()
        a.settled(id: "ard", name: "Das Erste")
        a.settled(id: "zdf", name: "ZDF")
        XCTAssertEqual(a.target(current: "ard"), "zdf")
    }
}
