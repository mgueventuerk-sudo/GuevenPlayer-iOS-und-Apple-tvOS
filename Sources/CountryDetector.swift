import Foundation

/// Länder-Erkennung aus Gruppen- und Sendernamen – Port der Android-Klasse `CountryDetector`
/// ("DE | Sport", "TR: Ulusal", "|AR| News", "Filme [TR]", "GERMANY HD", Flaggen-Emoji, Zierschrift).
enum CountryDetector {
    static let countries: [(code: String, label: String)] = [
        ("DE", "Deutschland"),
        ("AT", "Österreich"),
        ("CH", "Schweiz"),
        ("TR", "Türkei"),
        ("AR", "Arabisch"),
        ("KU", "Kurdisch"),
        ("FA", "Persisch"),
        ("UK", "Großbritannien"),
        ("EN", "Englisch"),
        ("US", "USA"),
        ("CA", "Kanada"),
        ("FR", "Frankreich"),
        ("BE", "Belgien"),
        ("NL", "Niederlande"),
        ("IT", "Italien"),
        ("ES", "Spanien"),
        ("PT", "Portugal"),
        ("BR", "Brasilien"),
        ("LATAM", "Lateinamerika"),
        ("PL", "Polen"),
        ("RU", "Russland"),
        ("UA", "Ukraine"),
        ("RO", "Rumänien"),
        ("BG", "Bulgarien"),
        ("GR", "Griechenland"),
        ("AL", "Albanien"),
        ("BALKAN", "Ex-Jugoslawien"),
        ("HU", "Ungarn"),
        ("CZ", "Tschechien"),
        ("SK", "Slowakei"),
        ("NORDIC", "Skandinavien"),
        ("IN", "Indien"),
        ("PK", "Pakistan"),
        ("AF", "Afghanistan"),
        ("AZ", "Aserbaidschan"),
        ("IL", "Israel"),
        ("AU", "Australien"),
        ("AFRICA", "Afrika"),
        ("ASIA", "Asien")
    ]

    static func label(for code: String) -> String { countries.first { $0.code == code }?.label ?? code }

    private static let shortCodes: [String: String] = {
        var map: [String: String] = [:]
        for entry in countries where entry.code.count == 2 { map[entry.code] = entry.code }
        let extra: [String: String] = [
        "GE": "DE",
        "GER": "DE",
        "DEU": "DE",
        "DACH": "DE",
        "TUR": "TR",
        "TRK": "TR",
        "ARA": "AR",
        "ARB": "AR",
        "GB": "UK",
        "ENG": "EN",
        "USA": "US",
        "FRA": "FR",
        "ITA": "IT",
        "SPA": "ES",
        "ESP": "ES",
        "POR": "PT",
        "BRA": "BR",
        "NED": "NL",
        "POL": "PL",
        "RUS": "RU",
        "ROM": "RO",
        "ALB": "AL",
        "EXYU": "BALKAN",
        "YU": "BALKAN",
        "RS": "BALKAN",
        "SRB": "BALKAN",
        "HR": "BALKAN",
        "HRV": "BALKAN",
        "BA": "BALKAN",
        "BIH": "BALKAN",
        "SI": "BALKAN",
        "MK": "BALKAN",
        "SE": "NORDIC",
        "SWE": "NORDIC",
        "NO": "NORDIC",
        "DK": "NORDIC",
        "FI": "NORDIC",
        "IR": "FA",
        "IRN": "FA",
        "AFG": "AF",
        "IE": "UK",
        "NZ": "AU",
        "MX": "LATAM",
        "CO": "LATAM",
        "CL": "LATAM",
        "LAT": "LATAM",
        "CN": "ASIA",
        "JP": "ASIA",
        "KR": "ASIA",
        "TH": "ASIA",
        "VN": "ASIA",
        "PH": "ASIA",
        "XK": "AL",
        "SA": "AR",
        "KSA": "AR",
        "AE": "AR",
        "UAE": "AR",
        "EG": "AR",
        "MA": "AR",
        "DZ": "AR",
        "TN": "AR",
        "IQ": "AR",
        "SY": "AR",
        "LB": "AR",
        "JO": "AR",
        "KW": "AR",
        "QA": "AR",
        "BH": "AR",
        "OM": "AR",
        "YE": "AR",
        "LY": "AR",
        "SD": "AR",
        "PS": "AR"
        ]
        map.merge(extra) { _, new in new }
        return map
    }()

