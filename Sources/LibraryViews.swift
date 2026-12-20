import SwiftUI
import Combine

struct MoviesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedMovie: Movie?
    @State private var letters: [String] = []
    @State private var filterDone = false
    @State private var counts: [String: Int] = [:]
    @State private var continueItems: [Movie] = []
    @State private var continueIDs: Set<String> = []
    @State private var continueOnly = false
    @State private var continueFractions: [String: Double] = [:]
    @State private var jumpTarget: String?
    @FocusState private var focusedID: String?
    @Namespace private var zoomNS
    @State private var lastOpenedID: String?
    @State private var visibleLimit = 120
    @State private var filteredState: [Movie] = []
    @State private var filterTask: Task<Void, Never>?

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: PlatformLayout.gridPosterWidth, maximum: PlatformLayout.gridCellMax), spacing: PlatformLayout.gridSpacing, alignment: .top)] }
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
                        Toggle("Favoriten", isOn: $favoritesOnly)
                        ForEach(store.movieCategories) { category in
                            Text(category.name).tag(category.id)
                        }
                    }
                    .navigationTitle("Filme")
                } detail: {
                    movieGrid
                }
            } else {
                NavigationStack {
                    #if os(tvOS)
                    HStack(alignment: .top, spacing: PlatformLayout.columnGap) {
                        TVLibrarySidebar(categories: store.movieCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly, continueOnly: $continueOnly, counts: counts)
                            .frame(width: TV.Layout.sidebarWidth)
                            .padding(.leading, -8)
                        movieGrid
                    }
                    .padding(.horizontal, PlatformLayout.screenPadding)
                    .rootBack("Filme")
                    #else
                    VStack(spacing: 0) {
                        CategoryChips(categories: store.movieCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly)
                        movieGrid
                    }
                    #endif
                }
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
        .onAppear { refreshFiltered(); refreshCounts(); refreshContinue() }
        .onReceive(
            Publishers.MergeMany([
                store.$movies.map { _ in () }.eraseToAnyPublisher(),
                store.$categories.map { _ in () }.eraseToAnyPublisher(),
                store.$settings.map { _ in () }.eraseToAnyPublisher(),
                store.$unlockedCategoryIDs.map { _ in () }.eraseToAnyPublisher(),
                store.$derivedGeneration.map { _ in () }.eraseToAnyPublisher()
            ])
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in refreshFiltered(); refreshCounts(); refreshContinue() }
    }

    private var movieGrid: some View {
        ScrollView {
            ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 20) {
            movieContinueRow
            LazyVGrid(columns: columns, spacing: PlatformLayout.gridSpacing + 6) {
                ForEach(Array(displayedMovies.enumerated()), id: \.element.id) { index, movie in
                    #if os(tvOS)
                    Button { lastOpenedID = movie.id; selectedMovie = movie } label: { MovieCard(movie: movie) }
                        .buttonStyle(GuevenCardButtonStyle())
                        .zoomSource(id: movie.id, in: zoomNS)
                        .contentShape(Rectangle())
                        .focused($focusedID, equals: movie.id)
                        .id(movie.id)
                        .onAppear {
                            if index >= displayedMovies.count - 12, visibleLimit < filtered.count { visibleLimit += 120 }
                            prefetchAhead(from: index)
                        }
                    #else
                    NavigationLink { MovieDetailView(movie: movie).detailBack() } label: { MovieCard(movie: movie) }
                        .buttonStyle(GuevenCardButtonStyle())
                    #endif
                }
            }
            .padding()
            #if os(tvOS)
            .padding(.trailing, 56)
            .padding(.bottom, 48)
            #endif
            }
            // Der Bereich über die ganze Breite: „Hinunter“ vom mittig sitzenden Suchknopf erreicht so das Raster.
            .tvFocusSection()
            .onChange(of: jumpTarget) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .top)
            }
            }
        }
        #if os(tvOS)
        .overlay(alignment: .trailing) {
            if letters.count > 1 { AZJumpBar(letters: letters) { jump(to: $0) } }
        }
        #endif
        .task(id: filtered.prefix(24).map(\.id)) {
            guard store.settings.preloadImages else { return }
            await ImageCache.shared.prefetch(filtered.prefix(24).compactMap(\.posterURL), maxPixelSize: 500)
        }
        #if os(tvOS)
        .onChange(of: selectedMovie) { _, new in
            guard new == nil, let id = lastOpenedID else { return }
            refreshContinue()
            // Ziel muss im geladenen Ausschnitt liegen, sonst gibt es nichts zu fokussieren.
            if let idx = filtered.firstIndex(where: { $0.id == id }) { visibleLimit = max(visibleLimit, idx + 60) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                focusedID = id
            }
        }
        .navigationDestination(item: $selectedMovie) { movie in MovieDetailView(movie: movie).detailBack().zoomDestination(id: movie.id, in: zoomNS) }
        #endif
        #if !os(tvOS)
        .searchable(text: $searchText, prompt: "Filme suchen")
        #endif
        .navigationTitle(selectedCategoryName)
        .tvHideNavigationBar()
        .overlay {
            if filtered.isEmpty && !filterDone { ScrollView { SkeletonPosterGrid() } }
            else if filtered.isEmpty { ListEmptyView(icon: "film", title: "Keine Filme", message: store.settings.hiddenCountries.isEmpty ? "Aktualisiere den Zugang oder wähle eine andere Kategorie." : "Ausgeblendete Länder können Inhalte verbergen.", actionTitle: store.emptyListAction?.title, action: store.emptyListAction?.run) }
        }
        .onChange(of: selectedCategoryID) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: searchText) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: favoritesOnly) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: continueOnly) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
    }

    @ViewBuilder private var movieContinueRow: some View {
        if searchText.isEmpty, selectedCategoryID == nil, !favoritesOnly, !continueOnly, !continueItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Weiterschauen").font(.title3.weight(.bold)).padding(.leading, 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 28) {
                        ForEach(continueItems) { m in
                            Button { lastOpenedID = m.id; selectedMovie = m } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    PosterImage(urlString: m.posterURL, title: m.name)
                                    ProgressBar(fraction: continueFractions[m.id] ?? 0)
                                }
                                .frame(width: PlatformLayout.posterWidth)
                            }
                            .buttonStyle(GuevenCardButtonStyle())
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 20)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func refreshContinue() {
        var result: [Movie] = []
        var fractions: [String: Double] = [:]
        let entries = store.continueWatching.prefix(40).filter { $0.key.hasPrefix("movie:") }
        let wanted = Set(entries.map(\.key))
        var byKey: [String: Movie] = [:]   // ein Durchlauf statt first(where:) je Eintrag
        for m in store.movies {
            let key = PlaybackProgress.movieKey(m.id)
            if wanted.contains(key), byKey[key] == nil { byKey[key] = m }
        }
        for entry in entries {
            if let m = byKey[entry.key] { result.append(m); fractions[m.id] = entry.progress.fraction }
            if result.count == 40 { break }
        }
        continueItems = Array(result.prefix(12))
        continueIDs = Set(result.map(\.id))
        continueFractions = fractions
    }

    private func refreshCounts() {
        let rows = store.visibleMovies
        Task { @MainActor in
            counts = await Task.detached(priority: .utility) {
                var map: [String: Int] = [:]
                for row in rows { map[row.categoryID, default: 0] += 1 }
                return map
            }.value
        }
    }

    private func jump(to letter: String) {
        guard let idx = filtered.firstIndex(where: { AZ.letter(of: $0.name) == letter }) else { return }
        visibleLimit = max(visibleLimit, idx + 60)
        let id = filtered[idx].id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            jumpTarget = nil
            jumpTarget = id
        }
    }

    /// Cover der nächsten ~3 Reihen vorladen, damit beim Scrollen keine Platzhalter aufblitzen.
    private func prefetchAhead(from index: Int) {
        guard store.settings.preloadImages, index % 12 == 0 else { return }
        let urls = filtered.dropFirst(index + 12).prefix(36).compactMap(\.posterURL)
        guard !urls.isEmpty else { return }
        Task { await ImageCache.shared.prefetch(Array(urls), maxPixelSize: 500) }
    }

    private var selectedCategoryName: String {
        if continueOnly { return "Weiterschauen" }
        if favoritesOnly { return "Lieblingsfilme" }
        return store.movieCategories.first(where: { $0.id == selectedCategoryID })?.name ?? "Filme"
    }

    private var displayedMovies: [Movie] {
        Array(filtered.prefix(visibleLimit))
    }

    private var filtered: [Movie] {
        filteredState
    }

    private func refreshFiltered() {
        filterTask?.cancel()
        let rowsInput = store.visibleMovies
        let favorites = favoritesOnly
        let onlyContinue = continueOnly
        let continueSet = continueIDs
        let categoryIDs = store.categoryIDs(for: selectedCategoryID)
        let query = searchText.normalizedSearchText
        filterTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                var rows = rowsInput
                if favorites { rows = rows.filter(\.favorite) }
                if onlyContinue { rows = rows.filter { continueSet.contains($0.id) } }
                if let categoryIDs { rows = rows.filter { categoryIDs.contains($0.categoryID) } }
                if !query.isEmpty {
                    rows = Perf.measure("Suche") { SearchMatch.filter(rows, query: query) { [NameIndex.key($0.name), NameIndex.key($0.rawName)] } }
                }
                let sorted = rows.sortedByFoldedName(\.name)
                return (sorted, AZ.letters(sorted.map(\.name)))
            }
            let (result, letterList) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            filteredState = result
            letters = letterList
            filterDone = true
        }
    }
}


