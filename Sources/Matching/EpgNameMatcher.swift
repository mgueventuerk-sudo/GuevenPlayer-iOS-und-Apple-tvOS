import Foundation

/// Ordnet Sendern ohne passende EPG-ID den XMLTV-Sender über bereinigte ID oder Anzeigename zu
/// (Port von `EpgImporter.matchRow`, Android): zuerst die bereinigte EPG-ID, dann der bereinigte Sendername.
enum EpgNameMatcher {
    struct Row: Sendable {
        var id: String
        var name: String
        var epgKey: String
    }

    /// Liefert je Sender-ID den XMLTV-Schlüssel – nur für Sender, die unter ihrem eigenen Schlüssel noch kein Programm haben,
    /// und nur wenn der gefundene XMLTV-Sender wirklich Programm hat.
    static func match(rows: [Row], displayNames: [String: [String]], keysWithPrograms: Set<String>) -> [String: String] {
        guard !rows.isEmpty, !displayNames.isEmpty || !keysWithPrograms.isEmpty else { return [:] }
        var byId: [String: String] = [:]
        var byName: [String: String] = [:]
        // Zuerst alle XMLTV-Sender mit Programm: Kandidaten ohne Programm dürfen einen Treffer nie verdecken.
        for key in keysWithPrograms.sorted() {
            let id = NameNormalizer.normalizeEpgId(key)
            if !id.isEmpty, byId[id] == nil { byId[id] = key }
            for display in displayNames[key] ?? [] {
                let n = NameNormalizer.normalize(display)
                if !n.isEmpty, byName[n] == nil { byName[n] = key }
            }
        }
        let normalizedCovered = Set(keysWithPrograms.map(\.normalizedMatchKey))
        var out: [String: String] = [:]
        for row in rows {
            if !row.epgKey.isEmpty, keysWithPrograms.contains(row.epgKey) || normalizedCovered.contains(row.epgKey.normalizedMatchKey) { continue }
            let byKey = row.epgKey.isEmpty ? nil : byId[NameNormalizer.normalizeEpgId(row.epgKey)]
            let name = NameNormalizer.normalize(row.name)
            guard let hit = byKey ?? (name.isEmpty ? nil : (byName[name] ?? byId[name])) else { continue }
            out[row.id] = hit
        }
        return out
    }
}
