import Foundation
import Network

/// Loopback-Server: lädt einen laufenden TS-Strom, schneidet ihn (TSSegmenter) und liefert ihn als HLS-Live-Liste.
final class LocalHLSProxy: @unchecked Sendable {
    static let shared = LocalHLSProxy()

    private final class Session: @unchecked Sendable {
        let id: String
        let url: URL
        let headers: [String: String]
        var segmenter = TSSegmenter()
        var segments: [(seq: Int, seg: TSSegment)] = []
        var nextSeq = 0
        var discontinuitySequence = 0
        var task: URLSessionDataTask?
        var urlSession: URLSession?
        var reconnects = 0
        /// Endgültiger Upstream-Fehler (401/403/404/410/429): wird an den Player durchgereicht statt als 504 verschluckt.
        var failedStatus: Int?
        var lastTouch = Date()
        var closed = false
        var waiting: [NWConnection] = []
        /// Interner Speicher: Segmente liegen als Dateien in `directory` statt im Arbeitsspeicher.
        var directory: URL?
        init(id: String, url: URL, headers: [String: String]) { self.id = id; self.url = url; self.headers = headers }
    }

    private let queue = DispatchQueue(label: "gueven.hlsproxy")
    private var listener: NWListener?
    private var port: UInt16?
    private var sessions: [String: Session] = [:]
    private var sweeper: DispatchSourceTimer?
    private let keepSegments = 8
    /// Auf der Platte ist Platz für ein langes Vorladen (≈ 60 s bei 2-s-Segmenten).
    private let keepSegmentsOnDisk = 30
    private let maxReconnects = 6
    private let idleLimit: TimeInterval = 90

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: LocalHLSProxy?
        let sessionID: String
        init(owner: LocalHLSProxy, id: String) { self.owner = owner; sessionID = id }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                completionHandler(.cancel)
                owner?.streamEnded(sessionID, failed: true, retry: !LocalHLSProxy.isFinal(http.statusCode), status: http.statusCode)
            } else {
                completionHandler(.allow)
            }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner?.ingest(sessionID, data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if (error as NSError?)?.code == NSURLErrorCancelled { return }
            owner?.streamEnded(sessionID, failed: error != nil)
        }
    }

    /// Diese Antworten ändert ein sofortiges Wiederholen nicht: 429 und Zugangsfehler gehören dem Wächter (Backoff, Hinweis).
    static func isFinal(_ status: Int) -> Bool { [401, 403, 404, 410, 429].contains(status) }

    static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 429: return "Too Many Requests"
        default: return "Gateway Timeout"
        }
    }

    // MARK: Öffentliche API

    /// Legt eine Sitzung an und liefert die lokale Playlist-Adresse (nil, wenn der Server nicht startet).
    func open(url: URL, headers: [String: String], spillToDisk: Bool = false) async -> (id: String, playlist: URL)? {
        guard await ensureListening() != nil else { return nil }
        return await withCheckedContinuation { cont in
            queue.async {
                guard let port = self.port else { cont.resume(returning: nil); return }
                let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let session = Session(id: id, url: url, headers: headers)
                if spillToDisk {
                    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
                    let dir = base.appendingPathComponent("StreamPreload/\(id)", isDirectory: true)
                    if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil { session.directory = dir }
                }
                self.sessions[id] = session
                self.connect(session)
                self.startSweeper()
                cont.resume(returning: (id, URL(string: "http://127.0.0.1:\(port)/s/\(id)/index.m3u8")!))
            }
        }
    }

    func close(_ id: String) {
        queue.async { self.drop(id) }
    }

    // MARK: Listener

    private var listenerWaiters: [CheckedContinuation<UInt16?, Never>] = []

    /// Startet den Listener genau einmal; parallele open()-Aufrufe warten auf denselben Start.
    private func ensureListening() async -> UInt16? {
        await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                if let port = self.port { cont.resume(returning: port); return }
                self.listenerWaiters.append(cont)
                guard self.listener == nil else { return } // Start läuft bereits
                @Sendable func finish(_ port: UInt16?) {
                    let waiters = self.listenerWaiters
                    self.listenerWaiters.removeAll()
                    for w in waiters { w.resume(returning: port) }
                }
                do {
                    let params = NWParameters.tcp
                    params.requiredInterfaceType = .loopback
                    let listener = try NWListener(using: params)
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            self.port = self.listener?.port?.rawValue
                            finish(self.port)
                        case .failed, .cancelled:
                            self.listener = nil
                            self.port = nil
                            finish(nil)
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                    self.listener = listener
                    listener.start(queue: self.queue)
                } catch {
                    finish(nil)
                }
            }
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self, let data, error == nil, let text = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let first = text.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = first.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET" else { self.respond(conn, status: 405, body: Data()); return }
            let path = parts[1].split(separator: "?").first.map(String.init) ?? ""
            let comps = path.split(separator: "/").map(String.init)
            guard comps.count == 3, comps[0] == "s", let session = self.sessions[comps[1]] else { self.respond(conn, status: 404, body: Data()); return }
            session.lastTouch = Date()
            if let status = session.failedStatus { self.respond(conn, status: status, body: Data()); return }
            if comps[2] == "index.m3u8" {
                self.servePlaylist(session, conn)
            } else if comps[2].hasPrefix("seg"), comps[2].hasSuffix(".ts"),
                      let n = Int(comps[2].dropFirst(3).dropLast(3)),
                      let item = session.segments.first(where: { $0.seq == n }) {
                let body = session.directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("seg\(n).ts")) } ?? item.seg.data
                self.respond(conn, status: 200, body: body, type: "video/MP2T")
            } else {
                self.respond(conn, status: 404, body: Data())
            }
        }
    }

    private func servePlaylist(_ s: Session, _ conn: NWConnection) {
        if s.segments.count >= 2 {
            respond(conn, status: 200, body: Data(playlist(s).utf8), type: "application/vnd.apple.mpegurl")
        } else {
            s.waiting.append(conn)
            // Wartet höchstens 20 s auf die ersten Segmente.
            queue.asyncAfter(deadline: .now() + 20) { [weak s, weak self] in
                guard let s, let self, let idx = s.waiting.firstIndex(where: { $0 === conn }) else { return }
                s.waiting.remove(at: idx)
                self.respond(conn, status: 504, body: Data())
            }
        }
    }

    private func playlist(_ s: Session) -> String {
        let target = Int(ceil(s.segments.map { $0.seg.duration }.max() ?? 2))
        var out = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(max(target, 2))\n#EXT-X-MEDIA-SEQUENCE:\(s.segments.first?.seq ?? 0)\n#EXT-X-DISCONTINUITY-SEQUENCE:\(s.discontinuitySequence)\n"
        for item in s.segments {
            if item.seg.discontinuity { out += "#EXT-X-DISCONTINUITY\n" }
            out += String(format: "#EXTINF:%.3f,\nseg%d.ts\n", item.seg.duration, item.seq)
        }
        return out
    }

    private func respond(_ conn: NWConnection, status: Int, body: Data, type: String = "text/plain") {
        let reason = Self.reasonPhrase(status)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: Upstream

    private func connect(_ s: Session) {
        guard !s.closed else { return }
        var request = URLRequest(url: s.url)
        request.timeoutInterval = 30
        for (k, v) in s.headers { request.setValue(v, forHTTPHeaderField: k) }
        if request.value(forHTTPHeaderField: "User-Agent") == nil { request.setValue("GuevenPlayer", forHTTPHeaderField: "User-Agent") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 24 * 3600
        cfg.urlCache = nil
        let opQueue = OperationQueue()
        opQueue.maxConcurrentOperationCount = 1
        opQueue.underlyingQueue = queue
        let urlSession = URLSession(configuration: cfg, delegate: Delegate(owner: self, id: s.id), delegateQueue: opQueue)
        s.urlSession = urlSession
        let task = urlSession.dataTask(with: request)
        s.task = task
        task.resume()
    }

    fileprivate func ingest(_ id: String, _ data: Data) {
        guard let s = sessions[id], !s.closed else { return }
        s.reconnects = 0
        let new = s.segmenter.feed(data)
        guard !new.isEmpty else { return }
        for seg in new {
            var stored = seg
            if let dir = s.directory {
                if (try? seg.data.write(to: dir.appendingPathComponent("seg\(s.nextSeq).ts"), options: .atomic)) != nil { stored.data = Data() }
            }
            s.segments.append((s.nextSeq, stored))
            s.nextSeq += 1
        }
        let limit = s.directory == nil ? keepSegments : keepSegmentsOnDisk
        if s.segments.count > limit {
            let drop = s.segments.count - limit
            s.discontinuitySequence += s.segments.prefix(drop).filter { $0.seg.discontinuity }.count
            if let dir = s.directory {
                for old in s.segments.prefix(drop) { try? FileManager.default.removeItem(at: dir.appendingPathComponent("seg\(old.seq).ts")) }
            }
            s.segments.removeFirst(drop)
        }
        if s.segments.count >= 2, !s.waiting.isEmpty {
            let body = Data(playlist(s).utf8)
            let waiting = s.waiting
            s.waiting.removeAll()
            for conn in waiting { respond(conn, status: 200, body: body, type: "application/vnd.apple.mpegurl") }
        }
    }

    fileprivate func streamEnded(_ id: String, failed: Bool, retry: Bool = true, status: Int? = nil) {
        guard let s = sessions[id], !s.closed else { return }
        s.urlSession?.invalidateAndCancel()
        s.task = nil
        guard retry, s.reconnects < maxReconnects else {
            if !retry, let status { fail(s, status: status) } else { drop(id) }
            return
        }
        s.reconnects += 1
        s.segmenter.restart()
        let delay = min(Double(s.reconnects), 4)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let s = self.sessions[id] else { return }
            self.connect(s)
        }
    }

    /// Sitzung bleibt bis zum Aufräumen stehen und antwortet dem Player mit dem echten Statuscode.
    private func fail(_ s: Session, status: Int) {
        s.closed = true
        s.failedStatus = status
        for conn in s.waiting { respond(conn, status: status, body: Data()) }
        s.waiting.removeAll()
    }

    private func drop(_ id: String) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        s.closed = true
        if let dir = s.directory { try? FileManager.default.removeItem(at: dir) }
        s.task?.cancel()
        s.urlSession?.invalidateAndCancel()
        for conn in s.waiting { respond(conn, status: 504, body: Data()) }
        s.waiting.removeAll()
    }

    private func startSweeper() {
        guard sweeper == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15, repeating: 15)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            for (id, s) in self.sessions where now.timeIntervalSince(s.lastTouch) > self.idleLimit { self.drop(id) }
        }
        timer.resume()
        sweeper = timer
    }
}
