import SwiftUI

/// Wie Android `SportAssignScreen`: Ligen ohne Sender bekommen von Hand einen Ersatzsender.
struct SportAssignView: View {
    @EnvironmentObject private var store: AppStore
    let unmatched: [SportEvent]
    @State private var picking: LeagueRow?
    @State private var query = "Sport"

    struct LeagueRow: Identifiable, Hashable {
        let key: String
        let name: String
        let unmatchedCount: Int
        let next: SportEvent?
        var id: String { key }
    }

    /// Ligen mit unzugeordneten Spielen plus Ligen mit Handzuordnung, nach Name sortiert.
    static func rows(unmatched: [SportEvent], manual: [String: String]) -> [LeagueRow] {
        let byLeague = Dictionary(grouping: unmatched) { $0.leagueKey ?? $0.league }
        let keys = Set(byLeague.keys).union(manual.keys)
        return keys.map { key in
            let list = (byLeague[key] ?? []).sorted { $0.start < $1.start }
            return LeagueRow(key: key, name: list.first?.league ?? key, unmatchedCount: list.count, next: list.first)
        }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    private var rows: [LeagueRow] { Self.rows(unmatched: unmatched, manual: store.settings.sportManualChannels) }

    private func channelName(_ id: String?) -> String? {
        id.flatMap { id in store.channels.first { $0.id == id }?.name }
    }

    private var results: [Channel] {
        Array(SearchMatch.filter(store.visibleChannels, query: query) { [NameIndex.key($0.name)] }.prefix(60))
    }

    var body: some View {
        Group {
            if let league = picking { picker(league) } else { leagueList }
        }
        .navigationTitle(picking.map { "Sender für \($0.name)" } ?? "Sport: Sender korrigieren")
        #if os(tvOS)
        .onExitCommand { if picking != nil { picking = nil } }
        #endif
    }

    private var leagueList: some View {
        List {
            Section {
                Text("Normalerweise findet die App die Sender selbst. Nur wenn sie für eine Liga keinen findet, kannst du hier einen Ersatz festlegen.")
                    .font(.subheadline).foregroundStyle(Color.dimText)
            }
            if rows.isEmpty {
                Text("Alle Spiele haben einen Sender. Oder es stehen keine Spiele an.").foregroundStyle(Color.dimText)
            }
            ForEach(rows) { row in
                Button { query = "Sport"; picking = row } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(row.name).font(.headline)
                            Spacer()
                            if let id = store.settings.sportManualChannels[row.key] {
                                Text(channelName(id) ?? "Sender fehlt").font(.subheadline).foregroundStyle(Color.dimText)
                            }
                        }
                        Text(Self.description(row)).font(.subheadline).foregroundStyle(Color.dimText).lineLimit(2)
                    }
                }
            }
        }
    }

    static func description(_ row: LeagueRow) -> String {
        var parts: [String] = []
        if row.unmatchedCount == 1 { parts.append("1 Spiel ohne Sender") } else if row.unmatchedCount > 1 { parts.append("\(row.unmatchedCount) Spiele ohne Sender") }
        if let next = row.next { parts.append("nächstes: \(next.title), \(SportView.kickoff(next.start))") }
        return parts.isEmpty ? "Alle Spiele zugeordnet" : parts.joined(separator: " · ")
    }

    private func picker(_ league: LeagueRow) -> some View {
        List {
            Section {
                TextField("Sendername (z. B. Sky Sport, DAZN)", text: $query)
            }
            if let id = store.settings.sportManualChannels[league.key] {
                Button(role: .destructive) {
                    store.assignSportChannel(leagueKey: league.key, channelID: nil)
                    picking = nil
                } label: { Label("Zuordnung entfernen – \(channelName(id) ?? "Sender fehlt")", systemImage: "xmark") }
            }
            ForEach(results) { channel in
                Button {
                    store.assignSportChannel(leagueKey: league.key, channelID: channel.id)
                    picking = nil
                } label: {
                    HStack {
                        Text(channel.name)
                        Spacer()
                        if store.settings.sportManualChannels[league.key] == channel.id { Text("gewählt").foregroundStyle(Color.dimText) }
                    }
                }
            }
        }
    }
}
