import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class UserSmartGroupTests: XCTestCase {
    func testParseTermsSplitsDedupesAndCaps() {
        XCTAssertEqual(UserSmartGroup.parseTerms("Sport; sport , a, Eurosport"), ["sport", "eurosport"])
        XCTAssertEqual(UserSmartGroup.parseTerms("aa,bb,cc,dd,ee,ff,gg,hh,ii,jj").count, UserSmartGroup.maxTerms)
    }

    func testValidityNeedsNameAndCondition() {
        XCTAssertFalse(UserSmartGroup(name: "X", terms: [], uhdOnly: false, favoritesOnly: false).isValid)
        XCTAssertFalse(UserSmartGroup(name: " ", terms: ["ab"], uhdOnly: false, favoritesOnly: false).isValid)
        XCTAssertTrue(UserSmartGroup(name: "X", terms: [], uhdOnly: true, favoritesOnly: false).isValid)
    }

    func testMatching() {
        let g = UserSmartGroup(name: "Sport 4K", terms: ["sport"], uhdOnly: true, favoritesOnly: false)
        XCTAssertTrue(g.matches(name: "DE: Sky Sport 1 4K", badges: ["4K"], favorite: false))
        XCTAssertFalse(g.matches(name: "DE: Sky Sport 1 HD", badges: ["HD"], favorite: false))
        XCTAssertFalse(g.matches(name: "DE: Das Erste 4K", badges: ["4K"], favorite: false))
        let fav = UserSmartGroup(name: "F", terms: [], uhdOnly: false, favoritesOnly: true)
        XCTAssertTrue(fav.matches(name: "irgendwas", badges: [], favorite: true))
        XCTAssertFalse(fav.matches(name: "irgendwas", badges: [], favorite: false))
    }

    func testDescribe() {
        let g = UserSmartGroup(name: "S", terms: ["sport", "liga"], uhdOnly: true, favoritesOnly: true)
        XCTAssertEqual(g.describe(), "Name enthält „sport“ oder „liga“ · nur 4K · nur Favoriten")
    }

    func testPersistenceRoundTripAndCap() {
        let d = UserDefaults(suiteName: "UserSmartGroupTests")!
        d.removePersistentDomain(forName: "UserSmartGroupTests")
        let store = UserSmartGroupStore(defaults: d)
        let groups = (0..<15).map { UserSmartGroup(name: "G\($0)", terms: ["ab"], uhdOnly: $0 % 2 == 0, favoritesOnly: false) }
        store.save(groups)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, UserSmartGroup.maxGroups)
        XCTAssertEqual(loaded.first, groups.first)
    }
}
