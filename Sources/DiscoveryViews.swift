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
                        .scrollClipDisabled()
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
                    .scrollClipDisabled()
                }
                if filteredHits.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "Nichts gefunden", message: "Für „\(debouncedQuery)“ gibt es hier keine Treffer.")
                        .listRowBackground(Color.clear)
                }
                // Wie Android TV: je Bereich eine Überschrift mit Trefferzahl und eine waagerechte Reihe (Sender-Kacheln, Poster).
                ForEach(ContentType.allCases) { type in
                    let rows = filteredHits.filter { $0.type == type }
                    if !rows.isEmpty {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 24) {
                                    ForEach(rows) { hit in
                                        SearchHitTile(hit: hit) { open(hit) }
                                    }
                                }
                                .padding(.vertical, 12)
                            }
                            .scrollClipDisabled()
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                        } header: {
                            HStack(spacing: 10) {
                                Text(type.title).font(.title3.weight(.semibold))
                                Text("\(rows.count) Treffer").font(.callout).foregroundStyle(Color.dimText)
                            }
                        }
                    }
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            debouncedQuery = query
        }
        .task(id: debouncedQuery) {
            let result = await store.searchAsync(debouncedQuery)
            if !Task.isCancelled { hits = result }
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
                .foregroundStyle(selected ? AnyShapeStyle(Color.black) : AnyShapeStyle(ForegroundStyle()))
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
                player.playLive(channel, store: store)
            }
        case .movie:
            openedMovie = store.movies.first(where: { $0.id == hit.id })
        case .series:
            openedSeries = store.series.first(where: { $0.id == hit.id })
        }
    }
}

struct SearchHitTile: View {
    let hit: SearchHit
    let action: () -> Void

    private var width: CGFloat { hit.type == .live ? (PlatformLayout.isTV ? 300 : 180) : (PlatformLayout.isTV ? 200 : 120) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                if hit.type == .live {
                    ZStack(alignment: .topLeading) {
                        Brand.panel
                        LogoImage(urlString: hit.imageURL, size: width * 0.5)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let badge = hit.badges.first { BadgeRow(badges: [badge]).padding(8) }
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
                } else {
                    PosterImage(urlString: hit.imageURL, title: hit.title)
                }
                Text(hit.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(hit.subtitle ?? (hit.type == .live ? "Live" : hit.type.title))
                    .font(.tvSmall)
                    .foregroundStyle(Color.dimText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(GuevenCardButtonStyle())
    }
}

/// Sport-Sektion wie in der Android-App: eine Liste mit Abschnitten „Jetzt live“, „Heute“, „Morgen“, „Diese Woche“,
/// darin je Sportart eine kleine Überschrift; pro Spiel Titel, Sender · Liga · Anstoß · Quelle und rechts LIVE bzw. Countdown.
/// Spiele ohne Sender im Zugang stehen unten in „Ohne Sender in deinem Zugang“.
struct SportView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var showLeagues = false
    @State private var showAssign = false
    @State private var matched: [MatchedSportEvent] = []
    @State private var unmatched: [SportEvent] = []
    @State private var prepared = false

    struct MatchedSportEvent: Identifiable {
        let event: SportEvent
        let channel: Channel
        let source: MatchSource
        var id: String { event.id }
    }

    private struct SportSectionData: Identifiable {
        let title: String
        let live: Bool
        let groups: [(sport: String, rows: [MatchedSportEvent])]
        var id: String { title }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                #if os(tvOS)
                Text("Sport").font(.largeTitle.weight(.bold)).padding(.bottom, 8)
                #endif
                if !prepared || store.isLoadingSport {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Sportdaten werden geladen…").font(.subheadline).foregroundStyle(Color.dimText)
                    }
                    .padding(.top, 24)
                } else if matched.isEmpty && unmatched.isEmpty {
                    if store.sportLoadFailed {
                        EmptyState(icon: "wifi.exclamationmark", title: "Laden fehlgeschlagen", message: "Die Sport-Daten sind gerade nicht erreichbar. Prüfe die Verbindung.",
                                   actionTitle: "Erneut laden") { Task { await store.refreshSportIfNeeded(force: true) } }
                    } else {
                        EmptyState(icon: "sportscourt", title: "Keine Spiele", message: "In den nächsten 7 Tagen keine Spiele der gewählten Ligen.",
                                   actionTitle: "Ligen wählen") { showLeagues = true }
                    }
                } else {
                    ForEach(sections) { section in
                        Text(section.title).font(.title3.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 14).padding(.leading, PlatformLayout.isTV ? 0 : 6)
                        ForEach(section.groups, id: \.sport) { group in
                            if !group.sport.isEmpty {
                                Text(group.sport).font(.subheadline.weight(.medium)).foregroundStyle(Color.dimText).padding(.leading, PlatformLayout.isTV ? 0 : 12).padding(.top, 4)
                            }
                            ForEach(group.rows) { row in
                                SportEventRow(row: row, live: section.live)
                            }
                        }
                    }
                    if !unmatched.isEmpty {
                        Text("Ohne Sender in deinem Zugang").font(.title3.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 18).padding(.leading, PlatformLayout.isTV ? 0 : 6)
                        ForEach(unmatched.prefix(40)) { event in SportUnmatchedRow(event: event) }
                    }
                    Button { showLeagues = true } label: { Label("Ligen wählen", systemImage: "gearshape") }
                        .detailSecondaryButton().padding(.top, 14)
                    Button { showAssign = true } label: { Label("Sender korrigieren", systemImage: "tv") }
                        .detailSecondaryButton()
                }
            }
            .padding(.horizontal, PlatformLayout.isTV ? PlatformLayout.screenPadding : 20)
            .padding(.bottom, PlatformLayout.isTV ? 48 : 40)
        }
        .navigationTitle("Sport")
        .navigationDestination(isPresented: $showLeagues) { SportLeagueSelectionView().detailBack() }
        .navigationDestination(isPresented: $showAssign) { SportAssignView(unmatched: unmatched).detailBack() }
        .tvHideNavigationBar()
        .toolbar {
            Button { Task { await store.refreshSportIfNeeded(force: true) } } label: {
                if store.isLoadingSport { ProgressView().accessibilityLabel("Sport-Daten werden geladen") } else { Image(systemName: "arrow.clockwise") }
            }
        }
        .task { await store.refreshSportIfNeeded() }
        .task(id: store.sportEvents.count) { rebuild() }
        .task(id: store.isLoadingSport) { rebuild() }
        .onChange(of: store.settings.sportManualChannels) { _, _ in rebuild() }
        .onChange(of: store.settings.sportWrongChannels) { _, _ in rebuild() }
    }

    private func rebuild() {
        let now = Date()
        var found: [MatchedSportEvent] = []
        var missing: [SportEvent] = []
        for event in store.sportEvents where SportEventFilter.isLive(event, now: now) || SportEventFilter.isUpcoming(event, now: now) {
            if let best = store.scoredChannels(for: event).first { found.append(MatchedSportEvent(event: event, channel: best.channel, source: best.source)) }
            else { missing.append(event) }
        }
        matched = found.sorted { $0.event.start < $1.event.start }
        unmatched = missing.sorted { $0.start < $1.start }
        prepared = true
    }

    /// Android-`SportEventFilter`: live (±15 Min, Status), danach Heute/Morgen/Diese Woche; Unterüberschriften nur bei mehreren Sportarten.
    private var sections: [SportSectionData] {
        SportEventFilter.categorize(matched, now: Date(), event: { $0.event }).sections().map { section in
            SportSectionData(title: section.title, live: section.live, groups: section.groups.map { (sport: $0.sport, rows: $0.events) })
        }
    }

    /// „Sa 31.10. 18:30“ (Ortszeit), wie Android `kickoff`.
    static func kickoff(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EE dd.MM. HH:mm"
        return f.string(from: date)
    }
}

