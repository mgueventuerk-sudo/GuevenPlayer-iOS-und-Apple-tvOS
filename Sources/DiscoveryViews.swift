import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.accentPalette) private var accent
    @State private var query = ""
    @State private var debouncedQuery = ""
    @State private var hits: [SearchHit] = []
    @State private var selectedType: ContentType?
    @State private var selectedAccount: UUID?
    @State private var openedSeries: Series?
    @State private var openedMovie: Movie?
    @State private var showPhoneTyping = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.dimText)
                    TextField("Titel, Sender oder Serie", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { store.rememberSearch(query) }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(GuevenCardButtonStyle())
                            .foregroundStyle(Color.dimText)
                    }
                    Button { showPhoneTyping = true } label: { Label("Am Handy eingeben", systemImage: "iphone.and.arrow.forward").lineLimit(1) }
                        .buttonStyle(GuevenCardButtonStyle())
                }
            }
            if debouncedQuery.count < 2 {
                if !store.settings.recentSearches.isEmpty {
                    Section("Zuletzt gesucht") {
                        ForEach(store.settings.recentSearches, id: \.self) { recent in
                            Button(recent) { query = recent }
                        }
                    }
                }
                Section {
                    EmptyState(icon: "magnifyingglass", title: "Wonach suchst du?", message: store.accounts.count > 1
                        ? "Mindestens zwei Zeichen eingeben – Sender, Filme und Serien aller Zugänge werden durchsucht. Danach zwischen „Alle“ und den einzelnen Zugängen wechseln."
                        : "Mindestens zwei Zeichen eingeben – Sender, Filme und Serien werden zusammen durchsucht.")
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    if store.accounts.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                chip("Alle (\(hits.count))", selected: selectedAccount == nil) { selectedAccount = nil }
                                ForEach(store.accounts) { account in
                                    chip("\(account.name) (\(hits.filter { $0.accountID == account.id }.count))", selected: selectedAccount == account.id) { selectedAccount = account.id }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            chip("Alles", selected: selectedType == nil) { selectedType = nil }
                            ForEach(ContentType.allCases) { type in
                                chip(type.title, selected: selectedType == type) { selectedType = type }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if filteredHits.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "Nichts gefunden", message: "Für „\(debouncedQuery)“ gibt es hier keine Treffer.")
                        .listRowBackground(Color.clear)
                }
                ForEach(filteredHits) { hit in
                    SearchHitRow(hit: hit) { open(hit) }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            debouncedQuery = query
        }
        .task(id: debouncedQuery) {
            hits = store.search(debouncedQuery)
        }
        .navigationTitle("Suche")
        .tvHideNavigationBar()
        .toolbar { ToolbarItem(placement: .topBarTrailing) { VoiceSearchButton(query: $query) } }
        .appSheet(isPresented: $showPhoneTyping) {
            PhoneTypeView { text in
                query = text
                showPhoneTyping = false
            }
        }
        // Gepusht statt als Vollbild-Cover: Der Player hängt am Wurzel-Cover und erscheint sonst erst nach dem Schließen des Details.
        .navigationDestination(item: $openedSeries) { series in SeriesDetailView(series: series).detailBack() }
        .navigationDestination(item: $openedMovie) { movie in MovieDetailView(movie: movie).detailBack() }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .foregroundStyle(selected ? Color.black : Color.primary)
                .background(selected ? accent.primary : Color.clear, in: Capsule())
        }
        .buttonStyle(TVRowButtonStyle())
    }

    private var filteredHits: [SearchHit] {
        hits.filter { (selectedType == nil || $0.type == selectedType) && (selectedAccount == nil || $0.accountID == selectedAccount) }
    }

    private func open(_ hit: SearchHit) {
        store.rememberSearch(query)
        switch hit.type {
        case .live:
            if let channel = store.channels.first(where: { $0.id == hit.id }) {
                player.play(store.playbackItem(for: channel))
            }
        case .movie:
            openedMovie = store.movies.first(where: { $0.id == hit.id })
        case .series:
            openedSeries = store.series.first(where: { $0.id == hit.id })
        }
    }
}

struct SearchHitRow: View {
    @Environment(\.accentPalette) private var accent
    let hit: SearchHit
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if hit.type == .live {
                    LogoImage(urlString: hit.imageURL, size: 58)
                } else {
                    PosterImage(urlString: hit.imageURL).frame(width: 58, height: 87)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(hit.title).font(.headline).lineLimit(2)
                    HStack {
                        Text(hit.type.title)
                        if let subtitle = hit.subtitle { Text("· \(subtitle)") }
                    }
                    .font(.tvSmall)
                    .foregroundStyle(Color.dimText)
                    BadgeRow(badges: hit.badges)
                }
                Spacer()
                Image(systemName: hit.type == .series ? "chevron.right" : "play.circle.fill")
                    .foregroundStyle(accent.primary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        }
        .buttonStyle(GuevenCardButtonStyle())
    }
}

