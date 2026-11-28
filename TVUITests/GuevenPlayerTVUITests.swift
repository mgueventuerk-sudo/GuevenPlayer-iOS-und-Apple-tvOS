import XCTest

final class GuevenPlayerTVUITests: XCTestCase {
    @MainActor
    private func launchApp(initialTab: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        if let initialTab {
            app.launchEnvironment["UITEST_INITIAL_TAB"] = initialTab
        }
        app.launch()
        return app
    }

    @MainActor
    func testHomeShowsLibraryAndFocusableTabs() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["Für dich"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Jetzt live"].exists)
        XCTAssertTrue(app.staticTexts["Demo Film"].exists)
        XCTAssertTrue(app.staticTexts["Weiterschauen"].exists)
        XCTAssertTrue(app.buttons["Live-TV"].exists || app.tabBars.buttons["Live-TV"].exists)
    }

    @MainActor
    func testLiveScreenRendersDemoChannel() {
        let app = launchApp(initialTab: "Live-TV")
        XCTAssertTrue(app.staticTexts["Demo Sender UHD"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["Sender suchen"].exists)
    }

    @MainActor
    func testGuideDayButtonsAreReadable() {
        let app = launchApp(initialTab: "Guide")
        XCTAssertTrue(app.buttons["Vorheriger Tag"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Nächster Tag"].exists)
    }

    @MainActor
    func testMovieScreenRendersDemoMovie() {
        let app = launchApp(initialTab: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testSeriesScreenRendersDemoSeries() {
        let app = launchApp(initialTab: "Serien")
        XCTAssertTrue(app.staticTexts["Demo Serie"].waitForExistence(timeout: 8))
    }
}
