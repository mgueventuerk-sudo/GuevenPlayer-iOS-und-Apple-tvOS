import XCTest

final class GuevenPlayerTVUITests: XCTestCase {
    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launch()
        return app
    }

    @MainActor
    func testHomeShowsLibraryAndFocusableTabs() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["GuevenPlayer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["2 Sender"].exists)
        XCTAssertTrue(app.staticTexts["1 Film"].exists)
        XCTAssertTrue(app.staticTexts["Weiterschauen"].exists)
        XCTAssertTrue(app.buttons["Live-TV"].exists || app.tabBars.buttons["Live-TV"].exists)
    }

    @MainActor
    func testRemoteNavigationOpensLiveAndGuide() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["GuevenPlayer"].waitForExistence(timeout: 8))
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Demo Sender HD"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["GuevenPlayer"].waitForExistence(timeout: 8))
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["TV-Guide"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testRemoteNavigationReachesMovieDetail() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["GuevenPlayer"].waitForExistence(timeout: 8))
        for _ in 0..<3 { XCUIRemote.shared.press(.right) }
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 8))
    }
}
