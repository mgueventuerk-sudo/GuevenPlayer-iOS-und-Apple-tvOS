import XCTest

/// Erzeugt Screenshots der wichtigsten tvOS-Bildschirme (Demo-Daten) für die CI-Auswertung.
/// Läuft nur mit `-only-testing:GuevenPlayerTVUITests/GuevenPlayerTVScreenshots` im Screenshot-Job.
final class GuevenPlayerTVScreenshots: XCTestCase {
    private let outputDir = "/tmp/guevenshots"

    @MainActor
    private func launch(tab: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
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
        for (index, tab) in ["Start", "Live-TV", "Guide", "Filme", "Serien", "Mehr"].enumerated() {
            let app = launch(tab: tab)
            _ = app.wait(for: .runningForeground, timeout: 10)
            shot("\(index + 1)-\(tab)")
            app.terminate()
        }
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
}
