import Foundation

/// „Alle Zugänge“: gleichartige Gruppen mehrerer Zugänge („DE | Sport“, „Deutschland ▸ Sport“) erscheinen als eine
/// Gruppe „Deutschland · Sport“ (Port von CombinedBuilder + CategoryTopics). Abweichung zu Android: Gruppen mit nur einem
/// Mitglied behalten ihren Namen, und gesperrte Gruppen werden nie zusammengelegt – so bleibt die PIN-Sperre unverändert.
enum CategoryMerge {
    static let prefix = "merged:"

    static func merge(_ categories: [MediaCategory], accountCount: Int) -> [MediaCategory] {
        guard accountCount > 1 else { return categories }
        var groups: [String: [MediaCategory]] = [:]
        var order: [String] = []
        var classified: [String: CategoryTopics.Classified] = [:]
        var result: [MediaCategory] = []
        for category in categories {
            if category.locked { result.append(category); continue }
            let c = CategoryTopics.classify("\(category.type)", category.name)
            if groups[c.key] == nil { order.append(c.key); classified[c.key] = c }
            groups[c.key, default: []].append(category)
        }
        for key in order {
            let members = groups[key] ?? []
            guard members.count > 1, Set(members.map(\.accountID)).count > 1, let first = members.first, let c = classified[key] else {
                result.append(contentsOf: members)
                continue
            }
            var merged = first
            merged.id = prefix + key
            merged.name = c.label
            merged.pinned = members.contains(where: \.pinned)
            merged.order = members.compactMap(\.order).min()
            merged.memberIDs = members.map(\.id)
            result.append(merged)
        }
        return result
    }

    /// Kategorie-IDs, die zu einer Auswahl gehören (bei zusammengelegten Gruppen alle Mitglieder).
    static func memberIDs(of id: String, in categories: [MediaCategory]) -> Set<String> {
        guard id.hasPrefix(prefix), let merged = categories.first(where: { $0.id == id }), let members = merged.memberIDs else { return [id] }
        return Set(members)
    }
}
