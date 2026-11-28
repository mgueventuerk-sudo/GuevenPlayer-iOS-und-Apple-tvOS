import Foundation

// Port von data/combined/MatchKeys.kt, NameRules.kt und TitleKey (CounterpartFinder.kt).

/// Eingebautes Wörterbuch gleichbedeutender Sendernamen (wird nicht aus dem Netz nachgeladen).
enum ChannelSynonyms {
    private static let map: [String: String] = {
        var m: [String: String] = [:]
        func same(_ canonical: String, _ aliases: String...) {
            m[canonical] = canonical
            for a in aliases { m[a] = canonical }
        }
        same("ard", "daserste", "erstes", "ard1", "dasersteard", "ardeins")
        same("rtl2", "rtlii", "rtlzwei")
        same("prosieben", "pro7")
        same("prosiebenmaxx", "pro7maxx")
        same("sat1", "sateins")
        same("kabel1", "kabeleins")
        same("kabel1doku", "kabeleinsdoku")
        same("rtlnitro", "nitro")
        same("welt", "weltn24", "n24")
        same("3sat", "dreisat")
        same("kika", "kinderkanal", "kikavonardundzdf")
        same("tagesschau24", "tagesschau")
        same("eurosport1", "eurosport", "eurosporteins")
        same("superrtl", "rtlsuper")
        same("bbcone", "bbc1")
        same("bbctwo", "bbc2")
        same("bbcthree", "bbc3")
        same("bbcfour", "bbc4")
        same("itv1", "itv")
        same("channel4", "ch4")
        same("channel5", "ch5")
        same("trt1", "trt")
        same("kanald", "kanaldhd")
        same("orf1", "orfeins")
        same("orf2", "orfzwei")
        same("srf1", "srfeins")
        same("srfzwei", "srf2")
        return m
    }()

    static func canonical(_ name: String) -> String { map[name] ?? name }
}

/// Vergleichsschlüssel für „Alle Zugänge“: Jeder Anbieter schreibt Namen anders, verglichen werden deshalb nur
/// Merkmale, die unabhängig von der Schreibweise sind.
enum MatchKeys {
    private static let ignoredEpgIds: Set<String> = ["", "none", "null", "0", "-", "noepg", "no epg", "n/a", "na", "unknown"]
    // „hd“ vor „fhd/uhd“: „ZDFHD“ ist ZDF + HD; die Lesart ohne F/U ergänzt epgKeys.
    private static let qualitySuffixes = ["hd", "sd", "4k", "hevc", "h265"]

    struct TitleParts: Hashable, Sendable {
        let tmdb: String?
        let title: String
        let titleOnly: String
    }

    /// Hauptschlüssel der EPG-ID (epgKeys liefert alle Lesarten).
    static func epg(_ epgChannelId: String) -> String? { epgKeys(epgChannelId).first }

    /// "ZDF.de" → "zdf.de", "DasErste.de" → "ard.de". Angehängte Qualität wird abgeschnitten; bei „…FHD/UHD“ gelten
    /// beide Lesarten. Unbrauchbare Platzhalter („none“, reine Nummern) → leer.
    static func epgKeys(_ epgChannelId: String) -> [String] {
        let raw = epgChannelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ignoredEpgIds.contains(raw) || raw.allDigits { return [] }
        let chars = Array(raw)
        var tld: String?
        var baseSource = raw
        if let dot = chars.lastIndex(of: "."), dot > 0 {
            let candidate = String(chars[(dot + 1)...])
            if (2...3).contains(candidate.count), candidate.unicodeScalars.allSatisfy({ $0.isLetterChar }) {
                tld = candidate
                baseSource = String(chars[..<dot])
            }
        }
        let base = NameNormalizer.normalize(baseSource)
        var readings: [String] = []
        func add(_ s: String) { if !readings.contains(s) { readings.append(s) } }
        let stripped = qualitySuffixes.first { base.count > $0.count + 1 && base.hasSuffix($0) }.map { String(base.dropLast($0.count)) }
        if let stripped {
            add(stripped)
            let fuBeforeHd = base.hasSuffix("hd") && (stripped.last.map { "fu".contains($0) } ?? false)
            if fuBeforeHd && stripped.count > 2 { add(String(stripped.dropLast())) }
        } else {
            add(base)
        }
        return readings.filter { $0.count >= 2 }.map { ChannelSynonyms.canonical($0) }.map { tld != nil ? "\($0).\(tld!)" : $0 }
    }

    /// groupKey „DE:daserste“ → „DE:ard“. Ohne Land bleibt der Doppelpunkt vorn („:ard“).
    static func channelName(_ groupKey: String) -> String? {
        if groupKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let country = groupKey.substringBefore(":", missing: "")
        let name = groupKey.substringAfter(":")
        if name.count < 2 { return nil }
        return "\(country):\(ChannelSynonyms.canonical(name))"
    }

