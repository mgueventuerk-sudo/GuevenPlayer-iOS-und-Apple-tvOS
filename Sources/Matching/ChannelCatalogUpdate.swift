import Foundation

/// Port von ChannelCatalogUpdate.kt: holt den aktuellen Senderkatalog von iptv-org (öffentliche Liste, ~10 MB JSON) und
/// legt ihn im App-Speicher ab. Gesendet wird nichts außer der Anfrage – keine Sendernamen, keine Zugangsdaten.
/// Sicher gegen kaputte Downloads: erst umwandeln und prüfen (Mindestzahl Sender, bekannte Sender), dann gegen die alte
/// Datei tauschen. Schlägt etwas fehl, bleibt der bisherige Katalog. Wirksam ab dem nächsten App-Start.
enum ChannelCatalogUpdate {
    static let url = URL(string: "https://iptv-org.github.io/api/channels.json")!
    static let fileName = "channel-catalog-online.txt"
    static let interval: TimeInterval = 7 * 86400
    static let retryDelay: TimeInterval = 6 * 3600
    static let maxDownloadBytes = 64 * 1024 * 1024
    private static let keyAt = "catalog_online_at", keyTried = "catalog_online_tried", keyCount = "catalog_online_count"

    /// Plausibilität des Downloads (Tests verkleinern sie).
    struct Check: Sendable {
        var minChannels = 20_000
        var mustContain: Set<String> = ["DasErste.de", "BBCOne.uk", "TRT1.tr"]
        var maxChannels = 200_000
    }

    enum Outcome: Equatable, Sendable {
        case updated(Int)
        case notDue
        case failed(String)
    }

    struct Invalid: Error, Equatable { let reason: String }

    static func lastUpdate(_ defaults: UserDefaults = .standard) -> Date? {
        let t = defaults.double(forKey: keyAt)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    static func isDue(now: Date, defaults: UserDefaults = .standard) -> Bool {
        guard let last = lastUpdate(defaults) else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// `channels.json` → Zeilen wie im mitgelieferten Katalog. Geschlossene Sender und Sender ohne Land fallen weg.
    static func convert(_ json: Data, check: Check = Check()) throws -> (text: String, count: Int) {
        guard let array = (try? JSONSerialization.jsonObject(with: json)) as? [Any] else { throw Invalid(reason: "Aufbau unerwartet") }
        if array.count > check.maxChannels { throw Invalid(reason: "Mehr als \(check.maxChannels) Einträge – Liste unplausibel") }
        var out = "# iptv-org/api channels.json – gemeinfrei (Unlicense). Spalten: id, land, namen (;)\n"
        var count = 0
        var seen = Set<String>()
        for case let item as [String: Any] in array {
            if let closed = item["closed"], !(closed is NSNull) { continue }
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty,
                  let name = item["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  let country = (item["country"] as? String)?.trimmingCharacters(in: .whitespaces), !country.isEmpty else { continue }
            let alt = (item["alt_names"] as? [Any])?.compactMap { $0 as? String } ?? []
            var names: [String] = []
            for raw in [name] + alt {
                let clean = raw.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: ";", with: ",").trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty, !names.contains(clean) { names.append(clean) }
            }
            out += "\(id)\t\(country.uppercased())\t\(names.joined(separator: ";"))\n"
            count += 1
            if check.mustContain.contains(id) { seen.insert(id) }
        }
        if count < check.minChannels { throw Invalid(reason: "Nur \(count) Sender – unvollständig") }
        if seen.count < check.mustContain.count { throw Invalid(reason: "Bekannte Sender fehlen") }
        return (out, count)
    }

    @Sendable static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw AppError.network("Senderkatalog antwortet nicht") }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        guard size <= maxDownloadBytes else { throw Invalid(reason: "Download zu groß") }
        return try Data(contentsOf: file)
    }

    /// Höchstens einmal pro Woche (`force` = auf Wunsch), nach einem Versuch frühestens nach 6 h (auch bei Fehlern).
    static func refresh(
        force: Bool = false,
        directory: URL = guevenPersistedStorageFolder(),
        defaults: UserDefaults = .standard,
        check: Check = Check(),
        clock: @Sendable () -> Date = Date.init,
        fetch: @Sendable (URL) async throws -> Data = ChannelCatalogUpdate.download
    ) async -> Outcome {
        let now = clock()
        if !force {
            guard isDue(now: now, defaults: defaults) else { return .notDue }
            if now.timeIntervalSince1970 - defaults.double(forKey: keyTried) < retryDelay { return .notDue }
        }
        defaults.set(now.timeIntervalSince1970, forKey: keyTried)
        do {
            let (text, count) = try convert(try await fetch(url), check: check)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent(fileName)
            let temp = directory.appendingPathComponent(fileName + ".part")
            try Data(text.utf8).write(to: temp, options: .atomic)
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: target)
            }
            defaults.set(now.timeIntervalSince1970, forKey: keyAt)
            defaults.set(count, forKey: keyCount)
            AppLog.shared.log("Zuordnung", "Senderkatalog aus dem Internet aktualisiert: \(count) Sender (iptv-org)")
            return .updated(count)
        } catch {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName + ".part"))
            let reason = (error as? Invalid)?.reason ?? error.localizedDescription
            AppLog.shared.log("Zuordnung", "Senderkatalog nicht aktualisiert (\(reason)) – der bisherige bleibt")
            return .failed(reason)
        }
    }
}

extension ChannelCatalog {
    /// Der aus dem Internet geholte Katalog, wenn er vorhanden und plausibel ist; sonst der mitgelieferte.
    static func loadBest(bundle: Bundle = .main, directory: URL = guevenPersistedStorageFolder(), minChannels: Int = 20_000) -> ChannelCatalog {
        let file = directory.appendingPathComponent(ChannelCatalogUpdate.fileName)
        if let data = try? Data(contentsOf: file) {
            let online = parse(data)
            if online.size >= minChannels { return online }
        }
        return loadBundled(bundle: bundle)
    }
}
