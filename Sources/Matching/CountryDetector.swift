import Foundation

// Port von core/util/CountryDetector.kt: Land/Sprache aus Namen wie "DE | Sport", "|AR| News", "GERMANY HD".

struct CountryInfo: Hashable, Sendable {
    let code: String
    let label: String
}

enum CountryDetector {
    static let countryList: [(String, String)] = [
        ("DE", "Deutschland"), ("AT", "Österreich"), ("CH", "Schweiz"), ("TR", "Türkei"), ("AR", "Arabisch"),
        ("KU", "Kurdisch"), ("FA", "Persisch"), ("UK", "Großbritannien"), ("EN", "Englisch"), ("US", "USA"),
        ("CA", "Kanada"), ("FR", "Frankreich"), ("BE", "Belgien"), ("NL", "Niederlande"), ("IT", "Italien"),
        ("ES", "Spanien"), ("PT", "Portugal"), ("BR", "Brasilien"), ("LATAM", "Lateinamerika"), ("PL", "Polen"),
        ("RU", "Russland"), ("UA", "Ukraine"), ("RO", "Rumänien"), ("BG", "Bulgarien"), ("GR", "Griechenland"),
        ("AL", "Albanien"), ("BALKAN", "Ex-Jugoslawien"), ("HU", "Ungarn"), ("CZ", "Tschechien"),
        ("SK", "Slowakei"), ("NORDIC", "Skandinavien"), ("IN", "Indien"), ("PK", "Pakistan"),
        ("AF", "Afghanistan"), ("AZ", "Aserbaidschan"), ("IL", "Israel"), ("AU", "Australien"),
        ("AFRICA", "Afrika"), ("ASIA", "Asien"),
    ]

    static let countries: [String: CountryInfo] = Dictionary(uniqueKeysWithValues: countryList.map { ($0.0, CountryInfo(code: $0.0, label: $0.1)) })

    /// Kürzel (2–4 Buchstaben), wie sie meist vor dem Gruppennamen stehen.
    private static let shortCodes: [String: String] = {
        var m: [String: String] = [:]
        for k in countries.keys where k.count == 2 { m[k] = k }
        let extra: [String: String] = [
            // Manche Anbieter schreiben "GE" statt "DE" für deutsche Inhalte.
            "GE": "DE", "GER": "DE", "DEU": "DE", "DACH": "DE", "TUR": "TR", "TRK": "TR", "ARA": "AR", "ARB": "AR",
            "GB": "UK", "ENG": "EN", "USA": "US", "FRA": "FR", "ITA": "IT", "SPA": "ES", "ESP": "ES",
            "POR": "PT", "BRA": "BR", "NED": "NL", "POL": "PL", "RUS": "RU", "ROM": "RO", "ALB": "AL",
            "EXYU": "BALKAN", "YU": "BALKAN", "RS": "BALKAN", "SRB": "BALKAN", "HR": "BALKAN",
            "HRV": "BALKAN", "BA": "BALKAN", "BIH": "BALKAN", "SI": "BALKAN", "MK": "BALKAN",
            "SE": "NORDIC", "SWE": "NORDIC", "NO": "NORDIC", "DK": "NORDIC", "FI": "NORDIC",
            "IR": "FA", "IRN": "FA", "AFG": "AF", "IE": "UK", "NZ": "AU", "MX": "LATAM",
            "CO": "LATAM", "CL": "LATAM", "LAT": "LATAM", "CN": "ASIA", "JP": "ASIA", "KR": "ASIA",
            "TH": "ASIA", "VN": "ASIA", "PH": "ASIA", "XK": "AL",
            // Arabische Länder
            "SA": "AR", "KSA": "AR", "AE": "AR", "UAE": "AR", "EG": "AR", "MA": "AR", "DZ": "AR",
            "TN": "AR", "IQ": "AR", "SY": "AR", "LB": "AR", "JO": "AR", "KW": "AR", "QA": "AR",
            "BH": "AR", "OM": "AR", "YE": "AR", "LY": "AR", "SD": "AR", "PS": "AR",
        ]
        m.merge(extra) { _, new in new }
        return m
    }()

