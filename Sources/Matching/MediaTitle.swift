import Foundation

// Port von core/util/MediaTitle.kt, data/tmdb/TitleCleaner.kt und core/util/NameNormalizer.kt.

/// Bereinigter Titel plus herausgelöste Qualitätsmerkmale ("4K", "HEVC" …) und Jahr.
struct TitleInfo: Hashable, Sendable {
    let title: String
    let badges: [String]
    let year: String?

    private static let resolutions: Set<String> = ["8K", "4K", "FHD", "HD", "SD"]

    /// Auflösung für die Ecke von Poster bzw. Senderkachel: "4K", "FHD", "HD" oder "SD".
    var resolution: String? { badges.first { Self.resolutions.contains($0) } }

    /// Bis zu zwei sichtbare Abzeichen, z. B. "4K" und "HEVC".
    var visibleBadges: [String] { Array(badges.filter { $0 != MediaTitle.backup }.prefix(2)) }
}

/// Smart Title Cleaning für Sender, Filme und Serien:
/// "|DE| Avatar (2009) [4K] [HEVC]" -> Titel "Avatar", Jahr 2009, Abzeichen 4K + HEVC.
/// Kanalnummern und Regionalnamen bleiben erhalten ("WDR (Köln)" bleibt "WDR (Köln)").
enum MediaTitle {
    static let backup = "BACKUP"

    /// Qualitäts-Token -> sichtbares Abzeichen (nil = nur entfernen).
    private static let qualityTokens: [String: String?] = [
        "8K": "8K", "4K": "4K", "UHD": "4K", "2160P": "4K", "FHD": "FHD", "FULLHD": "FHD",
        "1080P": "FHD", "1080I": "FHD", "HD": "HD", "720P": "HD", "SD": "SD", "576P": "SD",
        "480P": "SD", "HEVC": "HEVC", "H265": "HEVC", "H.265": "HEVC", "X265": "HEVC", "H264": nil,
        "H.264": nil, "RAW": "RAW", "50FPS": "50FPS", "60FPS": "50FPS", "HDR": "HDR", "HDR10": "HDR",
        "HDR10+": "HDR", "HQ": nil, "LQ": nil, "BACKUP": backup, "VIP": nil, "ORIG": nil,
    ]

    private static let bracket = NSRegularExpression.make("\\[([^\\]]{0,40})\\]|\\(([^)]{0,40})\\)|\\|([^|]{1,12})\\|")
    private static let year = NSRegularExpression.make("(19|20)\\d{2}")
    private static let leadingCode = NSRegularExpression.make("^\\s*([A-Za-z]{2,7})\\s*[:|▎┃•\\-–—]+\\s*")
    private static let leadingSpaceCode = NSRegularExpression.make("^\\s*(DE|AT|CH|TR|AR|UK|FR|ES|NL|PL|GE|GER|EN)\\s+(?=[\\p{L}\\d])")

    /// Buchstaben-Tags nur in Großschrift ("Raw" als Filmtitel bleibt), Zahlen-Tags egal wie geschrieben.
    private static let upperTag = NSRegularExpression.make("(?<![\\p{L}\\d])(UHD|FHD|FULLHD|HEVC|RAW|HDR10\\+?|HDR|HD|SD|HQ|LQ|BACKUP|VIP|ORIG)(?![\\p{L}\\d])")
    private static let numericTag = NSRegularExpression.make(
        "(?<![\\p{L}\\d])(4K|8K|2160P|1080P|1080I|720P|576P|480P|50FPS|60FPS|[HX]\\.?26[45])(?![\\p{L}\\d])",
        ignoreCase: true
    )
    private static let separatorsAtEdges = NSRegularExpression.make("^[\\s|:•▎┃\\-–—_]+|[\\s|:•▎┃\\-–—_]+$")
    private static let multiSpace = NSRegularExpression.make("\\s{2,}")
    private static let tokenSplit = NSRegularExpression.make("[\\s,+/]+")
    private static let umlauts: [Unicode.Scalar: String] = ["ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"]

    private enum Tag {
        case quality(String?)
        case country
    }

    private static func classify(_ token: String) -> Tag? {
        let upper = token.uppercased()
        if let badge = qualityTokens[upper] { return .quality(badge) }
        if CountryDetector.codeFor(upper) != nil { return .country }
        return nil
    }

    private static func splitTokens(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var cursor = 0
        for m in tokenSplit.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        return out.filter { !$0.isEmpty }
    }