#if os(tvOS)
struct TVLibrarySidebar: View {
    let categories: [MediaCategory]
    @Binding var selectedID: String?
    @Binding var favoritesOnly: Bool
    @Binding var continueOnly: Bool
    /// Einträge je Kategorie (leer = keine Zähler).
    var counts: [String: Int] = [:]
    /// Fokus-Gruppe wie in Live: Rückkehr aus dem Raster landet auf der gewählten Kategorie, nicht auf einer Nachbarzeile.
    @Namespace private var sidebarScope

    var body: some View {
        // „Alle“ und „Favoriten“ stehen fest über der Liste: so bleiben sie auch tief in langen Kategorielisten erreichbar.
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    selectedID = nil
                    favoritesOnly = false
                    continueOnly = false
                } label: { Label("Alle", systemImage: "square.grid.2x2") }
                .buttonStyle(TVRowButtonStyle(selected: selectedID == nil && !favoritesOnly && !continueOnly, onFocus: { selectedID = nil; favoritesOnly = false; continueOnly = false }))
                .prefersDefaultFocus(selectedID == nil && !favoritesOnly && !continueOnly, in: sidebarScope)
                Button {
                    continueOnly = true
                    favoritesOnly = false
                    selectedID = nil
                } label: { Label("Weiterschauen", systemImage: "play.circle") }
                .buttonStyle(TVRowButtonStyle(selected: continueOnly, onFocus: { continueOnly = true; favoritesOnly = false; selectedID = nil }))
                .prefersDefaultFocus(continueOnly, in: sidebarScope)
                Button {
                    favoritesOnly = true
                    continueOnly = false
                    selectedID = nil
                } label: { Label("Favoriten", systemImage: "heart.fill") }
                .buttonStyle(TVRowButtonStyle(selected: favoritesOnly, onFocus: { favoritesOnly = true; continueOnly = false; selectedID = nil }))
                .prefersDefaultFocus(favoritesOnly, in: sidebarScope)
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 8).padding(.top, 8)
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                    let group = category.name.countryHint
                    if index == 0 || group != categories[index - 1].name.countryHint {
                        Text(group.map { CountryDetector.info($0).label } ?? "Weitere")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(Color.dimText)
                            .padding(.top, 14).padding(.leading, 8)
                    }
                    Button {
                        selectedID = category.id
                        favoritesOnly = false
                        continueOnly = false
                    } label: {
                        HStack(spacing: 8) {
                            Text(category.name).lineLimit(2).font(.callout.weight(.semibold))
                            Spacer(minLength: 0)
                            if category.locked { Image(systemName: "lock.fill").font(.callout) }
                            else if let n = counts[category.id] { Text(n.formatted()).font(.callout).opacity(0.6) }
                        }
                        .frame(minHeight: 46)
                    }
                    .buttonStyle(TVRowButtonStyle(selected: selectedID == category.id, onFocus: category.locked ? nil : { selectedID = category.id; favoritesOnly = false; continueOnly = false }))
                    .prefersDefaultFocus(selectedID == category.id, in: sidebarScope)
                }
            }
            .padding(8)
            .font(.body.weight(.semibold))
            }
        }
        .focusScope(sidebarScope)
        .tvFocusSection()
    }
}
#endif

