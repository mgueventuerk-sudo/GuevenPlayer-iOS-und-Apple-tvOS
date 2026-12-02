import Foundation

/// Anzeigename von Gruppen: „TR| ULUSAL HD“ -> „TR · Ulusal HD“, „SPORT / DAZN“ -> „Sport · DAZN“.
/// Trenner `|` und `/` werden zu „ · “. Teile, die schon Kleinbuchstaben enthalten, bleiben unverändert;
/// reine Großschrift wird je Wort zu „Titelschreibweise“, außer kurze Wörter (< 4), Abkürzungen und Wörter mit Ziffern.
enum GroupNames {
    private static let minFix = 4
    private static let acronyms: Set<String> = [
        "IPTV", "VOD", "EPG", "HDR", "UHD", "FHD", "HEVC", "H264", "H265", "DAZN", "ORF", "SRF", "ARTE",
        "NBA", "NFL", "NHL", "MLB", "WWE", "MMA", "UFC", "ATP", "WTA", "F1", "MOTOGP", "PPV", "XXX", "VIP",
    ]
    private static let separator = NSRegularExpression.make("\\s*[|/]\\s*")
    private static let words = NSRegularExpression.make("[\\p{L}\\p{N}]+")

    static func display(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return trimmed }
        return separator.split(trimmed)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { fixCase($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .joined(separator: " · ")
    }

    private static func fixCase(_ part: String) -> String {
        if part.contains(where: { $0.isLowercase }) { return part }
        return words.replace(in: part) { match, ns in
            let word = ns.substring(with: match.range)
            if word.count < minFix || acronyms.contains(word.uppercased()) || word.contains(where: { $0.isNumber }) { return word }
            // „İ“ lässt beim Kleinschreiben einen Punkt zurück („i̇“); der wird entfernt, damit „SİNEMA“ zu „Sinema“ wird.
            let rest = String(word.dropFirst()).lowercased().replacingOccurrences(of: "\u{0307}", with: "")
            return String(word.prefix(1)) + rest
        }
    }
}