    /// Wie channelName, aber mit dem Originalnamen: Wird ein Name nur durch das Entfernen von „4K/UHD/8K“ zu einer
    /// Dachmarke, die das Synonym-Wörterbuch auf einen nummerierten Sender abbildet („TRT 4K“ → „TRT“ → „TRT 1“),
    /// ist es ein eigener UHD-Sender. Echte Qualitätsvarianten („TRT 1 UHD“, „ZDF UHD“) bleiben unberührt.
    static func channelName(_ groupKey: String, rawName: String?) -> String? {
        guard let canonical = channelName(groupKey) else { return nil }
        guard let rawName else { return canonical }
        let country = groupKey.substringBefore(":", missing: "")
        let name = groupKey.substringAfter(":")
        let synonym = ChannelSynonyms.canonical(name)
        let addsNumber = synonym != name && synonym.hasPrefix(name) && String(synonym.dropFirst(name.count)).allDigits
        if !addsNumber { return canonical }
        let badges = MediaTitle.parse(rawName).badges
        return (badges.contains("4K") || badges.contains("8K")) ? "\(country):\(name)uhd" : canonical
    }

    static func countryOf(_ nameKey: String) -> String { nameKey.substringBefore(":", missing: "") }

    static func withoutCountry(_ nameKey: String) -> String { nameKey.substringAfter(":") }

    /// Filme/Serien: „tmdb:603“ bzw. „t:matrix|1999“; nil = zu unsicher (kurzer Titel, Film ohne Jahr und ID).
    static func title(_ name: String, year: String?, tmdbId: String?, yearRequired: Bool) -> TitleParts? {
        // Erst Qualität/Länderpräfix weg (MediaTitle), dann das Jahr ohne Klammern suchen (TitleCleaner).
        let cleaned = TitleCleaner.clean(MediaTitle.parse(name).title)
        var key = TitleKey.of(name, year: year, tmdbId: tmdbId, yearRequired: false)
        if let k = key, !(k.year != nil || !yearRequired || k.tmdbId != nil) { key = nil }
        if key == nil { key = TitleKey.of(cleaned.title, year: year ?? cleaned.year, tmdbId: tmdbId, yearRequired: yearRequired) }
        guard let key else { return nil }
        return TitleParts(
            tmdb: key.tmdbId.map { "tmdb:\($0)" },
            title: "t:\(key.title)|\(key.year ?? "")",
            titleOnly: "t:\(key.title)|"
        )
    }
}

/// Vergleichsschlüssel für Filme/Serien: TMDB-ID, sonst bereinigter Titel (+ Jahr).
struct TitleKey: Hashable, Sendable {
    let tmdbId: String?
    let title: String
    let year: String?
    let searchTerm: String

    func matches(_ other: TitleKey?) -> Bool {
        guard let other else { return false }
        if let a = tmdbId, let b = other.tmdbId { return a == b }
        if title != other.title { return false }
        // Jahr nur vergleichen, wenn beide eins haben.
        return year == nil || other.year == nil || year == other.year
    }

    static func of(_ name: String, year: String?, tmdbId: String?, yearRequired: Bool = true) -> TitleKey? {
        let info = MediaTitle.parse(name)
        let title = SearchText.compact(info.title)
        if title.count < 2 { return nil }
        let y = (year ?? info.year).map { String($0.prefix(4)) }.flatMap { $0.count == 4 ? $0 : nil }
        let tmdb = tmdbId.flatMap { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != "0" ? $0 : nil }
        // Ohne TMDB-ID und ohne Jahr ist ein Film zu unsicher (Remakes) – dann lieber kein Gegenstück.
        if tmdb == nil && y == nil && yearRequired { return nil }
        return TitleKey(tmdbId: tmdb, title: title, year: y, searchTerm: info.title)
    }
}

/// Wann zwei Sendernamen (bereinigte Schlüssel ohne Land, Synonyme vereinheitlicht) sicher **verschiedene** Sender
/// bezeichnen – unabhängig von Katalog und EPG-ID: (1) andere Zahl bei gleichen Buchstaben (TRT 1/TRT 2),
/// (2) bedeutsames Zusatzwort (ProSieben/ProSieben MAXX, ZDF/ZDFneo). Neutrale Wörter (Qualität, „TV“, Länder) zählen nicht.
enum NameRules {
    private static let similar = 0.8
    private static let minStem = 3
    private static let minCompound = 3
    private static let minExtra = 2

    private static let neutralWords: [String] = [
        "tv", "channel", "kanal", "hd", "fhd", "uhd", "sd", "hevc", "raw", "4k", "8k", "ov", "live",
        "events", "eventsonly", "only", "backup", "bk", "vip", "fbs",
        "de", "deutschland", "germany", "at", "austria", "osterreich", "ch", "schweiz", "fr", "france", "es", "espana",
        "it", "italia", "italy", "uk", "gb", "us", "usa", "nl", "nederland", "tr", "turkiye", "turkey", "pl", "polska",
        "latam", "latino", "balkan", "exyu", "nordic", "asia", "arab", "arabic", "africa", "afrique", "brasil", "brazil",
        "ultra", "tele", "du", "la", "le", "les", "the", "of", "and", "et",
    ]
    private static let neutralSet = Set(neutralWords)
    private static let neutralLong: [[Character]] = neutralWords.filter { $0.count >= minCompound }.map { Array($0) }