struct MovieCard: View {
    @EnvironmentObject private var store: AppStore
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomLeading) {
                PosterImage(urlString: movie.posterURL, title: movie.name)
                if let progress = store.progress[PlaybackProgress.movieKey(movie.id)], progress.fraction > 0 {
                    ProgressBar(fraction: progress.fraction).padding(5)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(movie.name)
                    .font(PlatformLayout.cardTitleFont)
                    .lineLimit(2, reservesSpace: true)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if let year = movie.year { Text(year).foregroundStyle(Color.dimText) }
                    if let rating = movie.rating, rating > 0 { Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow).fixedSize() }
                    if movie.year == nil && (movie.rating ?? 0) <= 0 { Text(" ") }
                }
                .font(PlatformLayout.cardMetaFont)
                .lineLimit(1)
                BadgeRow(badges: movie.badges)
                    .frame(minHeight: 28, alignment: .leading)
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}


/// Handauswahl des TMDB-Treffers (Android: „TMDB-Zuordnung ändern“).
struct TmdbRematchView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let isSeries: Bool
    let initialQuery: String
    var onClose: (() -> Void)? = nil
    let onPick: (TmdbCandidate) -> Void
    @State private var query = ""
    @State private var results: [TmdbCandidate] = []
    @State private var message: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Titel suchen", text: $query).onSubmit { Task { await search() } }
                    Button("Suchen") { Task { await search() } }.disabled(query.trimmingCharacters(in: .whitespaces).count < 2 || loading)
                }
                if loading { ProgressView().accessibilityLabel("Wird geladen") }
                if let message { Text(message).foregroundStyle(Color.dimText) }
                ForEach(results) { r in
                    Button { onPick(r); closePanel() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title + (r.year.map { " (\($0))" } ?? "")).font(.headline)
                            if let o = r.metadata.overview { Text(o).font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2) }
                        }
                    }
                }
            }
            .navigationTitle(isSeries ? "TMDB-Serie wählen" : "TMDB-Film wählen")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { closePanel() } } }
        }
        .task { query = initialQuery; await search() }
    }

    private func closePanel() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return }
        loading = true; message = nil
        defer { loading = false }
        do {
            results = try await store.tmdbCandidates(series: isSeries, query: q)
            if results.isEmpty { message = "Keine Treffer für „\(q)“." }
        } catch {
            results = []
            message = UserMessage.text(error, "Die Suche hat nicht geklappt")
        }
    }
}

