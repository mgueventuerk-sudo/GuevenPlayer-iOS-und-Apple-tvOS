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
    @State private var showMosaic = false
    @State private var showSearch = false
    @State private var recordingChannel: Channel?
    /// Auswahl der Vorschau liegt in eigenem Objekt: Fokuswechsel sollen nicht die ganze Senderliste neu berechnen.
    @State private var selection = LivePreviewSelection()
    @State private var searchDebounce: Task<Void, Never>?
    #if os(tvOS)
    @State private var sidebarExpanded = true
    @Namespace private var liveScope
    @Environment(\.resetFocus) private var resetFocus
    @Environment(\.rootBack) private var rootBack
    #endif
    @State private var previewTask: Task<Void, Never>?
    @State private var visibleLimit = 120
    @State private var filteredChannelsState: [Channel] = []
    @State private var filtersReady = false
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
        .fullScreenCover(isPresented: $showMosaic) {
            MosaicView()
                .environmentObject(store)
                .environmentObject(player)
        }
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
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Brand.yellow, in: Capsule())
                }
                .buttonStyle(.plain)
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
                    Button { showMosaic = true } label: { Image(systemName: "square.grid.2x2") }
                        .accessibilityLabel("Live-Mosaik öffnen")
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
        HStack(alignment: .top, spacing: 28) {
            tvLiveSidebar
                .frame(width: sidebarExpanded ? 400 : 110)
                .focusScope(liveScope)
                .tvFocusSection()
                .animation(.easeOut(duration: 0.2), value: sidebarExpanded)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("\(filteredChannels.count) Sender")
                        .font(.headline)
                        .foregroundStyle(Color.dimText)
                    Spacer()
                    if showSearch {
                        TextField("Sender suchen", text: $searchText)
                            .compatibleRoundedTextField()
                            .focused($searchFieldFocused)
                            .frame(width: 310)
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
                TVChannelListView(channels: displayedChannels, total: filteredChannels.count, visibleLimit: $visibleLimit, store: store,
                                  onFocus: { sidebarExpanded = false; schedulePreview(channelID: $0) },
                                  play: { play($0) },
                                  menu: { channelMenu($0) })
                    .equatable()
                    .tvFocusSection()
            }
            .frame(maxWidth: .infinity)
            // Menü: Liste → Kategorien (Sidebar klappt auf) → erst dann verlässt der Root-Handler den Bereich.
            .onExitCommand {
                if sidebarExpanded { rootBack?() } else {
                    sidebarExpanded = true
                    resetFocus(in: liveScope)
                }
            }
            TVLivePreviewPanel(channels: filteredChannels, selection: selection, player: player, onMosaic: { showMosaic = true })
                .frame(width: 720)
                .tvFocusSection()
        }
        .padding(.leading, 12)
        .padding(.trailing, 0)
        .padding(.top, 12)
        .onDisappear {
            previewTask?.cancel()
            if player.isPreviewing { player.stop() }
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
        .overlay {
            if filtersReady && filteredChannels.isEmpty { liveEmptyState }
        }
    }

    private var tvLiveSidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                Button {
                    selectedCategoryID = nil
                    showFavoritesOnly = false
                    specialFilter = .none
                } label: {
                    Label("Alle Sender", systemImage: "list.bullet")
                }
                .buttonStyle(TVRowButtonStyle(selected: selectedCategoryID == nil && !showFavoritesOnly && specialFilter == .none, onFocus: { sidebarExpanded = true }))
                .prefersDefaultFocus(selectedCategoryID == nil && !showFavoritesOnly && specialFilter == .none, in: liveScope)
                Button {
                    showFavoritesOnly = true
                    selectedCategoryID = nil
                    specialFilter = .none
                } label: {
                    Label("Favoriten", systemImage: "heart.fill")
                }
                .buttonStyle(TVRowButtonStyle(selected: showFavoritesOnly && specialFilter == .none, onFocus: { sidebarExpanded = true }))
                .prefersDefaultFocus(showFavoritesOnly && specialFilter == .none, in: liveScope)
                Button {
                    specialFilter = .recent
                    showFavoritesOnly = false
                    selectedCategoryID = nil
                } label: {
                    Label("Zuletzt gesehen", systemImage: "clock")
                }
                .buttonStyle(TVRowButtonStyle(selected: specialFilter == .recent, onFocus: { sidebarExpanded = true }))
                .prefersDefaultFocus(specialFilter == .recent, in: liveScope)
                Button {
                    specialFilter = .often
                    showFavoritesOnly = false
                    selectedCategoryID = nil
                } label: {
                    Label("Oft gesehen", systemImage: "chart.bar")
                }
                .buttonStyle(TVRowButtonStyle(selected: specialFilter == .often, onFocus: { sidebarExpanded = true }))
                .prefersDefaultFocus(specialFilter == .often, in: liveScope)
                ForEach(store.liveCategories) { category in
                    Button {
                        selectedCategoryID = category.id
                        showFavoritesOnly = false
                        specialFilter = .none
                    } label: {
                        HStack {
                            Label(category.name, systemImage: category.locked ? "lock" : (category.pinned ? "star.fill" : "folder"))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer()
                        }
                    }
                    .buttonStyle(TVRowButtonStyle(selected: selectedCategoryID == category.id, onFocus: { sidebarExpanded = true }))
                .prefersDefaultFocus(selectedCategoryID == category.id, in: liveScope)
                    .contextMenu { groupFavoriteButton(category) }
                }
            }
            .padding(8)
            .font(.body.weight(.semibold))
            .labelStyle(SidebarLabelStyle(expanded: sidebarExpanded))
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
        let onFocus: (String) -> Void
        let play: (Channel) -> Void
        let menu: (Channel) -> MenuContent
        @Namespace private var listScope
        /// Letzter fokussierter Sender; Referenz statt State, damit Fokuswechsel die Liste nicht neu zeichnen.
        @State private var memory = FocusMemory()

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.total == rhs.total && lhs.channels.count == rhs.channels.count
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
        }
    }

    private final class FocusMemory { var id: String? }

    private struct SidebarLabelStyle: LabelStyle {
        let expanded: Bool
        func makeBody(configuration: Configuration) -> some View {
            if expanded {
                HStack(spacing: 12) { configuration.icon; configuration.title }
            } else {
                configuration.icon.frame(maxWidth: .infinity)
            }
        }
    }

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
        let onMosaic: () -> Void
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
                .frame(maxWidth: .infinity)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(Color.black, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            }
            .buttonStyle(TVPreviewButtonStyle())
            .accessibilityLabel("Live-Vorschau im Vollbild abspielen")
            .disabled(channel == nil || player.currentItem?.id != channel?.id)

            if let channel {
                TVEpgPanel(channel: channel, onMosaic: onMosaic)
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
        let onMosaic: () -> Void

        var body: some View {
            let nowDate = Date()
            let programs = store.programs(for: channel)
            let current = programs.first(where: { $0.start <= nowDate && $0.end > nowDate })
            let upcoming = Array(programs.filter { $0.start > nowDate }.prefix(5))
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
                        Text(text).font(.callout).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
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
                    Button(action: onMosaic) { Label("Mosaik", systemImage: "square.grid.2x2").lineLimit(1) }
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
                    rows = rows.filter { !Task.isCancelled && ($0.name.normalizedSearchText.contains(query) || (categoryNames[$0.categoryID] ?? "").normalizedSearchText.contains(query)) }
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

struct RecordingScheduleView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let channel: Channel
    @State private var startOffsetMinutes = 5
    @State private var durationMinutes = 60

    private var startDate: Date { Date().addingTimeInterval(TimeInterval(startOffsetMinutes * 60)) }
    private var endDate: Date { startDate.addingTimeInterval(TimeInterval(durationMinutes * 60)) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sender") {
                    Text(channel.name)
                }
                Section("Zeitplan") {
                    CompatibleStepper("Start in \(startOffsetMinutes) Minuten", value: $startOffsetMinutes, in: 1...(7 * 24 * 60), step: 5)
                    CompatibleStepper("Dauer: \(durationMinutes) Minuten", value: $durationMinutes, in: 5...360, step: 5)
                    Text("\(startDate.formatted(date: .abbreviated, time: .shortened)) – \(endDate.formatted(date: .omitted, time: .shortened))")
                        .font(.tvSmall)
                        .foregroundStyle(Color.dimText)
                }
            }
            .navigationTitle("Aufnahme planen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Planen") {
                        store.scheduleRecording(title: channel.name, channelName: channel.name, sourceURL: channel.streamURL, start: startDate, end: endDate)
                        dismiss()
                    }
                }
            }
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
    }

    private func progress(_ program: EpgProgram) -> Double {
        let total = program.end.timeIntervalSince(program.start)
        guard total > 0 else { return 0 }
        return Date().timeIntervalSince(program.start) / total
    }
}

