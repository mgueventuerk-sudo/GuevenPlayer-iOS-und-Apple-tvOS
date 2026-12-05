import SwiftUI
import Combine
import AVFoundation

/// Auswahl der Live-Vorschau in eigenem Objekt: Fokuswechsel sollen nicht die ganze Senderliste neu berechnen.
final class LivePreviewSelection: ObservableObject {
    @Published var channelID: String?
}

enum TVLiveSpecialFilter: Hashable {
    case none, recent, often
}

struct LiveView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var showFavoritesOnly = false
    @State private var specialFilter: TVLiveSpecialFilter = .none
    @State private var showSearch = false
    @State private var recordingChannel: Channel?
    /// Auswahl der Vorschau liegt in eigenem Objekt: Fokuswechsel sollen nicht die ganze Senderliste neu berechnen.
    @State private var selection = LivePreviewSelection()
    @State private var searchDebounce: Task<Void, Never>?
    #if os(tvOS)
    @Namespace private var liveScope
    @Environment(\.resetFocus) private var resetFocus
    #endif
    @State private var previewTask: Task<Void, Never>?
    @State private var visibleLimit = 120
    @State private var filteredChannelsState: [Channel] = []
    @State private var filtersReady = false
    @State private var playerReturnToken = 0
    @State private var filterTask: Task<Void, Never>?
    @FocusState private var searchFieldFocused: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var useSplitNavigation: Bool {
        #if os(tvOS)
        false
        #else
        horizontalSizeClass == .regular
        #endif
    }

    var body: some View {
        Group {
            if useSplitNavigation {
                NavigationSplitView {
                    List(selection: $selectedCategoryID) {
                        Button { showFavoritesOnly.toggle() } label: {
                            Label("Favoriten", systemImage: showFavoritesOnly ? "heart.fill" : "heart")
                                .foregroundStyle(showFavoritesOnly ? .red : .primary)
                        }
                        ForEach(store.liveCategories) { category in
                            Label(category.name, systemImage: category.locked ? "lock" : (category.pinned ? "star.fill" : "folder"))
                                .tag(category.id)
                                .contextMenu { groupFavoriteButton(category) }
                        }
                    }
                    .navigationTitle("Live-TV")
                } detail: {
                    channelList
                }
            } else {
                NavigationStack {
                    #if os(tvOS)
                    tvLiveLayout.rootBack("Live-TV")
                    #else
                    VStack(spacing: 0) {
                        CategoryChips(categories: store.liveCategories, selectedID: $selectedCategoryID, favoritesOnly: $showFavoritesOnly)
                        channelList
                    }
                    #endif
                }
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
        .appSheet(item: $recordingChannel) { channel in
            RecordingScheduleView(channel: channel)
                .environmentObject(store)
        }
        .onAppear { refreshFilteredChannels() }
        .onReceive(
            Publishers.MergeMany([
                store.$channels.map { _ in () }.eraseToAnyPublisher(),
                store.$categories.map { _ in () }.eraseToAnyPublisher(),
                store.$settings.map { _ in () }.eraseToAnyPublisher(),
                store.$favoriteKeys.map { _ in () }.eraseToAnyPublisher(),
                store.$unlockedCategoryIDs.map { _ in () }.eraseToAnyPublisher()
            ])
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in
            refreshFilteredChannels()
        }
    }

    private var channelList: some View {
        List(filteredChannels) { channel in
            Button { play(channel) } label: {
                ChannelRow(channel: channel)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GuevenCardButtonStyle())
            .compatibleSwipeActions {
                Button {
                    store.toggleFavorite(channel: channel)
                } label: {
                    Image(systemName: channel.favorite ? "heart.slash" : "heart.fill")
                }
                .tint(.red)
            }
            .contextMenu { channelMenu(channel) }
        }
        #if os(tvOS)
        .safeAreaInset(edge: .top) {
            if showSearch {
                TextField("Sender suchen", text: $searchText)
                    .compatibleRoundedTextField()
                    .focused($searchFieldFocused)
                    .padding(.horizontal, 80)
                    .padding(.top, 8)
            } else {
                Button {
                    showSearch = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        searchFieldFocused = true
                    }
                } label: {
                    Label("Sender suchen", systemImage: "magnifyingglass")
                }
                .buttonStyle(GlassPillButtonStyle())
                .padding(.horizontal, 80)
                .padding(.top, 8)
            }
        }
        #else
        .searchable(text: $searchText, prompt: "Sender suchen")
        .onChange(of: selectedCategoryID) { _, _ in visibleLimit = 120; refreshFilteredChannels() }
        .onChange(of: searchText) { _, _ in visibleLimit = 120; scheduleSearchRefresh() }
        .onChange(of: showFavoritesOnly) { _, _ in visibleLimit = 120; refreshFilteredChannels() }
        .onChange(of: specialFilter) { _, _ in visibleLimit = 120; refreshFilteredChannels() }
        #endif
        .navigationTitle(selectedCategoryName)
        .tvHideNavigationBar()
        .safeAreaInset(edge: .top) { ListStatusBar(shown: filteredChannels.count, total: store.visibleChannels.count) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack {
                    Button { Task { await store.refreshActiveAccount() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(store.isImporting)
                }
            }
        }
        .overlay {
            if filtersReady && filteredChannels.isEmpty { liveEmptyState }
        }
    }


#if os(tvOS)
    private var tvLiveLayout: some View {
        HStack(alignment: .top, spacing: 32) {
            tvLiveSidebar
                .frame(width: 472)
                .focusScope(liveScope)
                .tvFocusSection()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("\(filteredChannels.count) Sender")
                        .font(.headline)
                        .foregroundStyle(Color.dimText)
                    Spacer()
                    if showSearch {
                        HStack(spacing: 8) {
                            TextField("Sender suchen", text: $searchText)
                                .compatibleRoundedTextField()
                                .focused($searchFieldFocused)
                            QRFieldButton(title: "Suchbegriff", text: $searchText)
                        }
                        .frame(width: 360)
                    } else {
                        Button {
                            showSearch = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 120_000_000)
                                searchFieldFocused = true
                            }
                        } label: {
                            Label("Suche", systemImage: "magnifyingglass")
                            .lineLimit(1)
                            .fixedSize()
                        }
                        .buttonStyle(TVRowButtonStyle())
                        .frame(width: 215)
                    }
                }
                if filtersReady && filteredChannels.isEmpty {
                    liveEmptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !filtersReady && displayedChannels.isEmpty {
                    SkeletonRows(count: 9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    TVChannelListView(channels: displayedChannels, total: filteredChannels.count, visibleLimit: $visibleLimit, store: store,
                                      restoreToken: playerReturnToken,
                                      onFocus: { schedulePreview(channelID: $0) },
                                      play: { play($0) },
                                      menu: { channelMenu($0) })
                        .equatable()
                        .tvFocusSection()
                }
            }
            .frame(maxWidth: .infinity)
            // Menü: Liste → Kategorien; ein zweites Menü verlässt über den Root-Handler den Bereich.
            .onExitCommand { resetFocus(in: liveScope) }
            TVLivePreviewPanel(channels: filteredChannels, selection: selection, player: player)
                .frame(width: 568)
                .tvFocusSection()
        }
        .padding(.leading, PlatformLayout.screenPadding)
        .padding(.trailing, PlatformLayout.screenPadding)
        .padding(.top, 12)
        .onDisappear {
            previewTask?.cancel()
            if player.isPreviewing { player.stop() }
        }
        .onChange(of: player.presentationItem == nil) { _, closed in
            if closed { playerReturnToken += 1 }
        }
        .onChange(of: selectedCategoryID) { _, _ in
            visibleLimit = 120
            refreshFilteredChannels()
        }
        .onChange(of: searchText) { _, _ in
            visibleLimit = 120
            scheduleSearchRefresh()
        }
        .onChange(of: showFavoritesOnly) { _, _ in
            visibleLimit = 120
            refreshFilteredChannels()
        }
        .onChange(of: specialFilter) { _, _ in
            visibleLimit = 120
            refreshFilteredChannels()
        }
    }

    private var tvLiveSidebar: some View {
        // „Alle Sender“ und „Favoriten“ stehen fest über der Liste und bleiben so immer erreichbar.
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    selectedCategoryID = nil
                    showFavoritesOnly = false
                    specialFilter = .none
                } label: {
                    Label("Alle Sender", systemImage: "list.bullet")
                }
                .buttonStyle(TVRowButtonStyle(selected: selectedCategoryID == nil && !showFavoritesOnly && specialFilter == .none, onFocus: { selectedCategoryID = nil; showFavoritesOnly = false; specialFilter = .none }))
                .prefersDefaultFocus(selectedCategoryID == nil && !showFavoritesOnly && specialFilter == .none, in: liveScope)
                Button {
                    showFavoritesOnly = true
                    selectedCategoryID = nil
                    specialFilter = .none
                } label: {
                    Label("Favoriten", systemImage: "heart.fill")
                }
                .buttonStyle(TVRowButtonStyle(selected: showFavoritesOnly && specialFilter == .none, onFocus: { showFavoritesOnly = true; selectedCategoryID = nil; specialFilter = .none }))
                .prefersDefaultFocus(showFavoritesOnly && specialFilter == .none, in: liveScope)
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 8).padding(.top, 8)
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                Button {
                    specialFilter = .recent
                    showFavoritesOnly = false
                    selectedCategoryID = nil
                } label: {
                    Label("Zuletzt gesehen", systemImage: "clock")
                }
                .buttonStyle(TVRowButtonStyle(selected: specialFilter == .recent, onFocus: { specialFilter = .recent; showFavoritesOnly = false; selectedCategoryID = nil }))
                .prefersDefaultFocus(specialFilter == .recent, in: liveScope)
                Button {
                    specialFilter = .often
                    showFavoritesOnly = false
                    selectedCategoryID = nil
                } label: {
                    Label("Oft gesehen", systemImage: "chart.bar")
                }
                .buttonStyle(TVRowButtonStyle(selected: specialFilter == .often, onFocus: { specialFilter = .often; showFavoritesOnly = false; selectedCategoryID = nil }))
                .prefersDefaultFocus(specialFilter == .often, in: liveScope)
                ForEach(Array(store.liveCategories.enumerated()), id: \.element.id) { index, category in
                    let group = category.pinned ? nil : category.name.countryHint
                    let prev = index > 0 ? store.liveCategories[index - 1] : nil
                    let prevGroup = prev.flatMap { $0.pinned ? nil : $0.name.countryHint }
                    if !category.pinned && (index == 0 || prev?.pinned == true || group != prevGroup) {
                        Text(group.map { CountryDetector.info($0).label } ?? "Weitere")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(Color.dimText)
                            .padding(.top, 14).padding(.leading, 8)
                    }
                    Button {
                        selectedCategoryID = category.id
                        showFavoritesOnly = false
                        specialFilter = .none
                    } label: {
                        HStack(spacing: 8) {
                            Text(category.name)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .font(.callout.weight(.semibold))
                            Spacer(minLength: 0)
                            if category.locked { Image(systemName: "lock.fill").font(.callout) }
                            else if category.pinned { Image(systemName: "star.fill").font(.callout).foregroundStyle(.yellow) }
                        }
                        .frame(minHeight: 46)
                    }
                    .buttonStyle(TVRowButtonStyle(selected: selectedCategoryID == category.id, onFocus: category.locked ? nil : { selectedCategoryID = category.id; showFavoritesOnly = false; specialFilter = .none }))
                .prefersDefaultFocus(selectedCategoryID == category.id, in: liveScope)
                    .contextMenu { groupFavoriteButton(category) }
                }
            }
            .padding(8)
            .font(.body.weight(.semibold))
            }
        }
    }

    private func schedulePreview(channelID: String) {
        selection.channelID = channelID
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, selection.channelID == channelID,
                  let channel = store.channel(withID: channelID) else { return }
            player.playPreview(store.playbackItem(for: channel))
        }
    }

    /// Senderliste als eigene Ansicht: wird nur neu berechnet, wenn sich Sender oder Favoriten ändern – nicht bei Fokus-, Player- oder Store-Ticks.
    private struct TVChannelListView<MenuContent: View>: View, Equatable {
        let channels: [Channel]
        let total: Int
        @Binding var visibleLimit: Int
        let store: AppStore
        /// Zählt Rückkehr aus dem Vollbild-Player; setzt den Fokus auf den zuletzt gewählten Sender zurück.
        let restoreToken: Int
        let onFocus: (String) -> Void
        let play: (Channel) -> Void
        let menu: (Channel) -> MenuContent
        @Namespace private var listScope
        @FocusState private var focusedID: String?
        /// Letzter fokussierter Sender; Referenz statt State, damit Fokuswechsel die Liste nicht neu zeichnen.
        @State private var memory = FocusMemory()

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.total == rhs.total && lhs.restoreToken == rhs.restoreToken && lhs.channels.count == rhs.channels.count
                && zip(lhs.channels, rhs.channels).allSatisfy { $0.id == $1.id && $0.favorite == $1.favorite && $0.logoURL == $1.logoURL }
        }

        var body: some View {
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                        Button { play(channel) } label: {
                            TVChannelRow(channel: channel, number: index + 1, store: store, onFocus: { memory.id = $0; onFocus($0) })
                        }
                        .buttonStyle(TVRowButtonStyle())
                        .focused($focusedID, equals: channel.id)
                        .prefersDefaultFocus(channel.id == memory.id, in: listScope)
                        .contextMenu { menu(channel) }
                        .onAppear {
                            if index >= channels.count - 4, visibleLimit < total { visibleLimit += 120 }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .focusScope(listScope)
            .onChange(of: restoreToken) { _, _ in
                guard let id = memory.id else { return }
                Task { @MainActor in
                    // Nach dem Schließen des Covers hat die Focus-Engine schon einmal entschieden; danach überschreiben.
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    focusedID = id
                }
            }
        }
    }

    private final class FocusMemory { var id: String? }

    private struct TVChannelRow: View {
        let channel: Channel
        let number: Int
        /// Bewusst ohne Beobachtung: Die Zeile soll nicht bei jeder Store-Änderung neu zeichnen.
        let store: AppStore
        let onFocus: (String) -> Void
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let now = store.nowNext(for: channel).now
            HStack(spacing: 14) {
                Text("\(number)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Color.dimText)
                    .frame(width: 48, alignment: .trailing)
                LogoImage(urlString: channel.logoURL, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(channel.name).font(.headline.weight(.bold)).lineLimit(1)
                        if channel.favorite { Image(systemName: "heart.fill").foregroundStyle(.red).font(.tvSmall) }
                    }
                    if let now {
                        Text(now.title).font(.subheadline).foregroundStyle(Color.dimText).lineLimit(1)
                        ProgressBar(fraction: Date().timeIntervalSince(now.start) / max(now.end.timeIntervalSince(now.start), 1))
                            .frame(height: 4)
                    } else {
                        Text("–").font(.subheadline).foregroundStyle(Color.dimText).lineLimit(1)
                    }
                }
                Spacer()
            }
            .onChange(of: isFocused) { _, focused in
                if focused { onFocus(channel.id) }
            }
        }
    }

    /// Feste Vorschau rechts (nicht Teil der scrollenden Liste), mit Ton; Android: Vorschau + EpgDetails.
    private struct TVLivePreviewPanel: View {
        let channels: [Channel]
        @ObservedObject var selection: LivePreviewSelection
        @ObservedObject var player: PlaybackManager
        @EnvironmentObject private var store: AppStore

        var body: some View {
            let channel = channels.first(where: { $0.id == selection.channelID }) ?? channels.first
            VStack(alignment: .leading, spacing: 16) {
            Button {
                player.presentCurrentPlayback()
                if let channel { store.markChannelWatched(channel) }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    if player.isPreviewing, player.player != nil {
                        PlayerSurface(player: player.player)
                            .allowsHitTesting(false)
                    } else {
                        LinearGradient(colors: [Brand.panel, Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let channel {
                            LogoImage(urlString: channel.logoURL, size: 96)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Image(systemName: "tv")
                                .font(.system(size: 52))
                                .foregroundStyle(Color.dimText)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 10) {
                                Text(channel?.name ?? "Sender auswählen")
                                    .font(.headline.weight(.semibold))
                                    .lineLimit(1)
                                if let channel { BadgeRow(badges: channel.qualityBadges) }
                            }
                            Text(player.isPreviewing ? "Vorschau läuft · Auswahl für Vollbild" : "Vorschau wird vorbereitet…")
                                .font(.tvSmall)
                                .foregroundStyle(Color.dimText)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.left.and.arrow.down.right.rectangle")
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .padding(16)
                }
                .frame(width: 568, height: 320)
                .background(Color.black, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            }
            .buttonStyle(TVPreviewButtonStyle())
            .layoutPriority(2)
            .accessibilityLabel("Live-Vorschau im Vollbild abspielen")
            .disabled(channel == nil || player.currentItem?.id != channel?.id)

            if let channel {
                TVEpgPanel(channel: channel)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
            } else {
                Text("Wähle einen Sender – hier erscheinen die laufende Sendung und was danach kommt.")
                    .font(.callout)
                    .foregroundStyle(Color.dimText)
                    .padding(.horizontal, 8)
            }
        }
        }
    }

    /// Rechte Spalte unter der Vorschau (Android: EpgDetails): laufende Sendung mit Zeit, Fortschritt, Beschreibung, „Danach“, Fakten, Aktionen.
    private struct TVEpgPanel: View {
        @EnvironmentObject private var store: AppStore
        let channel: Channel

        var body: some View {
            let nowDate = Date()
            let programs = store.programs(for: channel)
            let current = programs.first(where: { $0.start <= nowDate && $0.end > nowDate })
            let upcoming = Array(programs.filter { $0.start > nowDate }.prefix(2))
            let variants = store.variants(for: channel).count
            let facts = [variants > 1 ? "\(variants) Quellen" : nil, channel.hasArchive ? "Archiv verfügbar" : nil].compactMap { $0 }.joined(separator: " · ")
            VStack(alignment: .leading, spacing: 8) {
                Text(channel.name).font(.title3.weight(.semibold)).lineLimit(1)
                if let current {
                    Text("\(current.start.formatted(date: .omitted, time: .shortened)) – \(current.end.formatted(date: .omitted, time: .shortened))")
                        .font(.callout.weight(.bold).monospacedDigit())
                        .foregroundStyle(Brand.yellow)
                    Text(current.title).font(.title3.weight(.semibold)).lineLimit(2)
                    ProgressBar(fraction: nowDate.timeIntervalSince(current.start) / max(current.end.timeIntervalSince(current.start), 1))
                        .frame(height: 5)
                    if let text = current.description, !text.isEmpty {
                        Text(text).font(.callout).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    }
                } else {
                    Text(epgGapText(loadFailed: false, short: true)).font(.callout).foregroundStyle(.white.opacity(0.85))
                }
                if !upcoming.isEmpty {
                    Text("Danach").font(.callout.weight(.bold)).foregroundStyle(Brand.yellow).padding(.top, 4)
                    ForEach(upcoming) { program in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(program.start.formatted(date: .omitted, time: .shortened))
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1).fixedSize()
                                .frame(minWidth: 84, alignment: .leading)
                            Text(program.title).font(.callout).foregroundStyle(.white).lineLimit(1)
                        }
                    }
                }
                if !facts.isEmpty { Text(facts).font(.callout).foregroundStyle(.white.opacity(0.85)) }
                HStack(spacing: 12) {
                    Button { store.toggleFavorite(channel: channel) } label: {
                        Label(channel.favorite ? "Entfernen" : "Favorit", systemImage: channel.favorite ? "heart.slash" : "heart")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(TVRowButtonStyle())
                .padding(.top, 4)
            }
            .padding(Studio.panelPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        }
    }
#endif

    private var selectedCategoryName: String {
        if showFavoritesOnly { return "Favoriten" }
        return store.liveCategories.first(where: { $0.id == selectedCategoryID })?.name ?? "Alle Sender"
    }

    private var displayedChannels: [Channel] {
        Array(filteredChannels.prefix(visibleLimit))
    }

    private var filteredChannels: [Channel] {
        filteredChannelsState
    }

    /// Tippen: erst nach 250 ms Pause filtern, damit nicht jeder Buchstabe einen vollen Durchlauf startet.
    private func scheduleSearchRefresh() {
        searchDebounce?.cancel()
        searchDebounce = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            refreshFilteredChannels()
        }
    }

    private func refreshFilteredChannels() {
        filterTask?.cancel()
        let rowsInput = store.visibleChannels
        let watchCounts = store.watchCounts
        let categoryNames = Dictionary(store.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let special = specialFilter
        let favoritesOnly = showFavoritesOnly
        let categoryIDs = store.categoryIDs(for: selectedCategoryID)
        let query = searchText.normalizedSearchText
        filterTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                var rows = rowsInput
                switch special {
                case .recent:
                    rows = rows.filter { $0.lastWatchedAt != nil }.sorted { ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast) }
                case .often:
                    rows = rows.filter { (watchCounts[$0.id] ?? 0) > 0 }.sorted { (watchCounts[$0.id] ?? 0) > (watchCounts[$1.id] ?? 0) }
                case .none:
                    if favoritesOnly { rows = rows.filter(\.favorite) }
                }
                if let categoryIDs { rows = rows.filter { categoryIDs.contains($0.categoryID) } }
                if !query.isEmpty {
                    rows = Perf.measure("SucheLive") {
                        SearchMatch.filter(rows, query: query) { [NameIndex.key($0.name), NameIndex.key($0.rawName), NameIndex.key(categoryNames[$0.categoryID] ?? "")] }
                    }
                }
                return rows
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            filteredChannelsState = result
            filtersReady = true
        }
    }

    private var selectionActive: Bool {
        selectedCategoryID != nil || showFavoritesOnly || specialFilter != .none || !searchText.isEmpty
    }

    @ViewBuilder
    private var liveEmptyState: some View {
        if !store.accounts.isEmpty && selectionActive {
            ListEmptyView(icon: "line.3.horizontal.decrease.circle", title: "Nichts in dieser Auswahl", message: "Gruppe, Favoriten oder Suche liefern keine Sender.", actionTitle: "Auswahl zurücksetzen") {
                selectedCategoryID = nil; showFavoritesOnly = false; specialFilter = .none; searchText = ""
            }
        } else {
            ListEmptyView(icon: "tv", title: "Keine Sender", message: store.accounts.isEmpty ? "Richte zuerst einen Zugang ein." : "Für diese Auswahl gibt es keine Sender.", actionTitle: store.emptyListAction?.title, action: store.emptyListAction?.run)
        }
    }

    private func groupFavoriteButton(_ category: MediaCategory) -> some View {
        Button {
            store.togglePinned(category: category)
        } label: {
            Label(category.pinned ? "Favorit-Gruppe entfernen" : "Als Favorit-Gruppe oben anzeigen", systemImage: category.pinned ? "star.slash" : "star")
        }
    }

    @ViewBuilder
    private func channelMenu(_ channel: Channel) -> some View {
        Button(channel.favorite ? "Favorit entfernen" : "Als Favorit markieren") {
            store.toggleFavorite(channel: channel)
        }
        if let next = store.nowNext(for: channel).next {
            Button("Erinnerung für nächste Sendung") {
                let fireDate = max(next.start.addingTimeInterval(-300), Date().addingTimeInterval(60))
                Task { await store.scheduleReminder(title: "\(next.title) – \(channel.name)", channelID: channel.id, date: fireDate) }
            }
        }
        if channel.hasArchive {
            NavigationLink("Archiv / Catch-up") { CatchupView(channel: channel) }
        }
        let variants = store.variants(for: channel)
        if variants.count > 1 {
            Menu("Qualität wählen") {
                ForEach(variants) { variant in
                    Button(variant.name) { play(variant) }
                }
            }
        }
        Menu("Programmdaten wählen") {
            ForEach(store.epgChoices(for: channel)) { other in
                Button(other.name) { store.useEpg(of: other, for: channel) }
            }
            if store.hasEpgOverride(channel) {
                Button("Zurück zur Automatik", role: .destructive) { store.resetEpg(for: channel) }
            }
        }
        Button("Aufnahme planen") {
            recordingChannel = channel
        }
    }

    private func play(_ channel: Channel) {
        store.markChannelWatched(channel)
        store.zapIDs = filteredChannels.map(\.id)
        let item = store.playbackItem(for: channel)
        if player.hasActivePlayback(for: item) {
            player.presentCurrentPlayback()
        } else {
            player.play(item)
        }
    }
}

struct ChannelRow: View {
    @EnvironmentObject private var store: AppStore
    let channel: Channel

    var body: some View {
        HStack(spacing: 12) {
            LogoImage(urlString: channel.logoURL, size: 62)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(channel.name).font(.headline).lineLimit(1)
                    if channel.favorite { Image(systemName: "heart.fill").foregroundStyle(.red).font(.tvSmall) }
                    if channel.hasArchive { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.blue).font(.tvSmall) }
                }
                let nowNext = store.nowNext(for: channel)
                if let now = nowNext.now {
                    Text(now.title).font(.subheadline).lineLimit(1)
                    ProgressBar(fraction: progress(now))
                    if let next = nowNext.next {
                        Text("Danach: \(next.title)").font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(1)
                    }
                } else {
                    Text(store.categoryName(for: channel.categoryID))
                        .font(.tvSmall)
                        .foregroundStyle(Color.dimText)
                        .lineLimit(1)
                }
            }
            Spacer()
            BadgeRow(badges: channel.qualityBadges)
        }
        .padding(.vertical, 4)
        .frame(minHeight: 80, alignment: .leading)
    }

    private func progress(_ program: EpgProgram) -> Double {
        let total = program.end.timeIntervalSince(program.start)
        guard total > 0 else { return 0 }
        return Date().timeIntervalSince(program.start) / total
    }
}
