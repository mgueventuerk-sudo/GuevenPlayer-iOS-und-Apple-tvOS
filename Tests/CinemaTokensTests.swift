import XCTest
@testable import GuevenPlayerTV

final class CinemaTokensTests: XCTestCase {
    func testReducedEffectsForcesPerformance() {
        XCTAssertEqual(VisualQuality.effective(chosen: .high, reducedEffects: true, reduceMotion: false), .performance)
    }

    func testReduceMotionCapsHighAtBalanced() {
        XCTAssertEqual(VisualQuality.effective(chosen: .high, reducedEffects: false, reduceMotion: true), .balanced)
        XCTAssertEqual(VisualQuality.effective(chosen: .performance, reducedEffects: false, reduceMotion: true), .performance)
    }

    func testChosenQualityKeptWithoutOverrides() {
        for q in VisualQuality.allCases {
            XCTAssertEqual(VisualQuality.effective(chosen: q, reducedEffects: false, reduceMotion: false), q)
        }
    }

    func testQualityCapabilities() {
        XCTAssertTrue(VisualQuality.high.allowsAmbientGlow)
        XCTAssertFalse(VisualQuality.balanced.allowsAmbientGlow)
        XCTAssertFalse(VisualQuality.performance.allowsRealtimeBlur)
        XCTAssertTrue(VisualQuality.balanced.allowsRealtimeBlur)
        XCTAssertFalse(VisualQuality.balanced.allowsParallax)
    }

    func testReduceMotionRemovesAnimation() {
        XCTAssertNil(Motion.resolve(.snappy, quality: .high, reduceMotion: true))
    }

    func testPerformanceUsesShortFadeInsteadOfSpring() {
        XCTAssertNotNil(Motion.resolve(.gentle, quality: .performance, reduceMotion: false))
        XCTAssertEqual(Motion.resolve(.gentle, quality: .performance, reduceMotion: false), Motion.resolve(.snappy, quality: .performance, reduceMotion: false))
    }

    func testStaggerIsCappedAtSixElements() {
        XCTAssertEqual(Motion.staggerDelay(index: 0), 0)
        XCTAssertEqual(Motion.staggerDelay(index: 5), 0.175, accuracy: 0.0001)
        XCTAssertEqual(Motion.staggerDelay(index: 50), 0.175, accuracy: 0.0001)
        XCTAssertEqual(Motion.staggerDelay(index: -3), 0)
    }

    func testFastNavigationWindow() {
        XCTAssertTrue(Motion.isFastNavigation(now: 10.10, last: 10.0))
        XCTAssertFalse(Motion.isFastNavigation(now: 10.50, last: 10.0))
    }

    func testSettingsDecodeUnknownQualityFallsBackToBalanced() throws {
        let json = Data(#"{"visualQuality":"turbo"}"#.utf8)
        let s = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(s.visualQuality, .balanced)
    }

    func testSettingsRoundtripKeepsQuality() throws {
        var s = AppSettings()
        s.visualQuality = .high
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.visualQuality, .high)
    }

    func testShadowLayersAreStaged() {
        XCTAssertEqual(Cinema.shadows(lifted: true).count, 2)
        XCTAssertGreaterThan(Cinema.shadows(lifted: true)[1].radius, Cinema.shadows(lifted: false)[1].radius)
    }
}

final class AmbientColorTests: XCTestCase {
    private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { ctx in
            UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
    }

    func testRedImageGivesRedDominant() throws {
        let c = try XCTUnwrap(AmbientColorExtractor.dominant(of: solid(0.8, 0.1, 0.1)))
        XCTAssertGreaterThan(c.r, 0.7)
        XCTAssertLessThan(c.g, 0.3)
    }

    func testGrayImageGivesNoColor() {
        XCTAssertNil(AmbientColorExtractor.dominant(of: solid(0.5, 0.5, 0.5)))
    }

    func testBlackImageGivesNoColor() {
        XCTAssertNil(AmbientColorExtractor.dominant(of: solid(0.02, 0.02, 0.02)))
    }

    func testResultIsNormalizedAndBounded() throws {
        let c = try XCTUnwrap(AmbientColorExtractor.dominant(of: solid(0.2, 0.3, 0.9)))
        XCTAssertLessThanOrEqual(max(c.r, c.g, c.b), 1.0)
        XCTAssertEqual(max(c.r, c.g, c.b), 0.85, accuracy: 0.02)
    }

    func testImageWithoutCGImageGivesNil() {
        XCTAssertNil(AmbientColorExtractor.dominant(of: UIImage()))
    }
}
