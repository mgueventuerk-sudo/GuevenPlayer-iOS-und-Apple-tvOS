import XCTest

/// Performance-Messung im Simulator (Mac-CPU, nicht Apple-TV-Hardware): Kaltstart mit 40.000 Sendern / 60.000 Filmen
/// und Scrollen in Live-TV. Ergebnis: Zeilen „measured [...]" im xcodebuild-Log, Werte nur relativ vergleichen.
final class GuevenPlayerTVPerformance: XCTestCase {
    @MainActor
    func testColdStartWithLargeLibrary() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoDataLarge"]
        app.launchEnvironment["UITEST_INITIAL_TAB"] = "Live-TV"
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 30)
            _ = app.staticTexts["Alle Sender"].waitForExistence(timeout: 60)
            app.terminate()
        }
    }

    @MainActor
    func testScrollingLargeChannelList() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-demoDataLarge"]
        app.launchEnvironment["UITEST_INITIAL_TAB"] = "Live-TV"
        app.launch()
        _ = app.staticTexts["Alle Sender"].waitForExistence(timeout: 60)
        let remote = XCUIRemote.shared
        remote.press(.down)
        remote.press(.right)
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            for _ in 0..<40 { remote.press(.down) }
            for _ in 0..<40 { remote.press(.up) }
        }
        XCTAssertEqual(app.state, .runningForeground)
        app.terminate()
    }
}
