import XCTest

final class GuevenPlayerUITests: XCTestCase {
    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launch()
        return app
    }

    @MainActor
    func testHomeShowsBrandContinueWatchingAndLibraryStats() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["GuevenPlayer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Weiterschauen"].exists)
        XCTAssertTrue(app.staticTexts["Lieblingssender"].exists)
        XCTAssertTrue(app.staticTexts["2 Sender"].exists)
    }

    @MainActor
    func testLiveTvShowsDemoChannelAndGuideEntry() {
        let app = launchApp()
        app.tabBars.buttons["Live-TV"].tap()
        XCTAssertTrue(app.staticTexts["Demo Sender HD"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Guide"].tap()
        XCTAssertTrue(app.staticTexts["TV-Guide"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMovieDetailOpensFromLibrary() {
        let app = launchApp()
        app.tabBars.buttons["Filme"].tap()
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 5))
        app.staticTexts["Demo Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Abspielen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Handlung"].exists)
    }

    @MainActor
    func testSearchFindsContentAcrossTypes() {
        let app = launchApp()
        openMoreTab(app: app, named: "Suche")
        let searchField = app.searchFields.firstMatch
        let field = searchField.exists ? searchField : app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Demo")
        XCTAssertTrue(app.staticTexts["Demo Sender HD"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo Film"].exists)
        XCTAssertTrue(app.staticTexts["Demo Serie"].exists)
    }

    @MainActor
    func testSettingsExposeBackupAndDeviations() {
        let app = launchApp()
        openMoreTab(app: app, named: "Einstellungen")
        XCTAssertTrue(app.staticTexts["Zugänge verwalten"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !app.buttons["Dokumentierte Abweichungen"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Verschlüsselte Sicherung erstellen"].exists)
        app.buttons["Dokumentierte Abweichungen"].tap()
        XCTAssertTrue(app.staticTexts["Nicht 1:1 möglich auf iOS"].waitForExistence(timeout: 5))
    }


    @MainActor
    func testMoviePlaybackControlsPauseAndClose() {
        let app = launchApp()
        app.tabBars.buttons["Filme"].tap()
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 5))
        app.staticTexts["Demo Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Abspielen"].waitForExistence(timeout: 5))
        app.buttons["Abspielen"].tap()
        let pause = app.buttons["Wiedergabe pausieren"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        XCTAssertTrue(app.buttons["Wiedergabe fortsetzen"].waitForExistence(timeout: 3))
        app.buttons["Schließen"].tap()
        XCTAssertTrue(app.staticTexts["Handlung"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openMoreTab(app: XCUIApplication, named name: String) {
        let direct = app.tabBars.buttons[name]
        if direct.exists {
            direct.tap()
            return
        }
        let more = app.tabBars.buttons["Mehr"]
        XCTAssertTrue(more.waitForExistence(timeout: 3), "Weder Tab noch More vorhanden: \(name)")
        more.tap()
        let cell = app.cells.staticTexts[name].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 3), "Mehr-Menü enthält \(name) nicht")
        cell.tap()
    }
}
