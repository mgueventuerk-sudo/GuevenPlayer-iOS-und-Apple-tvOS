import XCTest
@testable import GuevenPlayerTV

final class DRMAndXZTests: XCTestCase {
    private let kid = "0123456789abcdef0123456789abcdef"
    private let clearValue = "fedcba9876543210fedcba9876543210"

    private func entries(_ text: String) throws -> [M3uEntry] {
        var out: [M3uEntry] = []
        try M3UParser.parse(data: Data(text.utf8)) { out.append($0) }
        return out
    }

    func testKodiPropClearKeyIsParsedIntoPseudoHeaders() throws {
        let m3u = "#EXTM3U\n#EXTINF:-1,Sender\n#KODIPROP:inputstream.adaptive.license_type=clearkey\n#KODIPROP:inputstream.adaptive.license_key=\(kid):\(clearValue)\nhttp://h/a.mpd\n"
        let e = try entries(m3u)
        XCTAssertEqual(e.count, 1)
        var headers = e[0].headers
        XCTAssertEqual(DRMProps.extract(from: &headers), .clearKey(hex: "\(kid):\(clearValue)"))
        XCTAssertTrue(headers.isEmpty, "Pseudo-Header dürfen nie ins Netz")
    }

    func testWidevineIsUnsupportedAndStripped() throws {
        var h = ["X-GP-DRM-Type": "com.widevine.alpha", "X-GP-DRM-Key": "https://lic/x", "User-Agent": "UA"]
        XCTAssertEqual(DRMProps.extract(from: &h), .unsupported("Widevine"))
        XCTAssertEqual(h, ["User-Agent": "UA"])
    }

    func testPlayReadyIsUnsupported() {
        var h = ["X-GP-DRM-Type": "com.microsoft.playready"]
        XCTAssertEqual(DRMProps.extract(from: &h), .unsupported("PlayReady"))
    }

    func testNoDRMReturnsNilAndKeepsHeaders() {
        var h = ["Referer": "http://x"]
        XCTAssertNil(DRMProps.extract(from: &h))
        XCTAssertEqual(h, ["Referer": "http://x"])
    }

    func testClearKeyHexRejectsBadInput() {
        XCTAssertNil(DRMProps.clearKeyHex("https://license.example/key"))
        XCTAssertNil(DRMProps.clearKeyHex("abc:def"))
        XCTAssertNil(DRMProps.clearKeyHex("\(kid):\(clearValue):extra"))
        XCTAssertNil(DRMProps.clearKeyHex(""))
        XCTAssertNil(DRMProps.clearKeyHex("{\"keys\":[]}"))
        XCTAssertNil(DRMProps.clearKeyHex("{kaputt"))
    }

    func testClearKeyWithoutReadableKeyIsUnsupported() {
        var h = ["X-GP-DRM-Type": "clearkey", "X-GP-DRM-Key": "https://license.example/key"]
        guard case .unsupported? = DRMProps.extract(from: &h) else { return XCTFail("erwartet unsupported") }
    }

    func testClearKeyJSONBase64URL() {
        // kid 00..0f, key 10..1f (base64url ohne Padding)
        let kidB64 = "AAECAwQFBgcICQoLDA0ODw"
        let kB64 = "EBESExQVFhcYGRobHB0eHw"
        let json = "{\"keys\":[{\"kty\":\"oct\",\"kid\":\"\(kidB64)\",\"k\":\"\(kB64)\"}]}"
        XCTAssertEqual(DRMProps.clearKeyHex(json), "000102030405060708090a0b0c0d0e0f:101112131415161718191a1b1c1d1e1f")
    }

    func testClearKeyUppercaseHexIsNormalized() {
        XCTAssertEqual(DRMProps.clearKeyHex("\(kid.uppercased()):\(clearValue.uppercased())"), "\(kid):\(clearValue)")
    }

    func testXZFileDecompressesToXMLTV() throws {
        let b64 = "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4ABHADtdAB4dCsPg978Q0cMd0om+3sQquHnAy8dOKsvTM8pCj4qBXckP3dBOSVIEV3K6ZAoZfX4AwmRmQ0SfXAAAAADvdsPqYWHGIAABV0gat3utH7bzfQEAAAAABFla"
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xz")
        try Data(base64Encoded: b64)!.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let output = try GzipDecoder.decompressFileIfNeeded(input)
        defer { if output != input { try? FileManager.default.removeItem(at: output) } }
        XCTAssertNotEqual(output, input)
        XCTAssertTrue(try String(contentsOf: output).contains("<display-name>XZ Test</display-name>"))
    }

    func testTruncatedXZThrows() throws {
        let b64 = "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4ABHADtdAB4dCsPg978Q0cMd0om+3sQquHnAy8dOKsvTM8pCj4qBXckP3dBOSVIEV3K6ZAoZfX4A"
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xz")
        try Data(base64Encoded: b64 + "==")!.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        XCTAssertThrowsError(try GzipDecoder.decompressFileIfNeeded(input))
    }

    func testXZOutputLimitThrows() throws {
        let b64 = "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4ABHADtdAB4dCsPg978Q0cMd0om+3sQquHnAy8dOKsvTM8pCj4qBXckP3dBOSVIEV3K6ZAoZfX4AwmRmQ0SfXAAAAADvdsPqYWHGIAABV0gat3utH7bzfQEAAAAABFla"
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xz")
        try Data(base64Encoded: b64)!.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        XCTAssertThrowsError(try GzipDecoder.decompressFileIfNeeded(input, maxOutputSize: 10))
    }

    func testPlainFileIsReturnedUnchanged() throws {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xml")
        try Data("<tv/>".utf8).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        XCTAssertEqual(try GzipDecoder.decompressFileIfNeeded(input), input)
    }
}