struct SportEventRow: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    let row: SportView.MatchedSportEvent
    let live: Bool

    private var detail: Text {
        var text = Text(row.channel.name).fontWeight(.medium).foregroundColor(.primary)
        text = text + Text(" · \(row.event.league) · \(SportView.kickoff(row.event.start)) · \(row.source.label)").foregroundColor(.secondary)
        if row.channel.accountID != store.activeAccount?.id, let name = store.accountName(row.channel.accountID) {
            text = text + Text(" (Zugang \(name))").foregroundColor(.secondary)
        }
        return text
    }

    private var reminder: ReminderItem? {
        store.reminders.first { $0.channelID == row.channel.id && abs($0.fireDate.timeIntervalSince(row.event.start)) < 1 }
    }

    private func toggleReminder() {
        if let reminder { store.deleteReminder(reminder); return }
        Task { await store.scheduleReminder(title: row.event.title, channelID: row.channel.id, date: row.event.start) }
    }

    var body: some View {
        Button { player.playLive(row.channel, store: store) } label: {
            HStack(spacing: PlatformLayout.isTV ? 24 : 14) {
                Image(systemName: "trophy").font(.title3).foregroundStyle(Brand.aurora).frame(width: PlatformLayout.isTV ? 48 : 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.event.title).font(.headline).lineLimit(2)
                    detail.font(.subheadline).lineLimit(2)
                }
                Spacer(minLength: 8)
                if live {
                    Label("LIVE", systemImage: "circle.fill").labelStyle(SportLiveLabel())
                } else {
                    Text(row.event.start, style: .relative).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.aurora)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        }
        .buttonStyle(GuevenCardButtonStyle())
        .contextMenu {
            if !live {
                Button(reminder == nil ? "Erinnerung setzen" : "Erinnerung löschen", systemImage: "clock") { toggleReminder() }
            }
            Button("Sender jetzt ansehen", systemImage: "play.fill") { player.playLive(row.channel, store: store) }
            Button("Falscher Sender", systemImage: "xmark", role: .destructive) {
                store.markSportChannelWrong(event: row.event, channelID: row.channel.id)
            }
        }
    }
}

private struct SportLiveLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 8))
            configuration.title.font(.caption.weight(.heavy))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Color(red: 1.0, green: 0.22, blue: 0.38)))
    }
}

struct SportUnmatchedRow: View {
    @EnvironmentObject private var store: AppStore
    let event: SportEvent

    /// „läuft auf ZDF, Sky Sport 1 – nicht in deinem Zugang“ (Sender aus der Online-Senderliste, sonst der Hinweis der Quelle).
    private var hint: String {
        let names = StationReport.distinctNames(store.sportBroadcasters(for: event))
        let list = names.isEmpty ? (event.channelHint.map { [$0] } ?? []) : names
        return list.isEmpty ? "" : " · läuft auf \(list.prefix(3).joined(separator: ", ")) – nicht in deinem Zugang"
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "trophy").font(.title3).foregroundStyle(.secondary).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.headline).lineLimit(1)
                Text("\(event.league) · \(SportView.kickoff(event.start)) · \(formatCountdown(start: event.start, now: Date()))" + hint)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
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
                        if let path = recording.resolvedPath {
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