    /// Ausgeschriebene Länder- und Sprachnamen – werden überall im Namen erkannt.
    private static let words: [String: String] = [
        "GERMANY": "DE", "GERMAN": "DE", "DEUTSCH": "DE", "DEUTSCHLAND": "DE", "ALMANYA": "DE",
        "AUSTRIA": "AT", "ÖSTERREICH": "AT", "OESTERREICH": "AT", "SCHWEIZ": "CH", "SWISS": "CH",
        "SWITZERLAND": "CH", "TURKEY": "TR", "TURKIYE": "TR", "TÜRKIYE": "TR", "TURKISH": "TR",
        "TÜRK": "TR", "TURK": "TR", "TÜRKEI": "TR", "ARABIC": "AR", "ARAB": "AR", "ARABIA": "AR",
        "ARABISCH": "AR", "MAGHREB": "AR", "GULF": "AR", "KHALEEJI": "AR", "EGYPT": "AR", "EGYPTIAN": "AR",
        "ÄGYPTEN": "AR", "MAROC": "AR", "MOROCCO": "AR", "MAROKKO": "AR", "ALGERIA": "AR", "ALGERIE": "AR",
        "ALGERIEN": "AR", "TUNISIA": "AR", "TUNISIE": "AR", "TUNESIEN": "AR", "IRAQ": "AR", "IRAK": "AR",
        "SAUDI": "AR", "EMIRATES": "AR", "KUWAIT": "AR", "QATAR": "AR", "KATAR": "AR", "LEBANON": "AR",
        "LIBANON": "AR", "SYRIA": "AR", "SYRIAN": "AR", "SYRIEN": "AR", "OMAN": "AR", "YEMEN": "AR",
        "JEMEN": "AR", "LIBYA": "AR", "LIBYEN": "AR", "SUDAN": "AR", "PALESTINE": "AR", "BAHRAIN": "AR",
        "KURD": "KU", "KURDISH": "KU", "KURDISTAN": "KU",
        "KURDÎ": "KU", "IRAN": "FA", "PERSIAN": "FA", "FARSI": "FA", "ENGLAND": "UK", "BRITISH": "UK",
        "ENGLISH": "EN", "AMERICA": "US", "CANADA": "CA", "FRANCE": "FR", "FRENCH": "FR",
        "FRANCAIS": "FR", "BELGIUM": "BE", "BELGIE": "BE", "NETHERLANDS": "NL", "NEDERLAND": "NL",
        "DUTCH": "NL", "HOLLAND": "NL", "ITALY": "IT", "ITALIA": "IT", "ITALIAN": "IT", "SPAIN": "ES",
        "ESPANA": "ES", "ESPAÑA": "ES", "SPANISH": "ES", "PORTUGAL": "PT", "PORTUGUESE": "PT",
        "BRAZIL": "BR", "BRASIL": "BR", "LATINO": "LATAM", "LATAM": "LATAM", "MEXICO": "LATAM",
        "ARGENTINA": "LATAM", "COLOMBIA": "LATAM", "POLAND": "PL", "POLSKA": "PL", "POLISH": "PL",
        "RUSSIA": "RU", "RUSSIAN": "RU", "UKRAINE": "UA", "ROMANIA": "RO", "BULGARIA": "BG",
        "GREECE": "GR", "GREEK": "GR", "HELLAS": "GR", "ALBANIA": "AL", "SHQIP": "AL",
        "SHQIPERI": "AL", "KOSOVO": "AL", "BALKAN": "BALKAN", "SERBIA": "BALKAN", "CROATIA": "BALKAN",
        "BOSNIA": "BALKAN", "SLOVENIA": "BALKAN", "MACEDONIA": "BALKAN", "MONTENEGRO": "BALKAN",
        "HUNGARY": "HU", "CZECH": "CZ", "SLOVAKIA": "SK", "SWEDEN": "NORDIC", "SVERIGE": "NORDIC",
        "NORWAY": "NORDIC", "DENMARK": "NORDIC", "FINLAND": "NORDIC", "NORDIC": "NORDIC",
        "SCANDINAVIA": "NORDIC", "INDIA": "IN", "INDIAN": "IN", "HINDI": "IN", "PUNJABI": "IN", "TAMIL": "IN",
        "PAKISTAN": "PK", "URDU": "PK", "AFGHANISTAN": "AF", "AZERBAIJAN": "AZ", "ISRAEL": "IL",
        "AUSTRALIA": "AU", "AFRICA": "AFRICA", "AFRIQUE": "AFRICA", "NIGERIA": "AFRICA", "ASIA": "ASIA",
        "CHINA": "ASIA", "CHINESE": "ASIA", "JAPAN": "ASIA", "KOREA": "ASIA", "THAILAND": "ASIA",
        "PHILIPPINES": "ASIA", "INDONESIA": "ASIA",
    ]

    /// Kürzel, die auch normale Wörter sind – zählen nur mit eindeutigem Trennzeichen ("IT |", "[NO]").
    private static let ambiguous: Set<String> = ["IN", "NO", "IT", "AL", "BE", "ID", "AT", "AM", "IS", "OR", "SI", "MA", "CO", "PS", "OM", "SE", "BA"]

    /// Häufige Zusätze, die keine Länder sind.
    private static let noise: Set<String> = ["VOD", "TV", "HD", "FHD", "UHD", "SD", "4K", "8K", "HEVC", "H265", "24", "7", "PPV", "LIVE", "VIP", "NEW"]

    private static let splitter = NSRegularExpression.make("[^A-ZÄÖÜÇŞĞÎ0-9]+")
    private static let exYu = NSRegularExpression.make("EX[\\s-]YU")
    private static let separators = "|:▎┃•\\-–—/\\[\\]()»>#★●"

