import XCTest

/// Misst Layout-Fehler systemweit statt sie nach Foto zu flicken: lädt Stress-Daten (lange Namen, viele Gruppen),
/// geht jeden Hauptbereich samt Fokus-Schritten durch und prüft den Accessibility-Baum auf
/// (1) überlappende Blätter-Elemente, (2) Elemente außerhalb des Bildschirms, (3) ein Safe-Area-Randband.
/// Läuft nur mit `-only-testing:GuevenPlayerTVUITests/GuevenPlayerTVLayoutAudit`. Bericht: /tmp/guevenshots/layout-report.txt
final class GuevenPlayerTVLayoutAudit: XCTestCase {
    private let outputDir = "/tmp/guevenshots"
    private var report: [String] = []

    private struct Leaf { let type: String; let label: String; let frame: CGRect }

    private func collect(_ s: XCUIElementSnapshot, into out: inout [Leaf]) {
        let kids = s.children
        let interesting: [XCUIElement.ElementType] = [.staticText, .button, .image, .textField, .searchField, .switch, .cell]
        if kids.isEmpty, interesting.contains(s.elementType), s.frame.width > 1, s.frame.height > 1 {
            let label = s.label.isEmpty ? s.title : s.label
            out.append(Leaf(type: "\(s.elementType.rawValue)", label: label, frame: s.frame))
        }
        for k in kids { collect(k, into: &out) }
    }

    @MainActor
    private func audit(_ app: XCUIApplication, step: String) {
        guard let snap = try? app.snapshot() else { report.append("[\(step)] Snapshot fehlgeschlagen"); return }
        let screen = snap.frame
        var leaves: [Leaf] = []
        collect(snap, into: &leaves)
        var findings: [String] = []
        // Overscan-Rand: sichtbare Elemente dürfen nicht in die 60-pt-Seitenränder ragen (Scroll-Inhalt außerhalb des Bilds ignoriert).
        let margin: CGFloat = 60
        for l in leaves where !l.label.isEmpty {
            let visibleX = l.frame.maxX > screen.minX && l.frame.minX < screen.maxX
            let visibleY = l.frame.maxY > screen.minY && l.frame.minY < screen.maxY
            guard visibleX, visibleY else { continue }
            if l.frame.minX < screen.minX + margin - 1 || l.frame.maxX > screen.maxX - margin + 1 {
                findings.append("RANDBAND    \"\(l.label.prefix(40))\" \(l.frame.integral)")
            }
        }
        // Texte gegeneinander (nur beschriftete Blätter; Bild-/Hintergrundflächen ausgenommen)
        let texts = leaves.filter { !$0.label.isEmpty && ($0.type == "\(XCUIElement.ElementType.staticText.rawValue)" || $0.type == "\(XCUIElement.ElementType.button.rawValue)") }
        for i in 0..<texts.count {
            for j in (i + 1)..<texts.count {
                let a = texts[i], b = texts[j]
                // Suchleiste liegt bewusst mit Material-Hintergrund über scrollendem Inhalt (verdeckt, kein sichtbarer Konflikt).
                if a.label.hasSuffix("suchen") || b.label.hasSuffix("suchen") { continue }
                let inter = a.frame.intersection(b.frame)
                if inter.isNull || inter.isEmpty { continue }
                let smaller = min(a.frame.width * a.frame.height, b.frame.width * b.frame.height)
                if smaller > 0, inter.width * inter.height / smaller > 0.12, inter.width > 6, inter.height > 6 {
                    findings.append("ÜBERLAPPT   \"\(a.label.prefix(30))\" \(a.frame.integral)  ×  \"\(b.label.prefix(30))\" \(b.frame.integral)")
                }
            }
        }
        report.append("== \(step): \(leaves.count) Elemente, \(findings.count) Befunde")
        report.append(contentsOf: findings.prefix(40).map { "   " + $0 })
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
        scenario("Serien-Favoriten-leer", env: ["UITEST_INITIAL_TAB": "Serien"], keys: [.down, .left, .down, .select])
        scenario("Live-Zuletzt-leer", env: ["UITEST_INITIAL_TAB": "Live-TV"], keys: [.down, .left, .down, .down, .select])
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
