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

    #if os(tvOS)
    /// Lasttest: 120.000 Einträge; Tabs müssen reagieren, die App darf nicht hängen oder abstürzen.
    @MainActor
    func testLargeLibraryStaysResponsive() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoDataLarge"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Weiterschauen"].waitForExistence(timeout: 20), "Start mit großem Bestand zu langsam")
        for _ in 1...2 {
            for (tab, marker) in [("Live-TV", "Demo Sender UHD"), ("Filme", "Demo Film"), ("Serien", "Demo Serie"), ("Start", "Weiterschauen")] {
                let begin = Date()
                tapAppTab(app: app, named: tab)
                XCTAssertTrue(app.staticTexts[marker].waitForExistence(timeout: 8), "Hänger bei großem Bestand: \(tab)")
                XCTAssertLessThan(Date().timeIntervalSince(begin), 8)
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Menü-Taste auf der obersten Ebene eines Tabs darf die App nicht verlassen, sondern springt nach Start.
    @MainActor
    func testMenuButtonOnTabRootsReturnsHomeAndKeepsApp() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["Weiterschauen"].waitForExistence(timeout: 5))
        for tab in ["Live-TV", "Filme", "Mehr"] {
            tapAppTab(app: app, named: tab)
            XCUIRemote.shared.press(.down)   // Fokus aus der Tab-Leiste in den Inhalt
            XCUIRemote.shared.press(.menu)
            XCTAssertEqual(app.state, .runningForeground, "App verlassen bei Menü in \(tab)")
            XCTAssertTrue(app.staticTexts["Weiterschauen"].waitForExistence(timeout: 3), "Kein Sprung nach Start aus \(tab)")
        }
    }

    /// Menü in der Filmdetailansicht geht einen Schritt zurück zur Liste.
    @MainActor
    func testMenuButtonInMovieDetailGoesBackToList() {
        let app = launchApp()
        tapAppTab(app: app, named: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 5))
        app.staticTexts["Demo Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Abspielen"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Abspielen"].exists)
    }

    /// Hänger-Wächter: mehrfacher Tab-Wechsel, jeder Inhalt muss binnen 3 s erscheinen.
    @MainActor
    func testTabSwitchingStaysResponsive() {
        let app = launchApp()
        let markers: [(String, String)] = [("Live-TV", "Demo Sender UHD"), ("Guide", "TV-Guide"), ("Filme", "Demo Film"), ("Start", "Weiterschauen")]
        for round in 1...3 {
            for (tab, marker) in markers {
                tapAppTab(app: app, named: tab)
                XCTAssertTrue(app.staticTexts[marker].waitForExistence(timeout: 3), "Hänger: \(tab) Runde \(round)")
                XCUIRemote.shared.press(.down)
                XCUIRemote.shared.press(.up)
            }
        }
    }
    #endif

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
