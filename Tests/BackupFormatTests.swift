import XCTest
import CryptoKit
import CommonCrypto
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

final class BackupFormatTests: XCTestCase {
    private func payload() -> BackupPayload {
        let account = PlaylistAccount(name: "Alt", type: .xtream, serverURL: "https://example.com", username: "alt-user")
        return BackupPayload(accounts: [account], settings: AppSettings(), favorites: ["f"], passwords: [:], progress: [:], exportedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// Baut eine Sicherung exakt so, wie sie GPIB1 (bis v1.8.9) geschrieben hat: 100.000 Runden, keine AAD.
    private func legacyBlob(password: String) throws -> Data {
        let plain = try JSONEncoder.gueven.encode(payload())
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        var derived = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.utf8)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                          [UInt8](salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 100_000, &derived, 32)
        XCTAssertEqual(status, Int32(kCCSuccess))
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: derived))
        return Data("GPIB1".utf8) + salt + (try XCTUnwrap(sealed.combined))
    }

    func testLegacyGPIB1BackupStillRestores() throws {
        let restored = try BackupCrypto.decrypt(try legacyBlob(password: "altes-kennwort"), password: "altes-kennwort")
        XCTAssertEqual(restored.accounts.first?.username, "alt-user")
        XCTAssertThrowsError(try BackupCrypto.decrypt(try legacyBlob(password: "richtig"), password: "falsch"))
    }

    func testNewBackupsUseGPIB2() throws {
        let blob = try BackupCrypto.encrypt(payload(), password: "neues-kennwort")
        XCTAssertEqual(blob.prefix(5), Data("GPIB2".utf8))
        XCTAssertEqual(try BackupCrypto.decrypt(blob, password: "neues-kennwort").favorites, ["f"])
        XCTAssertGreaterThanOrEqual(BackupCrypto.currentRounds, 600_000)
    }

    func testChangedMagicOfGPIB2IsRejected() throws {
        var blob = try BackupCrypto.encrypt(payload(), password: "neues-kennwort")
        blob.replaceSubrange(0..<5, with: Data("GPIB1".utf8))   // GPIB2 als GPIB1 ausgeben: andere Runden, keine AAD
        XCTAssertThrowsError(try BackupCrypto.decrypt(blob, password: "neues-kennwort"))
    }

    func testForeignDataIsRejected() {
        XCTAssertThrowsError(try BackupCrypto.decrypt(Data(repeating: 7, count: 200), password: "x"))
    }
}
