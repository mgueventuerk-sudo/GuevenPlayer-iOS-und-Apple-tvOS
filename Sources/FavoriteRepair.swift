import SwiftUI

/// Ein Favorit, dessen Sender es nicht mehr gibt, mit dem besten Vorschlag aus derselben Gruppe (Port von FavoriteRepair.kt).
struct OrphanFavorite: Identifiable, Equatable {
    var id: String
    var name: String
    var groupKey: String
    var suggestion: Channel?
}

/// Ändert ein Anbieter Adresse oder Namen eines Senders, bekommt er eine neue ID und der Favorit zeigt ins Leere.
/// Name und Gruppe werden beim Markieren gemerkt; hier werden sie einem Sender derselben Gruppe vorgeschlagen.
/// **Nie automatisch**: Verknüpft wird nur auf Wunsch des Nutzers.
enum FavoriteRepair {
    struct Meta: Equatable { var name: String; var groupKey: String }

    static func encode(_ meta: Meta) -> String { "\(meta.name)\n\(meta.groupKey)" }

    static func decode(_ raw: String) -> Meta? {
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return Meta(name: String(parts[0]), groupKey: String(parts[1]))
    }

    /// Favoriten-IDs ohne Sender (nur mit gemerktem Namen), Vorschlag = erster Sender gleicher Gruppe, der selbst kein Favorit ist.
    static func orphans(favoriteIDs: Set<String>, channels: [Channel], meta: (String) -> Meta?) -> [OrphanFavorite] {
        let existing = Set(channels.map(\.id))
        return favoriteIDs.subtracting(existing).sorted().compactMap { id in
            guard let m = meta(id) else { return nil }
            let suggestion = channels.first { c in
                !favoriteIDs.contains(c.id)
                    && (c.groupKey.isEmpty ? c.name.normalizedChannelGroupKey : c.groupKey) == m.groupKey
            }
            return OrphanFavorite(id: id, name: m.name, groupKey: m.groupKey, suggestion: suggestion)
        }
    }
}

extension AppStore {
    private func metaKey(_ id: String) -> String { "favorite_meta." + id }

    func rememberFavorite(_ channel: Channel) {
        let group = channel.groupKey.isEmpty ? channel.name.normalizedChannelGroupKey : channel.groupKey
        guard !group.isEmpty else { return }
        UserDefaults.standard.set(FavoriteRepair.encode(.init(name: channel.name, groupKey: group)), forKey: metaKey(channel.id))
    }

    func orphanFavorites() -> [OrphanFavorite] {
        guard isLibraryLoaded else { return [] }
        return FavoriteRepair.orphans(favoriteIDs: favoriteKeys, channels: channels) {
            UserDefaults.standard.string(forKey: self.metaKey($0)).flatMap(FavoriteRepair.decode)
        }
    }

    /// Ersetzt den verwaisten Favoriten durch `channel` (gleiche Position in der eigenen Reihenfolge).
    func linkOrphan(_ orphan: OrphanFavorite, to channel: Channel) {
        guard favoriteKeys.contains(orphan.id), !channels.contains(where: { $0.id == orphan.id }),
              let index = channels.firstIndex(where: { $0.id == channel.id }) else { return }
        favoriteKeys.remove(orphan.id)
        favoriteKeys.insert(channel.id)
        channels[index].favorite = true
        saveFavoriteOrder(favoriteOrder.map { $0 == orphan.id ? channel.id : $0 })
        rememberFavorite(channel)
        UserDefaults.standard.removeObject(forKey: metaKey(orphan.id))
        save([.favorites])
    }

    func discardOrphan(_ orphan: OrphanFavorite) {
        guard favoriteKeys.contains(orphan.id), !channels.contains(where: { $0.id == orphan.id }) else { return }
        let oldMeta = UserDefaults.standard.object(forKey: metaKey(orphan.id))
        favoriteKeys.remove(orphan.id)
        UserDefaults.standard.removeObject(forKey: metaKey(orphan.id))
        save([.favorites])
        showNotice("Favorit entfernt.", kind: .success, actionTitle: "Rückgängig") { [weak self] in
            guard let self else { return }
            self.favoriteKeys.insert(orphan.id)
            if let oldMeta { UserDefaults.standard.set(oldMeta, forKey: self.metaKey(orphan.id)) }
            self.save([.favorites])
        }
    }
}

struct FavoriteRepairView: View {
    @EnvironmentObject private var store: AppStore
    @State private var orphans: [OrphanFavorite] = []

    var body: some View {
        List {
            if orphans.isEmpty {
                Text("Alle Favoriten sind vorhanden.").foregroundStyle(.secondary)
            }
            ForEach(orphans) { orphan in
                VStack(alignment: .leading, spacing: 6) {
                    Text(orphan.name).font(.headline)
                    if let suggestion = orphan.suggestion {
                        Button("Mit „\(suggestion.name)“ verknüpfen") { store.linkOrphan(orphan, to: suggestion); reload() }
                    } else {
                        Text("Kein passender Sender gefunden.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Entfernen", role: .destructive) { store.discardOrphan(orphan); reload() }
                }
            }
        }
        .navigationTitle("Favoriten reparieren")
        .onAppear(perform: reload)
    }

    private func reload() { orphans = store.orphanFavorites() }
}
