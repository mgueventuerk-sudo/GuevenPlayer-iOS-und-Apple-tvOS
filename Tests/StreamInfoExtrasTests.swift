import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class StreamInfoExtrasTests: XCTestCase {
    func testSourceHiddenWithSingleSource() {
        XCTAssertNil(StreamInfoExtras.source(index: 0, count: 1, name: "Nord"))
    }

    func testSourceShowsPositionAndName() {
        let row = StreamInfoExtras.source(index: 1, count: 3, name: "Zugang Nord")
        XCTAssertEqual(row?.0, "Quelle")
        XCTAssertEqual(row?.1, "2 von 3 · Zugang Nord")
    }

    func testSourceWithoutNameShowsOnlyPosition() {
        XCTAssertEqual(StreamInfoExtras.source(index: 0, count: 2, name: "")?.1, "1 von 2")
        XCTAssertEqual(StreamInfoExtras.source(index: 0, count: 2, name: nil)?.1, "1 von 2")
    }

    func testSourceIndexOutOfRangeIsHidden() {
        XCTAssertNil(StreamInfoExtras.source(index: 3, count: 3, name: nil))
        XCTAssertNil(StreamInfoExtras.source(index: -1, count: 3, name: nil))
    }

    func testEngineNames() {
        XCTAssertEqual(StreamInfoExtras.engineName(typeName: nil), "AVPlayer")
        XCTAssertEqual(StreamInfoExtras.engineName(typeName: "VLCEngine"), "VLC")
        XCTAssertEqual(StreamInfoExtras.engineName(typeName: "MPVEngine"), "mpv")
        XCTAssertEqual(StreamInfoExtras.engineName(typeName: "KSEngine"), "KSPlayer")
        XCTAssertEqual(StreamInfoExtras.engineName(typeName: "Stub"), "Zusatz-Engine")
    }
}