    private static let words: [String: String] = [
        "GERMANY": "DE",
        "GERMAN": "DE",
        "DEUTSCH": "DE",
        "DEUTSCHLAND": "DE",
        "ALMANYA": "DE",
        "AUSTRIA": "AT",
        "ÖSTERREICH": "AT",
        "OESTERREICH": "AT",
        "SCHWEIZ": "CH",
        "SWISS": "CH",
        "SWITZERLAND": "CH",
        "TURKEY": "TR",
        "TURKIYE": "TR",
        "TÜRKIYE": "TR",
        "TURKISH": "TR",
        "TÜRK": "TR",
        "TURK": "TR",
        "TÜRKEI": "TR",
        "ARABIC": "AR",
        "ARAB": "AR",
        "ARABIA": "AR",
        "ARABISCH": "AR",
        "MAGHREB": "AR",
        "GULF": "AR",
        "KHALEEJI": "AR",
        "EGYPT": "AR",
        "EGYPTIAN": "AR",
        "ÄGYPTEN": "AR",
        "MAROC": "AR",
        "MOROCCO": "AR",
        "MAROKKO": "AR",
        "ALGERIA": "AR",
        "ALGERIE": "AR",
        "ALGERIEN": "AR",
        "TUNISIA": "AR",
        "TUNISIE": "AR",
        "TUNESIEN": "AR",
        "IRAQ": "AR",
        "IRAK": "AR",
        "SAUDI": "AR",
        "EMIRATES": "AR",
        "KUWAIT": "AR",
        "QATAR": "AR",
        "KATAR": "AR",
        "LEBANON": "AR",
        "LIBANON": "AR",
        "SYRIA": "AR",
        "SYRIAN": "AR",
        "SYRIEN": "AR",
        "OMAN": "AR",
        "YEMEN": "AR",
        "JEMEN": "AR",
        "LIBYA": "AR",
        "LIBYEN": "AR",
        "SUDAN": "AR",
        "PALESTINE": "AR",
        "BAHRAIN": "AR",
        "KURD": "KU",
        "KURDISH": "KU",
        "KURDISTAN": "KU",
        "KURDÎ": "KU",
        "IRAN": "FA",
        "PERSIAN": "FA",
        "FARSI": "FA",
        "ENGLAND": "UK",
        "BRITISH": "UK",
        "ENGLISH": "EN",
        "AMERICA": "US",
        "CANADA": "CA",
        "FRANCE": "FR",
        "FRENCH": "FR",
        "FRANCAIS": "FR",
        "BELGIUM": "BE",
        "BELGIE": "BE",
        "NETHERLANDS": "NL",
        "NEDERLAND": "NL",
        "DUTCH": "NL",
        "HOLLAND": "NL",
        "ITALY": "IT",
        "ITALIA": "IT",
        "ITALIAN": "IT",
        "SPAIN": "ES",
        "ESPANA": "ES",
        "ESPAÑA": "ES",
        "SPANISH": "ES",
        "PORTUGAL": "PT",
        "PORTUGUESE": "PT",
        "BRAZIL": "BR",
        "BRASIL": "BR",
        "LATINO": "LATAM",
        "LATAM": "LATAM",
        "MEXICO": "LATAM",
        "ARGENTINA": "LATAM",
        "COLOMBIA": "LATAM",
        "POLAND": "PL",
        "POLSKA": "PL",
        "POLISH": "PL",
        "RUSSIA": "RU",
        "RUSSIAN": "RU",
        "UKRAINE": "UA",
        "ROMANIA": "RO",
        "BULGARIA": "BG",
        "GREECE": "GR",
        "GREEK": "GR",
        "HELLAS": "GR",
        "ALBANIA": "AL",
        "SHQIP": "AL",
        "SHQIPERI": "AL",
        "KOSOVO": "AL",
        "BALKAN": "BALKAN",
        "SERBIA": "BALKAN",
        "CROATIA": "BALKAN",
        "BOSNIA": "BALKAN",
        "SLOVENIA": "BALKAN",
        "MACEDONIA": "BALKAN",
        "MONTENEGRO": "BALKAN",
        "HUNGARY": "HU",
        "CZECH": "CZ",
        "SLOVAKIA": "SK",
        "SWEDEN": "NORDIC",
        "SVERIGE": "NORDIC",
        "NORWAY": "NORDIC",
        "DENMARK": "NORDIC",
        "FINLAND": "NORDIC",
        "NORDIC": "NORDIC",
        "SCANDINAVIA": "NORDIC",
        "INDIA": "IN",
        "INDIAN": "IN",
        "HINDI": "IN",
        "PUNJABI": "IN",
        "TAMIL": "IN",
        "PAKISTAN": "PK",
        "URDU": "PK",
        "AFGHANISTAN": "AF",
        "AZERBAIJAN": "AZ",
        "ISRAEL": "IL",
        "AUSTRALIA": "AU",
        "AFRICA": "AFRICA",
        "AFRIQUE": "AFRICA",
        "NIGERIA": "AFRICA",
        "ASIA": "ASIA",
        "CHINA": "ASIA",
        "CHINESE": "ASIA",
        "JAPAN": "ASIA",
        "KOREA": "ASIA",
        "THAILAND": "ASIA",
        "PHILIPPINES": "ASIA",
        "INDONESIA": "ASIA"
    ]

