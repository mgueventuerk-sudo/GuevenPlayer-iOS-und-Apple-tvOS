import XCTest

/// Stream-Simulation: Sender mit Fehlerbildern (404, leer, Müll, träge, wechselhaft) und ein echter HLS-Stream.
/// Prüft Robustheit: App bleibt im Vordergrund, reagiert auf Zapping-Sturm und Menü, kein Absturz.
/// Läuft nur im Job stream-sim (Mock-Server auf 127.0.0.1:8099). `-only-testing:GuevenPlayerTVUITests/GuevenPlayerTVStreamSim`
final class GuevenPlayerTVStreamSim: XCTestCase {
    private let outputDir = "/tmp/guevenshots"
    private var lines: [String] = []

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
    private func play(_ channelID: String, hold: TimeInterval) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launchEnvironment["UITEST_PLAYER"] = "1"
        app.launchEnvironment["UITEST_PLAYER_CHANNEL"] = channelID
        app.launchEnvironment["UITEST_MOCK_BASE"] = "http://127.0.0.1:8099"
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 15)
        Thread.sleep(forTimeInterval: hold)
        return app
    }

    @MainActor
    func testStreamFailureModesKeepAppAlive() {
        let remote = XCUIRemote.shared
        for (id, hold) in [("mock-ok", 12.0), ("mock-404", 8.0), ("mock-empty", 8.0), ("mock-garbage", 8.0), ("mock-flap", 10.0), ("mock-slow", 10.0)] {
            let app = play(id, hold: hold)
            let alive1 = app.state == .runningForeground
            shot("stream-\(id)")
            // Zapping-Sturm: schnell rauf/runter, dann Menü
            for _ in 0..<12 { remote.press(.down); Thread.sleep(forTimeInterval: 0.25) }
            for _ in 0..<12 { remote.press(.up); Thread.sleep(forTimeInterval: 0.25) }
            Thread.sleep(forTimeInterval: 1.5)
            let alive2 = app.state == .runningForeground
            shot("stream-\(id)-nach-zapping")
            remote.press(.menu)
            Thread.sleep(forTimeInterval: 1)
            let alive3 = app.state == .runningForeground
            lines.append("\(id): vorher=\(alive1) nachZapping=\(alive2) nachMenü=\(alive3)")
            XCTAssertTrue(alive1 && alive2, "App nicht im Vordergrund bei \(id)")
            app.terminate()
        }
        let text = lines.joined(separator: "\n")
        try? text.write(toFile: "\(outputDir)/stream-report.txt", atomically: true, encoding: .utf8)
        print("== STREAM-SIM ==\n" + text)
    }
}