struct CatchupView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    let channel: Channel

    var body: some View {
        List(programs) { program in
            Button {
                play(program)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(program.title).font(.headline)
                    Text("\(program.start.formatted(date: .abbreviated, time: .shortened)) – \(program.end.formatted(date: .omitted, time: .shortened))")
                        .font(.tvSmall)
                        .foregroundStyle(Color.dimText)
                    if let description = program.description {
                        Text(description).font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                    }
                }
            }
        }
        .navigationTitle("Archiv: \(channel.name)")
        .tvHideNavigationBar()
        .overlay {
            if programs.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "Kein Archiv geladen", message: "Sobald EPG-Daten vorhanden sind, erscheinen hier Sendungen der letzten \(channel.catchupDays) Tage.")
            }
        }
    }

    private var programs: [EpgProgram] {
        let earliest = Date().addingTimeInterval(-TimeInterval(channel.catchupDays) * 86_400)
        return store.programs(for: channel)
            .filter { $0.end >= earliest && $0.start <= Date() }
            .sorted { $0.start > $1.start }
    }

    private func play(_ program: EpgProgram) {
        let url = catchupURL(streamURL: channel.streamURL, start: program.start, end: program.end, type: channel.catchupType, source: channel.catchupSource)
        player.play(PlaybackItem(
            id: "\(channel.id)-catchup-\(program.id)",
            title: program.title,
            subtitle: channel.name,
            streamURL: url,
            accountID: channel.accountID,
            contentKey: "catchup:\(program.id)",
            startPosition: 0,
            isLive: false,
            headers: channel.headers
        ))
    }
}