struct MovieDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @EnvironmentObject private var player: PlaybackManager
    #if os(tvOS)
    @Namespace private var defaultFocus
    #endif
    let movie: Movie
    @State private var showRematch = false
    /// Fokus-Gedächtnis: letzte Aktion merken und nach Rückkehr (Player, Rematch-Panel) wiederherstellen.
    enum DetailAction: Hashable { case play, restart, favorite, rematch }
    @FocusState private var focus: DetailAction?
    @State private var lastFocus: DetailAction?
    @State private var infoTab = 0

    private var currentMovie: Movie {
        store.movies.first(where: { $0.id == movie.id }) ?? movie
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Wie Android (MovieDetailScreen): Bild füllt den Hintergrund, Titel und Angaben stehen im unteren Teil.
                Color.clear.frame(height: PlatformLayout.isTV ? 260 : 120)
                VStack(alignment: .leading, spacing: 10) {
                    Text(movie.name).font(.guevenDisplay(PlatformLayout.isTV ? 54 : 32, relativeTo: .largeTitle)).lineLimit(2)
                    HStack(spacing: 14) {
                        if let year = currentMovie.year { Text(year) }
                        if let duration = mediaDurationText(seconds: currentMovie.durationSec) { Text(duration) }
                        if let rating = currentMovie.rating, rating > 0 { RatingRing(rating: rating) }
                        BadgeRow(badges: currentMovie.badges)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.dimText)
                    ExpandableText(text: currentMovie.plot?.isEmpty == false ? currentMovie.plot! : "Keine Beschreibung verfügbar.")
                }
                .frame(maxWidth: PlatformLayout.isTV ? 1000 : .infinity, alignment: .leading)
                .padding(.horizontal, PlatformLayout.screenPadding)
                HStack(spacing: PlatformLayout.cardGap) {
                    Button { play() } label: {
                        Label(resumeLabel ?? "Abspielen", systemImage: "play.fill")
                            .frame(maxWidth: PlatformLayout.isTV ? nil : .infinity)
                    }
                    .detailPrimaryButton(tint: PlatformLayout.primaryActionUsesWhite ? Color.white : accent.primary)
                    .focused($focus, equals: .play)
                    #if os(tvOS)
                    .prefersDefaultFocus(in: defaultFocus)
                    #endif
                    if resumeLabel != nil {
                        Button { play(fromStart: true) } label: { Label("Von vorn", systemImage: "arrow.counterclockwise") }
                            .focused($focus, equals: .restart)
                            #if os(tvOS)
                            .buttonStyle(GlassPillButtonStyle())
                            #else
                            .detailSecondaryButton()
                            #endif
                    }
                    #if os(tvOS)
                    Button { store.toggleFavorite(movie: currentMovie) } label: {
                        Label(currentMovie.favorite ? "Favorit entfernen" : "Favorit", systemImage: currentMovie.favorite ? "heart.slash" : "heart")
                    }
                    .focused($focus, equals: .favorite)
                    .buttonStyle(GlassIconButtonStyle())
                    #else
                    Button(currentMovie.favorite ? "Favorit entfernen" : "Favorit") { store.toggleFavorite(movie: currentMovie) }
                        .detailSecondaryButton()
                    #endif
                    TrailerButton(title: TitleCleaner.clean(MediaTitle.parse(movie.name).title).title, year: currentMovie.year, isSeries: false)
                    Button { showRematch = true } label: { Label("TMDB-Treffer ändern", systemImage: "magnifyingglass") }
                        .focused($focus, equals: .rematch)
                        #if os(tvOS)
                        .buttonStyle(GlassPillButtonStyle())
                        #else
                        .detailSecondaryButton()
                        #endif
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                if let progress = store.progress[PlaybackProgress.movieKey(movie.id)], progress.fraction > 0.02 {
                    VStack(alignment: .leading) {
                        Text("Fortschritt: \(Int(progress.fraction * 100)) %")
                            .font(.tvSmall)
                        ProgressBar(fraction: progress.fraction)
                    }
                    .frame(maxWidth: PlatformLayout.detailColumnWidth, alignment: .leading)
                    .padding(.horizontal, PlatformLayout.screenPadding)
                }
                // Streaming-Stil: Reiter unter den Knöpfen wechseln zwischen Besetzung und Details.
                HStack(spacing: PlatformLayout.cardGap) {
                    ForEach(Array(["Besetzung", "Details"].enumerated()), id: \.offset) { index, name in
                        Button(name) { infoTab = index }
                            #if os(tvOS)
                            .buttonStyle(GlassPillButtonStyle(selected: infoTab == index, compact: true, onFocus: { infoTab = index }))
                            #else
                            .detailSecondaryButton()
                            #endif
                    }
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                Group {
                    if infoTab == 0 {
                        CastRow(title: TitleCleaner.clean(MediaTitle.parse(movie.name).title).title, year: currentMovie.year, isSeries: false)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            if let year = currentMovie.year { Text("Jahr: \(year)") }
                            if let duration = mediaDurationText(seconds: currentMovie.durationSec) { Text("Laufzeit: \(duration)") }
                            if let rating = currentMovie.rating, rating > 0 { Text("Bewertung: \(String(format: "%.1f", rating)) / 10") }
                        }
                        .font(.callout).foregroundStyle(Color.dimText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                SimilarRow(title: TitleCleaner.clean(MediaTitle.parse(movie.name).title).title, year: currentMovie.year, isSeries: false, excludeID: movie.id)
                    .padding(.horizontal, PlatformLayout.screenPadding)
                    .padding(.bottom, 40)
            }
        }
        .background {
            ZStack {
                Brand.background
                if let art = currentMovie.backdropURL ?? currentMovie.posterURL, !art.isEmpty {
                    PosterImage(urlString: art, aspect: 16 / 9, corner: 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .opacity(0.85)
                }
                LinearGradient(colors: [.black.opacity(0.1), Brand.background.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [Brand.background.opacity(0.8), .clear], startPoint: .leading, endPoint: .center)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(movie.name)
        .tvHideNavigationBar()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(tvOS)
        .focusScope(defaultFocus)
        #endif
        .task { await store.enrichMovie(movie) }
        .onChange(of: focus) { _, new in if let new { lastFocus = new } }
        .onChange(of: showRematch) { _, open in if !open { restoreFocus() } }
        .onAppear { restoreFocus() }
        .sidePanel(isPresented: $showRematch) {
            TmdbRematchView(isSeries: false, initialQuery: TitleCleaner.clean(MediaTitle.parse(movie.name).title).title, onClose: { showRematch = false }) {
                store.applyTmdb($0, movieID: movie.id)
            }
        }
    }

    private func restoreFocus() {
        guard let target = lastFocus else { return }
        DispatchQueue.main.async { focus = (target == .restart && resumeLabel == nil) ? .play : target }
    }

    /// „Fortsetzen bei mm:ss“ nur bei echtem Fortschritt (Android: > 30 s und nicht fertig gesehen).
    private var resumeLabel: String? {
        guard let saved = store.progress[PlaybackProgress.movieKey(movie.id)], !saved.watched, saved.position > 30 else { return nil }
        return "Fortsetzen bei \(saved.position.clockText)"
    }

    private func play(fromStart: Bool = false) {
        let key = PlaybackProgress.movieKey(movie.id)
        var item = store.playbackItem(for: movie)
        item.startPosition = fromStart ? 0 : (store.progress[key]?.position ?? 0)
        player.play(item)
    }
}

struct SeriesView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedSeries: Series?
    @State private var letters: [String] = []
    @State private var filterDone = false
    @State private var counts: [String: Int] = [:]
    @State private var continueItems: [Series] = []
    @State private var continueIDs: Set<String> = []
    @State private var continueOnly = false
    @State private var continueFractions: [String: Double] = [:]
    @State private var jumpTarget: String?
    @FocusState private var focusedID: String?
    @Namespace private var zoomNS
    @State private var lastOpenedID: String?
    @State private var visibleLimit = 120
    @State private var filteredState: [Series] = []
    @State private var filterTask: Task<Void, Never>?
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: PlatformLayout.gridPosterWidth, maximum: PlatformLayout.gridCellMax), spacing: PlatformLayout.gridSpacing, alignment: .top)] }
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
                        Toggle("Favoriten", isOn: $favoritesOnly)
                        ForEach(store.seriesCategories) { category in
                            Text(category.name).tag(category.id)
                        }
                    }
                    .navigationTitle("Serien")
                } detail: {
                    seriesGrid
                }
            } else {
                #if os(tvOS)
                HStack(alignment: .top, spacing: PlatformLayout.columnGap) {
                    TVLibrarySidebar(categories: store.seriesCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly, continueOnly: $continueOnly, counts: counts)
                        .frame(width: TV.Layout.sidebarWidth)
                        .padding(.leading, -8)
                    seriesGrid
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                #else
                VStack(spacing: 0) {
                    CategoryChips(categories: store.seriesCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly)
                    seriesGrid
                }
                #endif
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
        .onAppear { refreshFiltered(); refreshCounts(); refreshContinue() }
        .onReceive(
            Publishers.MergeMany([
                store.$series.map { _ in () }.eraseToAnyPublisher(),
                store.$categories.map { _ in () }.eraseToAnyPublisher(),
                store.$settings.map { _ in () }.eraseToAnyPublisher(),
                store.$unlockedCategoryIDs.map { _ in () }.eraseToAnyPublisher(),
                store.$derivedGeneration.map { _ in () }.eraseToAnyPublisher()
            ])
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in refreshFiltered(); refreshCounts(); refreshContinue() }

    }

    private var seriesGrid: some View {
        ScrollView {
            ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 20) {
            seriesContinueRow
            LazyVGrid(columns: columns, spacing: PlatformLayout.gridSpacing + 6) {
                ForEach(Array(displayedSeries.enumerated()), id: \.element.id) { index, show in
                    #if os(tvOS)
                    Button { lastOpenedID = show.id; selectedSeries = show } label: { SeriesCard(series: show) }
                        .buttonStyle(GuevenCardButtonStyle())
                        .zoomSource(id: show.id, in: zoomNS)
                        .contentShape(Rectangle())
                        .focused($focusedID, equals: show.id)
                        .id(show.id)
                        .onAppear {
                            if index >= displayedSeries.count - 12, visibleLimit < filtered.count { visibleLimit += 120 }
                            prefetchAhead(from: index)
                        }
                    #else
                    NavigationLink { SeriesDetailView(series: show) } label: { SeriesCard(series: show) }
                        .buttonStyle(GuevenCardButtonStyle())
                    #endif
                }
            }
            .padding()
            #if os(tvOS)
            .padding(.trailing, 56)
            .padding(.bottom, 48)
            #endif
            }
            // Der Bereich über die ganze Breite: „Hinunter“ vom mittig sitzenden Suchknopf erreicht so das Raster.
            .tvFocusSection()
            .onChange(of: jumpTarget) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .top)
            }
            }
        }
        #if os(tvOS)
        .overlay(alignment: .trailing) {
            if letters.count > 1 { AZJumpBar(letters: letters) { jump(to: $0) } }
        }
        #endif
        .task(id: filtered.prefix(24).map(\.id)) {
            guard store.settings.preloadImages else { return }
            await ImageCache.shared.prefetch(filtered.prefix(24).compactMap(\.posterURL), maxPixelSize: 500)
        }
        #if os(tvOS)
        .onChange(of: selectedSeries) { _, new in
            guard new == nil, let id = lastOpenedID else { return }
            refreshContinue()
            // Ziel muss im geladenen Ausschnitt liegen, sonst gibt es nichts zu fokussieren.
            if let idx = filtered.firstIndex(where: { $0.id == id }) { visibleLimit = max(visibleLimit, idx + 60) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                focusedID = id
            }
        }
        .navigationDestination(item: $selectedSeries) { series in SeriesDetailView(series: series).detailBack().zoomDestination(id: series.id, in: zoomNS) }
        #endif
        #if !os(tvOS)
        .searchable(text: $searchText, prompt: "Serien suchen")
        #endif
        .navigationTitle(selectedCategoryName)
        .tvHideNavigationBar()
        .overlay {
            if filtered.isEmpty && !filterDone { ScrollView { SkeletonPosterGrid() } }
            else if filtered.isEmpty { ListEmptyView(icon: "tv.inset.filled", title: "Keine Serien", message: store.settings.hiddenCountries.isEmpty ? "Aktualisiere den Zugang oder wähle eine andere Kategorie." : "Ausgeblendete Länder können Inhalte verbergen.", actionTitle: store.emptyListAction?.title, action: store.emptyListAction?.run) }
        }
        .onChange(of: selectedCategoryID) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: searchText) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: favoritesOnly) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
        .onChange(of: continueOnly) { _, _ in
            visibleLimit = 120
            refreshFiltered()
        }
    }

    @ViewBuilder private var seriesContinueRow: some View {
        if searchText.isEmpty, selectedCategoryID == nil, !favoritesOnly, !continueOnly, !continueItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Weiterschauen").font(.title3.weight(.bold)).padding(.leading, 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 28) {
                        ForEach(continueItems) { m in
                            Button { lastOpenedID = m.id; selectedSeries = m } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    PosterImage(urlString: m.posterURL, title: m.name)
                                    ProgressBar(fraction: continueFractions[m.id] ?? 0)
                                }
                                .frame(width: PlatformLayout.posterWidth)
                            }
                            .buttonStyle(GuevenCardButtonStyle())
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 20)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func refreshContinue() {
        var result: [Series] = []
        var fractions: [String: Double] = [:]
        let entries = store.continueWatching.prefix(40).filter { $0.key.hasPrefix("episode:") }
        let wanted = Set(entries.map(\.key))
        var episodeByKey: [String: Episode] = [:]
        for ep in store.episodes {
            let key = PlaybackProgress.episodeKey(ep.id)
            if wanted.contains(key), episodeByKey[key] == nil { episodeByKey[key] = ep }
        }
        let showKeys = Set(episodeByKey.values.map { "\($0.accountID)|\($0.seriesID)" })
        var showByKey: [String: Series] = [:]
        for show in store.series {
            let key = "\(show.accountID)|\(show.id)"
            if showKeys.contains(key), showByKey[key] == nil { showByKey[key] = show }
        }
        for entry in entries {
            guard let ep = episodeByKey[entry.key],
                  let show = showByKey["\(ep.accountID)|\(ep.seriesID)"],
                  !result.contains(where: { $0.id == show.id }) else { continue }
            result.append(show); fractions[show.id] = entry.progress.fraction
            if result.count == 40 { break }
        }
        continueItems = Array(result.prefix(12))
        continueIDs = Set(result.map(\.id))
        continueFractions = fractions
    }

    private func refreshCounts() {
        let rows = store.visibleSeries
        Task { @MainActor in
            counts = await Task.detached(priority: .utility) {
                var map: [String: Int] = [:]
                for row in rows { map[row.categoryID, default: 0] += 1 }
                return map
            }.value
        }
    }

    private func jump(to letter: String) {
        guard let idx = filtered.firstIndex(where: { AZ.letter(of: $0.name) == letter }) else { return }
        visibleLimit = max(visibleLimit, idx + 60)
        let id = filtered[idx].id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            jumpTarget = nil
            jumpTarget = id
        }
    }

    /// Cover der nächsten ~3 Reihen vorladen, damit beim Scrollen keine Platzhalter aufblitzen.
    private func prefetchAhead(from index: Int) {
        guard store.settings.preloadImages, index % 12 == 0 else { return }
        let urls = filtered.dropFirst(index + 12).prefix(36).compactMap(\.posterURL)
        guard !urls.isEmpty else { return }
        Task { await ImageCache.shared.prefetch(Array(urls), maxPixelSize: 500) }
    }

    private var selectedCategoryName: String {
        if continueOnly { return "Weiterschauen" }
        if favoritesOnly { return "Lieblingsserien" }
        return store.seriesCategories.first(where: { $0.id == selectedCategoryID })?.name ?? "Serien"
    }

    private var displayedSeries: [Series] {
        Array(filtered.prefix(visibleLimit))
    }

    private var filtered: [Series] {
        filteredState
    }

    private func refreshFiltered() {
        filterTask?.cancel()
        let rowsInput = store.visibleSeries
        let favorites = favoritesOnly
        let onlyContinue = continueOnly
        let continueSet = continueIDs
        let categoryIDs = store.categoryIDs(for: selectedCategoryID)
        let query = searchText.normalizedSearchText
        filterTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                var rows = rowsInput
                if favorites { rows = rows.filter(\.favorite) }
                if onlyContinue { rows = rows.filter { continueSet.contains($0.id) } }
                if let categoryIDs { rows = rows.filter { categoryIDs.contains($0.categoryID) } }
                if !query.isEmpty {
                    rows = Perf.measure("Suche") { SearchMatch.filter(rows, query: query) { [NameIndex.key($0.name), NameIndex.key($0.rawName)] } }
                }
                let sorted = rows.sortedByFoldedName(\.name)
                return (sorted, AZ.letters(sorted.map(\.name)))
            }
            let (result, letterList) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            filteredState = result
            letters = letterList
            filterDone = true
        }
    }
}

