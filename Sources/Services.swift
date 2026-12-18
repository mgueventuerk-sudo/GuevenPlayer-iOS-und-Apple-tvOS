import Foundation

struct M3uEntry: Sendable {
    var name: String
    var url: String
    var logo: String?
    var group: String
    var tvgID: String
    var tvgName: String?
    var catchupType: String?
    var catchupDays: Int
    var catchupSource: String?
    var headers: [String: String]
}

struct M3ULineParser {
    private var pendingInfo: String?
    private var pendingGroup: String?
    private var pendingHeaders: [String: String] = [:]
    private var defaults = (type: Optional<String>.none, days: 0, source: Optional<String>.none)
    private var dropped = 0

    mutating func process(rawLine: String, onHeaderEPG: (String) -> Void, onEntry: (M3uEntry) -> Void) throws {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{FEFF}", with: "")
        if line.count > M3UParser.maxLineLength {
            dropped += 1
            if dropped >= M3UParser.maxDroppedLines { throw AppError.decoding("Die Antwort des Anbieters ist keine gültige M3U-Liste") }
            return
        }
        if line.isEmpty { return }
        let lower = line.lowercased()
        if lower.hasPrefix("#extm3u") {
            let attrs = M3UParser.attributes(in: line)
            if let epg = attrs["url-tvg"] ?? attrs["x-tvg-url"] ?? attrs["tvg-url"], !epg.isEmpty {
                onHeaderEPG(epg.split(separator: ",").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? epg)
            }
            defaults = (attrs["catchup"], Int(attrs["catchup-days"] ?? "") ?? 0, attrs["catchup-source"])
        } else if lower.hasPrefix("#extinf") {
            pendingInfo = line
            pendingGroup = nil
            pendingHeaders.removeAll()
        } else if lower.hasPrefix("#extvlcopt:") {
            if let pair = M3UParser.vlcOption(String(line.dropFirst("#EXTVLCOPT:".count))) {
                M3UParser.putHeader(&pendingHeaders, pair.0, pair.1)
            }
        } else if lower.hasPrefix("#exthttp:") {
            for (key, value) in M3UParser.httpJSON(String(line.dropFirst("#EXTHTTP:".count))) {
                M3UParser.putHeader(&pendingHeaders, key, value)
            }
        } else if lower.hasPrefix("#kodiprop:") {
            DRMProps.apply(kodiProp: String(line.dropFirst("#KODIPROP:".count)), to: &pendingHeaders)
        } else if lower.hasPrefix("#extgrp:") {
            pendingGroup = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("#") {
            return
        } else if let info = pendingInfo {
            onEntry(M3UParser.buildEntry(info: info, extGroup: pendingGroup, url: line, defaults: defaults, headers: pendingHeaders))
            dropped = 0
            pendingInfo = nil
            pendingGroup = nil
            pendingHeaders.removeAll()
        }
    }
}

enum M3UParser {
    static let maxLineLength = 64 * 1024
    static let maxDroppedLines = 100
    static let maxNameLength = 512

    static func parse(data: Data, onHeaderEPG: (String) -> Void = { _ in }, onEntry: (M3uEntry) -> Void) throws {
        try parse(stream: InputStream(data: data), onHeaderEPG: onHeaderEPG, onEntry: onEntry)
    }

    static func parse(stream: InputStream, onHeaderEPG: (String) -> Void = { _ in }, onEntry: (M3uEntry) -> Void) throws {
        var lineParser = M3ULineParser()
        var lineBytes: [UInt8] = []
        lineBytes.reserveCapacity(4096)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)

        func consumeLine() throws {
            if lineBytes.last == 13 { lineBytes.removeLast() }
            guard !lineBytes.isEmpty else { return }
            try autoreleasepool {
                let text = String(bytes: lineBytes, encoding: .utf8) ?? String(bytes: lineBytes, encoding: .isoLatin1) ?? ""
                try lineParser.process(rawLine: text, onHeaderEPG: onHeaderEPG, onEntry: onEntry)
            }
            lineBytes.removeAll(keepingCapacity: true)
        }

