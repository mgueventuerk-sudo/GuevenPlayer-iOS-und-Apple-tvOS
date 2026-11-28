import Compression
import Foundation

// Port von data/combined/ChannelCatalog.kt. Daten: iptv-org/database (gemeinfrei), siehe Docs/licenses.

enum Gzip {
    /// Entpackt gzip (RFC 1952) mit dem System-Deflate. nil bei ungültigen Daten.
    static func decompress(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { return nil }
        let flags = b[3]
        var pos = 10
        if flags & 4 != 0 {
            guard pos + 2 <= b.count else { return nil }
            pos += 2 + (Int(b[pos]) | Int(b[pos + 1]) << 8)
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            while pos < b.count && b[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 2 != 0 { pos += 2 }
        guard pos < b.count - 8 else { return nil }
        let body = Data(b[pos..<(b.count - 8)])
        return try? (body as NSData).decompressed(using: .zlib) as Data
    }
}

/// Senderkatalog für die automatische Zuordnung: rund 30.000 Sender weltweit mit Land, Namen und Zweitnamen.
/// Er beantwortet „welcher echte Sender ist das?“ unabhängig von der Schreibweise des Anbieters: „Das Erste HD“, „ARD“
/// und die EPG-ID „DasErste.de“ führen alle zu `DasErste.de`; „ZDFneo“ führt nie zu `ZDF.de`. Ist ein Name im selben
/// Land mehrdeutig, gibt es keine Antwort – dann gilt der bisherige Abgleich.
final class ChannelCatalog: @unchecked Sendable {
    /// „DE:ard“ → „DasErste.de“; mehrdeutige Namen stehen nicht drin.
    private let byName: [String: String]
    /// „daserste.de“ (klein) → „DasErste.de“.
    private let byId: [String: String]
    /// „DasErste.de“ → Namensschlüssel ohne Land („ard“, …) – prüft, ob eine EPG-ID zum Namen passt.
    private let names: [String: [String]]

    private static let maxWords = 8

    /// Leerer Katalog (Tests, fehlende Datei): Die Zuordnung arbeitet dann ohne Katalog.
    static let empty = ChannelCatalog(byName: [:], byId: [:], names: [:])

    init(byName: [String: String], byId: [String: String], names: [String: [String]]) {
        self.byName = byName
        self.byId = byId
        self.names = names
    }

    var size: Int { byId.count }

    /// Katalog-ID über den Namen (Land + bereinigter Name wie beim Import).
    func byNameKey(_ nameKey: String?) -> String? { nameKey.flatMap { byName[$0] } }

    /// Katalog-ID über die EPG-ID des Anbieters („ntv.de“, „ntv.de@HD“). Mit `bareName` nur, wenn der Name des Anbieters
    /// zum Katalog-Sender passt – sonst ist die EPG-ID vermutlich falsch kopiert und sagt nichts.
    func byEpgId(_ epgChannelId: String, bareName: String? = nil, rawName: String? = nil) -> String? {
        let raw = epgChannelId.trimmingCharacters(in: .whitespacesAndNewlines).substringBefore("@", missing: epgChannelId.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        guard !raw.isEmpty, let id = byId[raw] else { return nil }
        guard let bareName else { return id }
        guard let known = names[id] else { return id }
        let fits = known.contains { NameRules.compatible($0, bareName) }
        let contains = rawName != nil && !known.contains { NameRules.clash($0, bareName) } && containsName(rawName!, known)
        return (fits || contains) ? id : nil
    }

    /// „ARD Das Erste HD“ enthält den Katalognamen „Das Erste“ als ganze Wörter (nicht „ZDFneo“ den Namen „ZDF“).
    private func containsName(_ rawName: String, _ known: [String]) -> Bool {
        let words = Array(MediaTitle.parse(rawName).title.split(separator: " ").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(Self.maxWords))
        for from in words.indices {
            for to in (from + 1)...words.count {
                let part = MediaTitle.groupKey(words[from..<to].joined(separator: " "), country: nil).substringAfter(":")
                if part.count >= 2, let n = MatchKeys.channelName(":\(part)")?.substringAfter(":"), known.contains(n) { return true }
            }
        }
        return false
    }

    // MARK: Laden

    /// Der mitgelieferte Katalog (Resource `channel-catalog.dat`, gzip); sonst leer.
    static func loadBundled(bundle: Bundle = .main) -> ChannelCatalog {
        guard let url = bundle.url(forResource: "channel-catalog", withExtension: "dat"),
              let raw = try? Data(contentsOf: url),
              let plain = Gzip.decompress(raw) else { return .empty }
        return parse(plain)
    }

    /// Wer einen Namensschlüssel beansprucht; `id` = nil: mehrdeutig auf diesem Rang.
    private struct Claim {
        var rank: Int
        var id: String?
    }

    /// Zeilen „id<TAB>land<TAB>name;zweitname…“; Zeilen mit # sind Kommentare.
    ///
    /// Führen zwei Sender im selben Land zum selben Schlüssel, gewinnt der echte Name vor dem abgeleiteten: „TRT 4K“
    /// wird nach dem Entfernen der Qualität zu „TRT“ (= TRT 1) – das darf „TRT 1“ selbst nicht verdrängen. Erst bei
    /// gleichem Rang ist der Name mehrdeutig und bleibt ohne Antwort.
    static func parse(_ data: Data) -> ChannelCatalog {
        var claims: [String: Claim] = [:]
        var byId: [String: String] = [:]
        var nameKeys: [String: [String]] = [:]
        let text = String(decoding: data, as: UTF8.self)
        text.enumerateLines { line, _ in
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") { return }
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if parts.count < 3 { return }
            let id = parts[0]
            byId[id.lowercased()] = id
            guard let country = CountryDetector.fromIso(parts[1]) else { return }
            let list = parts[2].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            for (index, name) in list.enumerated() { claim(&claims, name, country, id, rank(name, index)) }
            var seen = Set<String>()
            nameKeys[id] = list.compactMap { keyFor($0, country).map(MatchKeys.withoutCountry) }.filter { seen.insert($0).inserted }
        }
        var byName: [String: String] = [:]
        for (key, c) in claims { if let id = c.id { byName[key] = id } }
        return ChannelCatalog(byName: byName, byId: byId, names: nameKeys)
    }

    /// Rang: unveränderter Name zählt doppelt, der Hauptname (erster) einfach dazu.
    private static func rank(_ name: String, _ index: Int) -> Int {
        let exact = MediaTitle.parse(name).title.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        return (exact ? 2 : 0) + (index == 0 ? 1 : 0)
    }

    private static func claim(_ claims: inout [String: Claim], _ name: String, _ country: String, _ id: String, _ rank: Int) {
        guard let key = keyFor(name, country) else { return }
        if let current = claims[key] {
            if rank > current.rank { claims[key] = Claim(rank: rank, id: id) }
            else if rank == current.rank && current.id != id { claims[key]?.id = nil }
        } else {
            claims[key] = Claim(rank: rank, id: id)
        }
    }

    /// Derselbe Schlüssel wie beim Import (Qualität und Zierschrift weg, Synonyme vereinheitlicht).
    static func keyFor(_ name: String, _ country: String) -> String? {
        let clean = MediaTitle.parse(name).title
        return MatchKeys.channelName(MediaTitle.groupKey(clean, country: country), rawName: name)
    }
}
