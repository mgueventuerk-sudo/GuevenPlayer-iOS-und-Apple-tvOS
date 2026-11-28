import CryptoKit
import Foundation

/// Übertragung vom Handy (Zugangsdaten): Der Browser verschlüsselt mit ChaCha20-Poly1305 (siehe `SealScript`), der
/// Schlüssel steht nur im QR-Code (#k=…, das Fragment schickt der Browser nie mit). Port von core/security/ShareKey.kt.
struct ShareKey: Sendable {
    static let keyBytes = 32
    private let key: SymmetricKey

    init() { key = SymmetricKey(size: .bits256) }

    init?(raw: Data) {
        guard raw.count == Self.keyBytes else { return nil }
        key = SymmetricKey(data: raw)
    }

    /// Base64url ohne Auffüllung – für das URL-Fragment.
    var fragment: String {
        key.withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// {"n": Nonce, "c": Geheimtext + Prüfwert, "f": Dateiname} → Klartext und Dateiname; nil bei falschem Format oder veränderten Daten.
    func open(_ body: String) -> (text: String, filename: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let n = obj["n"] as? String, let c = obj["c"] as? String,
              let nonceData = Data(base64Encoded: n), let sealed = Data(base64Encoded: c), sealed.count >= 16,
              let nonce = try? ChaChaPoly.Nonce(data: nonceData),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)),
              let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        let name = (obj["f"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return (String(decoding: plain, as: UTF8.self), name)
    }

    /// Gegenstück zu `open` (Tests und Gegenprobe zum JavaScript im Browser).
    func seal(_ text: String, filename: String? = nil) -> String? {
        guard let box = try? ChaChaPoly.seal(Data(text.utf8), using: key) else { return nil }
        var obj: [String: Any] = ["n": Data(box.nonce).base64EncodedString(), "c": (box.ciphertext + box.tag).base64EncodedString()]
        if let filename { obj["f"] = filename }
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
