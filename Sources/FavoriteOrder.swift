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
    @State private var type: ContentType = .live
    @State private var items: [(id: String, name: String)] = []

    /// Aktuelle Favoriten der Sparte in gespeicherter Reihenfolge (neue oben).
    private func current() -> [(id: String, name: String)] {
        switch type {
        case .live: return store.orderedFavorites(store.channels.filter(\.favorite)).map { ($0.id, $0.name) }
        case .movie: return store.orderedFavorites(store.movies.filter(\.favorite)).map { ($0.id, $0.name) }
        case .series: return store.orderedFavorites(store.series.filter(\.favorite)).map { ($0.id, $0.name) }
        }
    }

    var body: some View {
        List {
            Picker("Sparte", selection: $type) {
                ForEach(ContentType.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if items.isEmpty {
                Text("Noch keine Favoriten.").foregroundStyle(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack {
                    Text(item.name).lineLimit(1)
                    Spacer()
                    Button { change(index, -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                    Button { change(index, 1) } label: { Image(systemName: "chevron.down") }.disabled(index == items.count - 1)
                }
            }
        }
        .navigationTitle("Favoriten ordnen")
        .onAppear { items = current() }
        .onChange(of: type) { _, _ in items = current() }
    }

    private func change(_ index: Int, _ delta: Int) {
        let ids = FavoriteOrder.move(items.map(\.id), from: index, by: delta)
        let names = Dictionary(items.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        items = ids.map { ($0, names[$0] ?? $0) }
        store.saveFavoriteOrder(ids, type: type)
    }
}