        stream.open()
        defer { stream.close() }
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                stream.read(rawBuffer.baseAddress!.assumingMemoryBound(to: UInt8.self), maxLength: rawBuffer.count)
            }
            if count == 0 { break }
            guard count > 0 else { throw AppError.decoding("Playlist-Datei konnte nicht gelesen werden") }
            for byte in buffer[..<count] {
                if byte == 10 {
                    try consumeLine()
                } else if lineBytes.count < maxLineLength * 4 {
                    lineBytes.append(byte)
                }
            }
        }
        try consumeLine()
    }

    static func buildEntry(info: String, extGroup: String?, url: String, defaults: (type: String?, days: Int, source: String?), headers: [String: String]) -> M3uEntry {
        let attrs = attributes(in: info)
        let catchupType = nonEmpty(attrs["catchup"]) ?? defaults.type
        let catchupDays = Int(attrs["catchup-days"] ?? "") ?? Int(attrs["tvg-rec"] ?? "") ?? defaults.days
        var name = displayName(info)
        if name.isEmpty { name = attrs["tvg-name"] ?? "" }
        if name.count > maxNameLength { name = String(name.prefix(maxNameLength)) }
        if name.isEmpty { name = "Unbenannt" }
        return M3uEntry(
            name: name,
            url: url,
            logo: nonEmpty(attrs["tvg-logo"]),
            group: nonEmpty(attrs["group-title"]) ?? nonEmpty(extGroup) ?? "Sonstige",
            tvgID: attrs["tvg-id"] ?? "",
            tvgName: attrs["tvg-name"],
            catchupType: catchupType,
            catchupDays: catchupType == nil ? 0 : max(1, catchupDays),
            catchupSource: nonEmpty(attrs["catchup-source"]) ?? defaults.source,
            headers: headers
        )
    }

    private static let attributeRegex = try? NSRegularExpression(pattern: #"(?<!^)([A-Za-z0-9_-]+)="([^"]*)""#)

    static func attributes(in line: String) -> [String: String] {
        guard let regex = attributeRegex else { return [:] }
        var result: [String: String] = [:]
        let range = NSRange(line.startIndex..., in: line)
        for match in regex.matches(in: line, range: range) {
            if let keyRange = Range(match.range(at: 1), in: line), let valueRange = Range(match.range(at: 2), in: line) {
                result[String(line[keyRange]).lowercased()] = String(line[valueRange])
            }
        }
        return result
    }

    private static func displayName(_ info: String) -> String {
        var inQuotes = false
        var commaIndex: String.Index?
        for index in info.indices {
            if info[index] == "\"" { inQuotes.toggle() }
            if info[index] == "," && !inQuotes {
                commaIndex = index
                break
            }
        }
        guard let commaIndex else { return "" }
        return String(info[info.index(after: commaIndex)...]).trimmingCharacters(in: .whitespaces)
    }

    static func vlcOption(_ option: String) -> (String, String)? {
        guard let equal = option.firstIndex(of: "=") else { return nil }
        let name = option[..<equal].trimmingCharacters(in: .whitespaces).lowercased()
        let value = option[option.index(after: equal)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !value.isEmpty else { return nil }
        switch name {
        case "http-user-agent": return ("User-Agent", value)
        case "http-referrer", "http-referer": return ("Referer", value)
        default: return nil
        }
    }

    static func httpJSON(_ json: String) -> [String: String] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { $0 as? String }.filter { !$0.value.isEmpty }
    }

    static func putHeader(_ headers: inout [String: String], _ name: String, _ value: String) {
        guard name.count <= 128, value.count <= 2048 else { return }
        if headers.count < 16 || headers[name] != nil { headers[name] = value }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

struct M3UImportSnapshot: Sendable {
    var headerEPG: String?
    var categories: [MediaCategory]
    var channels: [Channel]
    var movies: [Movie]
    var series: [Series]
    var episodes: [Episode]
}

struct M3UImportBuilder {
    let accountID: UUID
    let username: String
    let password: String
    var headerEPG: String?
    private var categories: [MediaCategory] = []
    private var channels: [Channel] = []
    private var movies: [Movie] = []
    private var seriesRows: [Series] = []
    private var episodeRows: [Episode] = []
    private var categoryIDs: [String: String] = [:]
    private var seriesIDs: [String: String] = [:]

    init(accountID: UUID, username: String, password: String) {
        self.accountID = accountID
        self.username = username
        self.password = password
    }

    private var usedIDs = Set<String>()
    /// Gleiche URL + gleicher Name ergäben dieselbe ID (Lazy-Listen: doppelte Zellen/Fokus-Sprünge): Suffix macht sie eindeutig.
    private mutating func uniqueID(_ base: String) -> String {
        var id = base, n = 1
        while !usedIDs.insert(id).inserted { n += 1; id = "\(base)#\(n)" }
        return id
    }

    mutating func add(_ entry: M3uEntry) {
        let storedEntryURL = maskCredentials(in: entry.url, username: username, password: password)
        let kind = M3uClassifier.classify(entry: entry, extension: M3uClassifier.fileExtension(entry.url))
        switch kind {
        case .live:
            let cleanedName = NameCleaning.clean(entry.name)
            channels.append(Channel(
                id: uniqueID("\(accountID.uuidString):L:\(stableHash(entry.url, entry.name))"),
                accountID: accountID,
                name: cleanedName.name,
                originalName: entry.name,
                logoURL: entry.logo,
                streamURL: storedEntryURL,
                categoryID: categoryID(for: .live, group: entry.group),
                epgKey: entry.tvgID.isEmpty ? (entry.tvgName ?? entry.name) : entry.tvgID,
                catchupDays: entry.catchupDays,
                catchupType: entry.catchupType,
                catchupSource: entry.catchupSource,
                headers: entry.headers,
                groupKey: entry.name.normalizedChannelGroupKey,
                quality: cleanedName.resolution,
                listPosition: channels.count
            ))
        case .movie:
            let cleanedName = NameCleaning.clean(entry.name)
            movies.append(Movie(
                id: uniqueID("\(accountID.uuidString):M:\(stableHash(entry.url))"),
                accountID: accountID,
                name: cleanedName.name,
                posterURL: entry.logo,
                backdropURL: nil,
                rating: nil,
                year: M3uClassifier.year(entry.name),
                streamURL: storedEntryURL,
                plot: nil,
                durationSec: nil,
                remoteID: "",
                categoryID: categoryID(for: .movie, group: entry.group),
                badges: cleanedName.resolution.map { [$0] } ?? [],
                headers: entry.headers,
                originalName: cleanedName.original
            ))
        case .series:
            let info = M3uClassifier.seriesInfo(entry.name) ?? M3uSeriesInfo(seriesName: entry.name, season: 1, episode: episodeRows.count + 1)
            let seriesLookup = entry.group + "|" + info.seriesName
            let seriesID = seriesIDs[seriesLookup] ?? "\(accountID.uuidString):S:\(stableHash(entry.group, info.seriesName))"
            if seriesIDs[seriesLookup] == nil {
                seriesIDs[seriesLookup] = seriesID
                let cleanedSeries = NameCleaning.clean(entry.name)
                let cleanedSeriesName = NameCleaning.clean(info.seriesName)
                seriesRows.append(Series(
                    id: seriesID,
                    accountID: accountID,
                    name: cleanedSeriesName.name,
                    originalName: cleanedSeriesName.original,
                    posterURL: entry.logo,
                    backdropURL: nil,
                    rating: nil,
                    year: M3uClassifier.year(entry.name),
                    plot: nil,
                    remoteID: "",
                    categoryID: categoryID(for: .series, group: entry.group),
                    badges: cleanedSeries.resolution.map { [$0] } ?? []
                ))
            }
            episodeRows.append(Episode(
                id: uniqueID("\(accountID.uuidString):E:\(stableHash(entry.url))"),
                accountID: accountID,
                seriesID: seriesID,
                season: info.season,
                episode: info.episode,
                title: entry.name,
                streamURL: storedEntryURL,
                imageURL: entry.logo,
                plot: nil,
                durationSec: nil,
                containerExtension: M3uClassifier.fileExtension(entry.url),
                headers: entry.headers
            ))
        }
    }

    private mutating func categoryID(for type: ContentType, group: String) -> String {
        let lookupKey = type.rawValue + "|" + group
        if let existing = categoryIDs[lookupKey] { return existing }
        let id = "\(accountID.uuidString):\(type.rawValue):\(stableHash(group))"
        categoryIDs[lookupKey] = id
        categories.append(MediaCategory(id: id, name: group, type: type, accountID: accountID))
        return id
    }

    func snapshot() -> M3UImportSnapshot {
        M3UImportSnapshot(headerEPG: headerEPG, categories: categories, channels: channels, movies: movies, series: seriesRows, episodes: episodeRows)
    }
}

enum M3UImportWorker {
    static func snapshot(data: Data, accountID: UUID, username: String, password: String) throws -> M3UImportSnapshot {
        var builder = M3UImportBuilder(accountID: accountID, username: username, password: password)
        try M3UParser.parse(data: data, onHeaderEPG: { builder.headerEPG = $0 }, onEntry: { builder.add($0) })
        return builder.snapshot()
    }

    static func snapshot(fileURL: URL, accountID: UUID, username: String, password: String) throws -> M3UImportSnapshot {
        guard let stream = InputStream(url: fileURL) else { throw AppError.decoding("Playlist-Datei konnte nicht gelesen werden") }
        var builder = M3UImportBuilder(accountID: accountID, username: username, password: password)
        try M3UParser.parse(stream: stream, onHeaderEPG: { builder.headerEPG = $0 }, onEntry: { builder.add($0) })
        return builder.snapshot()
    }

    static func stream(url: URL, accountID: UUID, username: String, password: String) async throws -> M3UImportSnapshot {
        var request = URLRequest(url: url)
        request.timeoutInterval = 90
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: NoDowngradeRedirect.shared)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError.network("Server antwortet mit HTTP \(http.statusCode)")
        }
        var parser = M3ULineParser()
        var builder = M3UImportBuilder(accountID: accountID, username: username, password: password)
        var totalBytes = 0
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            totalBytes += line.utf8.count + 1
            guard totalBytes < 256 * 1024 * 1024 else { throw AppError.network("Playlist ist zu groß") }
            try autoreleasepool {
                try parser.process(rawLine: line, onHeaderEPG: { builder.headerEPG = $0 }, onEntry: { builder.add($0) })
            }
        }
        return builder.snapshot()
    }
}

final class XtreamService: @unchecked Sendable {
    private let session: URLSession
    private let retryDelays: [TimeInterval]

