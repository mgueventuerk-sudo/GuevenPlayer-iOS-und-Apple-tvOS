import XCTest

/// „Zurück" darf die App nie verlassen, solange man nicht auf „Start" ist und dort nicht zweimal gedrückt hat.
/// Ablauf je Fall: in die Tiefe navigieren, dann Menü drücken, bis der Hinweis „Zum Beenden nochmals Zurück drücken" erscheint.
/// Verlässt die App vorher den Vordergrund, ist das ein Fehler.
final class GuevenPlayerTVBackNavigation: XCTestCase {
    @MainActor
    private func check(_ name: String, tab: String, env: [String: String] = [:], _ keys: [XCUIRemote.Button]) {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_INITIAL_TAB"] = tab
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 15)
        Thread.sleep(forTimeInterval: 2.5)
        for key in keys {
            XCUIRemote.shared.press(key)
            Thread.sleep(forTimeInterval: 1.0)
        }
        let toast = app.staticTexts["Zum Beenden nochmals Zurück drücken"]
        for press in 1...12 {
            XCUIRemote.shared.press(.menu)
            Thread.sleep(forTimeInterval: 1.5)
            if toast.exists { app.terminate(); return }   // Ziel erreicht: erst jetzt greift das Schließen
            if app.state != .runningForeground {
                XCTFail("\(name): App wurde beim \(press). Zurück verlassen, bevor „Start“ + Hinweis erreicht war")
                return
            }
        }
        XCTFail("\(name): nach 12× Zurück weder Hinweis noch Ende – Zurück-Kette hängt")
        app.terminate()
    }

    @MainActor
    func testBackNeverLeavesAppBeforeStart() {
        check("Live-TV Wurzel", tab: "Live-TV", [])
        check("Live-TV Kategorie", tab: "Live-TV", [.down, .down, .select])
        check("Filme Detail", tab: "Filme", [.down, .down, .right, .select])
        check("Serien Detail", tab: "Serien", [.down, .down, .right, .select])
        check("Suche", tab: "Suche", [.down, .select])
        check("Guide", tab: "Guide", [.down, .right, .select])
        check("Mehr → Einstellungen", tab: "Mehr", [.down, .right, .right, .select])
        check("Mehr → Einstellungen → Unterseite", tab: "Mehr", env: ["UITEST_SETTINGS_PAGE": "content"], [.down, .right, .right, .select, .down, .down, .down, .select])
        check("Mehr → Sport", tab: "Mehr", [.down, .select])
        check("Mehr → Aufnahmen", tab: "Mehr", [.down, .right, .select])
        check("Start → Mehr Infos", tab: "Start", [.down, .select])
    }
}