    /// Kürzel, die auch normale Wörter sind – zählen nur mit eindeutigem Trennzeichen ("IT |", "[NO]").
    private static let ambiguous: Set<String> = ["IN", "NO", "IT", "AL", "BE", "ID", "AT", "AM", "IS", "OR", "SI", "MA", "CO", "PS", "OM", "SE", "BA"]

    private static let noise: Set<String> = ["VOD", "TV", "HD", "FHD", "UHD", "SD", "4K", "8K", "HEVC", "H265", "24", "7", "PPV", "LIVE", "VIP", "NEW"]

    private static let separators: Set<Character> = ["|", ":", "▎", "┃", "•", "-", "–", "—", "/", "[", "]", "(", ")", "»", ">", "#", "★", "●"]

    private static let extraLetters: Set<Unicode.Scalar> = ["Ä", "Ö", "Ü", "Ç", "Ş", "Ğ", "Î"]

    private static let smallCaps: [Character: Character] = [
        "ᴀ": "A", "ʙ": "B", "ᴄ": "C", "ᴅ": "D", "ᴇ": "E", "ꜰ": "F", "ɢ": "G", "ʜ": "H", "ɪ": "I", "ᴊ": "J", "ᴋ": "K", "ʟ": "L",
        "ᴍ": "M", "ɴ": "N", "ᴏ": "O", "ᴘ": "P", "ǫ": "Q", "ʀ": "R", "ꜱ": "S", "ᴛ": "T", "ᴜ": "U", "ᴠ": "V", "ᴡ": "W", "ʏ": "Y", "ᴢ": "Z"
    ]

    /// Zierschrift der Anbieter ("ᴅᴇ ┃ ꜱᴘᴏʀᴛ", Vollbreite, mathematische Buchstaben) wie normale Schrift behandeln.
    private static func plain(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.map { smallCaps[$0] ?? $0 })
    }

    private static func isDelimited(_ chars: [Character], token: String) -> Bool {
        let t = Array(token)
        guard !t.isEmpty, chars.count >= t.count else { return false }
        var i = 0
        while i + t.count <= chars.count {
            if chars[i] == t[0], Array(chars[i..<i + t.count]) == t {
                var l = i - 1
                while l >= 0, chars[l].isWhitespace { l -= 1 }
                var r = i + t.count
                while r < chars.count, chars[r].isWhitespace { r += 1 }
                if (l < 0 || separators.contains(chars[l])) && (r >= chars.count || separators.contains(chars[r])) { return true }
            }
            i += 1
        }
        return false
    }

    private static func flagCode(_ text: String) -> String? {
        var previous: UInt32?
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x1F1E6...0x1F1FF).contains(v), let p = previous, (0x1F1E6...0x1F1FF).contains(p) {
                return String(Character(Unicode.Scalar(65 + p - 0x1F1E6)!)) + String(Character(Unicode.Scalar(65 + v - 0x1F1E6)!))
            }
            previous = v
        }
        return nil
    }

    private static func tokens(_ upper: String) -> [String] {
        var result: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in upper.unicodeScalars {
            let v = scalar.value
            if (65...90).contains(v) || (48...57).contains(v) || extraLetters.contains(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                result.append(String(current)); current.removeAll()
            }
        }
        if !current.isEmpty { result.append(String(current)) }
        return result.filter { !noise.contains($0) }
    }

    /// Ländercode (z. B. "DE") oder nil, wenn der Name keinen Hinweis enthält.
    static func detect(_ raw: String) -> String? {
        if let iso = flagCode(raw), let code = shortCodes[iso] ?? (countries.contains { $0.code == iso } ? iso : nil) { return code }
        let name = plain(raw)
        var upper = name.uppercased().replacingOccurrences(of: "İ", with: "I")
        if upper.contains("EX") {
            upper = upper.replacingOccurrences(of: "EX[\\s-]YU", with: "EXYU", options: .regularExpression)
        }
        let toks = tokens(upper)
        var chars: [Character]?
        for (index, token) in toks.prefix(3).enumerated() {
            guard let code = shortCodes[token] else { continue }
            if ambiguous.contains(token) {
                if isDelimited(chars ?? Array(upper), token: token) { return code }
                continue
            }
            if index == 0 { return code }
            if chars == nil { chars = Array(upper) }
            if isDelimited(chars!, token: token) || index == toks.count - 1 { return code }
        }
        for token in toks { if let code = words[token] { return code } }
        if name.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) { return "AR" }
        if name.unicodeScalars.contains(where: { (0x0370...0x03FF).contains($0.value) }) { return "GR" }
        if toks.count > 1, let last = toks.last, !ambiguous.contains(last), let code = shortCodes[last] { return code }
        return nil
    }
}
