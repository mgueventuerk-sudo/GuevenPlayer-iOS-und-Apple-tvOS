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
        XCTAssertTrue(app.staticTexts["1 Sender"].exists)
    }

    @MainActor
    func testLiveTvShowsDemoChannelAndGuideEntry() {
        let app = launchApp()
        tapAppTab(app: app, named: "Live-TV")
        XCTAssertTrue(app.staticTexts["Demo Sender UHD"].waitForExistence(timeout: 5))
        tapAppTab(app: app, named: "Guide")
        XCTAssertTrue(app.staticTexts["TV-Guide"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMovieDetailOpensFromLibrary() {
        let app = launchApp()
        tapAppTab(app: app, named: "Filme")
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
        XCTAssertTrue(app.staticTexts["Demo Sender UHD"].waitForExistence(timeout: 5))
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
        tapAppTab(app: app, named: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 5))
        app.staticTexts["Demo Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Abspielen"].waitForExistence(timeout: 5))
        app.buttons["Abspielen"].tap()
        let pause = app.buttons["Wiedergabe pausieren"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        if !app.buttons["Wiedergabe fortsetzen"].waitForExistence(timeout: 1) {
            let revealedPause = app.buttons["Wiedergabe pausieren"]
            if revealedPause.waitForExistence(timeout: 2) {
                revealedPause.tap()
            }
        }
        XCTAssertTrue(app.buttons["Wiedergabe fortsetzen"].waitForExistence(timeout: 3))
        app.buttons["Schließen"].tap()
        XCTAssertTrue(app.staticTexts["Handlung"].waitForExistence(timeout: 5))
    }


    @MainActor
    func testMoviePlaybackEndKeepsCloseReachable() {
        let app = launchApp()
        tapAppTab(app: app, named: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 5))
        app.staticTexts["Demo Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Abspielen"].waitForExistence(timeout: 5))
        app.buttons["Abspielen"].tap()
        XCTAssertTrue(app.buttons["Wiedergabe pausieren"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Wiedergabe fortsetzen"].waitForExistence(timeout: 16))
        let close = app.buttons["Schließen"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        close.tap()
        XCTAssertTrue(app.staticTexts["Handlung"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func tapAppTab(app: XCUIApplication, named name: String) {
        let tabButton = app.tabBars.buttons[name]
        if tabButton.exists {
            tabButton.tap()
            return
        }
        let regularButton = app.buttons[name].firstMatch
        if regularButton.waitForExistence(timeout: 2) {
            regularButton.tap()
            return
        }
        let label = app.staticTexts[name].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 2), "Tab nicht erreichbar: \(name)")
        label.tap()
    }

    @MainActor
    private func openMoreTab(app: XCUIApplication, named name: String) {
        let direct = app.tabBars.buttons[name]
        if direct.exists {
            direct.tap()
            return
        }
        let directButton = app.buttons[name].firstMatch
        if directButton.exists {
            directButton.tap()
            return
        }
        tapAppTab(app: app, named: "Mehr")
        let cell = app.cells.staticTexts[name].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 3), "Mehr-Menü enthält \(name) nicht")
        cell.tap()
    }
}