    /// Sind a und b nach Zahl oder Zusatzwort sicher verschiedene Sender?
    static func clash(_ a: String, _ b: String) -> Bool {
        if a == b || a.count < minExtra || b.count < minExtra { return false }
        return numbersDiffer(a, b) || differentTails(Array(a), Array(b))
    }

    /// Irgendein Name der einen Gruppe widerspricht irgendeinem der anderen.
    static func clash(_ a: Set<String>?, _ b: Set<String>?) -> Bool {
        guard let a, let b else { return false }
        for x in a { for y in b where clash(x, y) { return true } }
        return false
    }

    static func merge(_ a: Set<String>?, _ b: Set<String>?) -> Set<String>? {
        guard let a else { return b }
        guard let b else { return a }
        return a.union(b)
    }

    /// Namen passen für eine Verbindung über die EPG-ID: kein Widerspruch nach clash und ähnlich geschrieben
    /// (Bigramm-Dice ≥ 0,8). Ohne Namen: ja.
    static func compatible(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, a != b else { return true }
        return !clash(a, b) && dice(a, b) >= similar
    }

    private static func numbersDiffer(_ a: String, _ b: String) -> Bool {
        let (la, da) = split(a)
        let (lb, db) = split(b)
        return la == lb && da != db
    }

    /// „trt1“ → („trt“, „1“); „channel4plus1“ → („channel“, „4/1“).
    private static func split(_ key: String) -> (String, String) {
        var letters = ""
        var digits = ""
        var lastDigit = false
        for ch in key.replacingOccurrences(of: "plus", with: "") {
            let isDigit = ch.unicodeScalars.allSatisfy { $0.isDigitChar }
            if isDigit {
                if !lastDigit && !digits.isEmpty { digits.append("/") }
                digits.append(ch)
            } else {
                letters.append(ch)
            }
            lastDigit = isDigit
        }
        return (letters, digits)
    }

    /// Gleicher Stamm, aber ein bedeutsamer Unterschied vorn, in der Mitte oder hinten.
    private static func differentTails(_ a: [Character], _ b: [Character]) -> Bool {
        var p = 0
        while p < a.count && p < b.count && a[p] == b[p] { p += 1 }
        var q = 0
        while q < a.count - p && q < b.count - p && a[a.count - 1 - q] == b[b.count - 1 - q] { q += 1 }
        if p + q < minStem { return false }
        let ta = String(a[p..<(a.count - q)])
        let tb = String(b[p..<(b.count - q)])
        let sameLetters = ta.sorted() == tb.sorted()
        let aStr = String(a)
        let bStr = String(b)
        let synonym = (ta.isEmpty && ChannelSynonyms.canonical(tb) == aStr) || (tb.isEmpty && ChannelSynonyms.canonical(ta) == bStr)
        return !sameLetters && !synonym && (significant(ta) || significant(tb))
    }

    private static func significant(_ tail: String) -> Bool { tail.count >= minExtra && !onlyNeutral(tail) }

    /// Ist rest ein neutrales Wort oder eine Folge neutraler Wörter mit mindestens 3 Buchstaben („tvhd“, „france“)?
    /// Zweibuchstabige Kürzel nur einzeln – sonst ergab „pl“ + „us“ das neutrale „plus“.
    private static func onlyNeutral(_ rest: String) -> Bool {
        if neutralSet.contains(rest) { return true }
        let r = Array(rest)
        var ok = [Bool](repeating: false, count: r.count + 1)
        ok[0] = true
        for i in 0..<r.count where ok[i] {
            for w in neutralLong where i + w.count <= r.count && Array(r[i..<(i + w.count)]) == w { ok[i + w.count] = true }
        }
        return ok[r.count]
    }

    private static func dice(_ a: String, _ b: String) -> Double {
        let ga = bigrams(a)
        let gb = bigrams(b)
        if ga.isEmpty || gb.isEmpty { return 0 }
        var counts: [String: Int] = [:]
        for g in gb { counts[g, default: 0] += 1 }
        var common = 0
        for g in ga {
            let c = counts[g] ?? 0
            if c > 0 {
                common += 1
                counts[g] = c - 1
            }
        }
        return 2.0 * Double(common) / Double(ga.count + gb.count)
    }

    private static func bigrams(_ s: String) -> [String] {
        let c = Array(s)
        return c.count < 2 ? [] : (0..<(c.count - 1)).map { String(c[$0...($0 + 1)]) }
    }
}
