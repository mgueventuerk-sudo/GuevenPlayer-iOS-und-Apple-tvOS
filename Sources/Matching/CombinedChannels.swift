import Foundation

/// „Alle Zugänge“: derselbe Sender aus mehreren Zugängen wird zu einem Eintrag (wie bei Android).
/// Vorne steht die Quelle des vordersten Zugangs mit der besten Qualität; Favorit/Zuletzt-gesehen werden vereint.
enum CombinedChannels {
    /// Kataloge sind teuer zu laden und ändern sich nicht – einmal pro Prozess.
    private static let catalog = ChannelCatalog.loadBundled()

    /// Zuletzt berechnete Ausweichquellen (Eintrags-ID → Kanäle anderer Zugänge); vom Player beim Start gelesen.
    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String: [Channel]] = [:]
        func set(_ v: [String: [Channel]]) { lock.lock(); value = v; lock.unlock() }
        func get(_ id: String) -> [Channel] { lock.lock(); defer { lock.unlock() }; return value[id] ?? [] }
    }
    private static let lastAlternates = Store()

    /// Quellen anderer Zugänge für denselben Sender, beste Qualität zuerst; leer, wenn nichts zusammengeführt wurde.
    static func alternates(for id: String) -> [Channel] { lastAlternates.get(id) }

    struct Result: Sendable {
        var channels: [Channel]
        /// Eintrags-ID → übrige Quellen (beste Qualität zuerst), z. B. als Ausweichquellen beim Abspielen.
        var alternates: [String: [Channel]]
    }

    static func merge(_ channels: [Channel]) -> Result {
        guard Set(channels.map(\.accountID)).count > 1 else {
            lastAlternates.set([:])
            return Result(channels: channels, alternates: [:])
        }
        var order: [UUID: Int] = [:]
        for c in channels where order[c.accountID] == nil { order[c.accountID] = order.count }

        let rows: [ChannelSourceRow] = channels.enumerated().map { index, c in
            ChannelSourceRow.make(
                id: "\(index)", playlistId: c.accountID.uuidString, categoryId: c.categoryID,
                name: c.originalName.isEmpty ? c.name : c.originalName, logoUrl: c.logoURL,
                epgChannelId: c.epgKey, epgKey: c.epgKey, sortIndex: c.listPosition, catchupDays: c.catchupDays
            )
        }
        let clusters = ChannelClusterer.cluster(rows, catalog: catalog)
        var merged: [Channel] = []
        var alternates: [String: [Channel]] = [:]
        merged.reserveCapacity(clusters.count)
        for cluster in clusters {
            let members = cluster.members.compactMap { Int($0.id) }.map { (channels[$0], rows[$0].qualityRank) }
            let sorted = members.sorted { lhs, rhs in
                let la = order[lhs.0.accountID] ?? 0, ra = order[rhs.0.accountID] ?? 0
                if la != ra { return la < ra }
                return lhs.1 < rhs.1
            }
            guard var head = sorted.first?.0 else { continue }
            head.favorite = sorted.contains { $0.0.favorite }
            head.lastWatchedAt = sorted.compactMap { $0.0.lastWatchedAt }.max()
            let byQuality = sorted.sorted { $0.1 < $1.1 }.map(\.0).filter { $0.id != head.id }
            if !byQuality.isEmpty { alternates[head.id] = byQuality }
            merged.append(head)
        }
        merged.sort { lhs, rhs in
            if lhs.listPosition >= 0 && rhs.listPosition >= 0 { return lhs.listPosition < rhs.listPosition }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        lastAlternates.set(alternates)
        return Result(channels: merged, alternates: alternates)
    }
}