struct GuideView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var windowStart = GuideView.defaultWindowStart()
    @State private var selectedCategoryID: String?
    @State private var rows: [(channel: Channel, programs: [EpgProgram])] = []
    @State private var limit = 40
    @State private var info: String?
    @FocusState private var focusedProgramID: String?
    @Environment(\.accentPalette) private var accent
    #if os(tvOS)
    @Namespace private var guideFocus
    #endif

    private let windowHours: Double = 3
    private let hourWidth: CGFloat = 440
    private let rowHeight: CGFloat = 84
    private let channelWidth: CGFloat = 260

    private var windowEnd: Date { windowStart.addingTimeInterval(windowHours * 3600) }
    private var timelineWidth: CGFloat { hourWidth * CGFloat(windowHours) }

    private struct ReloadKey: Equatable {
        var category: String?
        var start: Date
        var limit: Int
        var epgCount: Int
        var channelCount: Int
    }

    static func defaultWindowStart() -> Date {
        let now = Date()
        let half = floor(now.timeIntervalSince1970 / 1800) * 1800
        return Date(timeIntervalSince1970: half - 1800)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            categoryChips
            if let info {
                Text(info).font(.callout.weight(.semibold)).foregroundStyle(accent.primary)
            }
            if rows.isEmpty {
                if store.loadFailure != nil && store.channels.isEmpty {
                    EmptyState(icon: "wifi.exclamationmark", title: "Laden fehlgeschlagen", message: "Die Mediathek konnte nicht geladen werden.",
                               actionTitle: "Erneut laden") { Task { await store.refreshActiveAccount() } }
                } else {
                EmptyState(icon: "calendar", title: "Kein Guide verfügbar", message: "Keine Sender in dieser Gruppe oder keine EPG-Daten. Lade EPG-Daten über den Zugang oder eine XMLTV-Adresse.")
                }
            } else {
                timeHeader
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(rows.enumerated()), id: \.element.channel.id) { index, row in
                            guideRow(row, number: index + 1)
                                .onAppear { if index >= rows.count - 5, limit < channelPool.count { limit += 40 } }
                        }
                    }
                    .padding(.bottom, 40)
                }
            }
        }
        .padding(.horizontal, 48)
        .task(id: ReloadKey(category: selectedCategoryID, start: windowStart, limit: limit, epgCount: store.epgPrograms.count, channelCount: store.channels.count)) {
            reload()
        }
        .task(id: info) {
            guard info != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            info = nil
        }
        #if os(tvOS)
        .focusScope(guideFocus)
        #endif
        .navigationTitle("TV-Guide")
        .tvHideNavigationBar()
    }

    private var channelPool: [Channel] {
        guard let id = selectedCategoryID else { return store.visibleChannels }
        return store.visibleChannels.filter { $0.categoryID == id }
    }

    private func reload() {
        rows = store.guideRows(channels: Array(channelPool.prefix(limit)), from: windowStart, to: windowEnd)
    }

    // MARK: Kopf

    private var focusedInfo: (channel: Channel, program: EpgProgram)? {
        guard let id = focusedProgramID else { return nil }
        for row in rows { if let p = row.programs.first(where: { $0.id == id }) { return (row.channel, p) } }
        return nil
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                if let f = focusedInfo {
                    Text(f.program.title).font(.title3.weight(.bold)).lineLimit(1)
                    Text("\(f.channel.name) · \(f.program.start.formatted(date: .omitted, time: .shortened))–\(f.program.end.formatted(date: .omitted, time: .shortened))")
                        .font(.callout).foregroundStyle(Color.dimText).lineLimit(1)
                    if let d = f.program.description, !d.isEmpty {
                        Text(d).font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                    }
                } else {
                    Text(windowStart.formatted(date: .complete, time: .omitted)).font(.title3.weight(.bold))
                    Text("Programm wählen für Details").font(.callout).foregroundStyle(Color.dimText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                shiftButton("1 Tag", "chevron.left", label: "Vorheriger Tag") { shift(hours: -24) }
                shiftButton("1 Std", "chevron.left", label: "Eine Stunde zurück") { shift(hours: -1) }
                shiftButton("Jetzt", "clock", label: "Jetzt") { windowStart = GuideView.defaultWindowStart() }
                shiftButton("1 Std", "chevron.right", label: "Eine Stunde vor") { shift(hours: 1) }
                shiftButton("1 Tag", "chevron.right", label: "Nächster Tag") { shift(hours: 24) }
            }
            .tvFocusSection()
        }
        .frame(height: 170, alignment: .top)
    }

    private func shiftButton(_ title: String, _ icon: String, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.semibold)).lineLimit(1).fixedSize()
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityLabel(label)
    }

    private func shift(hours: Double) {
        windowStart = windowStart.addingTimeInterval(hours * 3600)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                chip("Alle", id: nil)
                ForEach(store.liveCategories, id: \.id) { category in
                    chip(category.name, id: category.id)
                }
            }
            .padding(.vertical, 6)
        }
        .tvFocusSection()
    }

    private func chip(_ title: String, id: String?) -> some View {
        Button {
            selectedCategoryID = id
            limit = 40
        } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .foregroundStyle(selectedCategoryID == id ? Color.black : Color.primary)
                .background(selectedCategoryID == id ? accent.primary : Color.clear, in: Capsule())
        }
        .buttonStyle(TVRowButtonStyle())
    }

    // MARK: Raster

    private var timeHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: channelWidth + 12, height: 26)
            ForEach(0..<Int(windowHours * 2), id: \.self) { slot in
                Text(windowStart.addingTimeInterval(Double(slot) * 1800).formatted(date: .omitted, time: .shortened))
                    .font(.tvSmall.weight(.semibold))
                    .foregroundStyle(Color.dimText)
                    .frame(width: hourWidth / 2, alignment: .leading)
            }
        }
    }

    private func guideRow(_ row: (channel: Channel, programs: [EpgProgram]), number: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("\(number)").font(.tvSmall.monospacedDigit()).foregroundStyle(Color.dimText).frame(width: 30, alignment: .trailing)
                LogoImage(urlString: row.channel.logoURL, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.channel.name).font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    BadgeRow(badges: row.channel.qualityBadges)
                }
            }
            .frame(width: channelWidth, height: rowHeight, alignment: .leading)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Brand.panel.opacity(0.3)).frame(width: timelineWidth, height: rowHeight)
                if row.programs.isEmpty {
                    Text("–").font(.tvSmall).foregroundStyle(Color.dimText).padding(.leading, 14).frame(height: rowHeight)
                }
                ForEach(row.programs) { program in
                    programBlock(row.channel, program)
                }
                TimelineView(.everyMinute) { context in
                    if windowStart <= context.date, context.date < windowEnd {
                        Rectangle().fill(Brand.yellow).frame(width: 3, height: rowHeight)
                            .offset(x: xOffset(context.date))
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: timelineWidth, height: rowHeight)
        }
    }

    private func xOffset(_ date: Date) -> CGFloat {
        CGFloat(max(0, min(windowHours, date.timeIntervalSince(windowStart) / 3600))) * hourWidth
    }

    private func programBlock(_ channel: Channel, _ program: EpgProgram) -> some View {
        let start = max(program.start, windowStart)
        let end = min(program.end, windowEnd)
        let x = xOffset(start)
        let w = max(64, xOffset(end) - x - 4)
        return Button {
            open(channel, program)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(program.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(program.start.formatted(date: .omitted, time: .shortened))–\(program.end.formatted(date: .omitted, time: .shortened))")
                    .font(.tvTiny).opacity(0.9)
            }
            .foregroundStyle(program.isLive ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(width: w, height: rowHeight - 8, alignment: .leading)
            .background(program.isLive ? Color.red.opacity(0.78) : Brand.panelLight, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(GuevenCardButtonStyle())
        .focused($focusedProgramID, equals: program.id)
        .contextMenu {
            Button("Ansehen") { open(channel, program) }
            Button("Aufnehmen") {
                store.scheduleRecording(title: program.title, channelName: channel.name, sourceURL: channel.streamURL, start: program.start, end: program.end)
                info = "Aufnahme geplant: \(program.title)"
            }
        }
        .offset(x: x, y: 4)
    }

    private func open(_ channel: Channel, _ program: EpgProgram) {
        let now = Date()
        if program.isLive || program.start <= now && program.end > now {
            player.play(store.playbackItem(for: channel))
        } else if channel.hasArchive && program.end < now {
            player.play(PlaybackItem(id: program.id, title: program.title, subtitle: channel.name, streamURL: catchupURL(streamURL: channel.streamURL, start: program.start, end: program.end, type: channel.catchupType, source: channel.catchupSource), accountID: channel.accountID, contentKey: "catchup:\(program.id)", headers: channel.headers))
        } else if program.start > now {
            info = "Noch nicht gestartet: \(program.start.formatted(date: .omitted, time: .shortened)) Uhr"
        } else {
            info = "Kein Archiv für diesen Sender"
        }
    }
}

struct CategoryUnlockView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    let category: MediaCategory
    let unlocked: () -> Void
    @State private var pin = ""
    @State private var failed = false
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockSeconds: Int {
        store.pinLockedUntil.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(accent.gradient)
                Text("„\(category.name)“ ist gesperrt")
                    .font(.title3.weight(.bold))
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .compatibleRoundedTextField()
                    .frame(maxWidth: 240)
                if lockSeconds > 0 {
                    Text("Zu viele Versuche. Erneut in \(lockSeconds) s.").font(.tvSmall).foregroundStyle(.orange)
                } else if failed { Text("PIN ist falsch").foregroundStyle(Brand.errorText) }
                Button("Entsperren") {
                    now = Date()
                    if store.unlock(with: pin) {
                        unlocked()
                        dismiss()
                    } else {
                        failed = true
                        pin = ""
                    }
                }
                .disabled(lockSeconds > 0)
                .buttonStyle(.borderedProminent)
                .tint(accent.primary)
                .foregroundStyle(.black)
            }
            .padding()
            .onReceive(tick) { now = $0 }
            .navigationTitle("Kategorie gesperrt")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
        .presentationDetents([.height(360)])
    }
}


