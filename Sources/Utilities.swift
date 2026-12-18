import os
import Foundation
import Security
import CryptoKit
import CommonCrypto
import zlib

enum KeychainStore {
    // Zweitkopie im App-Container: Wird die App neu installiert/neu signiert (unsigniertes IPA), bleiben Zugänge im Container,
    // aber der Schlüsselbund ist für die neue Signatur leer – dann kam „Passwort fehlt“. Der Container bleibt für andere Apps unlesbar.
    private static let fallbackLock = NSLock()
    /// tvOS erlaubt keinen dauerhaften Application-Support-Ordner: Die App legt dort alles (Zugänge, Listen) im selben Ordner ab wie
    /// `guevenPersistedStorageFolder()`. Die Container-Kopie gehört dorthin, sonst wird sie nie geschrieben oder gelesen.
    private static var fallbackURL: URL? {
        let dir = guevenPersistedStorageFolder()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("credentials.fallback")
    }

    @discardableResult
    private static func fallbackUpdate(_ change: (inout [String: String]) -> Void) -> Bool {
        fallbackLock.lock(); defer { fallbackLock.unlock() }
        guard var url = fallbackURL else { return false }
        var map = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        change(&map)
        guard let data = try? JSONEncoder().encode(map) else { return false }
        do { try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } catch { return false }
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return true
    }

    private static func fallbackGet(_ key: String) -> String? {
        fallbackLock.lock(); defer { fallbackLock.unlock() }
        guard let url = fallbackURL, let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return map[key]
    }

    @discardableResult
    static func set(_ value: String, key: String) -> OSStatus {
        let fallbackSaved = fallbackUpdate { $0[key] = value }
        let status = setKeychain(value, key: key)
        if status != errSecSuccess { AppLog.shared.log("Schlüsselbund", "Schreiben fehlgeschlagen (OSStatus \(status)), Container-Kopie: \(fallbackSaved ? "ok" : "fehlgeschlagen")") }
        // Lesbar bleibt das Passwort, wenn eine der beiden Ablagen es hält (`get` liest beide).
        return fallbackSaved ? errSecSuccess : status
    }

    @discardableResult
    private static func setKeychain(_ value: String, key: String) -> OSStatus {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        // Erst aktualisieren (atomar): Delete+Add ließ parallele Leser kurz ein „fehlendes“ Passwort sehen.
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return updated }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        if let value = getKeychain(key), !value.isEmpty { return value }
        guard let saved = fallbackGet(key), !saved.isEmpty else {
            if key.hasPrefix("account.") { logMissing(key) }
            return nil
        }
        if setKeychain(saved, key: key) == errSecSuccess { AppLog.shared.log("Schlüsselbund", "Passwort aus App-Container wiederhergestellt") }
        return saved
    }

    nonisolated(unsafe) private static var loggedMissing = Set<String>()  // nur unter fallbackLock
    /// Einmal je Schlüssel: warum fehlt das Passwort? (Schlüsselbund-Status, Container-Datei vorhanden, Schlüssel darin)
    private static func logMissing(_ key: String) {
        fallbackLock.lock(); defer { fallbackLock.unlock() }
        guard loggedMissing.insert(key).inserted else { return }
        let file = fallbackURL
        let exists = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let map = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        AppLog.shared.log("Schlüsselbund", "Passwort fehlt: Container-Datei \(exists ? "vorhanden" : "fehlt"), \(map?.count ?? 0) Einträge, Schlüssel darin: \(map?[key] != nil ? "ja" : "nein")")
    }

    private static func getKeychain(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess && status != errSecItemNotFound {
            // Vorübergehend gesperrt/unerreichbar (z. B. kurz nach dem Start): einmal kurz warten und wiederholen.
            Thread.sleep(forTimeInterval: 0.15)
            status = SecItemCopyMatching(query as CFDictionary, &result)
            if status != errSecSuccess {
                AppLog.shared.log("Schlüsselbund", "Lesen fehlgeschlagen (OSStatus \(status)) für \(key.hasPrefix("account.") ? "Zugang" : key)")
            }
        }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        fallbackUpdate { $0[key] = nil }
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ] as CFDictionary)
    }
}

