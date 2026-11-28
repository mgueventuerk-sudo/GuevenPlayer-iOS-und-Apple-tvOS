import Foundation
import Network

/// Abspielweg für eine Stream-Adresse. AVPlayer spielt weder rohes MPEG-TS über HTTP noch MKV/AVI.
enum StreamTransport: Equatable, Sendable {
    /// Adresse direkt an AVPlayer (HLS, MP4, MOV).
    case direct(URL)
    /// Rohes TS wird lokal in HLS-Segmente verpackt (LocalHLSProxy).
    case repackaged(URL)

    var label: String {
        switch self {
        case .direct: return "direkt"
        case .repackaged: return "HLS-Umpackung"
        }
    }
}

enum StreamPlan {
    static let unsupportedContainers: Set<String> = ["mkv", "avi", "wmv", "flv", "webm", "divx", "mpg", "mpeg", "rmvb"]
    static let nativeContainers: Set<String> = ["m3u8", "mp4", "m4v", "mov", "m4a", "mp3", "aac"]

    /// Reihenfolge der Versuche. Leer = Container nicht abspielbar.
    static func candidates(for url: URL, isLive: Bool) -> [StreamTransport] {
        let ext = url.pathExtension.lowercased()
        if nativeContainers.contains(ext) { return [.direct(url)] }
        if unsupportedContainers.contains(ext) { return [] }
        if ext == "ts" {
            guard isLive else { return [.direct(url)] }
            // Xtream: gleicher Sender als HLS-Liste zuerst (AVPlayer-tauglich), sonst Umpackung.
            if url.path.contains("/live/"), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.path = (parts.path as NSString).deletingPathExtension + ".m3u8"
                if let hls = parts.url { return [.direct(hls), .repackaged(url)] }
            }
            return [.repackaged(url), .direct(url)]
        }
        if isLive, ext.isEmpty { return [.repackaged(url), .direct(url)] }
        return [.direct(url)]
    }
}

/// Loopback-Server: lädt einen laufenden TS-Strom, schneidet ihn (TSSegmenter) und liefert ihn als HLS-Live-Liste.
final class LocalHLSProxy: @unchecked Sendable {
    static let shared = LocalHLSProxy()

    private final class Session {
        let id: String
        let url: URL
        let headers: [String: String]
        var segmenter = TSSegmenter()
        var segments: [(seq: Int, seg: TSSegment)] = []
        var nextSeq = 0
        var task: URLSessionDataTask?
        var urlSession: URLSession?
        var reconnects = 0
        var lastTouch = Date()
        var closed = false
        var waiting: [NWConnection] = []
        init(id: String, url: URL, headers: [String: String]) { self.id = id; self.url = url; self.headers = headers }
    }

    private let queue = DispatchQueue(label: "gueven.hlsproxy")
    private var listener: NWListener?
    private var port: UInt16?
    private var sessions: [String: Session] = [:]
    private var sweeper: DispatchSourceTimer?
    private let keepSegments = 8
    private let maxReconnects = 6
    private let idleLimit: TimeInterval = 90

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: LocalHLSProxy?
        let sessionID: String
        init(owner: LocalHLSProxy, id: String) { self.owner = owner; sessionID = id }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                completionHandler(.cancel)
                owner?.streamEnded(sessionID, failed: true)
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

    // MARK: Öffentliche API

    /// Legt eine Sitzung an und liefert die lokale Playlist-Adresse (nil, wenn der Server nicht startet).
    func open(url: URL, headers: [String: String]) async -> (id: String, playlist: URL)? {
        guard await ensureListening() != nil else { return nil }
        return await withCheckedContinuation { cont in
            queue.async {
                guard let port = self.port else { cont.resume(returning: nil); return }
                let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let session = Session(id: id, url: url, headers: headers)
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

    private func ensureListening() async -> UInt16? {
        await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                if let port = self.port { cont.resume(returning: port); return }
                do {
                    let params = NWParameters.tcp
                    params.requiredInterfaceType = .loopback
                    let listener = try NWListener(using: params)
                    var resumed = false
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            self.port = listener.port?.rawValue
                            if !resumed { resumed = true; cont.resume(returning: self.port) }
                        case .failed, .cancelled:
                            self.listener = nil
                            self.port = nil
                            if !resumed { resumed = true; cont.resume(returning: nil) }
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                    self.listener = listener
                    listener.start(queue: self.queue)
                } catch {
                    cont.resume(returning: nil)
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
            if comps[2] == "index.m3u8" {
                self.servePlaylist(session, conn)
            } else if comps[2].hasPrefix("seg"), comps[2].hasSuffix(".ts"),
                      let n = Int(comps[2].dropFirst(3).dropLast(3)),
                      let item = session.segments.first(where: { $0.seq == n }) {
                self.respond(conn, status: 200, body: item.seg.data, type: "video/MP2T")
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
        var out = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(max(target, 2))\n#EXT-X-MEDIA-SEQUENCE:\(s.segments.first?.seq ?? 0)\n"
        for item in s.segments {
            if item.seg.discontinuity { out += "#EXT-X-DISCONTINUITY\n" }
            out += String(format: "#EXTINF:%.3f,\nseg%d.ts\n", item.seg.duration, item.seq)
        }
        return out
    }

    private func respond(_ conn: NWConnection, status: Int, body: Data, type: String = "text/plain") {
        let reason = status == 200 ? "OK" : (status == 404 ? "Not Found" : (status == 405 ? "Method Not Allowed" : "Gateway Timeout"))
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
            s.segments.append((s.nextSeq, seg))
            s.nextSeq += 1
        }
        if s.segments.count > keepSegments { s.segments.removeFirst(s.segments.count - keepSegments) }
        if s.segments.count >= 2, !s.waiting.isEmpty {
            let body = Data(playlist(s).utf8)
            let waiting = s.waiting
            s.waiting.removeAll()
            for conn in waiting { respond(conn, status: 200, body: body, type: "application/vnd.apple.mpegurl") }
        }
    }

    fileprivate func streamEnded(_ id: String, failed: Bool) {
        guard let s = sessions[id], !s.closed else { return }
        s.urlSession?.invalidateAndCancel()
        s.task = nil
        guard s.reconnects < maxReconnects else { drop(id); return }
        s.reconnects += 1
        s.segmenter.restart()
        let delay = min(Double(s.reconnects), 4)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let s = self.sessions[id] else { return }
            self.connect(s)
        }
    }

    private func drop(_ id: String) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        s.closed = true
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
