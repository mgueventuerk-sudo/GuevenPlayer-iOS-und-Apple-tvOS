import Foundation

/// Kopierschutz-Angaben aus M3U (`#KODIPROP:inputstream.adaptive.license_*`). Sie reisen als reservierte Pseudo-Header
/// in `Channel.headers` (kein Modellwechsel) und werden vor dem Start wieder entfernt – sie gehen nie ins Netz.
enum DRMInfo: Equatable {
    case clearKey(hex: String)       // "kid:key[,kid:key]" in Hex – von ffmpeg/mpv entschlüsselbar
    case unsupported(String)         // z. B. Widevine/PlayReady – auf Apple TV nicht abspielbar
}

enum DRMProps {
    static let typeKey = "X-GP-DRM-Type"
    static let keyKey = "X-GP-DRM-Key"
    /// Nur für die mpv-Engine bestimmt (aus dem Schlüssel abgeleitet).
    static let clearKeyHeader = "X-GP-ClearKey"
    static let reservedKeys: Set<String> = [typeKey.lowercased(), keyKey.lowercased(), clearKeyHeader.lowercased()]

    /// Liest eine `#KODIPROP:`-Zeile (ohne Präfix) und legt relevante Werte in die Header.
    static func apply(kodiProp line: String, to headers: inout [String: String]) {
        guard let eq = line.firstIndex(of: "=") else { return }
        let name = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
        let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        switch name {
        case "inputstream.adaptive.license_type": M3UParser.putHeader(&headers, typeKey, value.lowercased())
        case "inputstream.adaptive.license_key": M3UParser.putHeader(&headers, keyKey, value)
        default: break
        }
    }

    /// Entfernt alle Pseudo-Header und liefert die DRM-Angabe (nil = unverschlüsselt).
    static func extract(from headers: inout [String: String]) -> DRMInfo? {
        let type = headers.first { $0.key.lowercased() == typeKey.lowercased() }?.value
        let key = headers.first { $0.key.lowercased() == keyKey.lowercased() }?.value
        headers = headers.filter { !reservedKeys.contains($0.key.lowercased()) }
        guard let type, !type.isEmpty else { return nil }
        let clear = ["clearkey", "org.w3.clearkey", "com.widevine.alpha.clearkey"]
        guard clear.contains(type) else {
            let label = type.contains("widevine") ? "Widevine" : (type.contains("playready") ? "PlayReady" : type)
            return .unsupported(label)
        }
        guard let key, let hex = clearKeyHex(key) else { return .unsupported("ClearKey ohne lesbaren Schlüssel") }
        return .clearKey(hex: hex)
    }

    /// Akzeptiert `kid:key` (je 32 Hex, mehrere per Komma) oder JSON `{"keys":[{"kty":"oct","k":"<b64url>","kid":"<b64url>"}]}`.
    /// Lizenz-URLs werden nicht geholt (nil).
    static func clearKeyHex(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") {
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let keys = object["keys"] as? [[String: Any]] else { return nil }
            let pairs = keys.compactMap { entry -> String? in
                guard let k = (entry["k"] as? String).flatMap(base64URLHex), let kid = (entry["kid"] as? String).flatMap(base64URLHex) else { return nil }
                return "\(kid):\(k)"
            }
            return pairs.isEmpty ? nil : pairs.joined(separator: ",")
        }
        let pairs = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !pairs.isEmpty, pairs.count <= 8 else { return nil }
        for pair in pairs {
            let parts = pair.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.count == 32 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        }
        return pairs.map { $0.lowercased() }.joined(separator: ",")
    }

    private static func base64URLHex(_ value: String) -> String? {
        var b64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), data.count == 16 else { return nil }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    static func unsupportedMessage(_ what: String) -> String {
        "Dieser Sender ist verschlüsselt (\(what)). Apple TV erlaubt Drittanbieter-Apps kein Widevine oder PlayReady – er kann hier nicht abgespielt werden."
    }
}
