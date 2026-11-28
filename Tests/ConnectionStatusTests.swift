import XCTest
@testable import GuevenPlayer

final class ConnectionStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testLabelAndFull() {
        XCTAssertEqual(ConnectionStatus(active: 1, max: 1).label, "1/1")
        XCTAssertEqual(ConnectionStatus(active: 2, max: 0).label, "2/∞")
        XCTAssertTrue(ConnectionStatus(active: 1, max: 1).full)
        XCTAssertFalse(ConnectionStatus(active: 5, max: 0).full)
        XCTAssertEqual(ConnectionStatus(active: -3, max: 2).active, 0)
    }
    func testDescription() {
        XCTAssertEqual(ConnectionStatus(active: 0, max: 2).description, "Frei – 0 von 2 Verbindungen belegt")
        XCTAssertEqual(ConnectionStatus(active: 1, max: 1).description, "In Nutzung – 1 von 1 Verbindung belegt (voll)")
        XCTAssertEqual(ConnectionStatus(active: 1, max: 3).description, "In Nutzung – 1 von 3 Verbindungen belegt")
        XCTAssertEqual(ConnectionStatus(active: 1, max: 0).description, "1 Verbindung aktiv")
    }
    func testSubscriptionNotice() {
        func notice(_ delta: TimeInterval) -> ConnectionStatus.Notice? {
            ConnectionStatus(active: 0, max: 1, expiresAt: now.addingTimeInterval(delta)).subscriptionNotice(now: now)
        }
        XCTAssertEqual(notice(-10)?.expired, true)
        XCTAssertEqual(notice(3600)?.text, "Abo läuft heute ab")
        XCTAssertEqual(notice(86_400 * 1.5)?.text, "Abo läuft in 1 Tag ab")
        XCTAssertEqual(notice(86_400 * 3.5)?.text, "Abo läuft in 3 Tagen ab")
        XCTAssertEqual(notice(86_400 * 30)?.warning, false)
        XCTAssertNil(ConnectionStatus(active: 0, max: 1).subscriptionNotice(now: now))
    }
    func testAccessDeniedReason() {
        XCTAssertTrue(ConnectionStatus(active: 0, max: 1, expiresAt: now.addingTimeInterval(-1)).accessDeniedReason(now: now)!.contains("abgelaufen"))
        XCTAssertTrue(ConnectionStatus(active: 1, max: 1).accessDeniedReason(now: now)!.contains("einzige Verbindung"))
        XCTAssertTrue(ConnectionStatus(active: 2, max: 2).accessDeniedReason(now: now)!.contains("alle 2 Verbindungen"))
        XCTAssertTrue(ConnectionStatus(active: 1, max: 1).accessDeniedReason(now: now, usedHere: true)!.contains("noch nicht freigegeben"))
        XCTAssertNil(ConnectionStatus(active: 0, max: 2).accessDeniedReason(now: now))
    }
}
