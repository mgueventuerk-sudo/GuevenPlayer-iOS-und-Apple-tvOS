import XCTest

/// Erzeugt Screenshots der wichtigsten tvOS-Bildschirme (Demo-Daten) für die CI-Auswertung.
/// Läuft nur mit `-only-testing:GuevenPlayerTVUITests/GuevenPlayerTVScreenshots` im Screenshot-Job.
final class GuevenPlayerTVScreenshots: XCTestCase {
    private let outputDir = "/tmp/guevenshots"

    @MainActor
    private func launch(tab: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoGrid"]
        if let tab { app.launchEnvironment["UITEST_INITIAL_TAB"] = tab }
        app.launch()
        return app
    }

    @MainActor
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let screenshot = XCUIScreen.main.screenshot()
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "\(outputDir)/\(name).png"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testTabs() {
        for (index, tab) in ["Start", "Live-TV", "Guide", "Filme", "Serien", "Suche", "Mehr"].enumerated() {
            let app = launch(tab: tab)
            _ = app.wait(for: .runningForeground, timeout: 10)
            shot("\(index + 1)-\(tab)")
            app.terminate()
        }
    }

    @MainActor
    func testPlayerControls() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_PLAYER"] = "1"
        app.launch()
        Thread.sleep(forTimeInterval: 4)
        XCUIRemote.shared.press(.select)
        shot("player-controls")
        XCUIRemote.shared.press(.right)
        shot("player-controls-focus")
        app.terminate()
    }

    @MainActor
    func testQuickZapAndBanner() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_PLAYER"] = "1"
        app.launch()
        Thread.sleep(forTimeInterval: 4)
        let remote = XCUIRemote.shared
        Thread.sleep(forTimeInterval: 3)  // Leiste blendet sich nach 6 s selbst aus (4 s Start + 3 s)
        XCTAssertEqual(app.state, .runningForeground)
        remote.press(.left)
        Thread.sleep(forTimeInterval: 1.5)
        shot("player-quickzap")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1)
        remote.press(.down)
        Thread.sleep(forTimeInterval: 0.3)
        shot("player-zapbanner")
        app.terminate()
    }

    @MainActor
    func testMovieDetailAndSettings() {
        let app = launch(tab: "Filme")
        XCTAssertTrue(app.staticTexts["Demo Film"].waitForExistence(timeout: 10))
        let remote = XCUIRemote.shared
        remote.press(.down)
        remote.press(.right)
        remote.press(.down)
        remote.press(.down)
        shot("6b-Film-Fokus")
        remote.press(.select)
        _ = app.staticTexts["Demo Film"].waitForExistence(timeout: 3)
        shot("7-Film-Detail")
        remote.press(.menu)
        remote.press(.menu)
        shot("8-Nach-Zurueck")
        app.terminate()

        let more = launch(tab: "Mehr")
        _ = more.wait(for: .runningForeground, timeout: 10)
        remote.press(.down)
        remote.press(.select)
        shot("9-Mehr-Auswahl")
        more.terminate()
    }

    @MainActor
    func testDialogs() {
        for (name, open) in [("10-Zugang-einrichten", "setup"), ("11-Laenderwahl", "countries"), ("16-QR-Einrichtung", "qr")] {
            let app = XCUIApplication()
            app.launchArguments = ["-demoData"]
            app.launchEnvironment["UITEST_OPEN"] = open
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 10)
            let marker = ["setup": "Zugang einrichten", "qr": "Mit dem Handy einrichten"][open] ?? "Welche Länder möchtest du?"
            _ = app.staticTexts[marker].waitForExistence(timeout: 10)
            shot(name)
            app.terminate()
        }
    }

    @MainActor
    func testSettingsPages() {
        for (index, page) in ["accounts", "playback", "content", "sport", "security", "look", "system"].enumerated() {
            let app = XCUIApplication()
            app.launchArguments = ["-demoData"]
            app.launchEnvironment["UITEST_INITIAL_TAB"] = "Mehr"
            app.launchEnvironment["UITEST_SETTINGS_PAGE"] = page
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 10)
            let remote = XCUIRemote.shared
            remote.press(.down)
            remote.press(.select)
            _ = app.staticTexts["Einstellungen"].waitForExistence(timeout: 5)
            shot("12-Einstellungen-\(index + 1)-\(page)")
            app.terminate()
        }
    }

    @MainActor
    func testMoreSubpages() {
        for (name, rights) in [("14-Sport", 0), ("15-Aufnahmen", 1)] {
            let app = launch(tab: "Mehr")
            _ = app.wait(for: .runningForeground, timeout: 10)
            let remote = XCUIRemote.shared
            remote.press(.down)
            for _ in 0..<4 { remote.press(.left) }
            for _ in 0..<rights { remote.press(.right) }
            remote.press(.select)
            Thread.sleep(forTimeInterval: 1)
            shot(name)
            app.terminate()
        }
    }
}