    static func parse(_ raw: String) -> TitleInfo {
        var badges: [String] = []
        func addBadge(_ b: String?) { if let b, !badges.contains(b) { badges.append(b) } }
        var foundYear: String?
        // Hochgestellte Qualitätskürzel zuerst als eigene Wörter, danach Zierschriften in normale Buchstaben.
        var s = TextFold.plain(
            raw.replacingOccurrences(of: "ᵁᴴᴰ", with: " UHD ")
                .replacingOccurrences(of: "ᶠᴴᴰ", with: " FHD ")
                .replacingOccurrences(of: "ᴴᴰ", with: " HD ")
        )

        // 1) Klammern: nur Qualitäts-, Länder- oder Jahresangaben fliegen raus, alles andere bleibt.
        s = bracket.replace(in: s) { match, ns in
            var inner = ""
            for g in 1...3 {
                if let v = bracket.group(match, g, in: ns), !v.isEmpty { inner = v.trimmingCharacters(in: .whitespacesAndNewlines); break }
            }
            if year.matchesFully(inner) {
                foundYear = inner
                return " "
            }
            if inner.isEmpty { return " " }
            let classified = splitTokens(inner).map { classify($0) }
            if classified.allSatisfy({ $0 != nil }) {
                for case .some(.quality(let b)) in classified { addBadge(b) }
                return " "
            }
            return ns.substring(with: match.range)
        }
        // 2) Länderkürzel vorne: "DE: ", "GE - ", "TR | ", "DE " …
        if let m = leadingCode.firstMatch(in: s) {
            let ns = s as NSString
            if let code = leadingCode.group(m, 1, in: ns), CountryDetector.codeFor(code) != nil {
                s = ns.substring(from: m.range.location + m.range.length)
            }
        }
        if let m = leadingSpaceCode.firstMatch(in: s) {
            s = (s as NSString).substring(from: m.range.location + m.range.length)
        }
        // 3) Freistehende Qualitäts-Tags.
        s = upperTag.replace(in: s) { m, ns in
            addBadge(qualityTokens[ns.substring(with: m.range).uppercased()] ?? nil)
            return " "
        }
        s = numericTag.replace(in: s) { m, ns in
            addBadge(qualityTokens[ns.substring(with: m.range).uppercased()] ?? nil)
            return " "
        }
        // 4) Aufräumen.
        s = multiSpace.replace(in: s, with: " ")
        s = separatorsAtEdges.replace(in: s, with: "")
        let title = s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : s
        return TitleInfo(title: title, badges: order(badges), year: foundYear)
    }

    /// Rang für die Stream-Reihenfolge innerhalb eines Senders (kleiner = besser).
    static func qualityRank(_ badges: some Collection<String>) -> Int {
        let b = Set(badges)
        let base: Int
        if b.contains("8K") || b.contains("4K") { base = 0 }
        else if b.contains("RAW") || b.contains("50FPS") { base = 10 }
        else if b.contains("FHD") && b.contains("HEVC") { base = 20 }
        else if b.contains("FHD") { base = 30 }
        else if b.contains("HD") { base = 40 }
        else if b.contains("SD") { base = 60 }
        else { base = 50 }
        return b.contains(backup) ? base + 5 : base
    }

    /// Schlüssel zum Zusammenfassen von Sender-Varianten: Land + bereinigter Name ohne Satzzeichen.
    /// "DE: ZDF UHD" und "DE: ZDF HD" -> "DE:zdf"; "Sky Bundesliga 1" ≠ "Sky Bundesliga 2".
    static func groupKey(_ cleanTitle: String, country: String?) -> String {
        var sb = ""
        for ch in cleanTitle.lowercased().unicodeScalars {
            if let r = umlauts[ch] { sb += r }
            else if ch.isLetterOrDigitChar { sb.unicodeScalars.append(ch) }
            else if ch == "+" { sb += "plus" }
        }
        return "\(country ?? ""):\(sb)"
    }