    private static let isoOverrides: [String: String] = ["AR": "LATAM", "PE": "LATAM", "VE": "LATAM", "EC": "LATAM", "UY": "LATAM", "PY": "LATAM", "BO": "LATAM"]

    /// ISO-3166-Ländercode (z. B. aus dem Senderkatalog) → Kürzel dieser App („SE“ → „NORDIC“). „AR“ ist hier
    /// Argentinien, nicht Arabisch. Unbekannt → nil.
    static func fromIso(_ iso: String) -> String? {
        let upper = iso.uppercased()
        if let o = isoOverrides[upper] { return o }
        return shortCodes[upper] ?? (countries[upper] != nil ? upper : nil)
    }

    /// Liefert den Ländercode (z. B. "DE") oder nil, wenn der Name keinen Hinweis enthält.
    static func detect(_ raw: String) -> String? {
        if let hit = detectCache.value(for: raw) { return hit.isEmpty ? nil : hit }
        let result = detectUncached(raw)
        detectCache.store(result ?? "", for: raw)
        return result
    }

    /// Namen wiederholen sich (je Kanal, je Aktualisierung); die Erkennung ist teuer (Regex, Folding) und rein.
    private final class DetectCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        func value(for key: String) -> String? { lock.lock(); defer { lock.unlock() }; return map[key] }
        func store(_ value: String, for key: String) {
            lock.lock(); defer { lock.unlock() }
            if map.count > 60_000 { map.removeAll(keepingCapacity: true) }
            map[key] = value
        }
    }
    private static let detectCache = DetectCache()

    private static func detectUncached(_ raw: String) -> String? {
        if let iso = flagCode(raw), let code = shortCodes[iso] ?? (countries[iso] != nil ? iso : nil) { return code }
        let name = TextFold.plain(raw)
        var upper = name.uppercased().replacingOccurrences(of: "İ", with: "I")
        if upper.contains("EX") { upper = exYu.replace(in: upper, with: "EXYU") }
        let tokens = splitTokens(upper).filter { !$0.isEmpty && !noise.contains($0) }
        for (index, token) in tokens.prefix(3).enumerated() {
            guard let code = shortCodes[token] else { continue }
            let delimited = isDelimited(upper, token)
            let accepted: Bool
            if ambiguous.contains(token) {
                accepted = delimited
            } else if index == 0 {
                accepted = true
            } else {
                // "LIGA DE CAMPEONES" ist spanisch – "DE" mitten im Namen zählt nur mit Trennzeichen.
                accepted = delimited || index == tokens.count - 1
            }
            if accepted { return code }
        }
        for token in tokens { if let c = words[token] { return c } }
        if name.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) { return "AR" }
        if name.unicodeScalars.contains(where: { (0x0370...0x03FF).contains($0.value) }) { return "GR" }
        if tokens.count > 1, let last = tokens.last, let c = shortCodes[last], !ambiguous.contains(last) { return c }
        return nil
    }

    static func info(_ code: String) -> CountryInfo { countries[code] ?? CountryInfo(code: code, label: code) }

    /// Normalisiert ein einzelnes Kürzel oder Wort: "GE", "GER", "DEU", "GERMANY" -> "DE"; unbekannt -> nil.
    static func codeFor(_ token: String) -> String? {
        let upper = token.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "İ", with: "I")
        return shortCodes[upper] ?? words[upper]
    }

    private static func splitTokens(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var cursor = 0
        for m in splitter.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        return out
    }

    private static let patternLock = NSLock()
    nonisolated(unsafe) private static var delimiterPatterns: [String: NSRegularExpression] = [:]

    private static func isDelimited(_ upper: String, _ token: String) -> Bool {
        patternLock.lock()
        let re: NSRegularExpression
        if let cached = delimiterPatterns[token] {
            re = cached
        } else {
            re = NSRegularExpression.make("(^|[\(separators)])\\s*\(NSRegularExpression.escapedPattern(for: token))\\s*($|[\(separators)])")
            delimiterPatterns[token] = re
        }
        patternLock.unlock()
        return re.hasMatch(in: upper)
    }

    /// Flaggen-Emoji (zwei Regional-Indicator-Zeichen) -> ISO-Code, z. B. 🇩🇪 -> "DE".
    private static func flagCode(_ name: String) -> String? {
        var previous: UInt32 = 0
        for s in name.unicodeScalars {
            let p = s.value
            if (0x1F1E6...0x1F1FF).contains(p), (0x1F1E6...0x1F1FF).contains(previous) {
                return String(Unicode.Scalar(0x41 + (previous - 0x1F1E6))!) + String(Unicode.Scalar(0x41 + (p - 0x1F1E6))!)
            }
            previous = p
        }
        return nil
    }
}
