import Foundation
import Network

/// Winziger HTTP-Server im Heimnetz (Port von MiniHttpServer.kt): Handy ↔ Fernseher für Einrichtung und Sicherung.
/// Jede URL enthält ein Einmal-Token; nur Geräte aus dem eigenen Netz, höchstens 4 gleichzeitig, Gesamtfrist je Anfrage.
final class LocalHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private static let ports: [UInt16] = [8765, 8766, 8767, 8768, 8769]
    private static let maxClients = 4
    private static let tokenAlphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")

    let token: String
    private let maxBody: @Sendable (String) -> Int
    private let deadline: TimeInterval
    private let queue = DispatchQueue(label: "gueven.localhttp")
    private let lock = NSLock()
    private var listener: NWListener?
    private var throttle = FailureThrottle()
    private var active = 0
    private var ownAddress: [UInt8]?
    private var handler: Handler?

    /// `maxBody`: Obergrenze je Pfad (nur die Wiederherstellung darf groß sein).
    init(maxBody: @escaping @Sendable (String) -> Int = { _ in 16 * 1024 }, deadline: TimeInterval = 20) {
        self.maxBody = maxBody
        self.deadline = deadline
        var rng = SystemRandomNumberGenerator()
        token = String((0..<16).map { _ in Self.tokenAlphabet.randomElement(using: &rng)! })
    }

    func setHandler(_ handler: @escaping Handler) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    /// Token-Vergleich in konstanter Zeit.
    func isAuthorized(_ candidate: String?) -> Bool {
        guard let candidate else { return false }
        let a = Array(candidate.utf8), b = Array(token.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return listener != nil }

    private func runningState() -> (running: Bool, port: UInt16) {
        lock.lock(); defer { lock.unlock() }
        return (listener != nil, boundPort)
    }

    private func setOwnAddress(_ bytes: [UInt8]) {
        lock.lock(); ownAddress = bytes; lock.unlock()
    }

    private func installListener(_ candidate: NWListener, port: UInt16) {
        lock.lock(); listener = candidate; boundPort = port; lock.unlock()
    }

    private func clearListener() {
        lock.lock(); listener = nil; lock.unlock()
    }

    /// Startet den Server und liefert die Basis-Adresse (z. B. http://192.168.1.20:8765) oder nil ohne Netzwerk.
    func start() async -> String? {
        let state = runningState()
        if state.running, let ip = LocalNetwork.ipv4Address() { return "http://\(ip):\(state.port)" }
        guard let ip = LocalNetwork.ipv4Address(), let v4 = IPv4Address(ip) else { return nil }
        setOwnAddress(Array(v4.rawValue))
        for port in Self.ports {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            // Nur an die Heimnetz-Adresse binden, nicht an alle Schnittstellen.
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(v4), port: NWEndpoint.Port(rawValue: port)!)
            guard let l = try? NWListener(using: params) else { continue }
            l.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            if await waitUntilReady(l) {
                installListener(l, port: port)
                return "http://\(ip):\(port)"
            }
            l.cancel()
        }
        return nil
    }

    private var boundPort: UInt16 = 0

    func stop() {
        lock.lock(); let l = listener; listener = nil; lock.unlock()
        l?.cancel()
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) { lock.lock(); let first = !done; done = true; lock.unlock(); if first { body() } }
    }

    private func waitUntilReady(_ l: NWListener) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = Once()
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: once.run { cont.resume(returning: true) }
                case .failed, .cancelled: once.run { cont.resume(returning: false) }
                default: break
                }
                // Netzwechsel kann den Socket wegziehen: Server gilt dann als beendet, der Aufrufer startet neu.
                if case .failed = state { self?.clearListener() }
            }
            l.start(queue: queue)
        }
    }

    // MARK: Verbindungen

    private func clientKey(_ c: NWConnection) -> (key: String, bytes: [UInt8]?) {
        guard case let .hostPort(host, _) = c.endpoint else { return ("?", nil) }
        switch host {
        case .ipv4(let a): return ("\(a)", Array(a.rawValue))
        case .ipv6(let a): return ("\(a)", Array(a.rawValue))
        default: return ("\(host)", nil)
        }
    }

    private func isLocal(_ bytes: [UInt8]?) -> Bool {
        guard let bytes else { return false }
        if LocalNetwork.isPrivate(bytes) { return true }
        lock.lock(); let own = ownAddress; lock.unlock()
        return own.map { LocalNetwork.sameSubnet($0, bytes, prefix: 24) } ?? false
    }

    private func accept(_ c: NWConnection) {
        let (key, bytes) = clientKey(c)
        lock.lock()
        let allowed = isLocal(bytes) && active < Self.maxClients
        if allowed { active += 1 }
        let blocked = allowed && throttle.isThrottled(key)
        lock.unlock()
        guard allowed else { c.cancel(); return }
        c.start(queue: queue)
        let release: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.active -= 1; self.lock.unlock()
        }
        if blocked {
            // Viele Fehlversuche von derselben IP: diese IP eine Weile ablehnen, andere Geräte bleiben unberührt.
            send(HTTPResponse(code: 403, body: HTTPRequestReader.denied().body), on: c, release: release)
            return
        }
        // Gesamtfrist statt nur Leerlauf: Sonst hält ein Byte alle paar Sekunden einen der Plätze für immer.
        let timer = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + deadline, execute: timer)
        let reader = HTTPRequestReader(maxBody: maxBody) { [weak self] _, query in self?.isAuthorized(query["t"]) ?? false }
        read(c, reader: reader, key: key, timer: timer, release: release)
    }

    private func read(_ c: NWConnection, reader: HTTPRequestReader, key: String, timer: DispatchWorkItem, release: @escaping @Sendable () -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            var reader = reader
            if let data, !data.isEmpty {
                switch reader.feed(data) {
                case .needMore:
                    if complete || error != nil {
                        timer.cancel()
                        self.send(HTTPRequestReader.truncated(), on: c, release: release)
                    } else {
                        self.read(c, reader: reader, key: key, timer: timer, release: release)
                    }
                case .reject(let response, let authFailure):
                    timer.cancel()
                    if authFailure { self.lock.lock(); self.throttle.record(key); self.lock.unlock() }
                    self.send(response, on: c, release: release)
                case .done(let request):
                    timer.cancel()
                    self.lock.lock(); let h = self.handler; self.lock.unlock()
                    Task {
                        let response = await h?(request) ?? .html(503, "<h1>Nicht bereit</h1>")
                        self.send(response, on: c, release: release)
                    }
                }
            } else {
                timer.cancel()
                if complete || error != nil { c.cancel(); release() } else { self.read(c, reader: reader, key: key, timer: timer, release: release) }
            }
        }
    }

    private func send(_ response: HTTPResponse, on c: NWConnection, release: @escaping @Sendable () -> Void) {
        c.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            c.cancel()
            release()
        })
    }
}