    init(protocolClasses: [AnyClass]? = nil, retryDelays: [TimeInterval] = [1, 3]) {
        self.retryDelays = retryDelays
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = protocolClasses
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: NoDowngradeRedirect.shared, delegateQueue: nil)
    }

    func verify(account: PlaylistAccount, password: String) async throws -> (active: Int?, max: Int?, expires: Date?) {
        let data = try await request(playerAPI(account: account, password: password), allowInsecureHTTP: account.allowInsecureHTTP)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = object["user_info"] as? [String: Any] else { return (nil, nil, nil) }
        let auth = stringValue(user["auth"])
        if auth == "0" || auth.lowercased() == "false" { throw AppError.credentialsRejected }
        let active = intValue(user["active_cons"])
        let max = intValue(user["max_connections"])
        let expires = intValue(user["exp_date"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        return (active, max, expires)
    }

    /// Kurz-EPG eines Senders (`get_short_epg`): Titel sind Base64, Zeiten Unix-Sekunden.
    func shortEpg(account: PlaylistAccount, password: String, streamID: String, limit: Int = 12) async throws -> [EpgShow] {
        let data = try await request(playerAPI(account: account, password: password, action: "get_short_epg", extra: ["stream_id": streamID, "limit": String(limit)]), allowInsecureHTTP: account.allowInsecureHTTP)
        return Self.parseShortEpg(data)
    }

    static func parseShortEpg(_ data: Data) -> [EpgShow] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["epg_listings"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            let start = (row["start_timestamp"] as? String).flatMap(TimeInterval.init) ?? (row["start_timestamp"] as? NSNumber)?.doubleValue
            guard let start, let raw = row["title"] as? String, !raw.isEmpty else { return nil }
            let title = Data(base64Encoded: raw).flatMap { String(data: $0, encoding: .utf8) } ?? raw
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return EpgShow(title: title, start: Date(timeIntervalSince1970: start))
        }
    }

    /// Nur die Gruppenlisten (klein, schnell): damit vor dem vollen Import nach den gewünschten Ländern gefragt werden kann.
    func previewCategories(account: PlaylistAccount, password: String) async -> [MediaCategory] {
        var result: [MediaCategory] = []
        let specs: [(String, String, ContentType)] = [("get_live_categories", "live", .live), ("get_vod_categories", "movie", .movie), ("get_series_categories", "series", .series)]
        for (action, prefix, type) in specs {
            guard let rows = try? await fetchArray(account: account, password: password, action: action) else { continue }
            result += rows.map { row in
                MediaCategory(id: "\(account.id.uuidString):\(prefix).\(stringValue(row["category_id"]))", name: stringValue(row["category_name"]), type: type, accountID: account.id)
            }
        }
        return result
    }

    func importContent(account: PlaylistAccount, password: String, hiddenCountries: Set<String> = []) async throws -> (categories: [MediaCategory], channels: [Channel], movies: [Movie], series: [Series], warnings: [String], failed: Set<ContentType>) {
        var warnings: [String] = []
        var failed = Set<ContentType>()
        var categories: [MediaCategory] = []
        var channels: [Channel] = []
        var movies: [Movie] = []
        var series: [Series] = []

        /// Gruppen ausgeblendeter Länder schon hier verwerfen: So entstehen ihre Zeilen gar nicht erst im Speicher (Apple TV wird sonst beendet).
        func hiddenIDs(_ cats: [[String: Any]]) -> Set<String> {
            guard !hiddenCountries.isEmpty else { return [] }
            return Set(cats.compactMap { row in
                hiddenCountries.contains(stringValue(row["category_name"]).countryHint ?? CountryFilter.other) ? stringValue(row["category_id"]) : nil
            })
        }
        func visible(_ rows: [[String: Any]], hidden: Set<String>) -> [[String: Any]] {
            hidden.isEmpty ? rows : rows.filter { !hidden.contains(stringValue($0["category_id"])) }
        }
        var hiddenLive = Set<String>(), hiddenMovie = Set<String>(), hiddenSeries = Set<String>()

        do {
            let cats = try await fetchArray(account: account, password: password, action: "get_live_categories")
            hiddenLive = hiddenIDs(cats)
            categories += cats.filter { !hiddenLive.contains(stringValue($0["category_id"])) }.map { row in
                MediaCategory(id: "\(account.id.uuidString):live.\(stringValue(row["category_id"]))", name: stringValue(row["category_name"]), type: .live, accountID: account.id)
            }
        } catch { warnings.append("Live-Kategorien konnten nicht geladen werden"); failed.insert(.live) }

        do {
            let rows = visible(try await fetchArray(account: account, password: password, action: "get_live_streams"), hidden: hiddenLive)
            channels = rows.enumerated().map { index, row in
                let id = stringValue(row["stream_id"])
                let name = stringValue(row["name"])
                let category = stringValue(row["category_id"])
                let cleanedName = NameCleaning.clean(name)
                return Channel(
                    id: "\(account.id.uuidString):live:\(id)",
                    accountID: account.id,
                    name: cleanedName.name,
                    originalName: name,
                    logoURL: nonEmpty(stringValue(row["stream_icon"])),
                    streamURL: "xt://\(account.id.uuidString)/live/\(id).ts",
                    categoryID: "\(account.id.uuidString):live.\(category)",
                    epgKey: stringValue(row["epg_channel_id"]),
                    catchupDays: intValue(row["tv_archive_duration"]) ?? 0,
                    groupKey: name.normalizedChannelGroupKey,
                    quality: cleanedName.resolution,
                    listPosition: index
                )
            }
        } catch { warnings.append("Live-Sender konnten nicht geladen werden"); failed.insert(.live) }

        do {
            let cats = try await fetchArray(account: account, password: password, action: "get_vod_categories")
            hiddenMovie = hiddenIDs(cats)
            categories += cats.filter { !hiddenMovie.contains(stringValue($0["category_id"])) }.map { row in
                MediaCategory(id: "\(account.id.uuidString):movie.\(stringValue(row["category_id"]))", name: stringValue(row["category_name"]), type: .movie, accountID: account.id)
            }
        } catch { warnings.append("Film-Kategorien konnten nicht geladen werden"); failed.insert(.movie) }

        do {
            let rows = visible(try await fetchArray(account: account, password: password, action: "get_vod_streams"), hidden: hiddenMovie)
            movies = rows.map { row in
                let id = stringValue(row["stream_id"])
                let ext = nonEmpty(stringValue(row["container_extension"])) ?? "mp4"
                let name = stringValue(row["name"])
                let cleanedName = NameCleaning.clean(name)
                return Movie(
                    id: "\(account.id.uuidString):movie:\(id)",
                    accountID: account.id,
                    name: cleanedName.name,
                    posterURL: nonEmpty(stringValue(row["stream_icon"])),
                    backdropURL: nil,
                    rating: doubleValue(row["rating"]),
                    year: yearValue(row),
                    streamURL: "xt://\(account.id.uuidString)/movie/\(id).\(ext)",
                    plot: nonEmpty(stringValue(row["plot"])),
                    durationSec: nil,
                    remoteID: id,
                    categoryID: "\(account.id.uuidString):movie.\(stringValue(row["category_id"]))",
                    badges: cleanedName.resolution.map { [$0] } ?? [],
                    originalName: cleanedName.original
                )
            }
        } catch { warnings.append("Filme konnten nicht geladen werden"); failed.insert(.movie) }

        do {
            let cats = try await fetchArray(account: account, password: password, action: "get_series_categories")
            hiddenSeries = hiddenIDs(cats)
            categories += cats.filter { !hiddenSeries.contains(stringValue($0["category_id"])) }.map { row in
                MediaCategory(id: "\(account.id.uuidString):series.\(stringValue(row["category_id"]))", name: stringValue(row["category_name"]), type: .series, accountID: account.id)
            }
        } catch { warnings.append("Serien-Kategorien konnten nicht geladen werden"); failed.insert(.series) }

        do {
            let rows = visible(try await fetchArray(account: account, password: password, action: "get_series"), hidden: hiddenSeries)
            series = rows.map { row in
                let id = stringValue(row["series_id"])
                let name = stringValue(row["name"])
                let cleanedName = NameCleaning.clean(name)
                return Series(
                    id: "\(account.id.uuidString):series:\(id)",
                    accountID: account.id,
                    name: cleanedName.name,
                    originalName: cleanedName.original,
                    posterURL: imageValue(row["cover"]),
                    backdropURL: imageValue(row["backdrop_path"]),
                    rating: doubleValue(row["rating"]),
                    year: yearValue(row),
                    plot: nonEmpty(stringValue(row["plot"])),
                    remoteID: id,
                    categoryID: "\(account.id.uuidString):series.\(stringValue(row["category_id"]))",
                    badges: cleanedName.resolution.map { [$0] } ?? []
                )
            }
        } catch { warnings.append("Serien konnten nicht geladen werden"); failed.insert(.series) }

        return (categories, channels, movies, series, warnings, failed)
    }

    func seriesEpisodes(account: PlaylistAccount, password: String, series: Series) async throws -> [Episode] {
        let data = try await request(playerAPI(account: account, password: password, action: "get_series_info", extra: ["series_id": series.remoteID]), allowInsecureHTTP: account.allowInsecureHTTP)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let episodesObject = object["episodes"] as? [String: Any] else { return [] }
        var result: [Episode] = []
        for (seasonKey, value) in episodesObject {
            guard let season = Int(seasonKey), let rows = value as? [[String: Any]] else { continue }
            for row in rows {
                let episodeNumber = intValue(row["episode_num"]) ?? 0
                let remoteID = stringValue(row["id"])
                let ext = nonEmpty(stringValue(row["container_extension"])) ?? "mp4"
                let title = nonEmpty(stringValue(row["title"])) ?? "Folge \(episodeNumber)"
                let info = row["info"] as? [String: Any]
                result.append(Episode(
                    id: "\(account.id.uuidString):episode:\(remoteID)",
                    accountID: account.id,
                    seriesID: series.id,
                    season: season,
                    episode: episodeNumber,
                    title: title,
                    streamURL: "xt://\(account.id.uuidString)/series/\(remoteID).\(ext)",
                    imageURL: nonEmpty(stringValue(info?["movie_image"])),
                    plot: nonEmpty(stringValue(info?["plot"])),
                    durationSec: intValue(info?["duration_secs"]),
                    containerExtension: ext
                ))
            }
        }
        return result.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
    }

    func vodInfo(account: PlaylistAccount, password: String, movie: Movie) async throws -> Movie {
        let data = try await request(playerAPI(account: account, password: password, action: "get_vod_info", extra: ["vod_id": movie.remoteID]), allowInsecureHTTP: account.allowInsecureHTTP)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return movie }
        let info = object["info"] as? [String: Any] ?? object
        var copy = movie
        if let plot = nonEmpty(stringValue(info["plot"])) { copy.plot = plot }
        if let backdrop = imageValue(info["backdrop_path"]) { copy.backdropURL = backdrop }
        if let poster = imageValue(info["movie_image"]) ?? imageValue(info["cover"]) { copy.posterURL = poster }
        if let rating = doubleValue(info["rating"]) { copy.rating = rating }
        if let duration = intValue(info["duration_secs"]) { copy.durationSec = duration }
        if copy.year == nil { copy.year = yearValue(info) }
        return copy
    }

    func resolveStreamURL(account: PlaylistAccount, password: String, placeholder: String) -> String? {
        guard placeholder.hasPrefix("xt://") else { return placeholder }
        let trimmed = placeholder.replacingOccurrences(of: "xt://", with: "")
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts[0] == account.id.uuidString else { return nil }
        if parts.count == 5, parts[1] == "timeshift" {
            return "\(account.serverURL)/timeshift/\(account.username.urlPathEncoded)/\(password.urlPathEncoded)/\(parts[2])/\(parts[3])/\(parts[4])"
        }
        guard parts.count == 3 else { return nil }
        return "\(account.serverURL)/\(parts[1])/\(account.username.urlPathEncoded)/\(password.urlPathEncoded)/\(parts[2])"
    }

    private func playerAPI(account: PlaylistAccount, password: String, action: String? = nil, extra: [String: String] = [:]) -> String {
        guard var components = URLComponents(string: "\(account.serverURL)/player_api.php") else { return "\(account.serverURL)/player_api.php" }
        var items = [
            URLQueryItem(name: "username", value: account.username),
            URLQueryItem(name: "password", value: password)
        ]
        if let action { items.append(URLQueryItem(name: "action", value: action)) }
        items.append(contentsOf: extra.map { URLQueryItem(name: $0.key, value: $0.value) })
        components.queryItems = items
        return components.url?.absoluteString ?? "\(account.serverURL)/player_api.php"
    }

    func xmltvURL(account: PlaylistAccount, password: String) -> String {
        "\(account.serverURL)/xmltv.php?username=\(account.username.urlQueryEncoded)&password=\(password.urlQueryEncoded)"
    }

    private func fetchArray(account: PlaylistAccount, password: String, action: String) async throws -> [[String: Any]] {
        let data = try await request(playerAPI(account: account, password: password, action: action), allowInsecureHTTP: account.allowInsecureHTTP)
        AppLog.shared.mark("\(action): \(data.count / 1_048_576) MB geladen")
        let object = try JSONSerialization.jsonObject(with: data)
        var result: [[String: Any]] = []
        if let rows = object as? [[String: Any]] {
            result = rows
        } else if let dict = object as? [String: Any] {
            for key in ["streams", "categories", "series", "data", "results"] {
                if let rows = dict[key] as? [[String: Any]] { result = rows; break }
            }
        }
        AppLog.shared.mark("\(action): \(result.count) Zeilen gelesen")
        return result
    }

    private func request(_ urlString: String, allowInsecureHTTP: Bool) async throws -> Data {
        guard let url = URL(string: urlString) else { throw AppError.invalidInput("Ungültige Adresse") }
        if url.isInsecureHTTP && !allowInsecureHTTP {
            throw AppError.network("HTTP ist für diesen Zugang gesperrt – bei Bedarf in den Zugangseinstellungen freigeben")
        }
        let started = Date()
        let label = "\(url.host ?? "?")\(url.lastPathComponent.isEmpty ? "" : "/" + url.lastPathComponent)"
        var attempt = 0
        while true {
            // Auf Datei laden statt in den Speicher: Die Größe wird geprüft, bevor die Antwort im RAM landet.
            let downloaded: (URL, URLResponse)
            do {
                downloaded = try await session.download(from: url)
            } catch {
                AppLog.shared.log("Netz", "\(label) fehlgeschlagen nach \(String(format: "%.1f", Date().timeIntervalSince(started))) s: \(error.localizedDescription)")
                throw error
            }
            let (fileURL, response) = downloaded
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
            AppLog.shared.log("Netz", "\(label) → HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1), \(size / 1024) KB, \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            if let wait = Self.retryWait(response: response, attempt: attempt, delays: retryDelays) {
                attempt += 1
                AppLog.shared.log("Netz", "\(label): neuer Versuch \(attempt)/\(retryDelays.count) in \(String(format: "%.1f", wait)) s")
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            guard let http = response as? HTTPURLResponse else { throw AppError.network("Keine gültige Serverantwort") }
            if http.statusCode == 401 || http.statusCode == 403 { throw AppError.credentialsRejected }
            guard (200..<300).contains(http.statusCode) else { throw AppError.network("Server antwortet mit HTTP \(http.statusCode)") }
            guard size < 256 * 1024 * 1024 else { throw AppError.network("Antwort ist zu groß") }
            return try Data(contentsOf: fileURL, options: .mappedIfSafe)
        }
    }

    /// Wartezeit bis zum nächsten Versuch bei 429/5xx (Retry-After gedeckelt auf 10 s); nil = nicht wiederholen.
    static func retryWait(response: URLResponse, attempt: Int, delays: [TimeInterval]) -> TimeInterval? {
        guard let http = response as? HTTPURLResponse, attempt < delays.count,
              http.statusCode == 429 || (500...599).contains(http.statusCode) else { return nil }
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
        return max(delays[attempt], min(max(retryAfter, 0), 10))
    }

    private func stringValue(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        case is NSNull: return ""
        case .some(let other): return String(describing: other)
        case .none: return ""
        }
    }

    private func intValue(_ value: Any?) -> Int? {
        switch value {
        case let int as Int: return int
        case let number as NSNumber: return number.intValue
        case let string as String: return Int(string)
        default: return nil
        }
    }

    private func doubleValue(_ value: Any?) -> Double? {
        switch value {
        case let double as Double: return double
        case let number as NSNumber: return number.doubleValue
        case let string as String: return Double(string.replacingOccurrences(of: ",", with: "."))
        default: return nil
        }
    }

    private func yearValue(_ row: [String: Any]) -> String? {
        for key in ["year", "releasedate", "releaseDate"] {
            let value = stringValue(row[key])
            if value.count >= 4 { return String(value.prefix(4)) }
        }
        return nil
    }

    private func dateValue(_ value: Any?) -> Date? {
        if let number = value as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        if let string = value as? String {
            if let timestamp = Double(string) { return Date(timeIntervalSince1970: timestamp) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.date(from: string)
        }
        return nil
    }

    private func decodeBase64IfNeeded(_ value: String) -> String {
        guard value.count >= 8,
              value.range(of: #"^[A-Za-z0-9+/]+={0,2}$"#, options: .regularExpression) != nil,
              let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8),
              !decoded.isEmpty,
              decoded.unicodeScalars.allSatisfy({ !$0.properties.isNoncharacterCodePoint }) else { return value }
        return decoded
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value != "null" else { return nil }
        return value
    }

    /// Bild-URL aus einem Feld: Xtream liefert `backdrop_path` oft als Liste ["https://…"], nicht als Text.
    private func imageValue(_ value: Any?) -> String? {
        if let list = value as? [Any] { return list.lazy.compactMap { ImageURL.clean($0 as? String) }.first }
        return ImageURL.clean(value as? String)
    }
}

