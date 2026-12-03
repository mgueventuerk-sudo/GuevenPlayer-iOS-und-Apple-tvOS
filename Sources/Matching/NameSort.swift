import Foundation

/// Port von Android `NameSort`: Alphabetische Ordnung für Sendernamen, wie ein Mensch sie erwartet.
/// Anbieter-Vorsätze („DE:“, „|DE|“, „TR ▸“), Zierzeichen und Qualitätsangaben zählen nicht, Groß/Klein und Umlaute
/// sind egal, Zahlen werden als Zahl verglichen („Sky Sport 2“ vor „Sky Sport 10“).
enum NameSort {
    private static let prefix = NSRegularExpression.make("^\\s*(?:[\\[(|]\\s*)?[A-Za-z]{2,3}\\s*(?:[\\])|:▸►»]|\\s\\|)\\s*")
    private static let decoration = NSRegularExpression.make("[^\\p{L}\\p{N} ]")
    private static let digits = NSRegularExpression.make("\\d+")
    private static let quality: Set<String> = ["hd", "fhd", "uhd", "sd", "4k", "8k", "hevc", "h265", "1080p", "720p", "2160p", "raw"]
    private static let maxPrefixes = 3
    private static let numberWidth = 8

    /// Vergleichsschlüssel; gleiche Schlüssel ordnet der Aufrufer nach dem Originalnamen.
    static func key(_ name: String) -> String {
        var rest = name
        for _ in 0..<maxPrefixes { rest = prefix.replace(in: rest, with: "") }
        let plain = TextFold.plain(rest).lowercased()
        let words = decoration.replace(in: plain, with: " ").split(separator: " ").map(String.init).filter { !quality.contains($0) }
        return words.map { word in
            let ns = word as NSString
            var out = ""
            var last = 0
            for m in digits.matches(in: word, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let number = ns.substring(with: m.range)
                out += String(repeating: "0", count: max(0, numberWidth - number.count)) + number
                last = m.range.location + m.range.length
            }
            return out + ns.substring(from: last)
        }.joined(separator: " ")
    }

    /// Sortiert Zeilen A–Z; Schlüssel werden einmal berechnet, gleiche Schlüssel nach Originalnamen.
    static func sorted<T>(_ rows: [T], name: (T) -> String) -> [T] {
        let keyed = rows.map { (key: key(name($0)), name: name($0), row: $0) }
        return keyed.sorted { $0.key != $1.key ? $0.key < $1.key : $0.name < $1.name }.map(\.row)
    }
}
