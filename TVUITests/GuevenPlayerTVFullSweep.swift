import XCTest

/// Vollständiger Durchlauf (Crawler): läuft pro Bereich mit festem Zufallsstart (reproduzierbar) per Fernbedienung
/// durch die App, wählt Elemente aus, geht zurück, startet Streams (Mock-Server) und prüft nach JEDEM Schritt
/// (1) App läuft (Absturz = Fehler), (2) Layout (Überlappung), (3) zählt besuchte Bildschirme (Abdeckung).
/// Schritte pro Bereich: Umgebungsvariable SWEEP_STEPS (Standard 60). Bericht: /tmp/guevenshots/sweep-report.txt
final class GuevenPlayerTVFullSweep: XCTestCase {
    private let outputDir = "/tmp/guevenshots"

    /// Deterministischer Zufall (SplitMix64), damit ein Fehler mit derselben Startzahl wieder auftritt.
    private struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
    }

    private func name(_ key: XCUIRemote.Button) -> String {
        switch key {
        case .up: return "hoch"; case .down: return "runter"; case .left: return "links"; case .right: return "rechts"
        case .select: return "OK"; case .menu: return "Menü"; default: return "?"
        }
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
    func testSweepAllAreas() {
        let steps = Int(ProcessInfo.processInfo.environment["SWEEP_STEPS"] ?? "") ?? 60
        // Gewichtung: viel Navigation, regelmäßig OK, selten Menü (zurück).
        let keys: [XCUIRemote.Button] = [.down, .down, .down, .right, .right, .left, .up, .up, .select, .select, .menu]
        var out: [String] = ["Schritte je Bereich: \(steps)"]
        var allSignatures = Set<String>()
        var totalFindings = 0
        var crashes = 0

        let areas = ["Start", "Live-TV", "Guide", "Filme", "Serien", "Suche", "Mehr"]
        for (areaIndex, area) in areas.enumerated() {
            var rng = RNG(state: UInt64(1000 + areaIndex))
            let app = XCUIApplication()
            app.launchArguments = ["-demoData", "-demoDataStress"]
            app.launchEnvironment["UITEST_INITIAL_TAB"] = area
            app.launchEnvironment["UITEST_MOCK_BASE"] = "http://127.0.0.1:8099"
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 15)
            Thread.sleep(forTimeInterval: 2)
            var areaSignatures = Set<String>()
            var areaFindings: [String] = []
            var trail: [String] = []
            var menuStreak = 0
            for step in 0..<steps {
                var key = rng.pick(keys)
                if key == .menu { menuStreak += 1 } else { menuStreak = 0 }
                if menuStreak > 1 { key = .down; menuStreak = 0 }   // nie zweimal Menü hintereinander (würde die App verlassen)
                XCUIRemote.shared.press(key)
                trail.append(name(key))
                Thread.sleep(forTimeInterval: 0.7)

                switch app.state {
                case .notRunning:
                    crashes += 1
                    out.append("ABSTURZ in \(area) nach Schritt \(step): letzte Tasten = \(trail.suffix(12).joined(separator: ", "))")
                    XCTFail("App beendet in \(area) nach Schritt \(step): \(trail.suffix(12).joined(separator: ", "))")
                    app.launch()
                    trail.removeAll()
                    continue
                case .runningBackground, .runningBackgroundSuspended:
                    app.activate()   // Menü auf der Wurzel verlässt die App: kein Absturz
                    Thread.sleep(forTimeInterval: 1.5)
                default: break
                }

                guard let result = LayoutAuditKit.measure(app) else { continue }
                areaSignatures.insert(result.signature)
                let real = result.findings.filter { !$0.hasPrefix("RANDBAND") }
                if !real.isEmpty {
                    areaFindings.append("Schritt \(step) (\(trail.suffix(6).joined(separator: ", "))): " + real.joined(separator: " ; "))
                    if areaFindings.count <= 3 { shot("sweep-\(area)-befund-\(step)") }
                }
            }
            shot("sweep-\(area)-ende")
            allSignatures.formUnion(areaSignatures)
            totalFindings += areaFindings.count
            out.append("== \(area): \(areaSignatures.count) verschiedene Bildschirmzustände, \(areaFindings.count) Layout-Befunde")
            out.append(contentsOf: areaFindings.prefix(15).map { "   " + $0 })
            app.terminate()
        }
        out.append("GESAMT: \(allSignatures.count) Bildschirmzustände, \(totalFindings) Layout-Befunde, \(crashes) Abstürze")
        let text = out.joined(separator: "\n")
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        try? text.write(toFile: "\(outputDir)/sweep-report.txt", atomically: true, encoding: .utf8)
        print("== SWEEP ==\n" + text)
        XCTAssertEqual(crashes, 0, "Abstürze: \(crashes)")
        XCTAssertEqual(totalFindings, 0, "Layout-Befunde: \(totalFindings)\n\(text)")
    }
}
