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

    // MARK: Zurück-Taste (Menü): darf die App nie unerwartet schließen

    @MainActor
    func testBackFromEveryTabGoesHomeInsteadOfQuitting() {
        for tab in ["Live-TV", "Guide", "Filme", "Serien", "Suche", "Mehr"] {
            let app = launchApp(initialTab: tab)
            _ = app.wait(for: .runningForeground, timeout: 10)
            Thread.sleep(forTimeInterval: 2)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.staticTexts["Für dich"].waitForExistence(timeout: 6), "Zurück aus \(tab) führt nicht zu Start")
            XCTAssertEqual(app.state, .runningForeground, "App beendet bei Zurück aus \(tab)")
            app.terminate()
        }
    }

    @MainActor
    func testBackWithFocusOnTabBarGoesHome() {
        let app = launchApp(initialTab: "Live-TV")
        _ = app.wait(for: .runningForeground, timeout: 10)
        Thread.sleep(forTimeInterval: 2)
        XCUIRemote.shared.press(.up)
        XCUIRemote.shared.press(.up)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.staticTexts["Für dich"].waitForExistence(timeout: 6), "Zurück aus der Tab-Leiste führt nicht zu Start")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testBackOnHomeAsksFirstThenQuits() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["Für dich"].waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 1)
        XCUIRemote.shared.press(.menu)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.state, .runningForeground, "Erstes Zurück auf Start beendet die App")
        XCTAssertTrue(app.staticTexts["Zum Beenden nochmals Zurück drücken"].exists)
        XCUIRemote.shared.press(.menu)
        let gone = NSPredicate(format: "state != %d", XCUIApplication.State.runningForeground.rawValue)
        expectation(for: gone, evaluatedWith: app)
        waitForExpectations(timeout: 8)
    }

    @MainActor
    func testBackFromMovieDetailReturnsToListNotHome() {
        let app = launchApp(initialTab: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        let remote = XCUIRemote.shared
        // Layout kennt Weiterschauen-Reihe, Sidebar und A–Z-Leiste: Fokus gezielt auf eine Film-Karte bringen statt blind zu zählen.
        let cards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Demo Film'"))
        remote.press(.down)
        let path: [XCUIRemote.Button] = [.right, .down, .left, .down, .right, .up, .left, .up]
        for step in path {
            // Ein Abfrage-Aufruf statt Index-Liste: ändert sich die Liste zwischen Auflisten und Fokus-Prüfung, schlug der Snapshot fehl.
            if cards.matching(NSPredicate(format: "hasFocus == true")).count > 0 { break }
            remote.press(step)
            Thread.sleep(forTimeInterval: 0.4)
        }
        remote.press(.select)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(app.buttons["Abspielen"].exists, "Detail wurde nicht geöffnet (Fokus-Pfad im Test)")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(app.staticTexts["Für dich"].exists, "Detail-Zurück springt zu Start statt zur Liste")
        XCTAssertTrue(app.staticTexts["Demo Film"].exists)
    }

    @MainActor
    func testBackInsideMoreSubpageStaysInMoreNotHome() throws {
        let app = launchApp(initialTab: "Mehr")
        XCTAssertTrue(app.staticTexts["Einstellungen"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        let remote = XCUIRemote.shared
        remote.press(.down)
        for _ in 0..<6 {
            if app.buttons["Einstellungen"].exists, app.buttons["Einstellungen"].hasFocus { break }
            remote.press(.right)
        }
        remote.press(.select)
        Thread.sleep(forTimeInterval: 2)
        try XCTSkipIf(app.staticTexts["Sport, Aufnahmen und Einstellungen"].exists, "Einstellungen nicht erreicht (Fokus-Pfad)")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(app.staticTexts["Für dich"].exists, "Zurück in Untermenü springt zu Start")
        XCTAssertTrue(app.staticTexts["Sport, Aufnahmen und Einstellungen"].exists)
    }
}
