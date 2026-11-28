import XCTest

#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SecurityHardeningTests: XCTestCase {
    func testHttpsToHttpRedirectIsDowngrade() {
        let https = URL(string: "https://anbieter.example/get.php")
        let http = URL(string: "http://anbieter.example/get.php")
        XCTAssertTrue(NoDowngradeRedirect.isDowngrade(from: https, to: http))
        XCTAssertFalse(NoDowngradeRedirect.isDowngrade(from: http, to: http))
        XCTAssertFalse(NoDowngradeRedirect.isDowngrade(from: https, to: https))
        XCTAssertFalse(NoDowngradeRedirect.isDowngrade(from: http, to: https))
    }
}