struct MosaicView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: [String] = []
    @State private var audioChannelID: String?

    private var candidates: [Channel] {
        let favorites = store.visibleChannels.filter(\.favorite)
        let rest = store.visibleChannels.filter { !$0.favorite }
        return Array((favorites + rest).prefix(24))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button { dismiss() } label: { Label("Zurück", systemImage: "chevron.left") }
                    Spacer()
                    Text("Live-Mosaik").font(.headline)
                    Spacer()
                    Text("\(selectedIDs.count) Sender").foregroundStyle(Color.dimText)
                }
                .padding(.horizontal)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(selectedIDs, id: \.self) { id in
                        if let channel = store.visibleChannels.first(where: { $0.id == id }) {
                            MosaicChannelTile(channel: channel,
                                              channels: candidates,
                                              isAudio: audioChannelID == channel.id,
                                              selectChannel: { replacement in replace(id, with: replacement.id) },
                                              toggleAudio: { audioChannelID = audioChannelID == channel.id ? nil : channel.id },
                                              openFullscreen: { player.play(store.playbackItem(for: channel)); dismiss() })
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .onAppear {
            if selectedIDs.isEmpty {
                selectedIDs = Array(candidates.prefix(4).map(\.id))
                audioChannelID = selectedIDs.first
            }
        }
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }

    private func replace(_ oldID: String, with newID: String) {
        guard let index = selectedIDs.firstIndex(of: oldID), !selectedIDs.contains(newID) else { return }
        selectedIDs[index] = newID
    }
}

