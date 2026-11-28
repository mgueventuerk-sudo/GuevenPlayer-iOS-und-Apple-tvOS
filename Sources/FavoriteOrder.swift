import SwiftUI

/// Eigene Reihenfolge der Favoriten (Port von FavoriteOrderRepository): gespeicherte IDs zuerst in ihrer Reihenfolge,
/// alles Neue (noch nicht einsortiert) steht oben, in der Reihenfolge des Eingangs.
enum FavoriteOrder {
    static func apply<T>(_ order: [String], to items: [T], id: (T) -> String) -> [T] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let unknown = items.filter { position[id($0)] == nil }
        let known = items.filter { position[id($0)] != nil }.sorted { position[id($0)]! < position[id($1)]! }
        return unknown + known
    }

    /// Element `index` um `delta` Stellen verschieben (begrenzt auf die Liste).
    static func move(_ ids: [String], from index: Int, by delta: Int) -> [String] {
        guard ids.indices.contains(index) else { return ids }
        let target = min(max(index + delta, 0), ids.count - 1)
        guard target != index else { return ids }
        var copy = ids
        copy.insert(copy.remove(at: index), at: target)
        return copy
    }
}

struct FavoriteOrderView: View {
    @EnvironmentObject private var store: AppStore
    @State private var ids: [String] = []

    private var channels: [Channel] { store.orderedFavorites(store.channels.filter(\.favorite)) }

    var body: some View {
        List {
            if ids.isEmpty {
                Text("Noch keine Favoriten-Sender.").foregroundStyle(.secondary)
            }
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                HStack {
                    Text(store.channels.first { $0.id == id }?.name ?? id).lineLimit(1)
                    Spacer()
                    Button { change(index, -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                    Button { change(index, 1) } label: { Image(systemName: "chevron.down") }.disabled(index == ids.count - 1)
                }
            }
        }
        .navigationTitle("Favoriten ordnen")
        .onAppear { ids = channels.map(\.id) }
    }

    private func change(_ index: Int, _ delta: Int) {
        ids = FavoriteOrder.move(ids, from: index, by: delta)
        store.saveFavoriteOrder(ids)
    }
}
