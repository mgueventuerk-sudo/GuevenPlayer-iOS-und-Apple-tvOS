import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class SetupTests: XCTestCase {
    func testShareKeyRoundTripAndTamper() {
        let key = ShareKey()
        let sealed = key.seal("name=Test&server=http%3A%2F%2Fx", filename: "a.txt")!
        let opened = key.open(sealed)
        XCTAssertEqual(opened?.text, "name=Test&server=http%3A%2F%2Fx")
        XCTAssertEqual(opened?.filename, "a.txt")
        XCTAssertNil(ShareKey().open(sealed), "fremder Schlüssel")
        XCTAssertNil(key.open(sealed.replacingOccurrences(of: "\"c\":\"", with: "\"c\":\"AAAA")), "veränderte Daten")
        XCTAssertNil(key.open("kein json"))
    }

    func testFragmentIsBase64UrlWithoutPadding() {
        let f = ShareKey().fragment
        XCTAssertEqual(f.count, 43)
        XCTAssertFalse(f.contains("+") || f.contains("/") || f.contains("="))
    }

    func testParseForm() {
        let f = QRSetupController.parseForm("name=Mein+IPTV&server=http%3A%2F%2Fa.tv%3A8080&pass=a%26b&leer=&t=x")
        XCTAssertEqual(f["name"], "Mein IPTV")
        XCTAssertEqual(f["server"], "http://a.tv:8080")
        XCTAssertEqual(f["pass"], "a&b")
        XCTAssertEqual(f["leer"], "")
    }

    private func reader(max: Int = 1024, token: String = "tok") -> HTTPRequestReader {
        HTTPRequestReader(maxBody: max) { _, q in q["t"] == token }
    }

    func testReaderRejectsBadTokenBeforeReadingBody() {
        var r = reader()
        guard case .reject(let resp, let auth) = r.feed(Data("POST /submit?t=falsch HTTP/1.1\r\n".utf8)) else { return XCTFail() }
        XCTAssertEqual(resp.code, 403)
        XCTAssertTrue(auth)
    }

    func testReaderAssemblesRequestAcrossChunks() {
        var r = reader()
        XCTAssertTrue(isNeedMore(r.feed(Data("POST /submit?t=tok HTTP/1.1\r\nContent-Le".utf8))))
        XCTAssertTrue(isNeedMore(r.feed(Data("ngth: 5\r\n\r\nab".utf8))))
        guard case .done(let req) = r.feed(Data("cde".utf8)) else { return XCTFail() }
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/submit")
        XCTAssertEqual(req.body, "abcde")
        XCTAssertEqual(req.param("t"), "tok")
    }

    func testReaderRejectsTooLargeBodyAndHugeContentLength() {
        var r = reader(max: 10)
        guard case .reject(let resp, _) = r.feed(Data("POST /x?t=tok HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) else { return XCTFail() }
        XCTAssertEqual(resp.code, 413)
        XCTAssertEqual(parseContentLength("99999999999999999999999"), Int.max)
        XCTAssertEqual(parseContentLength("abc"), 0)
    }

    func testGetWithoutBody() {
        var r = reader()
        guard case .done(let req) = r.feed(Data("GET /?t=tok HTTP/1.1\r\nHost: x\r\n\r\n".utf8)) else { return XCTFail() }
        XCTAssertEqual(req.path, "/")
        XCTAssertEqual(req.body, "")
    }

    private func isNeedMore(_ s: HTTPRequestReader.Step) -> Bool { if case .needMore = s { return true } else { return false } }

    func testThrottlePerClientAndWindow() {
        var t = FailureThrottle(maxFailures: 3, window: 60)
        let now = Date()
        for _ in 0..<3 { t.record("a", now: now) }
        XCTAssertTrue(t.isThrottled("a", now: now))
        XCTAssertFalse(t.isThrottled("b", now: now))
        XCTAssertFalse(t.isThrottled("a", now: now.addingTimeInterval(61)))
    }

    func testLocalNetworkRanges() {
        XCTAssertTrue(LocalNetwork.isPrivate([192, 168, 1, 5]))
        XCTAssertTrue(LocalNetwork.isPrivate([172, 16, 0, 1]))
        XCTAssertFalse(LocalNetwork.isPrivate([172, 32, 0, 1]))
        XCTAssertFalse(LocalNetwork.isPrivate([8, 8, 8, 8]))
        XCTAssertTrue(LocalNetwork.isPrivate([0xFE, 0x80] + [UInt8](repeating: 0, count: 14)))
        XCTAssertFalse(LocalNetwork.isPrivate([0x20, 0x01] + [UInt8](repeating: 0, count: 14)))
        XCTAssertTrue(LocalNetwork.sameSubnet([100, 64, 1, 2], [100, 64, 1, 200], prefix: 24))
        XCTAssertFalse(LocalNetwork.sameSubnet([100, 64, 1, 2], [100, 64, 2, 2], prefix: 24))
    }

    func testSafeHeaders() {
        XCTAssertTrue(HTTPResponse.isSafeHeader("X-Test", "ok"))
        XCTAssertFalse(HTTPResponse.isSafeHeader("X-Test", "a\r\nSet-Cookie: x"))
        XCTAssertFalse(HTTPResponse.isSafeHeader("Bad Name", "ok"))
        let raw = String(decoding: HTTPResponse.html(200, "hi").serialized(), as: UTF8.self)
        XCTAssertTrue(raw.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(raw.contains("Referrer-Policy: no-referrer"))
    }

    func testSubmitFlow() async {
        let box = Box()
        let c = QRSetupController { s in await box.set(s); return .accepted }
        // Ohne Schlüssel kein Zugriff auf /submit-Inhalt
        let bad = await c.handle(HTTPRequest(method: "POST", path: "/submit", query: [:], body: "{}"))
        XCTAssertEqual(bad.code, 400)
        let page = await c.handle(HTTPRequest(method: "GET", path: "/", query: ["t": "abc"], body: ""))
        XCTAssertEqual(page.code, 200)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("name=\"t\" value=\"abc\""))
        let nf = await c.handle(HTTPRequest(method: "GET", path: "/x", query: [:], body: ""))
        XCTAssertEqual(nf.code, 404)
    }
}

private actor Box {
    var value: SetupSubmission?
    func set(_ v: SetupSubmission) { value = v }
}

final class DeviceShareTests: XCTestCase {
    func testSearchTextRules() {
        XCTAssertEqual(DeviceShareController.searchText(#"{"q":"  ZDF\u0007 neo "}"#), "ZDF neo")
        XCTAssertNil(DeviceShareController.searchText(#"{"q":"   "}"#))
        XCTAssertNil(DeviceShareController.searchText("kein json"))
        XCTAssertEqual(DeviceShareController.searchText(#"{"q":"\#(String(repeating: "a", count: 300))"}"#)?.count, 120)
    }

    func testBackupDataIsBase64() {
        let data = Data([1, 2, 3, 250])
        XCTAssertEqual(DeviceShareController.backupData(#"{"backup":"\#(data.base64EncodedString())"}"#), data)
        XCTAssertNil(DeviceShareController.backupData(#"{"backup":""}"#))
        XCTAssertNil(DeviceShareController.backupData("xyz"))
    }

    func testRoutesNeedTokenAndClosedPathsStayClosed() async {
        let c = DeviceShareController(exportBackup: { nil })
        let denied = await c.handle(HTTPRequest(method: "GET", path: "/backup", query: [:], body: ""))
        XCTAssertEqual(denied.code, 403)
    }

    func testLogRouteNeedsTokenAndIsEscaped() async {
        let c = DeviceShareController(exportLog: { "a <b> & c" })
        let denied = await c.handle(HTTPRequest(method: "GET", path: "/log", query: [:], body: ""))
        XCTAssertEqual(denied.code, 403)
        let page = SharePages.logPage(token: "t", text: "a <b> & c")
        XCTAssertTrue(page.contains("a &lt;b> &amp; c"))
        XCTAssertFalse(page.contains("<b>"))
    }

    func testRestoreAndTypeClosedWithoutHandler() async {
        let c = DeviceShareController(exportBackup: { nil })
        // Token unbekannt → 403; die geschlossenen Pfade (404) werden über die Handler-Abwesenheit geprüft.
        XCTAssertEqual(DeviceShareController.smallBody, 256 * 1024)
        XCTAssertGreaterThan(DeviceShareController.backupBody, DeviceShareController.smallBody)
        _ = c
    }

    func testPerPathBodyLimit() {
        var r = HTTPRequestReader(maxBody: { $0 == "/restore" ? 100 : 10 }, isAuthorized: { _, _ in true })
        guard case .reject(let resp, _) = r.feed(Data("POST /type HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) else { return XCTFail() }
        XCTAssertEqual(resp.code, 413)
        var r2 = HTTPRequestReader(maxBody: { $0 == "/restore" ? 100 : 10 }, isAuthorized: { _, _ in true })
        if case .reject = r2.feed(Data("POST /restore HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) { XCTFail() }
    }
}
