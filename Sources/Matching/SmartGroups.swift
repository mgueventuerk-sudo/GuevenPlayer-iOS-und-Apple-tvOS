import Foundation

/// Sortiert Sender aus Sammelgruppen („DE“, „EU“, „Europa“, „Alle“), in denen mehrere Länder und Rubriken gemischt liegen,
/// einzeln in „Land · Rubrik“-Gruppen („Deutschland · Sport“, „Türkei · Nachrichten“). Die Namen sind dieselben wie bei
/// `CategoryTopics`, sodass sie sich bei „Alle Zugänge“ mit gleichnamigen Gruppen anderer Zugänge zusammenlegen.
/// Ein Sender wird nur verschoben, wenn es ein eindeutiges Zeichen gibt (Länderkürzel im Namen, bekannter Sender, Rubrik-Wort);
/// sonst bleibt er in seiner Gruppe. Gesperrte und ausgeblendete Gruppen bleiben unberührt.
enum SmartGroups {
    /// Wörter, die eine Gruppe als Sammelgruppe ausweisen (zusätzlich zu Ländernamen und -kürzeln).
    private static let generic: Set<String> = [
        "eu", "europe", "europa", "all", "alle", "int", "international", "mixed", "misc", "other", "others", "sonstige", "sonstiges",
        "weitere", "diverse", "various", "world", "welt", "tv", "live", "channels", "channel", "kanale", "sender", "iptv", "free",
        "premium", "vip", "hd", "fhd", "uhd", "4k", "sd", "hevc", "raw", "backup", "main"
    ]

    /// Rubriken, die für Live-Sender sinnvoll sind (Filmgenres und Streamingdienste sind bei Sendern Namensbestandteile).
    private static let liveTopics: Set<CategoryTopics.Topic> = [.sport, .news, .kids, .docu, .music, .religion, .regional, .adult, .entertainment, .general]

    private static let germanMarkers: [String] = [
        "ard", "das erste", "zdf", "rtl", "sat 1", "sat1", "prosieben", "pro 7", "pro7", "kabel eins", "kabel 1", "vox", "rtl2", "rtl zwei",
        "super rtl", "3sat", "arte", "tele 5", "sixx", "nitro", "dmax", "kika", "phoenix", "tagesschau", "n tv", "welt", "sport1", "sport 1",
        "dazn", "eurosport", "servus tv", "br fernsehen", "wdr", "ndr", "mdr", "swr", "hr fernsehen", "rbb", "sky sport", "sky cinema",
        "sky one", "sky atlantic", "joyn", "zdfneo", "zdf neo", "zdfinfo", "zdf info", "one", "alpha", "ard alpha", "tlc", "toggo", "comedy central"
    ]
    private static let turkishMarkers: [String] = [
        "trt", "kanal d", "show tv", "star tv", "atv", "fox tr", "tv8", "tv 8", "tv100", "tv 100", "beyaz tv", "kanal 7", "flash tv",
        "a haber", "cnn turk", "haberturk", "ntv", "tgrt", "ulke tv", "halk tv", "sozcu", "now tv", "dream tv", "power tv", "kral",
        "number1", "minika", "cocuk", "dizi", "sinema", "yerli", "tivibu", "bein sports haber", "a spor", "a2", "ekol tv", "tele1", "24 tv"
    ]
    private static let generalMarkers: [String] = [
        "ard", "das erste", "zdf", "rtl", "sat 1", "sat1", "prosieben", "pro7", "pro 7", "kabel eins", "kabel 1", "vox", "rtl2", "rtl zwei",
        "super rtl", "3sat", "arte", "servus tv", "br fernsehen", "wdr", "ndr", "mdr", "swr", "hr fernsehen", "rbb", "trt 1", "kanal d",
        "show tv", "star tv", "atv", "fox tr", "tv8", "tv 8", "kanal 7", "beyaz tv", "tgrt eu", "flash tv"
    ]
    private static let newsMarkers: [String] = [
        "n tv", "welt", "tagesschau", "cnn", "bbc news", "euronews", "france 24", "al jazeera", "n24", "phoenix", "zdfinfo", "zdf info",
        "a haber", "cnn turk", "haberturk", "ntv", "tgrt haber", "ulke tv", "halk tv", "sozcu", "tele1", "24 tv", "ekol tv"
    ]
    private static let kidsMarkers: [String] = ["kika", "nick", "nickelodeon", "cartoon network", "boomerang", "toggo", "super rtl", "disney channel", "disney junior", "minika", "duck tv", "baby tv"]
    private static let musicMarkers: [String] = ["mtv", "viva", "dream tv", "power tv", "kral", "number1", "deluxe music", "heimatkanal"]
    private static let docuMarkers: [String] = ["dmax", "national geographic", "nat geo", "discovery", "history", "spiegel geschichte", "tlc", "arte"]
    private static let entertainmentMarkers: [String] = ["comedy central", "tele 5", "sixx", "nitro", "one", "tnt", "joyn"]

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

    private static func contains(_ folded: String, _ markers: [String]) -> Bool {
        markers.contains { folded.contains(" \($0) ") }
    }

    /// Sammelgruppe: nach Abzug von Ländernamen/-kürzeln und Füllwörtern bleibt nichts übrig und es gibt keine Rubrik.
    static func isMixedGroup(_ name: String) -> Bool {
        if CategoryTopics.classify("live", name).topic != nil { return false }
        let rest = fold(name).split(separator: " ").map(String.init).filter { token in
            CountryDetector.codeFor(token) == nil && !generic.contains(token) && Int(token) == nil
        }
        return rest.isEmpty
    }

    static func country(of channel: Channel) -> String? {
        if let explicit = CountryDetector.detect(channel.rawName) { return explicit }
        let folded = fold(channel.rawName)
        if channel.rawName.contains(where: { "şğıİçŞĞ".contains($0) }) { return "TR" }
        if contains(folded, turkishMarkers) { return "TR" }
        if contains(folded, germanMarkers) { return "DE" }
        return nil
    }

    static func topic(of channel: Channel) -> CategoryTopics.Topic? {
        let folded = fold(channel.rawName)
        if contains(folded, newsMarkers) { return .news }
        if contains(folded, kidsMarkers) { return .kids }
        if contains(folded, musicMarkers) { return .music }
        if let keyword = CategoryTopics.classify("live", channel.rawName).topic, liveTopics.contains(keyword) { return keyword }
        if contains(folded, docuMarkers) { return .docu }
        if contains(folded, entertainmentMarkers) { return .entertainment }
        if contains(folded, generalMarkers) { return .general }
        return nil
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
