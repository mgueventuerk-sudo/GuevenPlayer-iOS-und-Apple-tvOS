import Foundation

// Port von core/util/TextFold.kt, data/search/SearchText.kt und den Regex-Helfern.
// Alle Matching-Dateien sind reine Logik ohne UI und lassen sich getrennt testen.

extension NSRegularExpression {
    /// Wie Kotlin `Regex(pattern)`; Muster sind Konstanten, ein Fehler ist ein Programmierfehler.
    static func make(_ pattern: String, ignoreCase: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    func firstMatch(in s: String) -> NSTextCheckingResult? {
        firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    func hasMatch(in s: String) -> Bool { firstMatch(in: s) != nil }

    /// Ganzer Text passt (Kotlin `Regex.matches`).
    func matchesFully(_ s: String) -> Bool {
        guard let m = firstMatch(in: s) else { return false }
        return m.range.location == 0 && m.range.length == (s as NSString).length
    }

    /// Ersetzt jeden Treffer durch den Rückgabewert (wörtlich, ohne Template-Auswertung).
    func replace(in s: String, _ transform: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        let found = matches(in: s, range: NSRange(location: 0, length: ns.length))
        if found.isEmpty { return s }
        var out = ""
        var cursor = 0
        for m in found {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += transform(m, ns)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    func replace(in s: String, with literal: String) -> String { replace(in: s) { _, _ in literal } }

    func group(_ m: NSTextCheckingResult, _ i: Int, in ns: NSString) -> String? {
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
    }
}

extension Unicode.Scalar {
    /// Kotlin `Char.isLetter()`.
    var isLetterChar: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// Kotlin `Char.isDigit()` (Nd).
    var isDigitChar: Bool { properties.generalCategory == .decimalNumber }

    var isLetterOrDigitChar: Bool { isLetterChar || isDigitChar }
}

extension String {
    /// Kotlin `substringBefore(delimiter, missingDelimiterValue)`.
    func substringBefore(_ d: Character, missing: String) -> String {
        guard let i = firstIndex(of: d) else { return missing }
        return String(self[..<i])
    }

    /// Kotlin `substringAfter(delimiter)`; ohne Trennzeichen der ganze Text.
    func substringAfter(_ d: Character) -> String {
        guard let i = firstIndex(of: d) else { return self }
        return String(self[index(after: i)...])
    }

    var allDigits: Bool { unicodeScalars.allSatisfy { $0.isDigitChar } }

    /// `String.hashCode()` der JVM (UTF-16), stabil über Läufe.
    var javaHash: Int32 {
        var h: Int32 = 0
        for u in utf16 { h = h &* 31 &+ Int32(u) }
        return h
    }
}

/// Zierschrift der Anbieter ("ᴅᴇ ┃ ᴢᴅꜰ ʜᴅ", "𝗭𝗗𝗙", "ＺＤＦ", "🅉🄳🄵") in normale Schrift umwandeln.
enum TextFold {
    private static let smallCapitals: [Unicode.Scalar: Character] = [
        "ᴀ": "A", "ʙ": "B", "ᴄ": "C", "ᴅ": "D", "ᴇ": "E", "ꜰ": "F", "ɢ": "G", "ʜ": "H", "ɪ": "I",
        "ᴊ": "J", "ᴋ": "K", "ʟ": "L", "ᴍ": "M", "ɴ": "N", "ᴏ": "O", "ᴘ": "P", "ꞯ": "Q", "ʀ": "R",
        "ꜱ": "S", "ᴛ": "T", "ᴜ": "U", "ᴠ": "V", "ᴡ": "W", "ʏ": "Y", "ᴢ": "Z",
    ]

    static func plain(_ text: String) -> String {
        if !text.unicodeScalars.contains(where: { $0.value > 0x7F }) { return text }
        var out = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            let cp = s.value
            if (0x1F150...0x1F169).contains(cp) {
                out.append(Unicode.Scalar(0x41 + (cp - 0x1F150))!)
            } else if (0x1F170...0x1F189).contains(cp) {
                out.append(Unicode.Scalar(0x41 + (cp - 0x1F170))!)
            } else if let mapped = smallCapitals[s] {
                out.append(contentsOf: String(mapped).unicodeScalars)
            } else {
                out.append(s)
            }
        }
        return String(out).precomposedStringWithCompatibilityMapping // NFKC
    }
}

/// Wie Titel im Suchindex abgelegt und Eingaben verglichen werden (Faltung von Zierschrift, Akzenten, Umlauten).
enum SearchText {
    private static let combiningMarks = NSRegularExpression.make("\\p{Mn}+")
    private static let special: [Unicode.Scalar: String] = [
        "ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "ı": "i", "đ": "d", "þ": "th",
    ]
    private static let germanUmlauts: [Unicode.Scalar: String] = ["ä": "ae", "ö": "oe", "ü": "ue"]

    static let maxQueryWords = 6

    private static func fold(_ text: String) -> String {
        let lower = TextFold.plain(text).lowercased()
        var sb = ""
        for s in lower.unicodeScalars { sb += special[s] ?? String(s) }
        let decomposed = sb.decomposedStringWithCompatibilityMapping // NFKD
        return combiningMarks.replace(in: decomposed, with: "").lowercased()
    }

    private static func split(_ s: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        for sc in s.unicodeScalars {
            if sc.isLetterChar || sc.isDigitChar {
                cur.append(sc)
            } else if !cur.isEmpty {
                out.append(String(cur))
                cur = String.UnicodeScalarView()
            }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    /// Text -> kleingeschriebene Wörter ohne Akzente und Zierschrift.
    static func words(_ text: String) -> [String] { split(fold(text)) }

    static func containsPhrase(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for i in 0...(words.count - phrase.count) where phrase.indices.allSatisfy({ words[i + $0] == phrase[$0] }) { return true }
        return false
    }

    /// Index-Inhalt: alle Wörter (gefaltet + Umlaut-Schreibweise) plus zusammengeschriebene Form.
    static func indexTerms(_ name: String) -> String {
        let folded = words(name)
        let german = germanWords(name)
        var all: [String] = []
        func add(_ s: String) { if !s.isEmpty, !all.contains(s) { all.append(s) } }
        folded.forEach(add)
        german.forEach(add)
        add(folded.joined())
        add(german.joined())
        return all.joined(separator: " ")
    }

    /// Eingabe -> Suchabfrage mit Präfixen ("zdf hd" -> "zdf* hd*"); nil, wenn nichts übrig bleibt.
    static func ftsQuery(_ input: String) -> String? {
        let tokens = words(input).prefix(maxQueryWords)
        return tokens.isEmpty ? nil : tokens.map { "\($0)*" }.joined(separator: " ")
    }

    /// Eingabe zusammengeschrieben ("Z D F" -> "zdf", "n-tv" -> "ntv").
    static func compact(_ input: String) -> String { words(input).prefix(maxQueryWords).joined() }

    /// Für die Sortierung: Titel und Eingabe in derselben Form vergleichen.
    static func comparable(_ text: String) -> String { words(text).joined(separator: " ") }

    private static func germanWords(_ text: String) -> [String] {
        // Nur wenn der Titel überhaupt Umlaute enthält (NFC, damit "a"+Trema als ein Zeichen zählt).
        let lower = TextFold.plain(text).lowercased().precomposedStringWithCanonicalMapping
        guard lower.unicodeScalars.contains(where: { germanUmlauts[$0] != nil }) else { return [] }
        var sb = ""
        for s in lower.unicodeScalars { sb += germanUmlauts[s] ?? String(s) }
        return words(sb)
    }
}
