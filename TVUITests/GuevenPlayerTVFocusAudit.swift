import XCTest

/// Fokus-Audit mit der Siri Remote: In jedem Hauptbereich muss nach jeder Pfeiltaste ein Element Fokus haben (kein Fokusverlust),
/// die App muss im Vordergrund bleiben, und der Fokus muss sich überhaupt bewegen lassen (keine Fokusfalle am Einstieg).
/// Ränder dürfen den Fokus legitim festhalten – geprüft wird daher nur über eine Rundreise in alle vier Richtungen.
final class GuevenPlayerTVFocusAudit: XCTestCase {
    private let tabs = ["Start", "Live-TV", "Guide", "Filme", "Serien", "Suche", "Mehr"]

    @MainActor
    private func focusedElement(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    }

    @MainActor
    private func launch(tab: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_INITIAL_TAB"] = tab
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 15)
        Thread.sleep(forTimeInterval: 2.5)
        return app
    }

    @MainActor
    func testFocusNeverGetsLostAndCanMoveInEveryTab() {
        for tab in tabs {
            let app = launch(tab: tab)
            var seenFrames = Set<String>()
            let route: [XCUIRemote.Button] = [.down, .down, .down, .right, .right, .right, .up, .left, .left, .down, .right, .down, .up, .up, .left]
            if focusedElement(app).exists { seenFrames.insert(NSCoder.string(for: focusedElement(app).frame)) }
            for (index, key) in route.enumerated() {
                XCUIRemote.shared.press(key)
                Thread.sleep(forTimeInterval: 0.6)
                XCTAssertEqual(app.state, .runningForeground, "\(tab): App verließ nach Taste \(index + 1) den Vordergrund")
                let focused = focusedElement(app)
                XCTAssertTrue(focused.waitForExistence(timeout: 3), "\(tab): nach Taste \(index + 1) (\(key.rawValue)) hat kein Element Fokus – Fokus verloren")
                if focused.exists { seenFrames.insert(NSCoder.string(for: focused.frame)) }
            }
            XCTAssertGreaterThanOrEqual(seenFrames.count, 2, "\(tab): Fokus ließ sich nicht bewegen – mögliche Fokusfalle")
            app.terminate()
        }
    }

    @MainActor
    func testFocusedElementIsAlwaysVisibleOnScreen() {
        for tab in tabs {
            let app = launch(tab: tab)
            let screen = app.frame
            for key in [XCUIRemote.Button.down, .down, .right, .down, .right, .up] {
                XCUIRemote.shared.press(key)
                Thread.sleep(forTimeInterval: 0.6)
                let focused = focusedElement(app)
                guard focused.waitForExistence(timeout: 3) else { XCTFail("\(tab): kein Fokus"); continue }
                let f = focused.frame
                let visible = f.intersection(screen)
                XCTAssertFalse(visible.isNull || visible.width < 20 || visible.height < 20, "\(tab): fokussiertes Element liegt außerhalb des Bildschirms (\(f))")
            }
            app.terminate()
        }
    }

    @MainActor
    func testRapidDirectionalInputDoesNotFreezeOrCrash() {
        for tab in ["Live-TV", "Filme", "Serien", "Guide"] {
            let app = launch(tab: tab)
            for _ in 0..<5 {
                for key in [XCUIRemote.Button.down, .down, .down, .down, .right, .right, .up, .up, .left] {
                    XCUIRemote.shared.press(key)       // bewusst ohne Pause: schnelles Wischen über 10-Foot-Listen
                }
            }
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertEqual(app.state, .runningForeground, "\(tab): App stürzte bei schnellem Navigieren ab")
            XCTAssertTrue(focusedElement(app).waitForExistence(timeout: 5), "\(tab): nach schnellem Navigieren kein Fokus")
            app.terminate()
        }
    }

    @MainActor
    func testPlayPauseOnMenusDoesNotLeaveApp() {
        for tab in ["Start", "Live-TV", "Filme"] {
            let app = launch(tab: tab)
            XCUIRemote.shared.press(.playPause)
            Thread.sleep(forTimeInterval: 1.0)
            XCTAssertEqual(app.state, .runningForeground, "\(tab): Play/Pause beendete die App")
            XCTAssertTrue(focusedElement(app).waitForExistence(timeout: 3), "\(tab): nach Play/Pause kein Fokus")
            app.terminate()
        }
    }
}
