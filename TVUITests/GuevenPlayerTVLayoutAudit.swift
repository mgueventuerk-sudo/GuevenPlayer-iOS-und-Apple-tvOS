import XCTest

/// Misst Layout-Fehler systemweit statt sie nach Foto zu flicken: lädt Stress-Daten (lange Namen, viele Gruppen),
/// geht jeden Hauptbereich samt Fokus-Schritten durch und prüft den Accessibility-Baum auf
/// (1) überlappende Blätter-Elemente, (2) Elemente außerhalb des Bildschirms, (3) ein Safe-Area-Randband.
/// Läuft nur mit `-only-testing:GuevenPlayerTVUITests/GuevenPlayerTVLayoutAudit`. Bericht: /tmp/guevenshots/layout-report.txt
final class GuevenPlayerTVLayoutAudit: XCTestCase {
    private let outputDir = "/tmp/guevenshots"
    private var report: [String] = []

    @MainActor
    private func audit(_ app: XCUIApplication, step: String) {
        guard let result = LayoutAuditKit.measure(app) else { report.append("[\(step)] Snapshot fehlgeschlagen"); return }
        report.append("== \(step): \(result.elements) Elemente, \(result.findings.count) Befunde")
        report.append(contentsOf: result.findings.prefix(40).map { "   " + $0 })
    }

    @MainActor
    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "\(outputDir)/\(name).png"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testStressLayoutAllTabs() {
        let remote = XCUIRemote.shared
        let moves: [(String, XCUIRemote.Button)] = [("Start", .down), ("runter", .down), ("rechts", .right), ("runter-2", .down), ("rechts-2", .right), ("links", .left)]
        for tab in ["Start", "Live-TV", "Guide", "Filme", "Serien", "Suche", "Mehr"] {
            let app = XCUIApplication()
            app.launchArguments = ["-demoData", "-demoDataStress"]
            app.launchEnvironment["UITEST_INITIAL_TAB"] = tab
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 10)
            Thread.sleep(forTimeInterval: 2.5)
            audit(app, step: "\(tab) / Start")
            shot("audit-\(tab)-0")
            for (index, move) in moves.enumerated() {
                remote.press(move.1)
                Thread.sleep(forTimeInterval: 0.8)
                audit(app, step: "\(tab) / \(move.0)")
                if index == 2 || index == 4 || index == 5 { shot("audit-\(tab)-\(index)") }
            }
            app.terminate()
        }
        let text = report.joined(separator: "\n")
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? text.write(toFile: "\(outputDir)/layout-report.txt", atomically: true, encoding: .utf8)
        let att = XCTAttachment(string: text)
        att.name = "layout-report"
        att.lifetime = .keepAlways
        add(att)
        print(text)
        let total = report.filter { $0.hasPrefix("   ") && !$0.contains("RANDBAND") }.count
        XCTAssertEqual(total, 0, "Layout-Befunde: \(total)\n\(text)")
    }

    /// Weitere Szenarien: Leer-Zustände, Einstellungsseiten, Player-Overlays mit langen Titeln.
    @MainActor
    private func scenario(_ name: String, env: [String: String], keys: [XCUIRemote.Button]) {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoDataStress"]
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 10)
        Thread.sleep(forTimeInterval: 2.5)
        audit(app, step: "\(name) / Start")
        for (i, key) in keys.enumerated() {
            XCUIRemote.shared.press(key)
            Thread.sleep(forTimeInterval: 0.9)
            audit(app, step: "\(name) / Taste \(i + 1)")
        }
        shot("audit-szenario-\(name)")
        app.terminate()
    }

    @MainActor
    func testScenarios() {
        scenario("Serien-Favoriten-leer", env: ["UITEST_INITIAL_TAB": "Serien"], keys: [.down, .select])
        scenario("Live-Zuletzt-leer", env: ["UITEST_INITIAL_TAB": "Live-TV"], keys: [.down, .down, .select])
        scenario("Live-Suche", env: ["UITEST_INITIAL_TAB": "Live-TV"], keys: [.down, .right, .up, .select])
        for page in ["accounts", "playback", "content", "sport", "security", "look", "system"] {
            scenario("Einstellungen-\(page)", env: ["UITEST_INITIAL_TAB": "Mehr", "UITEST_SETTINGS_PAGE": page], keys: [.down, .select, .down, .down, .down])
        }
        scenario("Player-Controls-lang", env: ["UITEST_PLAYER": "1", "UITEST_PLAYER_CHANNEL": "st-live-1"], keys: [.select, .right, .right])
        scenario("Player-QuickZap-lang", env: ["UITEST_PLAYER": "1", "UITEST_PLAYER_CHANNEL": "st-live-1"], keys: [.left, .down, .down])
        let text = report.joined(separator: "\n")
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? text.write(toFile: "\(outputDir)/layout-report-szenarien.txt", atomically: true, encoding: .utf8)
        let att = XCTAttachment(string: text)
        att.name = "layout-report-szenarien"
        att.lifetime = .keepAlways
        add(att)
        print(text)
        let total = report.filter { $0.hasPrefix("   ") && !$0.contains("RANDBAND") }.count
        XCTAssertEqual(total, 0, "Layout-Befunde: \(total)\n\(text)")
    }
}