struct MosaicChannelTile: View {
    @EnvironmentObject private var store: AppStore
    let channel: Channel
    let channels: [Channel]
    let isAudio: Bool
    let selectChannel: (Channel) -> Void
    let toggleAudio: () -> Void
    let openFullscreen: () -> Void
    @State private var tilePlayer: AVPlayer?
    @State private var proxySession: String?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                Color.black
                if tilePlayer != nil {
                    PlayerSurface(player: tilePlayer, gravity: .resizeAspectFill)
                } else {
                    VStack(spacing: 8) {
                        LogoImage(urlString: channel.logoURL, size: 72)
                        Text(isAudio ? "Lädt …" : "Ton wählen, um zu starten").font(.tvSmall).foregroundStyle(Color.dimText)
                    }
                }
            }
                .aspectRatio(16/9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(isAudio ? Brand.yellow : .white.opacity(0.12), lineWidth: isAudio ? 3 : 1))
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(channel.name).font(.tvSmall.weight(.bold)).lineLimit(1)
                        BadgeRow(badges: channel.qualityBadges)
                    }
                    if let now = store.nowNext(for: channel).now {
                        Text(now.title).font(.tvTiny).foregroundStyle(Color.dimText).lineLimit(1)
                    }
                }
                Spacer()
                Menu {
                    ForEach(channels) { option in
                        Button(option.name) { selectChannel(option) }
                    }
                } label: { Image(systemName: "rectangle.grid.1x2") }
                    .accessibilityLabel("Sender für Mosaik-Kachel wählen")
                Button(action: toggleAudio) {
                    Image(systemName: isAudio ? "speaker.wave.2.fill" : "speaker.slash")
                }
                .accessibilityLabel(isAudio ? "Ton dieser Kachel stummschalten" : "Ton dieser Kachel aktivieren")
                Button(action: openFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right.rectangle")
                }
                .accessibilityLabel("Vollbild öffnen")
            }
            .padding(10)
            .foregroundStyle(.white)
        }
        .task(id: "\(channel.id)-\(isAudio)") {
            // Wie Android: nur eine Verbindung zum Anbieter. Nur die Kachel mit Ton spielt, die anderen zeigen Logo und Programm.
            closeTile()
            guard isAudio, let source = store.playbackURL(for: channel.streamURL, accountID: channel.accountID) else { return }
            let headers = channel.headers.merging(source.headers) { current, _ in current }
            var playURL: URL?
            switch StreamPlan.candidates(for: source.url, isLive: true).first {
            case .direct(let url)?: playURL = url
            case .repackaged(let url)?:
                if let opened = await LocalHLSProxy.shared.open(url: url, headers: headers) {
                    proxySession = opened.id
                    playURL = opened.playlist
                }
            case .vlc?, .ksplayer?, nil: break
            }
            guard let playURL, !Task.isCancelled else { closeTile(); return }
            let options = (headers.isEmpty || proxySession != nil) ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
            let item = AVPlayerItem(asset: AVURLAsset(url: playURL, options: options))
            item.preferredForwardBufferDuration = 2
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            avPlayer.play()
            tilePlayer = avPlayer
        }
        .onDisappear { closeTile() }
    }

    private func closeTile() {
        tilePlayer?.pause()
        tilePlayer = nil
        if let id = proxySession { LocalHLSProxy.shared.close(id); proxySession = nil }
    }
}