struct SportView: View {
    @EnvironmentObject private var store: AppStore
    @State private var section: SportSection = .today
    @State private var showLeagues = false

    enum SportSection: String, CaseIterable, Identifiable {
        case live = "Jetzt live"
        case today = "Heute"
        case tomorrow = "Morgen"
        case week = "Woche"
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Picker("Zeitraum", selection: $section) {
                ForEach(SportSection.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            let grouped = groupedEvents
            ForEach(grouped.keys.sorted(), id: \.self) { sport in
                Section(sport) {
                    ForEach(grouped[sport] ?? []) { event in
                        SportEventRow(event: event)
                    }
                }
            }
        }
        .navigationTitle("Sport")
        .navigationDestination(isPresented: $showLeagues) { SportLeagueSelectionView().detailBack() }
        .tvHideNavigationBar()
        .toolbar {
            Button { Task { await store.refreshSportIfNeeded(force: true) } } label: {
                if store.isLoadingSport { ProgressView().accessibilityLabel("Sport-Daten werden geladen") } else { Image(systemName: "arrow.clockwise") }
            }
        }
        .overlay {
            if store.isLoadingSport {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Sportdaten werden geladen…")
                        .font(.subheadline)
                        .foregroundStyle(Color.dimText)
                }
            } else if groupedEvents.isEmpty && store.sportLoadFailed {
                EmptyState(icon: "wifi.exclamationmark", title: "Laden fehlgeschlagen", message: "Die Sport-Daten sind gerade nicht erreichbar. Prüfe die Verbindung.",
                           actionTitle: "Erneut laden") { Task { await store.refreshSportIfNeeded(force: true) } }
            } else if groupedEvents.isEmpty {
                EmptyState(icon: "sportscourt", title: "Keine Spiele", message: "Für diesen Zeitraum wurden keine Sport-Events gefunden.",
                           actionTitle: "Ligen wählen") { showLeagues = true }
            }
        }
        .task { await store.refreshSportIfNeeded() }
    }

    private var events: [SportEvent] {
        let calendar = Calendar.current
        let now = Date()
        switch section {
        case .live: return store.sportEvents.filter(\.isLive)
        case .today: return store.sportEvents.filter { calendar.isDateInToday($0.start) }
        case .tomorrow: return store.sportEvents.filter { calendar.isDateInTomorrow($0.start) }
        case .week:
            guard let end = calendar.date(byAdding: .day, value: 7, to: now) else { return store.sportEvents }
            return store.sportEvents.filter { $0.start >= now && $0.start < end }
        }
    }

    private var groupedEvents: [String: [SportEvent]] {
        Dictionary(grouping: events) { sportGroupKey(canonicalSportGroup(sport: $0.sport, league: $0.league)) }
    }

    private func sportGroupKey(_ key: String) -> String {
        switch key {
        case "soccer": return "Fußball"
        case "motorsport": return "Motorsport"
        case "fighting": return "Kampfsport"
        case "us-sports": return "US-Sport"
        case "tennis": return "Tennis"
        default: return "Weitere Sportarten"
        }
    }
}

struct SportEventRow: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    let event: SportEvent

    private var scored: [(channel: Channel, source: MatchSource)] { store.scoredChannels(for: event) }
    private var matches: [Channel] { scored.map(\.channel) }

    var body: some View {
        Button {
            if let channel = matches.first { player.play(store.playbackItem(for: channel)) }
        } label: {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(event.league).font(.tvSmall.weight(.bold)).foregroundStyle(Color.dimText)
                Spacer()
                if event.isLive { Text("LIVE").font(.tvTiny.weight(.black)).padding(.horizontal, 6).padding(.vertical, 2).background(.red, in: Capsule()) }
            }
            HStack {
                VStack(alignment: .leading) {
                    Text(event.homeTeam.isEmpty ? event.title : event.homeTeam).font(.headline)
                    Text(event.awayTeam).font(.headline)
                }
                Spacer()
                if let homeScore = event.homeScore, let awayScore = event.awayScore {
                    VStack(alignment: .trailing) {
                        Text(homeScore).font(.headline.monospacedDigit())
                        Text(awayScore).font(.headline.monospacedDigit())
                    }
                }
            }
            HStack {
                Label(event.start.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                if let channel = event.channelHint { Label(channel, systemImage: "tv") }
            }
            .font(.tvSmall)
            .foregroundStyle(Color.dimText)
        }
        .padding(.vertical, 4)
        }
        .buttonStyle(GuevenCardButtonStyle())
        #if !os(tvOS)
        .disabled(matches.isEmpty)
        #endif
        .overlay(alignment: .bottomTrailing) {
            if matches.isEmpty {
                Text("Kein passender Sender im Zugang").font(.tvTiny).foregroundStyle(Color.dimText).padding(4)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Label(scored.first?.channel.name ?? "Sender", systemImage: "play.fill").font(.tvTiny.weight(.bold))
                        .foregroundStyle(scored.first?.source.guessed == true ? .orange : .green)
                    if let source = scored.first?.source { Text(source.label).font(.tvTiny).foregroundStyle(Color.dimText) }
                }
                .padding(4)
            }
        }
    }
}

