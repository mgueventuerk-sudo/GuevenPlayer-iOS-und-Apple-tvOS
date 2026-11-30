import Foundation

/// Port von data/combined/VariantUnifier.kt: Innerhalb eines Zugangs werden alle Quellen desselben Senders
/// („TR| BEIN SPORTS 1 FHD“, „|TR| BEINSPORT 1 (UHD)“ …) mit derselben Logik wie „Alle Zugänge“ (`ChannelClusterer`)
/// unter einem gemeinsamen Gruppenschlüssel zusammengefasst. Liste, Quellen-Wahl und Wächter hängen am Gruppenschlüssel.
enum VariantUnifier {
    private static let catalog = ChannelCatalog.loadBundled()

    /// Liefert die Kanäle mit vereinheitlichtem `groupKey` und die Zahl der umgehängten Quellen.
    static func unify(_ channels: [Channel]) -> (channels: [Channel], moved: Int) {
        var result = channels
        var moved = 0
        var byAccount: [UUID: [Int]] = [:]
        for (i, c) in channels.enumerated() { byAccount[c.accountID, default: []].append(i) }
        for (account, indices) in byAccount where indices.count > 1 {
            let rows: [ChannelSourceRow] = indices.enumerated().map { local, i in
                let c = channels[i]
                return ChannelSourceRow.make(
                    id: "\(local)", playlistId: account.uuidString, categoryId: c.categoryID,
                    name: c.originalName.isEmpty ? c.name : c.originalName, logoUrl: c.logoURL,
                    epgChannelId: c.epgKey, epgKey: c.epgKey, sortIndex: c.listPosition, catchupDays: c.catchupDays
                )
            }
            for cluster in ChannelClusterer.cluster(rows, catalog: catalog) {
                let members = cluster.members.compactMap { Int($0.id) }.map { indices[$0] }
                let keys = members.map { key(of: channels[$0]) }
                guard Set(keys).count > 1 else { continue }
                let target = representative(keys)
                for i in members where key(of: channels[i]) != target {
                    result[i].groupKey = target
                    moved += 1
                }
            }
        }
        return (result, moved)
    }

    private static func key(of c: Channel) -> String {
        c.groupKey.isEmpty ? c.name.normalizedChannelGroupKey : c.groupKey
    }

    /// Häufigster Schlüssel; bei Gleichstand der mit Land, dann der kürzere, dann alphabetisch (stabil).
    static func representative(_ keys: [String]) -> String {
        var counts: [String: Int] = [:]
        for k in keys { counts[k, default: 0] += 1 }
        return counts.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            let ac = a.key.contains(":") && !a.key.hasPrefix(":") ? 0 : 1
            let bc = b.key.contains(":") && !b.key.hasPrefix(":") ? 0 : 1
            if ac != bc { return ac < bc }
            if a.key.count != b.key.count { return a.key.count < b.key.count }
            return a.key < b.key
        }[0].key
    }
}