enum ImageURL {
    /// Erste http(s)-Adresse im Text (auch aus einer als Text gespeicherten Liste); sonst nil.
    static func clean(_ raw: String?) -> String? {
        guard let raw, let r = raw.range(of: #"https?://[^\s"'\\)]+"#, options: .regularExpression) else { return nil }
        return String(raw[r])
    }
}

final class XMLTVParser: NSObject, XMLParserDelegate {
    private var programs: [EpgProgram] = []
    private var channelMap: [String: String] = [:]
    private var currentElement = ""
    private var currentChannelID: String?
    private var currentProgramChannel: String?
    private var currentStartRaw: String?
    private var currentEndRaw: String?
    private var currentTitle = ""
    private var currentDescription = ""
    private var inTitle = false
    private var inDescription = false
    /// Anzeigenamen je XMLTV-Sender (id → alle `<display-name>`), Grundlage der Namenszuordnung nach dem Import.
    private(set) var displayNames: [String: [String]] = [:]
    /// Normalisierte Namen/IDs der eigenen Sender: XMLTV-Sender mit passendem Namen oder bereinigter ID werden übernommen (wie Android `Wanted.accepts`).
    fileprivate var wantedNames: Set<String>?
    fileprivate var acceptedIDs = Set<String>()
    private var currentNames: [String] = []
    private var currentNameBuffer = ""
    private var inDisplayName = false

