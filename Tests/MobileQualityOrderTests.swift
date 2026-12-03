import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Port von MobileQualityOrderTest (Android).
final class MobileQualityOrderTests: XCTestCase {
    private func order(_ level: MobileQualityLevel, _ q: [String?]) -> [String?] {
        MobileQualityOrder.order(q, level: level) { $0 }
    }
    private let all: [String?] = ["4K", "FHD", "HD", "SD"]

    func testOffKeepsOrder() { XCTAssertEqual(order(.off, all), all) }
    func testHighPicksFullHdFirstThenDownThenUp() { XCTAssertEqual(order(.high, all), ["FHD", "HD", "SD", "4K"]) }
    func testMediumPicksHdFirstLargerAsFallbackSmallestFirst() { XCTAssertEqual(order(.medium, all), ["HD", "SD", "FHD", "4K"]) }
    func testLowPicksSdFirst() { XCTAssertEqual(order(.low, all), ["SD", "HD", "FHD", "4K"]) }
    func testIfNothingFitsTheSmallestComesFirst() { XCTAssertEqual(order(.low, ["4K", "FHD", "HD"]), ["HD", "FHD", "4K"]) }

    func testEqualHeightsKeepEarlierOrder() {
        let items = ["FHD-gesund", "FHD-schwach", "HD"]
        let out = MobileQualityOrder.order(items, level: .high) { $0.hasPrefix("FHD") ? "FHD" : "HD" }
        XCTAssertEqual(out, items)
    }

    func testUnlabeledCountsAsHd() { XCTAssertEqual(order(.medium, ["FHD", nil, "SD"]), [nil, "SD", "FHD"]) }
    func testSingleVariantUntouched() { XCTAssertEqual(order(.low, ["4K"]), ["4K"]) }

    func testNoVariantIsEverRemoved() {
        let items: [String?] = ["8K", "4K", "FHD", "HD", "SD", nil]
        for level in MobileQualityLevel.allCases {
            let out = order(level, items)
            XCTAssertEqual(out.count, items.count)
            XCTAssertEqual(Set(out.map { $0 ?? "-" }), Set(items.map { $0 ?? "-" }))
        }
    }

    func testLevelOnlyAppliesOverCellular() {
        for level in MobileQualityLevel.allCases {
            XCTAssertEqual(MobileQualityOrder.effective(level, cellular: true), level)
            XCTAssertEqual(MobileQualityOrder.effective(level, cellular: false), .off)
        }
    }

    func testHeightLimitsGrowWithLevel() {
        XCTAssertNil(MobileQualityLevel.off.maxHeight)
        XCTAssertEqual([MobileQualityLevel.high, .medium, .low].map(\.maxHeight), [1080, 720, 480])
    }

    func testOldSettingValuesMigrate() {
        XCTAssertEqual(MobileQualityLevel(setting: "Aus"), .off)
        XCTAssertEqual(MobileQualityLevel(setting: "Daten sparen"), .low)
        XCTAssertEqual(MobileQualityLevel(setting: "HD bevorzugen"), .medium)
        XCTAssertEqual(MobileQualityLevel(setting: "Hoch"), .high)
        XCTAssertEqual(MobileQualityLevel(setting: "???"), .off)
    }

    func testLabelFromChannelName() {
        XCTAssertEqual(MobileQualityOrder.label(forName: "RTL UHD"), "4K")
        XCTAssertEqual(MobileQualityOrder.label(forName: "RTL FHD"), "FHD")
        XCTAssertEqual(MobileQualityOrder.label(forName: "RTL HD"), "HD")
        XCTAssertEqual(MobileQualityOrder.label(forName: "RTL SD"), "SD")
        XCTAssertNil(MobileQualityOrder.label(forName: "RTL"))
    }
}

final class MobileQualitySettingMigrationTests: XCTestCase {
    private func decode(_ value: String) throws -> String {
        try JSONDecoder().decode(AppSettings.self, from: Data(#"{"mobileQuality":"\#(value)"}"#.utf8)).mobileQuality
    }

    func testOldValuesMigrate() throws {
        XCTAssertEqual(try decode("Daten sparen"), "Niedrig")
        XCTAssertEqual(try decode("HD bevorzugen"), "Mittel")
    }

    func testNewAndOffValuesStay() throws {
        for v in ["Aus", "Hoch", "Mittel", "Niedrig"] { XCTAssertEqual(try decode(v), v) }
    }
}