struct SeriesCard: View {
    let series: Series
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PosterImage(urlString: series.posterURL, title: series.name)
            VStack(alignment: .leading, spacing: 7) {
                Text(series.name)
                    .font(PlatformLayout.cardTitleFont)
                    .lineLimit(2, reservesSpace: true)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if let year = series.year { Text(year).foregroundStyle(Color.dimText) }
                    if let rating = series.rating, rating > 0 { Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow).fixedSize() }
                    if series.year == nil && (series.rating ?? 0) <= 0 { Text(" ") }
                }
                .font(PlatformLayout.cardMetaFont)
                .lineLimit(1)
                BadgeRow(badges: series.badges)
                    .frame(minHeight: 28, alignment: .leading)
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct SeriesDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @EnvironmentObject private var player: PlaybackManager
    let series: Series
    private var currentSeries: Series {
        store.series.first(where: { $0.id == series.id }) ?? series
    }
    @State private var episodes: [Episode] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedSeason: Int?
    @State private var showRematch = false
    enum DetailAction: Hashable { case play, favorite, rematch }
    @FocusState private var focus: DetailAction?
    @State private var lastFocus: DetailAction?
    #if os(tvOS)
    @Namespace private var defaultFocus
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                HStack(spacing: PlatformLayout.cardGap) {
                    if let first = nextEpisode ?? episodes.first {
                        Button { play(first) } label: {
                            Label(continueLabel(first), systemImage: "play.fill")
                                .frame(maxWidth: PlatformLayout.isTV ? nil : .infinity)
                        }
                        .detailPrimaryButton(tint: PlatformLayout.primaryActionUsesWhite ? Color.white : accent.primary)
                        .focused($focus, equals: .play)
                        #if os(tvOS)
                        .prefersDefaultFocus(in: defaultFocus)
                        #endif
                    }
                    #if os(tvOS)
                    Button { store.toggleFavorite(series: currentSeries) } label: {
                        Label(currentSeries.favorite ? "Favorit entfernen" : "Favorit", systemImage: currentSeries.favorite ? "heart.slash" : "heart")
                    }
                    .focused($focus, equals: .favorite)
                    .buttonStyle(GlassIconButtonStyle())
                    #else
                    Button(currentSeries.favorite ? "Favorit entfernen" : "Favorit") { store.toggleFavorite(series: currentSeries) }
                        .detailSecondaryButton()
                    #endif
                    TrailerButton(title: TitleCleaner.clean(MediaTitle.parse(series.name).title).title, year: currentSeries.year, isSeries: true)
                    Button { showRematch = true } label: { Label("TMDB-Treffer ändern", systemImage: "magnifyingglass") }
                        .focused($focus, equals: .rematch)
                        #if os(tvOS)
                        .buttonStyle(GlassPillButtonStyle())
                        #else
                        .detailSecondaryButton()
                        #endif
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                if isLoading {
                    SkeletonRows(count: 4, rowHeight: 64).accessibilityLabel("Folgen werden geladen")
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(Brand.errorText).padding(.horizontal) }
                seasonPicker
                episodeList
                CastRow(title: TitleCleaner.clean(MediaTitle.parse(series.name).title).title, year: currentSeries.year, isSeries: true)
                    .padding(.horizontal, PlatformLayout.screenPadding)
                SimilarRow(title: TitleCleaner.clean(MediaTitle.parse(series.name).title).title, year: currentSeries.year, isSeries: true, excludeID: series.id)
                    .padding(.horizontal, PlatformLayout.screenPadding)
                    .padding(.bottom, 40)
            }
        }
        .sidePanel(isPresented: $showRematch) {
            TmdbRematchView(isSeries: true, initialQuery: TitleCleaner.clean(MediaTitle.parse(series.name).title).title, onClose: { showRematch = false }) {
                store.applyTmdb($0, seriesID: series.id)
            }
        }
        .background {
            ZStack {
                Brand.background
                if let art = ImageURL.clean(currentSeries.backdropURL) ?? ImageURL.clean(currentSeries.posterURL) {
                    PosterImage(urlString: art, aspect: 16 / 9, corner: 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .opacity(0.85)
                }
                LinearGradient(colors: [.black.opacity(0.1), Brand.background.opacity(0.94)], startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [Brand.background.opacity(0.8), .clear], startPoint: .leading, endPoint: .center)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(series.name)
        .tvHideNavigationBar()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(tvOS)
        .focusScope(defaultFocus)
        #endif
        .onChange(of: focus) { _, new in if let new { lastFocus = new } }
        .onChange(of: showRematch) { _, open in
            if !open, let target = lastFocus { DispatchQueue.main.async { focus = target } }
        }
        .onAppear {
            if let target = lastFocus { DispatchQueue.main.async { focus = target } }
        }
        .task {
            async let enrichment: () = store.enrichSeries(series)
            async let episodesLoad: () = load()
            _ = await (enrichment, episodesLoad)
        }
    }

    /// Wie Android (SeriesDetailScreen): Titel, Meta-Zeile und Beschreibung links über dem Backdrop.
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.frame(height: PlatformLayout.isTV ? 150 : 60)
            TitleLogo(name: series.name, searchTitle: TitleCleaner.clean(MediaTitle.parse(series.name).title).title, year: currentSeries.year,
                      isSeries: true, textSize: PlatformLayout.isTV ? 50 : 30)
            HStack(spacing: 14) {
                if let year = currentSeries.year { Text(year) }
                if !seasons.isEmpty { Text("\(seasons.count) Staffel\(seasons.count == 1 ? "" : "n")") }
                if let rating = currentSeries.rating, rating > 0 { RatingRing(rating: rating) }
                BadgeRow(badges: series.badges)
            }
            .font(.subheadline).foregroundStyle(Color.dimText)
            if let plot = currentSeries.plot, !plot.isEmpty {
                ExpandableText(text: plot)
            }
        }
        .frame(maxWidth: PlatformLayout.isTV ? 1000 : .infinity, alignment: .leading)
        .padding(.horizontal, PlatformLayout.screenPadding)
    }

    private var seasons: [Int] {
        Array(Set(episodes.map(\.season))).sorted()
    }

    @ViewBuilder
    private var seasonPicker: some View {
        if seasons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(seasons, id: \.self) { season in
                        Button("Staffel \(season)") { selectedSeason = season }
                            #if os(tvOS)
                            .buttonStyle(GlassPillButtonStyle(selected: (selectedSeason ?? seasons.first) == season))
                            .fixedSize()
                            #else
                            .detailSecondaryButton()
                            .tint((selectedSeason ?? seasons.first) == season ? accent.primary : .gray)
                            #endif
                    }
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
            }
            .scrollClipDisabled()
        }
    }

    private var episodeList: some View {
        let selected = selectedSeason ?? seasons.first ?? 1
        let rows = episodes.filter { $0.season == selected }
        #if os(tvOS)
        // Streaming-Stil: jede Folge als Zeile mit Vorschaubild links, Text rechts.
        return LazyVStack(spacing: 16) {
            ForEach(rows) { episode in
                EpisodeRow(episode: episode) { play(episode) }
            }
        }
        .padding(.horizontal, PlatformLayout.screenPadding)
        #else
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 24, alignment: .top)], spacing: 24) {
            ForEach(rows) { episode in
                EpisodeRow(episode: episode) { play(episode) }
            }
        }
        .padding(.horizontal, PlatformLayout.screenPadding)
        #endif
    }

    private func continueLabel(_ episode: Episode) -> String {
        let saved = store.progress[PlaybackProgress.episodeKey(episode.id)]
        if let saved, !saved.watched, saved.position > 30 { return "Weiterschauen · \(episode.code) bei \(saved.position.clockText)" }
        // „Weiterschauen“ nur, wenn die Serie schon angefangen wurde; sonst ist es der erste Start.
        let started = episodes.contains { e in
            guard let p = store.progress[PlaybackProgress.episodeKey(e.id)] else { return false }
            return p.watched || p.fraction > 0.03
        }
        return started ? "Weiterschauen · \(episode.code)" : "Abspielen · \(episode.code)"
    }

    private var nextEpisode: Episode? {
        let unfinished = episodes.filter { episode in
            guard let progress = store.progress[PlaybackProgress.episodeKey(episode.id)] else { return false }
            return progress.fraction > 0.03 && progress.fraction < 0.95
        }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        if let current = unfinished.first { return current }
        let watched = episodes.filter { store.progress[PlaybackProgress.episodeKey($0.id)]?.watched == true }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
            .last
        guard let watched else { return episodes.first }
        return episodes.first { ($0.season, $0.episode) > (watched.season, watched.episode) } ?? episodes.first
    }

    private func load() async {
        guard episodes.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            episodes = try await store.loadEpisodes(for: series)
            selectedSeason = seasons.first
        } catch {
            errorMessage = UserMessage.text(error, "Die Folgen konnten nicht geladen werden")
        }
    }

    private func play(_ episode: Episode) {
        player.play(store.playbackItem(for: episode))
    }
}