    private var maxPrograms = 250_000
    /// Nur Programme dieser Sender (Schlüssel roh oder normalisiert) und innerhalb des Zeitfensters behalten:
    /// Anbieter-EPGs mit Zehntausenden Sendern und Millionen Sendungen sprengen sonst den Speicher.
    fileprivate var wantedChannels: Set<String>?
    private var windowStart: Date?
    private var windowEnd: Date?
    fileprivate var wantedCache: [String: Bool] = [:]
    static let maxDescriptionLength = 400

    func parse(data: Data, maxPrograms: Int = 250_000) -> (programs: [EpgProgram], channels: [String: String]) {
        parse(stream: InputStream(data: data), maxPrograms: maxPrograms)
    }

    func parse(stream: InputStream, maxPrograms: Int = 250_000, wantedChannels: Set<String>? = nil, wantedNames: Set<String>? = nil, window: ClosedRange<Date>? = nil) -> (programs: [EpgProgram], channels: [String: String]) {
        self.maxPrograms = maxPrograms
        self.wantedChannels = wantedChannels
        self.wantedNames = wantedNames
        displayNames.removeAll()
        acceptedIDs.removeAll()
        windowStart = window?.lowerBound
        windowEnd = window?.upperBound
        wantedCache.removeAll()
        programs.removeAll()
        channelMap.removeAll()
        let parser = XMLParser(stream: stream)
        parser.delegate = self
        parser.parse()
        return (programs, channelMap)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        switch elementName {
        case "channel":
            currentChannelID = attributeDict["id"]
            currentNames = []
        case "display-name":
            inTitle = false
            inDisplayName = true
            currentNameBuffer = ""
        case "programme":
            currentProgramChannel = attributeDict["channel"]
            currentStartRaw = attributeDict["start"]
            currentEndRaw = attributeDict["stop"]
            currentTitle = ""
            currentDescription = ""
        case "title":
            inTitle = true
        case "desc":
            inDescription = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement == "display-name", let id = currentChannelID {
            channelMap[id, default: ""] += string
            if inDisplayName { currentNameBuffer += string }
        } else if inTitle {
            currentTitle += string
        } else if inDescription {
            currentDescription += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "display-name":
            inDisplayName = false
            let name = currentNameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { currentNames.append(name) }
        case "channel":
            if let id = currentChannelID, !currentNames.isEmpty {
                displayNames[id] = currentNames
                if let names = wantedNames,
                   names.contains(NameNormalizer.normalizeEpgId(id)) || currentNames.contains(where: { names.contains(NameNormalizer.normalize($0)) }) {
                    acceptedIDs.insert(id)
                }
            }
            currentChannelID = nil
        case "title": inTitle = false
        case "desc": inDescription = false
        case "programme":
            // Erst den billigen Filter (Sender, Titel), Datumsumrechnung nur für Treffer.
            if let channel = currentProgramChannel, !currentTitle.isEmpty, isWanted(channel),
               let start = currentStartRaw.flatMap(Date.fromXMLTV), let end = currentEndRaw.flatMap(Date.fromXMLTV),
               (windowStart.map { end >= $0 } ?? true), (windowEnd.map { start <= $0 } ?? true) {
                if programs.count >= maxPrograms { parser.abortParsing(); return }
                programs.append(EpgProgram(
                    id: stableHash(channel, String(start.timeIntervalSince1970), currentTitle),
                    channelKey: channel,
                    title: currentTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: Self.shortDescription(currentDescription),
                    start: start,
                    end: end
                ))
            }
            currentProgramChannel = nil
            currentStartRaw = nil
            currentEndRaw = nil
        default:
            break
        }
    }
}


extension XMLTVParser {
    fileprivate func isWanted(_ channel: String) -> Bool {
        guard let wanted = wantedChannels else { return true }
        if acceptedIDs.contains(channel) { return true }
        if let cached = wantedCache[channel] { return cached }
        let result = wanted.contains(channel) || wanted.contains(channel.normalizedMatchKey)
        wantedCache[channel] = result
        return result
    }