    private static func order(_ badges: [String]) -> [String] {
        let priority = ["8K", "4K", "FHD", "HD", "SD", "RAW", "50FPS", "HDR", "HEVC", backup]
        func rank(_ b: String) -> Int { priority.firstIndex(of: b) ?? priority.count }
        var seen = Set<String>()
        let distinct = badges.filter { seen.insert($0).inserted }
        return distinct.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// Macht aus IPTV-Titeln wie "DE: Der Pate (1972) FHD" oder "Dune.Part.Two.2024.MULTI.1080p"
/// einen suchbaren Titel plus Jahr.
enum TitleCleaner {
    struct Cleaned: Hashable, Sendable {
        let title: String
        let year: String?
    }

    private static let prefix = NSRegularExpression.make("^\\s*(\\|[^|]{1,8}\\||\\[[^\\]]{1,8}\\]|[A-Z]{2,3}\\s*[:|]\\s*|[A-Z]{2}\\s+-\\s+)")
    private static let whitespace = NSRegularExpression.make("\\s+")
    private static let parenYear = NSRegularExpression.make("[(\\[]((?:19|20)\\d{2})[)\\]]")
    private static let releaseYear = NSRegularExpression.make("[._]((?:19|20)\\d{2})(?=[._]|$)")
    private static let trailingYear = NSRegularExpression.make("\\s((?:19|20)\\d{2})\\s*$")
    private static let brackets = NSRegularExpression.make("[(\\[][^)\\]]*[)\\]]")
    private static let junk: Set<String> = [
        "4k", "uhd", "fhd", "hd", "sd", "hdr", "hdr10", "dv", "multi", "multisub", "multi-sub", "dual", "german", "deutsch",
        "dl", "ac3", "dts", "x264", "x265", "h264", "h265", "hevc", "1080p", "720p", "2160p", "480p", "web", "webrip",
        "web-dl", "bluray", "bdrip", "dvdrip", "remux", "imax", "vod", "ger", "eng", "sub", "subbed", "lq", "hq",
    ]

    static func clean(_ raw: String) -> Cleaned {
        var s = prefix.replace(in: raw, with: "")
        var year: String?
        func cut(_ re: NSRegularExpression, plausibleOnly: Bool) {
            guard year == nil, let m = re.firstMatch(in: s) else { return }
            let ns = s as NSString
            guard let y = re.group(m, 1, in: ns) else { return }
            if plausibleOnly && !plausible(y) { return }
            year = y
            s = ns.substring(to: m.range.location)
        }
        cut(parenYear, plausibleOnly: false)
        cut(releaseYear, plausibleOnly: true)
        cut(trailingYear, plausibleOnly: true)
        s = brackets.replace(in: s, with: " ").replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        let words = whitespace.split(s).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !junk.contains($0.lowercased()) }
        var title = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = title.last, "-:|,".contains(last) { title.removeLast() }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Cleaned(title: title.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : title, year: year)
    }

    /// Für den Vergleich von Titeln: nur Buchstaben/Ziffern, Umlaute ausgeschrieben.
    static func normalize(_ title: String) -> String {
        var sb = ""
        for ch in title.lowercased().unicodeScalars {
            switch ch {
            case "ä": sb += "ae"
            case "ö": sb += "oe"
            case "ü": sb += "ue"
            case "ß": sb += "ss"
            default: if ch.isLetterOrDigitChar { sb.unicodeScalars.append(ch) }
            }
        }
        return sb
    }

    private static func plausible(_ year: String) -> Bool {
        guard let y = Int(year) else { return false }
        return y >= 1900 && y <= Calendar.current.component(.year, from: Date()) + 1
    }
}

extension NSRegularExpression {
    /// Kotlin `String.split(Regex)`: Texte zwischen den Treffern (inklusive leerer).
    func split(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var cursor = 0
        for m in matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        return out
    }
}

/// Bereinigt Sendernamen für das EPG-Fuzzy-Matching: "DE: Das Erste HD" -> "daserste", "|UK| BBC One FHD" -> "bbcone".
enum NameNormalizer {
    private static let countryPrefix = NSRegularExpression.make("^\\s*(\\|[a-z]{2,4}\\||\\[[a-z]{2,4}\\]|[a-z]{2,4}\\s*\\||[a-z]{2,4}\\s*:|[a-z]{2}\\s+-\\s+)\\s*")
    private static let brackets = NSRegularExpression.make("[\\[(][^\\])]*[\\])]")
    private static let qualityTokens: Set<String> = [
        "hd", "fhd", "uhd", "sd", "hq", "lq", "4k", "8k", "hevc", "h265", "h264", "raw",
        "50fps", "60fps", "1080p", "1080i", "720p", "2160p", "hdr", "backup", "orig", "vip",
    ]
    private static let umlauts: [Unicode.Scalar: String] = ["ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"]

    static func normalize(_ name: String) -> String {
        var s = TextFold.plain(name).lowercased()
        s = countryPrefix.replace(in: s, with: "")
        s = brackets.replace(in: s, with: " ")
        var sb = ""
        for ch in s.unicodeScalars {
            if let r = umlauts[ch] { sb += r }
            else if ch.isLetterOrDigitChar { sb.unicodeScalars.append(ch) }
            else if ch == "+" { sb += " plus " }
            else { sb += " " }
        }
        return sb.split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !qualityTokens.contains($0) }
            .joined()
    }

    /// "ARD.de" -> "ard", "DasErste.de" -> "daserste".
    static func normalizeEpgId(_ id: String) -> String {
        let lower = id.lowercased()
        let chars = Array(lower)
        if let dot = chars.lastIndex(of: "."), dot > 0, (3...4).contains(chars.count - dot) {
            return normalize(String(chars[..<dot]))
        }
        return normalize(lower)
    }
}