struct EpisodeRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    let episode: Episode
    let action: () -> Void
    private var progress: PlaybackProgress? { store.progress[PlaybackProgress.episodeKey(episode.id)] }

    var body: some View {
        #if os(tvOS)
        Button(action: action) {
            HStack(alignment: .center, spacing: 24) {
                ZStack(alignment: .bottomLeading) {
                    PosterImage(urlString: episode.imageURL, aspect: 16/9, corner: 14, title: episode.title)
                    if let progress, progress.fraction > 0 {
                        ProgressBar(fraction: progress.fraction).frame(height: 4).padding(8)
                    }
                }
                .frame(width: 300)
                .overlay(alignment: .topTrailing) {
                    if progress?.watched == true {
                        Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                            .padding(8).accessibilityLabel("Gesehen")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(episode.code).font(.tvSmall.weight(.semibold)).foregroundStyle(accent.primary)
                    Text(episode.title).font(.headline).lineLimit(1)
                    Text(episode.plot ?? " ").font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        }
        .buttonStyle(GuevenCardButtonStyle())
        #else
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    PosterImage(urlString: episode.imageURL, aspect: 16/9, corner: 18, title: episode.title)
                    if let progress, progress.fraction > 0 {
                        ProgressBar(fraction: progress.fraction).frame(height: 4).padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if progress?.watched == true {
                        Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                            .padding(8).accessibilityLabel("Gesehen")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(episode.code).font(.tvSmall.weight(.semibold)).foregroundStyle(accent.primary)
                    Text(episode.title).font(.headline).lineLimit(1)
                    Text(episode.plot ?? " ").font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
            }
            .padding(10)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        }
        .buttonStyle(GuevenCardButtonStyle())
        #endif
    }
}
