import Foundation

/// Port von SportGuideStore.kt: lädt das öffentliche Sport-Programm je Land höchstens alle 20 h, filtert beim Lesen auf Sport
/// und legt es klein als TSV im Cache ab. Schlägt der Abruf fehl, gilt der letzte Stand weiter (bis 3 Tage), nächster Versuch nach 1 h.
actor SportGuideStore {
    static let refreshInterval: TimeInterval = 20 * 3600
    static let maxAge: TimeInterval = 3 * 86400
    private static let retryDelay: TimeInterval = 3600
    private static let maxText = 240

    private let directory: URL
    private let fetch: @Sendable (URL) async throws -> URL
    private let clock: @Sendable () -> Date
    private var retryAt: [String: Date] = [:]
    private var cached: (signature: String, guide: SportGuide)?

    init(directory: URL = guevenPersistedStorageFolder().appendingPathComponent("sportguide", isDirectory: true),
         fetch: @escaping @Sendable (URL) async throws -> URL = SportGuideStore.download,
         clock: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.fetch = fetch
        self.clock = clock
    }

    @Sendable static func download(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let (file, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw AppError.network("Sport-Programm antwortet nicht") }
        return file
    }

    func guide(countries: [String]) async -> SportGuide {
        var files: [(file: String, country: String)] = []
        for c in countries { for f in GuideCatalog.files(for: c) where !files.contains(where: { $0.file == f }) { files.append((f, GuideNames.canonicalCountry(c))) } }
        if files.isEmpty { return .empty }
        for (file, country) in files where isStale(file) { await refresh(file, country: country) }
        let now = clock()
        let signature = files.map { "\($0.file):\(modified(cacheURL($0.file))?.timeIntervalSince1970 ?? 0)" }.joined(separator: ",")
        if let cached, cached.signature == signature { return cached.guide }
        let parts = files.compactMap { f -> SportGuide? in
            guard let m = modified(cacheURL(f.file)), now.timeIntervalSince(m) < Self.maxAge else { return nil }
            return Self.readCache(cacheURL(f.file))
        }
        let merged = SportGuide.merge(parts.isEmpty ? [.empty] : parts)
        cached = (signature, merged)
        return merged
    }

    func clear() {
        cached = nil
        retryAt.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func cacheURL(_ file: String) -> URL { directory.appendingPathComponent("\(file).tsv") }
    private func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    private func isStale(_ file: String) -> Bool {
        if let r = retryAt[file], r > clock() { return false }
        guard let m = modified(cacheURL(file)) else { return true }
        return clock().timeIntervalSince(m) > Self.refreshInterval
    }

    private func refresh(_ file: String, country: String) async {
        let now = clock()
        do {
            guard let url = GuideCatalog.url(for: file) else { return }
            let downloaded = try await fetch(url)
            defer { try? FileManager.default.removeItem(at: downloaded) }
            let xml = try GzipDecoder.decompressFileIfNeeded(downloaded)
            defer { if xml != downloaded { try? FileManager.default.removeItem(at: xml) } }
            guard let stream = InputStream(url: xml) else { throw AppError.decoding("Sport-Programm nicht lesbar") }
            let guide = try Self.parse(stream, country: country, from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(8 * 86400))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let tmp = directory.appendingPathComponent("\(file).tmp")
            try Self.serialize(guide).write(to: tmp, atomically: true, encoding: .utf8)
            _ = try? FileManager.default.removeItem(at: cacheURL(file))
            try FileManager.default.moveItem(at: tmp, to: cacheURL(file))
            retryAt[file] = nil
            AppLog.shared.log("Sport", "Sport-Programm \(file): \(guide.channels.count) Sender, \(guide.programs.count) Sendungen")
        } catch {
            // Änderungszeit der alten Datei bleibt unberührt, sonst griffe die 3-Tage-Grenze nie.
            AppLog.shared.log("Sport", "Sport-Programm \(file) nicht geladen: \(type(of: error))")
            retryAt[file] = now.addingTimeInterval(Self.retryDelay)
        }
    }

    // MARK: XMLTV lesen und auf Sport filtern

    private final class Reader: NSObject, XMLParserDelegate {
        let country: String, from: Date, to: Date
        var channels: [String: GuideChannel] = [:]
        var sportIDs = Set<String>()
        var displayNames: [String: [String]] = [:]
        var programs: [GuideProgram] = []
        private var channelID: String?, element = "", name = ""
        private var progChannel: String?, startRaw: String?, endRaw: String?, title = "", desc = ""
        private var inTitle = false, inDesc = false, inName = false

        init(country: String, from: Date, to: Date) { self.country = country; self.from = from; self.to = to }

        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "channel": channelID = a["id"]; displayNames[a["id"] ?? ""] = []
            case "display-name": inName = true; name = ""
            case "programme": progChannel = a["channel"]; startRaw = a["start"]; endRaw = a["stop"]; title = ""; desc = ""
            case "title": inTitle = true
            case "desc": inDesc = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters s: String) {
            if inName { name += s } else if inTitle { title += s } else if inDesc, desc.count < SportGuideStore.maxText { desc += s }
        }

        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            switch e {
            case "display-name":
                inName = false
                if let id = channelID { displayNames[id, default: []].append(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
            case "channel":
                if let id = channelID, GuideCatalog.isSportChannel(id: id, names: displayNames[id] ?? []) { sportIDs.insert(id) }
                channelID = nil
            case "title": inTitle = false
            case "desc": inDesc = false
            case "programme":
                defer { progChannel = nil }
                guard let ch = progChannel, let sRaw = startRaw, let eRaw = endRaw, let start = Date.fromXMLTV(sRaw), let end = Date.fromXMLTV(eRaw),
                      end >= from, start <= to else { return }
                let t = SportGuideStore.clean(title)
                guard sportIDs.contains(ch) || GuideCatalog.isSportProgram(t) else { return }
                if channels[ch] == nil {
                    let display = displayNames[ch]?.first(where: { !$0.isEmpty }) ?? ch
                    channels[ch] = GuideChannel(id: ch, name: display, country: GuideCatalog.countryOfID(ch) ?? country)
                }
                let text = SportGuideStore.clean(t + " " + String(desc.prefix(SportGuideStore.maxText)))
                programs.append(GuideProgram(channelID: ch, start: start, end: end, title: t, text: text))
            default: break
            }
        }
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func parse(_ stream: InputStream, country: String, from: Date, to: Date) throws -> SportGuide {
        let reader = Reader(country: country, from: from, to: to)
        let parser = XMLParser(stream: stream)
        parser.delegate = reader
        guard parser.parse() else { throw AppError.decoding("XMLTV nicht lesbar") }
        return SportGuide(channels: reader.channels, programs: reader.programs)
    }

    static func serialize(_ guide: SportGuide) -> String {
        var out = ""
        for c in guide.channels.values { out += "C\t\(c.id)\t\(clean(c.name))\t\(c.country)\n" }
        for p in guide.programs { out += "P\t\(p.channelID)\t\(Int(p.start.timeIntervalSince1970))\t\(Int(p.end.timeIntervalSince1970))\t\(clean(p.title))\t\(clean(p.text))\n" }
        return out
    }

    static func readCache(_ url: URL) -> SportGuide? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return deserialize(text)
    }

    static func deserialize(_ text: String) -> SportGuide {
        var channels: [String: GuideChannel] = [:]
        var programs: [GuideProgram] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.count == 4, f[0] == "C" { channels[f[1]] = GuideChannel(id: f[1], name: f[2], country: f[3]) }
            else if f.count == 6, f[0] == "P", let s = TimeInterval(f[2]), let e = TimeInterval(f[3]) {
                programs.append(GuideProgram(channelID: f[1], start: Date(timeIntervalSince1970: s), end: Date(timeIntervalSince1970: e), title: f[4], text: f[5]))
            }
        }
        return SportGuide(channels: channels, programs: programs)
    }
}