// recordingsExitCommandApplied
struct RecordingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.dismiss) private var dismiss
    @State private var recordingToDelete: RecordingItem?
    @State private var recordingToCancel: RecordingItem?

    var body: some View {
        List {
            if !store.reminders.isEmpty {
                Section("Erinnerungen") {
                    ForEach(store.reminders) { reminder in
                        VStack(alignment: .leading) {
                            Text(reminder.title).font(.headline)
                            Text(reminder.fireDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.tvSmall).foregroundStyle(Color.dimText)
                            #if os(tvOS)
                            Button("Erinnerung löschen", role: .destructive) { store.deleteReminder(reminder) }
                                .detailSecondaryButton()
                            #endif
                        }
                    }
                    .onDelete { indexSet in
                        for index in indexSet { store.deleteReminder(store.reminders[index]) }
                    }
                }
            }
            if !store.recordings.isEmpty {
            Section {
                ForEach(store.recordings) { recording in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(recording.title).font(.headline)
                            Spacer()
                            Text(recording.state).font(.tvSmall.weight(.bold)).foregroundStyle(.orange)
                        }
                        Text(recording.channelName).font(.tvSmall).foregroundStyle(Color.dimText)
                        Text("\(recording.scheduledStart.formatted(date: .abbreviated, time: .shortened)) – \(recording.scheduledEnd.formatted(date: .omitted, time: .shortened))")
                            .font(.tvTiny).foregroundStyle(Color.dimText)
                        if let error = recording.errorMessage, !error.isEmpty {
                            Text(error)
                                .font(.tvTiny)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                        if recording.state == "Geplant" || recording.state == "Läuft" {
                            Button("Aufnahme abbrechen", role: .destructive) { recordingToCancel = recording }
                                .detailSecondaryButton()
                        }
                        #if os(tvOS)
                        if recording.state != "Geplant" && recording.state != "Läuft" {
                            Button("Eintrag löschen", role: .destructive) { recordingToDelete = recording }
                                .detailSecondaryButton()
                        }
                        #endif
                        if let path = recording.localPath {
                            Button {
                                player.play(PlaybackItem(id: recording.id.uuidString, title: recording.title, subtitle: recording.channelName, streamURL: path, accountID: recording.accountID ?? UUID(), contentKey: "recording:\(recording.id.uuidString)"))
                            } label: {
                                Label("Aufnahme abspielen", systemImage: "play.fill")
                            }
                            .detailSecondaryButton()
                        }
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet { store.deleteRecording(store.recordings[index]) }
                }
            } header: {
                Text("Geplante Aufnahmen").font(.headline).foregroundStyle(.primary)
            }
            }
        }
        .navigationTitle("Aufnahmen")
        .tvHideNavigationBar()
        .confirmationDialog("„\(recordingToDelete?.title ?? "")“ löschen?", isPresented: Binding(get: { recordingToDelete != nil }, set: { if !$0 { recordingToDelete = nil } }), titleVisibility: .visible) {
            Button("Aufnahme löschen", role: .destructive) { if let r = recordingToDelete { store.deleteRecording(r) }; recordingToDelete = nil }
            Button("Abbrechen", role: .cancel) { recordingToDelete = nil }
        } message: { Text("Die Datei wird vom Gerät entfernt.") }
        .confirmationDialog("Aufnahme abbrechen?", isPresented: Binding(get: { recordingToCancel != nil }, set: { if !$0 { recordingToCancel = nil } }), titleVisibility: .visible) {
            Button("Aufnahme abbrechen", role: .destructive) { if let r = recordingToCancel { store.cancelRecording(r) }; recordingToCancel = nil }
            Button("Weiter aufnehmen", role: .cancel) { recordingToCancel = nil }
        }
        .overlay {
            if store.recordings.isEmpty && store.reminders.isEmpty {
                VStack(spacing: 18) {
                    EmptyState(icon: "record.circle", title: "Keine Aufnahmen", message: "Plane Aufnahmen oder Erinnerungen aus der Senderliste.")
                    #if os(tvOS)
                    Button { dismiss() } label: { Label("Zurück zu Mehr", systemImage: "chevron.left").lineLimit(1) }
                        .buttonStyle(TVRowButtonStyle())
                        .frame(width: 380)
                    #endif
                }
            }
        }
    }
}