    fileprivate static func shortDescription(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > maxDescriptionLength ? String(trimmed.prefix(maxDescriptionLength)) + "…" : trimmed
    }
}

struct CastMember: Identifiable, Hashable, Sendable {
    var name: String
    var character: String?
    var photoURL: String?
    var id: String { name + (character ?? "") }
}

struct TMDBMetadata: Sendable {
    var tmdbID: Int? = nil
    var posterURL: String?
    var backdropURL: String?
    var overview: String?
    var rating: Double?
    var year: String?
}

private struct TMDBSearchResponse: Decodable {
    struct Result: Decodable {
        var id: Int?
        var posterPath: String?
        var backdropPath: String?
        var overview: String?
        var voteAverage: Double?
        var releaseDate: String?
        var firstAirDate: String?
        var title: String?
        var name: String?
        var originalTitle: String?
        var originalName: String?

        enum CodingKeys: String, CodingKey {
            case id, title, name
            case originalTitle = "original_title"
            case originalName = "original_name"
            case posterPath = "poster_path"
            case backdropPath = "backdrop_path"
            case overview
            case voteAverage = "vote_average"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
        }
    }
    var results: [Result]
}

/// Ein TMDB-Suchtreffer zur Handauswahl („Anderen TMDB-Treffer wählen“).
struct TmdbCandidate: Identifiable, Hashable, Sendable {
    var id: Int
    var title: String
    var year: String?
    var metadata: TMDBMetadata
}

extension TMDBMetadata: Hashable {}

final class TMDBService: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    func searchMovie(title: String, year: String?, apiKey: String) async throws -> TMDBMetadata? {
        try await search(kind: "movie", title: title, year: year, apiKey: apiKey)
    }

    func searchSeries(title: String, year: String?, apiKey: String) async throws -> TMDBMetadata? {
        try await search(kind: "tv", title: title, year: year, apiKey: apiKey)
    }

    /// Besetzung (bis zu 20 Personen) eines Titels; leer bei Fehlern.
    func cast(series: Bool, tmdbID: Int, apiKey: String) async -> [CastMember] {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(series ? "tv" : "movie")/\(tmdbID)/credits")
        components?.queryItems = [URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "language", value: "de-DE")]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 8 * 1024 * 1024,
              let decoded = try? JSONDecoder().decode(CastResponse.self, from: data) else { return [] }
        var seen = Set<String>()
        return decoded.cast.prefix(30).compactMap { person in
            let key = person.name + (person.character ?? "")
            guard seen.insert(key).inserted else { return nil }
            return CastMember(name: person.name, character: person.character?.isEmpty == false ? person.character : nil,
                              photoURL: person.profilePath.map { "https://image.tmdb.org/t/p/w185\($0)" })
        }.prefix(20).map { $0 }
    }

    /// Titel-Logo (transparentes PNG) von TMDB: bevorzugt Deutsch, dann Englisch/ohne Sprache, innerhalb davon die beste Bewertung.
    func logo(series: Bool, tmdbID: Int, apiKey: String) async -> String? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(series ? "tv" : "movie")/\(tmdbID)/images")
        components?.queryItems = [URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "include_image_language", value: "de,en,null")]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 8 * 1024 * 1024,
              let decoded = try? JSONDecoder().decode(ImagesResponse.self, from: data) else { return nil }
        return Self.pickLogo(decoded.logos).map { "https://image.tmdb.org/t/p/w500\($0)" }
    }

    struct LogoCandidate: Decodable, Sendable {
        var filePath: String
        var language: String?
        var voteAverage: Double?
        enum CodingKeys: String, CodingKey { case language; case filePath = "file_path"; case voteAverage = "vote_average" }
    }
    fileprivate struct ImagesResponse: Decodable { var logos: [LogoCandidate] }

    static func pickLogo(_ logos: [LogoCandidate]) -> String? {
        func tier(_ l: LogoCandidate) -> Int {
            switch l.language { case "de": return 0; case "en": return 1; case nil: return 2; default: return 3 }
        }
        let usable = logos.filter { !$0.filePath.lowercased().hasSuffix(".svg") && tier($0) < 3 }
        return usable.enumerated().min { a, b in
            (tier(a.element), -(a.element.voteAverage ?? 0), a.offset) < (tier(b.element), -(b.element.voteAverage ?? 0), b.offset)
        }?.element.filePath
    }

    private struct CastResponse: Decodable {
        struct Person: Decodable {
            var name: String
            var character: String?
            var profilePath: String?
            enum CodingKeys: String, CodingKey { case name, character; case profilePath = "profile_path" }
        }
        var cast: [Person]
    }

    /// Bis zu 10 Treffer für die Handauswahl; Fehler werden geworfen (die Oberfläche zeigt sie an).
    func candidates(series: Bool, query: String, apiKey: String) async throws -> [TmdbCandidate] {
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(series ? "tv" : "movie")")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "language", value: "de-DE"), URLQueryItem(name: "include_adult", value: "false"),
        ]
        guard let url = components?.url else { throw AppError.invalidInput("TMDB-Anfrage ist ungültig") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.network("TMDB antwortet nicht") }
        guard http.statusCode != 401 else { throw AppError.network("TMDB-API-Schlüssel ungültig") }
        guard (200..<300).contains(http.statusCode) else { throw AppError.network("TMDB antwortet mit HTTP \(http.statusCode)") }
        guard data.count < 8 * 1024 * 1024 else { throw AppError.network("TMDB-Antwort ist zu groß") }
        let decoded = try JSONDecoder().decode(TMDBSearchResponse.self, from: data)
        return decoded.results.prefix(10).enumerated().compactMap { index, r in
            guard let title = r.title ?? r.name else { return nil }
            let date = r.releaseDate ?? r.firstAirDate ?? ""
            let year = date.count >= 4 ? String(date.prefix(4)) : nil
            return TmdbCandidate(
                id: index, title: title, year: year,
                metadata: TMDBMetadata(posterURL: r.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                                       backdropURL: r.backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" },
                                       overview: r.overview?.isEmpty == false ? r.overview : nil, rating: r.voteAverage, year: year))
        }
    }

    /// Erster exakter Treffer, sonst erster ähnlicher – nie blind das erste Ergebnis (Port von TmdbTitleMatcher).
    fileprivate static func bestMatch(_ results: [TMDBSearchResponse.Result], libraryTitle: String) -> TMDBSearchResponse.Result? {
        var approximate: TMDBSearchResponse.Result?
        for result in results.prefix(8) {
            let names = [result.title, result.name, result.originalTitle, result.originalName].compactMap { $0 }.filter { !$0.isEmpty }
            switch TmdbTitleMatcher.compare(catalogTitles: names, libraryTitle: libraryTitle) {
            case .exact?: return result
            case .approximate?: if approximate == nil { approximate = result }
            case nil: break
            }
        }
        return approximate
    }

    private func search(kind: String, title: String, year: String?, apiKey: String) async throws -> TMDBMetadata? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(kind)")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "language", value: "de-DE"),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if let year, !year.isEmpty {
            components?.queryItems?.append(URLQueryItem(name: kind == "movie" ? "year" : "first_air_date_year", value: year))
        }
        guard let url = components?.url else { throw AppError.invalidInput("TMDB-Anfrage ist ungültig") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.network("TMDB antwortet nicht") }
        guard (200..<300).contains(http.statusCode) else { throw AppError.network("TMDB antwortet mit HTTP \(http.statusCode)") }
        guard data.count < 8 * 1024 * 1024 else { throw AppError.network("TMDB-Antwort ist zu groß") }
        let decoded = try JSONDecoder().decode(TMDBSearchResponse.self, from: data)
        guard let first = Self.bestMatch(decoded.results, libraryTitle: title) else {
            // Das Jahr des Anbieters passt bei Serien oft nicht zum Erstausstrahlungsjahr: ohne Jahr noch einmal suchen.
            if let year, !year.isEmpty { return try await search(kind: kind, title: title, year: nil, apiKey: apiKey) }
            return nil
        }
        return TMDBMetadata(
            tmdbID: first.id,
            posterURL: first.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
            backdropURL: first.backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" },
            overview: first.overview?.isEmpty == false ? first.overview : nil,
            rating: first.voteAverage,
            year: String((first.releaseDate ?? first.firstAirDate ?? "").prefix(4)).isEmpty ? nil : String((first.releaseDate ?? first.firstAirDate ?? "").prefix(4))
        )
    }
}

