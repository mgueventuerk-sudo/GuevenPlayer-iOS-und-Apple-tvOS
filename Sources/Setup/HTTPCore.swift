import Foundation

// Reine Logik des kleinen HTTP-Servers (Port von core/net/MiniHttpServer.kt), getrennt vom Netzwerk und damit testbar.

struct HTTPRequest: Sendable {
    var method: String
    var path: String
    var query: [String: String]
    var body: String
    func param(_ name: String) -> String? { query[name] }
}

struct HTTPResponse: Sendable {
    var code: Int
    var body: Data
    var contentType = "text/html; charset=utf-8"
    var headers: [String: String] = [:]

    static func html(_ code: Int, _ html: String) -> HTTPResponse { HTTPResponse(code: code, body: Data(html.utf8)) }

    /// Schutz für die Seiten im Handy-Browser: kein Referer, keine fremden Skripte/Verbindungen, kein Einbetten.
    static let securityHeaders: [(String, String)] = [
        ("Referrer-Policy", "no-referrer"),
        ("X-Content-Type-Options", "nosniff"),
        ("X-Frame-Options", "DENY"),
        ("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"),
    ]

    private static let reasons = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 413: "Payload Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]

    /// RFC 7230: Name nur aus Token-Zeichen, Wert ohne Steuerzeichen (keine eingeschleusten Kopfzeilen).
    static func isSafeHeader(_ name: String, _ value: String) -> Bool {
        let token = Set("!#$%&'*+-.^_`|~abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return !name.isEmpty && name.allSatisfy { token.contains($0) } && !value.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7F }
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(code) \(Self.reasons[code] ?? "Error")\r\n"
        head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        for (k, v) in Self.securityHeaders { head += "\(k): \(v)\r\n" }
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) where Self.isSafeHeader(k, v) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

/// Content-Length als Int. Eine Zahl, die nicht in einen Int passt, zählt als „riesig“ (Ablehnung), nicht als 0.
func parseContentLength(_ raw: String) -> Int {
    let text = raw.trimmingCharacters(in: .whitespaces)
    if let n = Int(text) { return max(0, n) }
    return !text.isEmpty && text.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int.max : 0
}

/// Liest eine Anfrage stückweise. Das Token wird nach der ersten Zeile geprüft, BEVOR Kopfzeilen und Inhalt gelesen werden.
struct HTTPRequestReader: Sendable {
    enum Step {
        case needMore
        /// `authFailure`: Zugriff verweigert (zählt für die Drossel).
        case reject(HTTPResponse, authFailure: Bool)
        case done(HTTPRequest)
    }

    static let maxHeaderBytes = 16 * 1024
    static let maxLineBytes = 8 * 1024

    let maxBody: @Sendable (_ path: String) -> Int
    let isAuthorized: @Sendable (_ path: String, _ query: [String: String]) -> Bool
    private var buffer = Data()
    private var line: (method: String, path: String, query: [String: String])?
    private var contentLength: Int?
    private var bodyStart = 0

    init(maxBody: @escaping @Sendable (String) -> Int, isAuthorized: @escaping @Sendable (String, [String: String]) -> Bool) {
        self.maxBody = maxBody
        self.isAuthorized = isAuthorized
    }

    init(maxBody: Int, isAuthorized: @escaping @Sendable (String, [String: String]) -> Bool) {
        self.init(maxBody: { _ in maxBody }, isAuthorized: isAuthorized)
    }

    static func denied() -> HTTPResponse { .html(403, "<h1>Abgelehnt</h1><p>Bitte den QR-Code am Fernseher erneut scannen.</p>") }
    private static func bad() -> HTTPResponse { .html(400, "<h1>Unvollständig</h1><p>Die Anfrage war nicht lesbar.</p>") }

    mutating func feed(_ data: Data) -> Step {
        buffer.append(data)
        if line == nil {
            guard let nl = buffer.firstIndex(of: 0x0A) else {
                return buffer.count > Self.maxLineBytes ? .reject(Self.bad(), authFailure: false) : .needMore
            }
            let first = String(decoding: buffer[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = first.split(separator: " ").map(String.init)
            guard parts.count >= 2, let comps = URLComponents(string: "http://x" + parts[1]) else {
                return .reject(Self.bad(), authFailure: false)
            }
            var query: [String: String] = [:]
            for item in comps.queryItems ?? [] where query[item.name] == nil { query[item.name] = item.value ?? "" }
            let path = comps.path.isEmpty ? "/" : comps.path
            guard isAuthorized(path, query) else { return .reject(Self.denied(), authFailure: true) }
            line = (parts[0], path, query)
        }
        if contentLength == nil {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return buffer.count > Self.maxHeaderBytes ? .reject(Self.bad(), authFailure: false) : .needMore
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            var length = 0
            for header in head.components(separatedBy: "\r\n").dropFirst() where header.lowercased().hasPrefix("content-length:") {
                length = parseContentLength(String(header.dropFirst("content-length:".count)))
            }
            // Zu groß: ablehnen statt abschneiden – ein abgeschnittenes Backup darf nie beim Handler ankommen.
            if length > maxBody(line?.path ?? "/") { return .reject(.html(413, "<h1>Zu groß</h1><p>Die Datei ist zu groß für den Fernseher.</p>"), authFailure: false) }
            contentLength = length
            bodyStart = end.upperBound
        }
        guard let length = contentLength, let line else { return .needMore }
        if buffer.count - bodyStart < length { return .needMore }
        let body = String(decoding: buffer[bodyStart..<(bodyStart + length)], as: UTF8.self)
        return .done(HTTPRequest(method: line.method, path: line.path, query: line.query, body: body))
    }

    /// Die Verbindung endete vor dem Ende des Inhalts: nie ein abgeschnittenes Formular weitergeben.
    static func truncated() -> HTTPResponse { .html(400, "<h1>Unvollständig</h1><p>Die Übertragung wurde abgebrochen.</p>") }
}

/// Fehlversuche je Gerät (IP), nicht global: Ein Gerät mit falschem Code sperrt nie das echte Gerät aus.
struct FailureThrottle {
    var maxFailures = 20
    var window: TimeInterval = 10 * 60
    var maxTracked = 256
    private var failures: [String: [Date]] = [:]

    init(maxFailures: Int = 20, window: TimeInterval = 10 * 60, maxTracked: Int = 256) {
        self.maxFailures = maxFailures
        self.window = window
        self.maxTracked = maxTracked
    }

    mutating func isThrottled(_ key: String, now: Date = Date()) -> Bool {
        guard var list = failures[key] else { return false }
        list.removeAll { $0 < now.addingTimeInterval(-window) }
        if list.isEmpty { failures[key] = nil } else { failures[key] = list }
        return list.count >= maxFailures
    }

    mutating func record(_ key: String, now: Date = Date()) {
        if failures.count >= maxTracked {
            failures = failures.filter { !$0.value.isEmpty && ($0.value.last ?? .distantPast) >= now.addingTimeInterval(-window) }
        }
        failures[key, default: []].append(now)
    }
}

enum LocalNetwork {
    /// Heimnetz: private Adressbereiche, Link-Local oder Loopback (IPv4 als 4 Bytes, IPv6 als 16).
    static func isPrivate(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            return bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
                (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
        }
        guard bytes.count == 16 else { return false }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true } // ::1
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10
        if (bytes[0] & 0xFE) == 0xFC { return true } // fc00::/7
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF { return isPrivate(Array(bytes[12..<16])) } // ::ffff:a.b.c.d
        return false
    }

    /// Liegen beide Adressen im selben Teilnetz (Präfixlänge in Bit)?
    static func sameSubnet(_ a: [UInt8], _ b: [UInt8], prefix: Int) -> Bool {
        guard a.count == b.count else { return false }
        var bits = min(max(prefix, 0), a.count * 8)
        for i in a.indices {
            if bits <= 0 { return true }
            let mask: UInt8 = bits >= 8 ? 0xFF : UInt8((0xFF << (8 - bits)) & 0xFF)
            if (a[i] & mask) != (b[i] & mask) { return false }
            bits -= 8
        }
        return true
    }

    /// Eigene IPv4-Adresse im Heimnetz (WLAN/LAN zuerst), nil ohne Netzwerk.
    static func ipv4Address() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var found: [(rank: Int, ip: String)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            found.append((name.hasPrefix("en") ? 0 : 1, String(cString: host)))
        }
        return found.sorted { $0.rank < $1.rank }.first?.ip
    }
}
