import XCTest

/// Gezielte Abläufe durch Bereiche, die der Zufalls-Crawler nur selten erreicht: Detailseiten, Dialoge, Einstellungszeilen,
/// Kategorien, Player (Controls, Seitenpanels, QuickZap, Zapping) mit langen Titeln und laufendem Mock-Stream.
/// Nach JEDER Taste: App läuft? + Layout-Messung. Bericht: /tmp/guevenshots/flows-report.txt
final class GuevenPlayerTVFlows: XCTestCase {
    private let outputDir = "/tmp/guevenshots"
    private var report: [String] = []
    private var failures = 0
    private var crashes = 0

    /// Kürzel: d=runter u=hoch l=links r=rechts k=OK m=Menü w=3 s warten
    private func keys(_ s: String) -> [Character] { s.split(separator: " ").compactMap { $0.first } }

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
    private func flow(_ name: String, tab: String? = nil, env: [String: String] = [:], _ sequence: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoDataStress"]
        app.launchEnvironment["UITEST_MOCK_BASE"] = "http://127.0.0.1:8099"
        if let tab { app.launchEnvironment["UITEST_INITIAL_TAB"] = tab }
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 15)
        Thread.sleep(forTimeInterval: env["UITEST_PLAYER"] == "1" ? 8 : 2.5)
        var states = Set<String>()
        var findings: [String] = []
        var trail: [String] = []
        func check(_ step: String) {
            guard let r = LayoutAuditKit.measure(app) else { return }
            states.insert(r.signature)
            let real = r.findings.filter { !$0.hasPrefix("RANDBAND") }
            if !real.isEmpty { findings.append("\(step): " + real.joined(separator: " ; ")) }
        }
        check("Start")
        let all = keys(sequence)
        for (i, c) in all.enumerated() {
            switch c {
            case "d": XCUIRemote.shared.press(.down)
            case "u": XCUIRemote.shared.press(.up)
            case "l": XCUIRemote.shared.press(.left)
            case "r": XCUIRemote.shared.press(.right)
            case "k": XCUIRemote.shared.press(.select)
            case "m": XCUIRemote.shared.press(.menu)
            case "w": Thread.sleep(forTimeInterval: 3)
            default: break
            }
            trail.append(String(c))
            Thread.sleep(forTimeInterval: 0.8)
            switch app.state {
            case .notRunning:
                crashes += 1
                report.append("ABSTURZ in \(name) nach Taste \(i + 1) (\(trail.suffix(10).joined(separator: " ")))")
                XCTFail("App beendet in \(name) nach \(trail.joined(separator: " "))")
                return
            case .runningBackground, .runningBackgroundSuspended:
                app.activate(); Thread.sleep(forTimeInterval: 1.5)
            default: break
            }
            check("Taste \(i + 1) [\(trail.suffix(6).joined(separator: " "))]")
            if i == all.count / 2 { shot("flow-\(name)-mitte") }
        }
        shot("flow-\(name)-ende")
        failures += findings.count
        report.append("== \(name): \(states.count) Zustände, \(findings.count) Befunde")
        report.append(contentsOf: findings.prefix(10).map { "   " + $0 })
        app.terminate()
    }

    @MainActor
    func testGuidedFlows() {
        // Kategorien in der Seitenleiste durchschalten
        flow("Live-Kategorien", tab: "Live-TV", "d d k d k d k d k d k d k d k d k d k")
        flow("Filme-Kategorien", tab: "Filme", "d d k d k d k d k d k")
        flow("Serien-Kategorien", tab: "Serien", "d d k d k d k d k d k")
        // Detailseiten: Film, Serie, Episoden
        flow("Film-Detail", tab: "Filme", "d d r k w d d r k w m m")
        flow("Serie-Detail", tab: "Serien", "d d r k w d d d k w d k w m m")
        // Suche mit Eingabe-Ansicht und Ergebnissen
        flow("Suche", tab: "Suche", "d k w d d d r r k m m")
        flow("Live-Suche", tab: "Live-TV", "d r u k w d d m")
        // Guide
        flow("Guide", tab: "Guide", "d d r r r d d r k w m d d d k w m")
        // Start (Karussells, Hero-Buttons)
        flow("Start", tab: "Start", "d r r d d r r d d d r k w m")
        // Dialoge
        flow("Dialog-Setup", env: ["UITEST_OPEN": "setup"], "d d k w m d d d k w m")
        flow("Dialog-Laender", env: ["UITEST_OPEN": "countries"], "d d d k d d k r d k m")
        flow("Dialog-QR", env: ["UITEST_OPEN": "qr"], "d d k w m")
        // Einstellungen: alle Seiten, Zeilen durchlaufen und anwählen
        for page in ["accounts", "playback", "content", "sport", "security", "look", "system"] {
            flow("Einstellungen-\(page)", tab: "Mehr", env: ["UITEST_SETTINGS_PAGE": page], "d k d d d d k m d d d d d k m d d d d d d d k m")
        }
        // Mehr-Unterseiten
        flow("Mehr-Zeilen", tab: "Mehr", "d d k m d d k m d d d k m d d d d k m d d d d d k m")
        // Player mit langem Titel und laufendem Mock-Stream
        let player = ["UITEST_PLAYER": "1", "UITEST_PLAYER_CHANNEL": "st-live-1"]
        flow("Player-Controls", env: player, "k w k w r r r r d d u u m")
        flow("Player-QuickZap", env: player, "l w d d d d u u k w")
        flow("Player-Zapping", env: player, "u w u w u w d w d w d w")
        flow("Player-Panels", env: player, "k d d d k w l r u u m m")
        flow("Player-lang-2", env: ["UITEST_PLAYER": "1", "UITEST_PLAYER_CHANNEL": "st-live-2"], "k w r r d d m l w d d m")

        let text = report.joined(separator: "\n") + "\nGESAMT: \(failures) Layout-Befunde, \(crashes) Abstürze"
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? text.write(toFile: "\(outputDir)/flows-report.txt", atomically: true, encoding: .utf8)
        print("== FLOWS ==\n" + text)
        XCTAssertEqual(crashes, 0, "Abstürze: \(crashes)")
        XCTAssertEqual(failures, 0, "Layout-Befunde: \(failures)\n\(text)")
    }
}