/// Wählbare ESPN-Ligen (wie Android `EspnSource.LEAGUES`, ohne Tennis); „Ligen wählen“ listet diese einzeln.
struct SportLeague: Identifiable, Hashable, Sendable {
    let sport: String
    let slug: String
    let label: String
    var id: String { key }
    var key: String { "espn:\(sport)/\(slug)" }
    var url: String { "https://site.api.espn.com/apis/site/v2/sports/\(sport)/\(slug)/scoreboard" }
    var group: String { canonicalSportGroup(sport: sport, league: label) }
}

enum SportCatalog {
    static let all: [SportLeague] = [
        ("soccer", "ger.1", "Bundesliga"), ("soccer", "ger.2", "2. Bundesliga"), ("soccer", "ger.dfb_pokal", "DFB-Pokal"),
        ("soccer", "uefa.champions", "Champions League"), ("soccer", "uefa.europa", "Europa League"),
        ("soccer", "uefa.europa.conf", "Conference League"), ("soccer", "uefa.nations", "Nations League"),
        ("soccer", "fifa.worldq.uefa", "WM-Qualifikation Europa"), ("soccer", "eng.1", "Premier League"),
        ("soccer", "esp.1", "LaLiga"), ("soccer", "ita.1", "Serie A"), ("soccer", "fra.1", "Ligue 1"),
        ("soccer", "tur.1", "Süper Lig"), ("soccer", "ned.1", "Eredivisie"), ("soccer", "aut.1", "Österreichische Bundesliga"),
        ("soccer", "eng.fa", "FA Cup"), ("soccer", "fifa.world", "Weltmeisterschaft"), ("soccer", "uefa.euro", "Europameisterschaft"),
        ("soccer", "uefa.euroq", "EM-Qualifikation"), ("soccer", "fifa.friendly", "Länderspiele"),
        ("mma", "ufc", "UFC"), ("racing", "f1", "Formel 1"), ("basketball", "nba", "NBA"), ("football", "nfl", "NFL"), ("hockey", "nhl", "NHL")
    ].map { SportLeague(sport: $0.0, slug: $0.1, label: $0.2) }

    /// Voreinstellung, solange man nichts gewählt hat (wie Android): große Ligen, Süper Lig, Europapokal, WM/EM, UFC.
    static let defaultKeys: Set<String> = Set(all.filter {
        ["eng.1", "esp.1", "ger.1", "ita.1", "fra.1", "tur.1", "uefa.champions", "uefa.europa", "fifa.world", "uefa.euro", "ufc"].contains($0.slug)
    }.map(\.key))

    /// Gespeichert in `settings.sportLeagues`: die Marke „custom“ plus die gewählten Schlüssel; alte Gruppen-Einträge zählen nicht.
    static func followed(_ stored: [String]) -> Set<String> {
        stored.contains("custom") ? Set(stored.filter { $0.hasPrefix("espn:") || $0.hasPrefix(GuideSeries.keyPrefix) }) : defaultKeys
    }

    static func stored(_ keys: Set<String>) -> [String] { ["custom"] + keys.sorted() }
}

final class SportService: @unchecked Sendable {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    func fetchEvents(keys: Set<String>) async -> [SportEvent] {
        var all: [SportEvent] = []
        let leagues = SportCatalog.all.filter { keys.contains($0.key) }
        await withTaskGroup(of: [SportEvent].self) { group in
            for league in leagues {
                group.addTask {
                    let events = await self.fetchScoreboard(league.url)
                    // Länderspiele nur mit Deutschland/Türkei (wie Android), sonst flutet jedes Freundschaftsspiel die Liste.
                    guard league.slug == "fifa.friendly" else { return events }
                    return events.filter { [$0.homeTeam, $0.awayTeam].contains { ["germany", "turkey", "türkiye", "turkiye"].contains($0.lowercased()) } }
                }
            }
            for await events in group { all.append(contentsOf: events) }
        }
        return all.sorted { $0.start < $1.start }
    }

    /// ESPN liefert „2026-12-04T19:30Z“ (ohne Sekunden); der Standard-ISO8601DateFormatter verlangt Sekunden und verwarf sonst jedes Spiel.
    static func espnDate(_ iso: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: iso) { return date }
        let minutes = DateFormatter()
        minutes.locale = Locale(identifier: "en_US_POSIX")
        minutes.timeZone = TimeZone(identifier: "UTC")
        minutes.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return minutes.date(from: iso)
    }

    /// „…/sports/soccer/ger.1/scoreboard“ → „espn:soccer/ger.1“.
    static func espnKey(_ urlString: String) -> String? {
        guard let from = urlString.range(of: "/sports/"), let to = urlString.range(of: "/scoreboard") else { return nil }
        return "espn:" + String(urlString[from.upperBound..<to.lowerBound])
    }

    private func fetchScoreboard(_ urlString: String) async -> [SportEvent] {
        guard let url = URL(string: urlString), let data = try? await session.data(from: url).0,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = object["events"] as? [[String: Any]] else { return [] }
        let league = ((object["leagues"] as? [[String: Any]])?.first?["name"] as? String) ?? (object["name"] as? String) ?? "Sport"
        return events.compactMap { event in
            let id = String(describing: event["id"] ?? UUID().uuidString)
            let title = (event["name"] as? String) ?? "Sport-Event"
            let competitions = event["competitions"] as? [[String: Any]]
            let competition = competitions?.first
            let competitors = competition?["competitors"] as? [[String: Any]] ?? []
            let home = competitors.first(where: { ($0["homeAway"] as? String) == "home" }) ?? competitors.first
            let away = competitors.first(where: { ($0["homeAway"] as? String) == "away" }) ?? competitors.dropFirst().first
            let homeName = ((home?["team"] as? [String: Any])?["displayName"] as? String) ?? ""
            let awayName = ((away?["team"] as? [String: Any])?["displayName"] as? String) ?? ""
            let iso = (event["date"] as? String) ?? ""
            guard let start = Self.espnDate(iso) else { return nil }
            let status = (((event["status"] as? [String: Any])?["type"] as? [String: Any])?["description"] as? String) ?? ""
            let broadcast = ((competition?["broadcasts"] as? [[String: Any]])?.first?["names"] as? [String])?.joined(separator: ", ")
            let sport = ((object["leagues"] as? [[String: Any]])?.first?["slug"] as? String) ?? "sport"
            return SportEvent(
                id: id,
                league: league,
                sport: sport,
                title: title,
                homeTeam: homeName,
                awayTeam: awayName,
                start: start,
                status: status,
                channelHint: broadcast,
                homeScore: home?["score"] as? String,
                awayScore: away?["score"] as? String,
                leagueKey: Self.espnKey(urlString)
            )
        }
    }
}