enum PINHasher {
    static func hash(_ pin: String, salt: Data? = nil) -> String? {
        let actualSalt = salt ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        var derived = Data(repeating: 0, count: 32)
        var status = Int32(kCCSuccess)
        let pinData = Data(pin.utf8)
        derived.withUnsafeMutableBytes { output in
            pinData.withUnsafeBytes { input in
                actualSalt.withUnsafeBytes { saltBytes in
                    status = CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        input.baseAddress?.assumingMemoryBound(to: Int8.self),
                        input.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        actualSalt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        100_000,
                        output.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return actualSalt.base64EncodedString() + ":" + derived.base64EncodedString()
    }

    static func verify(_ pin: String, stored: String) -> Bool {
        let parts = stored.split(separator: ":")
        guard parts.count == 2, let salt = Data(base64Encoded: String(parts[0])) else { return false }
        guard let candidate = hash(pin, salt: salt) else { return false }
        return constantTimeEqual(Data(candidate.utf8), Data(stored.utf8))
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}

enum BackupCrypto {
    static func encrypt(_ payload: BackupPayload, password: String) throws -> Data {
        let plain = try JSONEncoder.gueven.encode(payload)
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let key = try keyFromPassword(password, salt: salt, rounds: currentRounds)
        // Kopfdaten als AAD: Wer die Kennung ändert, bricht die Prüfsumme.
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(currentMagic.utf8))
        guard let combined = sealed.combined else { throw AppError.unsupported("Verschlüsselung fehlgeschlagen") }
        return Data(currentMagic.utf8) + salt + combined
    }

    static func decrypt(_ data: Data, password: String) throws -> BackupPayload {
        guard data.count > 21 + 28 else { throw AppError.invalidInput("Das ist keine GuevenPlayer-Sicherung") }
        let magic = data.prefix(5)
        let isV2 = magic == Data(currentMagic.utf8)
        // GPIB1 (100.000 Runden, ohne AAD) wird weiter gelesen, aber nicht mehr geschrieben.
        guard isV2 || magic == Data(legacyMagic.utf8) else { throw AppError.invalidInput("Das ist keine GuevenPlayer-Sicherung") }
        let salt = data.subdata(in: 5..<21)
        let boxData = data.subdata(in: 21..<data.count)
        let key = try keyFromPassword(password, salt: salt, rounds: isV2 ? currentRounds : legacyRounds)
        let box = try AES.GCM.SealedBox(combined: boxData)
        let plain = isV2 ? try AES.GCM.open(box, using: key, authenticating: Data(currentMagic.utf8)) : try AES.GCM.open(box, using: key)
        return try JSONDecoder.gueven.decode(BackupPayload.self, from: plain)
    }

    private static let currentMagic = "GPIB2"
    private static let legacyMagic = "GPIB1"
    /// OWASP-Empfehlung für PBKDF2-HMAC-SHA256; gleiche Größe wie in der Android-App (Format 2).
    static let currentRounds: UInt32 = 600_000
    static let legacyRounds: UInt32 = 100_000

    private static func keyFromPassword(_ password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        var derived = Data(repeating: 0, count: 32)
        var status = Int32(kCCSuccess)
        let passwordData = Data(password.utf8)
        derived.withUnsafeMutableBytes { output in
            passwordData.withUnsafeBytes { input in
                salt.withUnsafeBytes { saltBytes in
                    status = CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        input.baseAddress?.assumingMemoryBound(to: Int8.self),
                        input.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        rounds,
                        output.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw AppError.unsupported("Krypto-Schlüssel konnte nicht abgeleitet werden") }
        return SymmetricKey(data: derived)
    }
}

extension JSONEncoder {
    static var gueven: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var gueven: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private enum SharedTextRegex {
    static let channelTokens = try? NSRegularExpression(pattern: #"(?i)(^|[^a-z0-9])(uhd|fullhd|fhd|hd|sd|4k|8k|hevc|h265|h264|live|tv|de|at|ch|tr|uk|us|fr|it|es|nl|ar|pl|gr|pt|be)(?=[^a-z0-9]|$)"#)
    static let country = try? NSRegularExpression(pattern: #"(?i)(^|[|\-:\s])(DE|AT|CH|TR|UK|US|FR|IT|ES|NL|AR|PL|GR|PT|BE|NL)([|\-:\s]|$)"#)
}

extension String {
    var normalizedSearchText: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "ß", with: "ss")
            .lowercased()
    }

    var normalizedMatchKey: String {
        let cleaned = normalizedSearchText
        return String(cleaned.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    var normalizedChannelGroupKey: String {
        var value = normalizedSearchText
        if let regex = SharedTextRegex.channelTokens {
            value = regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "$1")
        }
        let key = String(value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return key.isEmpty ? normalizedMatchKey : key
    }

    var urlPathEncoded: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    var urlQueryEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    var qualityBadges: [String] {
        let upper = uppercased()
        var result: [String] = []
        for token in ["4K", "UHD", "FHD", "FULLHD", "HD", "HEVC", "H265", "RAW", "SD"] {
            if upper.contains(token) && !result.contains(token) { result.append(token == "FULLHD" ? "FHD" : token) }
        }
        return result
    }

    var countryHint: String? { CountryDetector.detect(self) }
}

private enum XMLTVDateFormatterCache {
    static let formatters: [DateFormatter] = [
        "yyyyMMddHHmmss Z",
        "yyyyMMddHHmmss zzz",
        "yyyyMMddHHmmss",
        "yyyy-MM-dd'T'HH:mm:ss'Z'"
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }
}

extension Date {
    var xmltvFormat: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: self)
    }

    /// Schneller Pfad ohne DateFormatter: "yyyyMMddHHmmss[ ±HHMM|Z|UTC|GMT]" und "yyyy-MM-dd'T'HH:mm:ss'Z'".
    /// Bei großen EPG-Dateien ist DateFormatter der Hauptkostenfaktor (Millionen Aufrufe).
    static func fastXMLTV(_ value: String) -> Date? {
        var digits = [Int](); digits.reserveCapacity(14)
        var index = value.utf8.startIndex
        let end = value.utf8.endIndex
        while index < end, digits.count < 14 {
            let c = value.utf8[index]
            if c >= 48 && c <= 57 { digits.append(Int(c - 48)) }
            else if c == 45 || c == 58 || c == 84 || c == 32 { if digits.count < 8 && c != 45 { return nil } }
            else { break }
            index = value.utf8.index(after: index)
            if digits.count == 14 { break }
        }
        guard digits.count == 14 else { return nil }
        func num(_ a: Int, _ b: Int) -> Int { digits[a..<b].reduce(0) { $0 * 10 + $1 } }
        let year = num(0, 4), month = num(4, 6), day = num(6, 8), hour = num(8, 10), minute = num(10, 12), second = num(12, 14)
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        // Zeitzonenrest
        var offset = 0
        var tail = [UInt8]()
        while index < end { let c = value.utf8[index]; if c != 32 { tail.append(c) }; index = value.utf8.index(after: index) }
        if !tail.isEmpty {
            if tail[0] == 43 || tail[0] == 45 {
                let t = tail.dropFirst().filter { $0 >= 48 && $0 <= 57 }.map { Int($0 - 48) }
                guard t.count == 4 || t.count == 2 else { return nil }
                let h = t[0] * 10 + t[1], m = t.count == 4 ? t[2] * 10 + t[3] : 0
                offset = (h * 3600 + m * 60) * (tail[0] == 45 ? -1 : 1)
            } else if tail == Array("Z".utf8) || tail == Array("UTC".utf8) || tail == Array("GMT".utf8) {
                offset = 0
            } else { return nil }
        }
        // Tage seit 1970 (Howard Hinnant, days_from_civil)
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        return Date(timeIntervalSince1970: TimeInterval(days * 86_400 + hour * 3600 + minute * 60 + second - offset))
    }

    static func fromXMLTV(_ value: String) -> Date? {
        if let fast = fastXMLTV(value) { return fast }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for formatter in XMLTVDateFormatterCache.formatters {
            if let date = formatter.date(from: cleaned) { return date }
        }
        return nil
    }
}

extension TimeInterval {
    var clockText: String {
        let total = Int(self.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

extension URL {
    var isInsecureHTTP: Bool { scheme?.lowercased() == "http" }
}

func mediaDurationText(seconds: Int?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    if seconds < 60 { return "\(seconds) Sek." }
    let minutes = seconds / 60
    let remainder = seconds % 60
    if minutes < 10 && remainder >= 30 { return "\(minutes):\(String(format: "%02d", remainder)) Min." }
    return "\(minutes) Min."
}

func sanitizeBaseURL(_ raw: String) throws -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { throw AppError.invalidInput("Server-Adresse fehlt") }
    if !value.contains("://") { value = "http://" + value }
    guard var components = URLComponents(string: value) else { throw AppError.invalidInput("Server-Adresse ist ungültig") }
    components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "" : components.path
    components.query = nil
    components.fragment = nil
    guard let url = components.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) else {
        throw AppError.invalidInput("Server-Adresse ist ungültig")
    }
    return url
}

func catchupURL(streamURL: String, start: Date, end: Date, type: String? = nil, source: String? = nil) -> String {
    let durationMinutes = max(1, Int(ceil(end.timeIntervalSince(start) / 60)))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd:HH-mm"
    if streamURL.hasPrefix("xt://") {
        let trimmed = streamURL.replacingOccurrences(of: "xt://", with: "")
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 {
            return "xt://\(parts[0])/timeshift/\(durationMinutes)/\(formatter.string(from: start))/\(parts[2])"
        }
        return streamURL
    }
    let now = Int(Date().timeIntervalSince1970)
    switch type?.lowercased() {
    case "append":
        if let source { return streamURL + fillCatchupTemplate(source, start: start, end: end) }
    case "shift", "timeshift":
        let separator = streamURL.contains("?") ? "&" : "?"
        return "\(streamURL)\(separator)utc=\(Int(start.timeIntervalSince1970))&lutc=\(now)"
    case "flussonic", "flussonic-hls", "flussonic-ts", "fs":
        guard var components = URLComponents(string: streamURL) else { return streamURL }
        let path = components.path
        let directory = path.split(separator: "/").dropLast().map(String.init).joined(separator: "/")
        let stamp = Int(start.timeIntervalSince1970)
        let duration = max(1, Int(end.timeIntervalSince(start)))
        let file = path.hasSuffix(".m3u8") ? "index-\(stamp)-\(duration).m3u8" : "timeshift_abs-\(stamp).ts"
        components.path = "/" + ([directory, file].filter { !$0.isEmpty }.joined(separator: "/"))
        return components.string ?? streamURL
    default:
        if let source { return fillCatchupTemplate(source, start: start, end: end) }
    }
    guard var components = URLComponents(string: streamURL) else { return streamURL }
    var items = components.queryItems ?? []
    items.append(URLQueryItem(name: "utc", value: String(Int(start.timeIntervalSince1970))))
    items.append(URLQueryItem(name: "lutc", value: String(now)))
    items.append(URLQueryItem(name: "duration", value: String(durationMinutes)))
    components.queryItems = items
    return components.string ?? streamURL
}

func fillCatchupTemplate(_ template: String, start: Date, end: Date) -> String {
    let startSeconds = Int(start.timeIntervalSince1970)
    let endSeconds = Int(end.timeIntervalSince1970)
    let nowSeconds = Int(Date().timeIntervalSince1970)
    let duration = max(1, endSeconds - startSeconds)
    var result = template
    let replacements: [String: Int] = [
        "${start}": startSeconds, "{start}": startSeconds, "{utc}": startSeconds, "${timestamp}": startSeconds,
        "${end}": endSeconds, "{end}": endSeconds, "{utcend}": endSeconds,
        "${now}": nowSeconds, "{now}": nowSeconds, "{lutc}": nowSeconds,
        "${duration}": duration, "{duration}": duration,
        "${offset}": nowSeconds - startSeconds, "{offset}": nowSeconds - startSeconds
    ]
    for (key, value) in replacements { result = result.replacingOccurrences(of: key, with: String(value)) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
    func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
    result = result.replacingOccurrences(of: "{Y}", with: String(parts.year ?? 0))
    result = result.replacingOccurrences(of: "{m}", with: two(parts.month))
    result = result.replacingOccurrences(of: "{d}", with: two(parts.day))
    result = result.replacingOccurrences(of: "{H}", with: two(parts.hour))
    result = result.replacingOccurrences(of: "{M}", with: two(parts.minute))
    result = result.replacingOccurrences(of: "{S}", with: two(parts.second))
    if let regex = try? NSRegularExpression(pattern: #"\{duration:(\d+)\}"#) {
        let range = NSRange(result.startIndex..., in: result)
        let matches = regex.matches(in: result, range: range).reversed()
        for match in matches {
            guard let divisorRange = Range(match.range(at: 1), in: result), let divisor = Int(result[divisorRange]), divisor > 0,
                  let whole = Range(match.range, in: result) else { continue }
            result.replaceSubrange(whole, with: String(duration / divisor))
        }
    }
    return result
}

func stableHash(_ parts: String...) -> String {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for part in parts {
        for byte in part.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        hash ^= 0xff
        hash &*= 1_099_511_628_211
    }
    return String(hash, radix: 16)
}


func qualityRank(_ name: String) -> Int {
    let upper = name.uppercased()
    if upper.contains("4K") || upper.contains("UHD") { return 50 }
    if upper.contains("FHD") || upper.contains("FULLHD") || upper.contains("1080") { return 40 }
    if upper.contains("HEVC") || upper.contains("H265") { return 35 }
    if upper.contains("HD") || upper.contains("720") { return 30 }
    if upper.contains("SD") { return 10 }
    return 20
}

struct M3UCredentials: Equatable, Sendable {
    var baseURL: String
    var username: String
    var password: String
}

func credentialsFromM3U(_ urlString: String) -> M3UCredentials? {
    guard let components = URLComponents(string: urlString),
          let scheme = components.scheme,
          let host = components.host else { return nil }
    let items = components.queryItems ?? []
    guard let username = items.first(where: { $0.name.lowercased() == "username" })?.value,
          let password = items.first(where: { $0.name.lowercased() == "password" })?.value,
          !username.isEmpty, !password.isEmpty else { return nil }
    let port = components.port.map { ":\($0)" } ?? ""
    return M3UCredentials(baseURL: "\(scheme)://\(host)\(port)", username: username, password: password)
}

func maskCredentials(in url: String, username: String, password: String) -> String {
    guard !username.isEmpty, !password.isEmpty else { return url }
    return url
        .replacingOccurrences(of: "/\(username)/\(password)/", with: "/{u}/{p}/")
        .replacingOccurrences(of: "username=\(username)&", with: "username={u}&")
        .replacingOccurrences(of: "password=\(password)&", with: "password={p}&")
        .replacingOccurrences(of: "username=\(username)", with: "username={u}")
        .replacingOccurrences(of: "password=\(password)", with: "password={p}")
}

func revealCredentials(in url: String, username: String, password: String) -> String {
    let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&@"))) ?? username
    let pass = password.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&@"))) ?? password
    return url.replacingOccurrences(of: "{u}", with: user).replacingOccurrences(of: "{p}", with: pass)
}


enum GzipDecoder {
    static func decompress(_ data: Data, maxOutputSize: Int = 128 * 1024 * 1024) throws -> Data {
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b else { return data }
        var stream = z_stream()
        var status = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw AppError.decoding("GZip-Daten konnten nicht gelesen werden") }
        defer { inflateEnd(&stream) }

        let chunkSize = 512 * 1024
        var output = Data()
        try data.withUnsafeBytes { inputBuffer in
            guard let inputBase = inputBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
            stream.next_in = UnsafeMutablePointer(mutating: inputBase)
            stream.avail_in = uInt(data.count)
            let chunk = UnsafeMutablePointer<Bytef>.allocate(capacity: chunkSize)
            defer { chunk.deallocate() }
            repeat {
                stream.next_out = chunk
                stream.avail_out = uInt(chunkSize)
                status = inflate(&stream, Z_NO_FLUSH)
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                    throw AppError.decoding("GZip-Daten sind beschädigt")
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(chunk, count: produced) }
                if output.count > maxOutputSize { throw AppError.network("GZip-Antwort ist zu groß") }
                if status == Z_BUF_ERROR && produced == 0 { throw AppError.decoding("GZip-Daten sind unvollständig") }
            } while status != Z_STREAM_END
        }
        return output
    }

    static func decompressFileIfNeeded(_ inputURL: URL, maxOutputSize: Int = 256 * 1024 * 1024) throws -> URL {
        guard let input = try? FileHandle(forReadingFrom: inputURL) else { throw AppError.decoding("GZip-Datei konnte nicht gelesen werden") }
        defer { try? input.close() }
        let magic = try input.read(upToCount: XZDecoder.magic.count) ?? Data()
        if XZDecoder.isXZ(magic) { return try XZDecoder.decompressFile(inputURL, maxOutputSize: maxOutputSize) }
        guard magic.count >= 2, magic[0] == 0x1f, magic[1] == 0x8b else { return inputURL }
        try input.seek(toOffset: 0)

        let outputURL = inputURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".xmltv")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        var stream = z_stream()
        var status = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw AppError.decoding("GZip-Daten konnten nicht gelesen werden") }
        defer { inflateEnd(&stream) }

        let inputChunkSize = 512 * 1024
        let outputChunkSize = 512 * 1024
        let outputChunk = UnsafeMutablePointer<Bytef>.allocate(capacity: outputChunkSize)
        defer { outputChunk.deallocate() }
        var totalOutput = 0
        var inputData = Data()
        var inputOffset = 0
        var reachedEnd = false

        do {
            while !reachedEnd {
                if inputOffset >= inputData.count {
                    inputData = try input.read(upToCount: inputChunkSize) ?? Data()
                    inputOffset = 0
                    if inputData.isEmpty { throw AppError.decoding("GZip-Daten sind unvollständig") }
                }
                try inputData.withUnsafeBytes { inputBuffer in
                    guard let base = inputBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
                    let available = inputData.count - inputOffset
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: inputOffset))
                    stream.avail_in = uInt(available)
                    repeat {
                        stream.next_out = outputChunk
                        stream.avail_out = uInt(outputChunkSize)
                        status = inflate(&stream, Z_NO_FLUSH)
                        guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                            throw AppError.decoding("GZip-Daten sind beschädigt")
                        }
                        let produced = outputChunkSize - Int(stream.avail_out)
                        if produced > 0 {
                            output.write(Data(bytes: outputChunk, count: produced))
                            totalOutput += produced
                            if totalOutput > maxOutputSize { throw AppError.network("GZip-Antwort ist zu groß") }
                        }
                        if status == Z_STREAM_END { reachedEnd = true }
                        if status == Z_BUF_ERROR && produced == 0 && available == 0 { throw AppError.decoding("GZip-Daten sind unvollständig") }
                    } while stream.avail_in > 0 && !reachedEnd
                }
                inputOffset = inputData.count
            }
            try output.close()
            return outputURL
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

}

/// Bremse gegen PIN-Raten: ab dem 3. Fehlversuch 15 s, danach verdoppelt bis 5 min; übersteht App-Neustarts.
struct PINThrottle {
    static let attemptsKey = "pin.failedAttempts"
    static let lockKey = "pin.lockedUntil"
    private let defaults: UserDefaults
    private(set) var attempts: Int
    private(set) var lockedUntil: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        attempts = defaults.integer(forKey: Self.attemptsKey)
        lockedUntil = defaults.object(forKey: Self.lockKey) as? Date
    }

    func remaining(at now: Date = Date()) -> TimeInterval {
        guard let lockedUntil else { return 0 }
        return max(0, lockedUntil.timeIntervalSince(now))
    }

    mutating func recordFailure(at now: Date = Date()) {
        attempts += 1
        if attempts >= 3 {
            lockedUntil = now.addingTimeInterval(TimeInterval(min(300, 15 * (1 << min(attempts - 3, 4)))))
        }
        defaults.set(attempts, forKey: Self.attemptsKey)
        defaults.set(lockedUntil, forKey: Self.lockKey)
    }

    mutating func reset() {
        attempts = 0
        lockedUntil = nil
        defaults.removeObject(forKey: Self.attemptsKey)
        defaults.removeObject(forKey: Self.lockKey)
    }
}

extension Array {
    /// Sortiert nach Namen ohne pro Vergleich ICU aufzurufen: Schlüssel (Groß-/Kleinschreibung und Akzente gefaltet) einmal berechnen.
    /// Bei 100 000+ Einträgen ist das um ein Vielfaches schneller als `localizedCaseInsensitiveCompare` im Komparator.
    func sortedByFoldedName(_ name: (Element) -> String) -> [Element] {
        var keyed = map { (key: name($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil), row: $0) }
        keyed.sort { $0.key < $1.key }
        return keyed.map(\.row)
    }
}


/// Länderfilter: Pseudo-Eintrag für alle Gruppen/Inhalte, denen kein Land zugeordnet werden kann („Sonstige Länder“).
enum CountryFilter {
    static let other = "OTHER"
}

enum ZapOrder {
    /// Zielindex beim Zappen mit Umbruch; nil bei leerer/einelementiger Liste oder unbekanntem Sender.
    static func target(ids: [String], current: String, delta: Int) -> Int? {
        guard ids.count > 1, let index = ids.firstIndex(of: current) else { return nil }
        let n = ids.count
        return ((index + delta) % n + n) % n
    }
}

/// Trennzeilen, die Anbieter als „Sender“ in die Liste legen („##### ULUSAL #####“, „≣≣≣≣ TR | ULUSAL | …“, „═══ SPORT ═══“): keine abspielbaren Sender.
/// Erkennung: mindestens drei Zierzeichen (Symbole/Striche/Satzzeichen, kein Emoji, kein Punkt) in Folge am Anfang oder Ende des Namens.
enum ChannelNoise {
    private static func isDecoration(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "." || scalar.properties.isEmojiPresentation { return false }
        switch scalar.properties.generalCategory {
        case .mathSymbol, .otherSymbol, .modifierSymbol, .dashPunctuation, .connectorPunctuation, .otherPunctuation: return true
        default: return false
        }
    }

    static func isSeparator(_ name: String) -> Bool {
        let scalars = Array(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
        guard scalars.count >= 3 else { return false }
        return scalars.prefix(3).allSatisfy(isDecoration) || scalars.suffix(3).allSatisfy(isDecoration)
    }
}

/// Saubere Namen und native Qualität (SD/HD/FHD/4K) für Sender, Filme und Serien.
enum NameCleaning {
    struct Result: Sendable {
        let name: String
        /// Rohname, nur wenn er vom bereinigten abweicht (Länderhinweis und Zusammenführung brauchen ihn).
        let original: String?
        /// Genau eine native Auflösung ("8K", "4K", "FHD", "HD", "SD") oder nil.
        let resolution: String?
    }

    static func clean(_ raw: String) -> Result {
        let info = MediaTitle.parse(raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = scrub(info.title)
        // „Full HD“: der Parser entfernt nur „HD“ und lässt „Full“ stehen.
        if raw.range(of: "full\\s*hd", options: [.regularExpression, .caseInsensitive]) != nil,
           let tail = name.range(of: "\\s+full$", options: [.regularExpression, .caseInsensitive]) {
            name.removeSubrange(tail)
        }
        return Result(name: name, original: name == trimmed ? nil : raw, resolution: info.resolution)
    }

    // Anzeigename: Qualität (HD/FHD/4K/8K …) und Länderkürzel (TR/DE/AR/EU …) gehören nicht in den Namen.
    // Sie dienen nur der Einordnung (Rohname bleibt in `originalName`) und erscheinen als Abzeichen/Gruppe.
    private static let leadingCode = NSRegularExpression.make("^[\\s►▶»›★☆✦•·|\\[\\(]*(TR|TUR|DE|GE|GER|AT|CH|AR|ARA|EU|EUR|EUROPA|UK|FR|ES|NL|PL|IT|US|EN)[\\s\\]\\)]*[:|►▶»›/•·\\-–—]+\\s*", ignoreCase: true)
    private static let leadingSpaceCode = NSRegularExpression.make("^(EU|EUR|TUR)\\s+(?=\\p{L})")
    private static let qualityAnyCase = NSRegularExpression.make("(?<![\\p{L}\\d])(FULL\\s*HD|FHD|UHD|HD|4K|8K|HEVC|H\\.?26[45]|HDR10?\\+?|2160p|1080[pi]|720p|576p|480p|50FPS|60FPS)\\+?(?![\\p{L}\\d])", ignoreCase: true)
    private static let qualityUpper = NSRegularExpression.make("(?<![\\p{L}\\d])(SD|RAW|HQ|LQ|VIP|BACKUP)(?![\\p{L}\\d])")
    private static let trailingCode = NSRegularExpression.make("\\s+(TR|DE|AT|CH|AR|EU|UK)\\s*$")
    private static let emptyBrackets = NSRegularExpression.make("\\(\\s*\\)|\\[\\s*\\]|\\|\\s*\\|")
    private static let multiSpace = NSRegularExpression.make("\\s{2,}")
    private static let edgeJunk = NSRegularExpression.make("^[\\s|:•·►▶»›★☆✦/\\-–—_+]+|[\\s|:•·►▶»›★☆✦/\\-–—_+]+$")

    /// Entfernt Qualitäts- und Länderzusätze aus einem bereits grob bereinigten Titel; leeres Ergebnis -> unverändert.
    static func scrub(_ title: String) -> String {
        var s = title
        s = leadingCode.replace(in: s, with: "")
        s = leadingSpaceCode.replace(in: s, with: "")
        s = qualityAnyCase.replace(in: s, with: " ")
        s = qualityUpper.replace(in: s, with: " ")
        s = emptyBrackets.replace(in: s, with: " ")
        s = multiSpace.replace(in: s, with: " ")
        s = edgeJunk.replace(in: s, with: "")
        s = trailingCode.replace(in: s, with: "")
        s = edgeJunk.replace(in: s, with: "")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? title : s
    }

    /// Echte Auflösung des laufenden Bildes → native Qualität (Breite zählt mit, damit Kino-Formate nicht abgewertet werden).
    static func resolution(width: CGFloat, height: CGFloat) -> String? {
        guard width > 0, height > 0 else { return nil }
        if height >= 4000 || width >= 7600 { return "8K" }
        if height >= 2000 || width >= 3800 { return "4K" }
        if height >= 1000 || width >= 1900 { return "FHD" }
        if height >= 700 || width >= 1270 { return "HD" }
        return "SD"
    }

    /// Alte Speicherstände: Kürzel wie "UHD"/"HEVC" auf eine Auflösung abbilden.
    static func resolution(fromStored badge: String?) -> String? {
        switch badge?.uppercased() {
        case "8K": return "8K"
        case "4K", "UHD": return "4K"
        case "FHD", "FULLHD": return "FHD"
        case "HD": return "HD"
        case "SD": return "SD"
        default: return nil
        }
    }
}


/// Messpunkte für Instruments („os_signpost“, Kategorie „perf“): zeigen auf dem echten Gerät, wo Zeit verloren geht.
enum Perf {
    static let signposter = OSSignposter(subsystem: "GuevenPlayer", category: "perf")

    @discardableResult
    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try body()
    }
}

/// Normalisierte Namen einmal berechnen: die Suche faltet sonst bei jedem Tastendruck alle ~70.000 Titel neu (ICU).
enum NameIndex {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 250_000
        return c
    }()

    static func key(_ name: String) -> String {
        let ns = name as NSString
        if let hit = cache.object(forKey: ns) { return hit as String }
        let value = name.normalizedSearchText
        cache.setObject(value as NSString, forKey: ns)
        return value
    }
}
