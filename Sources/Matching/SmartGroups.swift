import Foundation

/// Sortiert Sender aus Sammelgruppen („DE“, „EU“, „Europa“, „Alle“), in denen mehrere Länder und Rubriken gemischt liegen,
/// einzeln in „Land · Rubrik“-Gruppen („Deutschland · Sport“, „Türkei · Nachrichten“). Die Namen sind dieselben wie bei
/// `CategoryTopics`, sodass sie sich bei „Alle Zugänge“ mit gleichnamigen Gruppen anderer Zugänge zusammenlegen.
/// Feste Regeln, kein Raten: Ein Sender wird nur verschoben, wenn sein Name ein Länderkürzel („TR:“, „DE |“) oder ein Rubrik-Wort
/// („Sport“, „News“, „Kinder“) enthält; sonst bleibt er in seiner Gruppe. Gesperrte und ausgeblendete Gruppen bleiben unberührt.
enum SmartGroups {
    /// Wörter, die eine Gruppe als Sammelgruppe ausweisen (zusätzlich zu Ländernamen und -kürzeln).
    private static let generic: Set<String> = [
        "eu", "europe", "europa", "all", "alle", "int", "international", "mixed", "misc", "other", "others", "sonstige", "sonstiges",
        "weitere", "diverse", "various", "world", "welt", "tv", "live", "channels", "channel", "kanale", "sender", "iptv", "free",
        "premium", "vip", "hd", "fhd", "uhd", "4k", "sd", "hevc", "raw", "backup", "main"
    ]

    /// Rubriken, die für Live-Sender sinnvoll sind (Filmgenres und Streamingdienste sind bei Sendern Namensbestandteile).
    private static let liveTopics: Set<CategoryTopics.Topic> = [.sport, .news, .kids, .docu, .music, .religion, .regional, .adult, .entertainment, .general]

    struct Result { var movedChannels = 0 }

    /// Normalisiert für den Vergleich: klein, ohne Akzente, nur Wörter, mit Leerzeichen an beiden Enden.
    static func fold(_ text: String) -> String {
        var lower = TextFold.plain(text).lowercased()
        for (a, b) in [("ä", "a"), ("ö", "o"), ("ü", "u"), ("ş", "s"), ("ç", "c"), ("ğ", "g"), ("ı", "i"), ("İ", "i")] {
            lower = lower.replacingOccurrences(of: a, with: b)
        }
        let words = lower.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        return " " + words.joined(separator: " ") + " "
    }

    /// Sammelgruppe: nach Abzug von Ländernamen/-kürzeln und Füllwörtern bleibt nichts übrig und es gibt keine Rubrik.
    static func isMixedGroup(_ name: String) -> Bool {
        if CategoryTopics.classify("live", name).topic != nil { return false }
        let rest = fold(name).split(separator: " ").map(String.init).filter { token in
            CountryDetector.codeFor(token) == nil && !generic.contains(token) && Int(token) == nil
        }
        return rest.isEmpty
    }

    static func country(of channel: Channel) -> String? { CountryDetector.detect(channel.rawName) }

    static func topic(of channel: Channel) -> CategoryTopics.Topic? {
        CategoryTopics.classify("live", channel.rawName).topic.flatMap { liveTopics.contains($0) ? $0 : nil }
    }

    /// Zielgruppe für einen Sender aus einer Sammelgruppe; nil = bleibt, wo er ist.
    static func target(for channel: Channel, groupCountry: String?) -> String? {
        let own = country(of: channel)
        guard let country = own ?? groupCountry else { return nil }
        let topic = topic(of: channel)
        guard own != nil || topic != nil else { return nil }
        let label = CountryDetector.info(country).label
        return "\(label) · \(topic?.label ?? "Weitere")"
    }

    /// Verschiebt Sender aus Sammelgruppen in „Land · Rubrik“-Gruppen und räumt dadurch leere Sammelgruppen weg.
    @discardableResult
    static func apply(accountID: UUID, categories: inout [MediaCategory], channels: inout [Channel]) -> Result {
        var result = Result()
        let mixed: [String: MediaCategory] = Dictionary(
            categories.filter { $0.type == .live && !$0.locked && !$0.hidden && isMixedGroup($0.name) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !mixed.isEmpty else { return result }
        var idsByName: [String: String] = [:]
        var created: [MediaCategory] = []
        var touched = Set<String>()
        for index in channels.indices {
            guard let group = mixed[channels[index].categoryID],
                  let name = target(for: channels[index], groupCountry: CountryDetector.detect(group.name)) else { continue }
            let id: String
            if let known = idsByName[name] { id = known } else {
                id = "\(accountID.uuidString):live:\(stableHash(name))"
                idsByName[name] = id
                if !categories.contains(where: { $0.id == id }) {
                    created.append(MediaCategory(id: id, name: name, type: .live, accountID: accountID))
                }
            }
            touched.insert(channels[index].categoryID)
            channels[index].categoryID = id
            result.movedChannels += 1
        }
        categories += created
        // Sammelgruppen, die dadurch leer wurden, verschwinden.
        let stillUsed = Set(channels.map(\.categoryID))
        categories.removeAll { touched.contains($0.id) && !stillUsed.contains($0.id) }
        return result
    }
}