enum M3uKind: Sendable {
    case live
    case movie
    case series
}

struct M3uSeriesInfo: Sendable {
    var seriesName: String
    var season: Int
    var episode: Int
}

enum M3uClassifier {
    private static let videoExtensions: Set<String> = ["mkv", "mp4", "avi", "mov", "wmv", "m4v", "mpg", "mpeg", "flv", "webm"]
    private static let seriesRegexes = [
        try? NSRegularExpression(pattern: #"(?i)^(.*?)[\s._\-|]*S(\d{1,2})[\s._\-]*E(\d{1,3})"#),
        try? NSRegularExpression(pattern: #"(?i)^(.*?)[\s._\-|]+(\d{1,2})x(\d{1,3})\b"#)
    ]
    private static let yearRegex = try? NSRegularExpression(pattern: #"[\(\[]((?:19|20)\d{2})[\)\]]"#)

    static func classify(entry: M3uEntry, extension ext: String) -> M3uKind {
        let url = entry.url.lowercased()
        if url.contains("/series/") { return .series }
        if url.contains("/movie/") { return .movie }
        if url.contains("/live/") { return .live }
        if videoExtensions.contains(ext.lowercased()) {
            return seriesInfo(entry.name) == nil ? .movie : .series
        }
        return .live
    }

    static func seriesInfo(_ name: String) -> M3uSeriesInfo? {
        for regex in seriesRegexes {
            guard let regex,
                  let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                  match.numberOfRanges >= 4,
                  let seriesRange = Range(match.range(at: 1), in: name),
                  let seasonRange = Range(match.range(at: 2), in: name),
                  let episodeRange = Range(match.range(at: 3), in: name),
                  let season = Int(name[seasonRange]),
                  let episode = Int(name[episodeRange]) else { continue }
            var seriesName = String(name[seriesRange]).trimmingCharacters(in: .whitespaces)
            while let last = seriesName.last, "-|:".contains(last) { seriesName.removeLast() }
            seriesName = seriesName.trimmingCharacters(in: .whitespaces)
            return M3uSeriesInfo(seriesName: seriesName.isEmpty ? name : seriesName, season: season, episode: episode)
        }
        return nil
    }

    static func year(_ name: String) -> String? {
        guard let regex = yearRegex,
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let range = Range(match.range(at: 1), in: name) else { return nil }
        return String(name[range])
    }

    static func fileExtension(_ urlString: String) -> String {
        let end = urlString.firstIndex(of: "?") ?? urlString.firstIndex(of: "#") ?? urlString.endIndex
        let path = urlString[..<end]
        guard let dot = path.lastIndex(of: "."), dot > path.startIndex,
              !path[dot...].contains("/") else { return "" }
        return String(path[path.index(after: dot)...]).lowercased()
    }
}


// MARK: - Trailer (tvOS hat kein WebKit: TMDB-Kennung + Invidious-MP4 statt YouTube-Einbettung)

extension TMDBService {
    /// Nur ein echter YouTube-Trailer (nie Teaser), deutsche Sprache bevorzugt – wie die Android-App.
    static func pickTrailerKey(from data: Data) -> String? {
        struct Video: Decodable { var site: String?; var type: String?; var key: String?; var iso_639_1: String? }
        struct Response: Decodable { var results: [Video] }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let trailers = response.results.filter { $0.site == "YouTube" && $0.type == "Trailer" && TrailerResolver.isValidKey($0.key) }
        return (trailers.first { $0.iso_639_1 == "de" } ?? trailers.first)?.key
    }

    func trailerKey(series: Bool, tmdbID: Int, apiKey: String) async -> String? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(series ? "tv" : "movie")/\(tmdbID)/videos")
        components?.queryItems = [URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "language", value: "de-DE"),
                                  URLQueryItem(name: "include_video_language", value: "de,en,null")]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 2 * 1024 * 1024 else { return nil }
        return Self.pickTrailerKey(from: data)
    }

    /// Titel der von TMDB als „ähnlich“ geführten Einträge (wie Android `TmdbApi.details`, `similar`, bis 20); leer bei Fehlern.
    func similarTitles(series: Bool, tmdbID: Int, apiKey: String) async -> [String] {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(series ? "tv" : "movie")/\(tmdbID)/similar")
        components?.queryItems = [URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "language", value: "de-DE")]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 2 * 1024 * 1024 else { return [] }
        return Self.similarTitles(from: data, series: series)
    }

    static func similarTitles(from data: Data, series: Bool) -> [String] {
        struct Response: Decodable {
            struct Item: Decodable { var title: String?; var name: String? }
            var results: [Item]
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return decoded.results.prefix(20).compactMap { item in
            let title = (series ? item.name : item.title)?.trimmingCharacters(in: .whitespaces)
            return title?.isEmpty == false ? title : nil
        }
    }
}

enum TrailerResolver {
    static func isValidKey(_ key: String?) -> Bool {
        guard let key, (6...20).contains(key.count) else { return false }
        return key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Nur https mit Host; abschließende Schrägstriche und Pfade werden entfernt.
    static func normalizedInstance(_ text: String) -> URL? {
        guard var components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty else { return nil }
        components.path = ""; components.query = nil; components.fragment = nil; components.user = nil; components.password = nil
        return components.url
    }

    /// Beste MP4-Mischspur (Bild + Ton, AVPlayer-tauglich) bis 1080p aus der Invidious-Antwort.
    static func pickStream(from data: Data) -> URL? {
        struct Stream: Decodable { var url: String?; var container: String?; var resolution: String?; var qualityLabel: String? }
        struct Response: Decodable { var formatStreams: [Stream]? }
        guard let streams = (try? JSONDecoder().decode(Response.self, from: data))?.formatStreams else { return nil }
        func height(_ s: Stream) -> Int { Int((s.resolution ?? s.qualityLabel ?? "").prefix { $0.isNumber }) ?? 0 }
        let candidates = streams.filter { $0.container == "mp4" && ($0.url.flatMap(URL.init(string:))?.scheme?.lowercased() == "https") }
        let best = candidates.filter { height($0) <= 1080 }.max { height($0) < height($1) } ?? candidates.first
        return best?.url.flatMap(URL.init(string:))
    }

    static func resolve(videoKey: String, instance: URL) async -> URL? {
        guard isValidKey(videoKey) else { return nil }
        var components = URLComponents(url: instance, resolvingAgainstBaseURL: false)
        components?.path = "/api/v1/videos/\(videoKey)"
        components?.queryItems = [URLQueryItem(name: "fields", value: "formatStreams"), URLQueryItem(name: "local", value: "true")]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count < 2 * 1024 * 1024 else { return nil }
        return pickStream(from: data)
    }
}
