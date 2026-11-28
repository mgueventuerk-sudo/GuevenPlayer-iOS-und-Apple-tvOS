import Foundation

actor RecordingEngine {
    static let shared = RecordingEngine()

    struct Result: Sendable {
        var path: String?
        var state: String
        var error: String?
    }

    func record(url: URL, headers: [String: String], title: String, end: Date) async -> Result {
        var output: URL?
        do {
            let folder = try recordingsFolder()
            try ensureDiskSpace(in: folder)
            let safeTitle = title.replacingOccurrences(of: "/", with: "-").prefix(60)
            let ext = url.pathExtension.isEmpty ? "ts" : url.pathExtension
            let target = folder.appendingPathComponent("\(safeTitle)-\(Int(Date().timeIntervalSince1970)).\(ext == "m3u8" ? "ts" : ext)")
            output = target
            if url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8") {
                try await recordHLS(url: url, headers: headers, output: target, end: end)
            } else {
                try await recordDirect(url: url, headers: headers, output: target, end: end)
            }
            return Result(path: target.path, state: "Fertig", error: nil)
        } catch {
            if let output { try? FileManager.default.removeItem(at: output) }
            return Result(path: nil, state: "Fehlgeschlagen", error: error.localizedDescription)
        }
    }

    private func recordingsFolder() throws -> URL {
        guard let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw AppError.network("Dokumentenverzeichnis ist nicht verfügbar")
        }
        let folder = base.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func ensureDiskSpace(in folder: URL) throws {
        #if os(tvOS)
        let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let available = values.volumeAvailableCapacity ?? 0
        #else
        let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let available = values.volumeAvailableCapacityForImportantUsage ?? 0
        #endif
        guard available > 500 * 1024 * 1024 else {
            throw AppError.network("Zu wenig freier Speicherplatz für eine Aufnahme")
        }
    }

    private func request(url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private func recordDirect(url: URL, headers: [String: String], output: URL, end: Date) async throws {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let (bytes, response) = try await URLSession.shared.bytes(for: request(url: url, headers: headers))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError.network("Aufnahme fehlgeschlagen: HTTP \(http.statusCode)")
        }
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var written = 0
        let maximumBytes = 8 * 1024 * 1024 * 1024
        var seen = 0
        for try await byte in bytes {
            seen &+= 1
            // Zeit und Abbruch nur alle 4096 Bytes prüfen (nicht pro Byte).
            if seen & 0xFFF == 0 {
                if Task.isCancelled { throw CancellationError() }
                // Ende der geplanten Zeit ist der Normalfall: Puffer schreiben und Datei behalten.
                if Date() >= end { break }
            }
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                written += buffer.count
                buffer.removeAll(keepingCapacity: true)
                if written > maximumBytes { throw AppError.network("Aufnahme überschreitet das Größenlimit") }
                if written % (64 * 1024 * 1024) < 64 * 1024 { try ensureDiskSpace(in: output.deletingLastPathComponent()) }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
    }

    private func recordHLS(url: URL, headers: [String: String], output: URL, end: Date) async throws {
        var playlistURL = url
        let firstText = try await text(for: playlistURL, headers: headers)
        if firstText.contains("#EXT-X-STREAM-INF") {
            let lines = firstText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var bestBandwidth = -1
            var bestVariant: String?
            for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
                let bandwidth = Int(line.components(separatedBy: "BANDWIDTH=").dropFirst().first?.split(separator: ",").first.map(String.init) ?? "") ?? 0
                guard let variant = lines.dropFirst(index + 1).first(where: { !$0.hasPrefix("#") && !$0.isEmpty }) else { continue }
                if bandwidth > bestBandwidth {
                    bestBandwidth = bandwidth
                    bestVariant = variant
                }
            }
            guard let variant = bestVariant,
                  let resolved = URL(string: variant, relativeTo: playlistURL)?.absoluteURL else {
                throw AppError.network("Master-Playlist ohne abspielbare Variante")
            }
            playlistURL = resolved
        }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var seen: Set<String> = []
        var persistedByteOffsets: [String: Int] = [:]
        var playlistEnded = false
        while Date() < end && !Task.isCancelled && !playlistEnded {
            let playlist = try await text(for: playlistURL, headers: headers)
            playlistEnded = playlist.contains("#EXT-X-ENDLIST")
            if playlist.contains("#EXT-X-KEY") {
                throw AppError.unsupported("Verschlüsselte HLS-Aufnahmen werden von dieser Version nicht unterstützt")
            }
            if playlist.contains("#EXT-X-MAP") {
                throw AppError.unsupported("fMP4-HLS-Aufnahmen mit Init-Segmenten werden von dieser Version nicht unterstützt")
            }
            let lines = playlist.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var newSegments: [(url: URL, byteRange: String?)] = []
            var pendingByteRange: String?
            var parsedOffsets = persistedByteOffsets
            for line in lines {
                if line.hasPrefix("#EXT-X-BYTERANGE:") {
                    let specification = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
                    let parts = specification.split(separator: "@")
                    if let length = Int(parts.first ?? ""), length > 0 {
                        pendingByteRange = "\(length)|\(parts.count > 1 ? parts[1].description : "")"
                    }
                    continue
                }
                guard !line.isEmpty && !line.hasPrefix("#") else { continue }
                guard let segmentURL = URL(string: line, relativeTo: playlistURL)?.absoluteURL else { continue }
                var rangeHeader: String?
                if let pendingByteRange {
                    let parts = pendingByteRange.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    if let length = Int(parts.first ?? ""), length > 0 {
                        let explicit = parts.count > 1 ? Int(parts[1]) : nil
                        let start = explicit ?? parsedOffsets[segmentURL.absoluteString] ?? 0
                        let end = start + length - 1
                        rangeHeader = "\(start)-\(end)"
                        parsedOffsets[segmentURL.absoluteString] = end + 1
                    }
                }
                let key = segmentURL.absoluteString + "|" + (rangeHeader ?? "")
                if !seen.contains(key) {
                    seen.insert(key)
                    newSegments.append((segmentURL, rangeHeader))
                }
                pendingByteRange = nil
            }
            persistedByteOffsets = parsedOffsets
            for segment in newSegments {
                if Date() >= end || Task.isCancelled { break }
                var segmentHeaders = headers
                if let byteRange = segment.byteRange { segmentHeaders["Range"] = "bytes=\(byteRange)" }
                let (bytes, response) = try await URLSession.shared.bytes(for: request(url: segment.url, headers: segmentHeaders))
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
                var buffer = Data()
                buffer.reserveCapacity(64 * 1024)
                var segmentBytes = 0
                for try await byte in bytes {
                    if Date() >= end || Task.isCancelled { break }
                    buffer.append(byte)
                    segmentBytes += 1
                    if buffer.count >= 64 * 1024 {
                        try handle.write(contentsOf: buffer)
                        buffer.removeAll(keepingCapacity: true)
                    }
                    if segmentBytes > 256 * 1024 * 1024 { throw AppError.network("HLS-Segment überschreitet das Größenlimit") }
                }
                if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
                try ensureDiskSpace(in: output.deletingLastPathComponent())
            }
            let targetDuration = lines.compactMap { line -> Double? in
                guard line.hasPrefix("#EXTINF:") else { return nil }
                return Double(line.dropFirst(8).split(separator: ",").first.map(String.init) ?? "")
            }.max() ?? 6
            if !playlistEnded && Date() < end {
                try await Task.sleep(nanoseconds: UInt64(max(2, min(targetDuration, 10)) * 1_000_000_000))
            }
        }
    }

    private func text(for url: URL, headers: [String: String]) async throws -> String {
        let (data, response) = try await URLSession.shared.data(for: request(url: url, headers: headers))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError.network("Playlist HTTP \(http.statusCode)")
        }
        guard let text = String(data: data, encoding: .utf8), text.contains("#EXTM3U") else {
            throw AppError.decoding("HLS-Playlist ist ungültig")
        }
        return text
    }
}
