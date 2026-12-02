import XCTest

/// Im Vollbild-Player muss OK die Steuerleiste einblenden, auch nachdem sie versteckt wurde (Menü blendet sie aus).
final class GuevenPlayerTVPlayerOK: XCTestCase {
    @MainActor
    func testSelectRevealsControlsAfterHide() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_PLAYER"] = "1"
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 15)
        let close = app.buttons["Schließen"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), "Player zeigt anfangs keine Steuerleiste")
        XCUIRemote.shared.press(.menu)             // Leiste ausblenden
        Thread.sleep(forTimeInterval: 2.0)
        XCTAssertFalse(close.exists, "Leiste ließ sich nicht ausblenden")
        for attempt in 1...3 {
            XCUIRemote.shared.press(.select)
            Thread.sleep(forTimeInterval: 1.5)
            if close.exists { return }
            XCTFail("OK Versuch \(attempt): Steuerleiste erscheint nicht")
        }
    }
}
