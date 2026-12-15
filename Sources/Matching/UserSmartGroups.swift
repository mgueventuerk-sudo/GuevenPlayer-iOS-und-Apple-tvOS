import Foundation

/// Eigene Smart-Gruppe (Regel statt fester Liste), z. B. „Sport in 4K“. Port der Android-`SmartGroup`.
struct UserSmartGroup: Identifiable, Hashable, Sendable {
    static let maxGroups = 12
    static let maxName = 40
    static let maxTerms = 8

    var id: UUID = UUID()
    var name: String
    var terms: [String]
    var uhdOnly: Bool
    var favoritesOnly: Bool

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && (!terms.isEmpty || uhdOnly || favoritesOnly)
    }

    func describe() -> String {
        var parts: [String] = []
        if !terms.isEmpty { parts.append("Name enthält " + terms.map { "„\($0)“" }.joined(separator: " oder ")) }
        if uhdOnly { parts.append("nur 4K") }
        if favoritesOnly { parts.append("nur Favoriten") }
        return parts.joined(separator: " · ")
    }

    /// Stichwörter getrennt durch , oder ; – normalisiert, ≥ 2 Zeichen, ohne Doppelte, höchstens 8.
    static func parseTerms(_ input: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for piece in input.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let t = NameNormalizer.normalize(String(piece))
            guard t.count >= 2, seen.insert(t).inserted else { continue }
            out.append(t)
            if out.count == maxTerms { break }
        }
        return out
    }

    func matches(name: String, badges: [String], favorite: Bool) -> Bool {
        if favoritesOnly && !favorite { return false }
        if uhdOnly && !badges.contains(where: { ["4k", "8k"].contains($0.lowercased()) }) { return false }
        if terms.isEmpty { return true }
        let n = NameNormalizer.normalize(name)
        return terms.contains { n.contains($0) }
    }

    func matches(_ c: Channel) -> Bool {
        matches(name: c.rawName, badges: c.qualityBadges, favorite: c.favorite)
    }

    /// In Listenreihenfolge, je Sender (groupKey) nur eine Variante.
    func select(_ channels: [Channel]) -> [Channel] {
        var seen = Set<String>()
        var out: [Channel] = []
        for c in channels where matches(c) {
            let key = c.groupKey.isEmpty ? c.id : c.groupKey
            if seen.insert(key).inserted { out.append(c) }
        }
        return out
    }

    // Persistenz: eine Zeile je Gruppe, Felder getrennt durch U+001F (wie Android).
    private static let us = "\u{1F}"
    var encoded: String {
        [id.uuidString, name, terms.joined(separator: ","), uhdOnly ? "1" : "0", favoritesOnly ? "1" : "0"].joined(separator: Self.us)
    }

    static func decode(_ line: String) -> UserSmartGroup? {
        let f = line.components(separatedBy: us)
        guard f.count == 5, let id = UUID(uuidString: f[0]) else { return nil }
        let g = UserSmartGroup(id: id, name: String(f[1].prefix(maxName)), terms: f[2].isEmpty ? [] : f[2].components(separatedBy: ","), uhdOnly: f[3] == "1", favoritesOnly: f[4] == "1")
        return g.isValid ? g : nil
    }
}

/// Speicher der eigenen Smart-Gruppen (UserDefaults).
final class UserSmartGroupStore {
    private let defaults: UserDefaults
    private let key = "userSmartGroups"
    init(defaults: UserDefaults) { self.defaults = defaults }

    func load() -> [UserSmartGroup] {
        let text = defaults.string(forKey: key) ?? ""
        return Array(text.split(separator: "\n").compactMap { UserSmartGroup.decode(String($0)) }.prefix(UserSmartGroup.maxGroups))
    }

    func save(_ groups: [UserSmartGroup]) {
        defaults.set(groups.prefix(UserSmartGroup.maxGroups).map(\.encoded).joined(separator: "\n"), forKey: key)
    }
}
