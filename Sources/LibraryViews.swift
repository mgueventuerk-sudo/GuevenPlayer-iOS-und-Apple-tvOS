import SwiftUI

struct MoviesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let columns = [GridItem(.adaptive(minimum: 120), spacing: 14)]

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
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
                    VStack(spacing: 0) {
                        CategoryChips(categories: store.movieCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly)
                        movieGrid
                    }
                }
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
    }

    private var movieGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(filtered) { movie in
                    NavigationLink { MovieDetailView(movie: movie) } label: { MovieCard(movie: movie) }
                        .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding()
        }
        .task(id: filtered.prefix(24).map(\.id)) {
            guard store.settings.preloadImages else { return }
            await ImageCache.shared.prefetch(filtered.prefix(24).compactMap(\.posterURL), maxPixelSize: 500)
        }
        .searchable(text: $searchText, prompt: "Filme suchen")
        .navigationTitle(selectedCategoryName)
        .overlay {
            if filtered.isEmpty { EmptyState(icon: "film", title: "Keine Filme", message: "Aktualisiere den Zugang oder wähle eine andere Kategorie.") }
        }
    }

    private var selectedCategoryName: String {
        if favoritesOnly { return "Lieblingsfilme" }
        return store.categories.first(where: { $0.id == selectedCategoryID })?.name ?? "Filme"
    }

    private var filtered: [Movie] {
        guard store.activeAccount != nil else { return [] }
        var rows = store.visibleMovies
        if favoritesOnly { rows = rows.filter(\.favorite) }
        if let selectedCategoryID { rows = rows.filter { $0.categoryID == selectedCategoryID } }
        if !searchText.isEmpty {
            let q = searchText.normalizedSearchText
            rows = rows.filter { $0.name.normalizedSearchText.contains(q) }
        }
        return rows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct MovieCard: View {
    @EnvironmentObject private var store: AppStore
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomLeading) {
                PosterImage(urlString: movie.posterURL)
                if let progress = store.progress[PlaybackProgress.movieKey(movie.id)], progress.fraction > 0 {
                    ProgressBar(fraction: progress.fraction).padding(5)
                }
            }
            Text(movie.name).font(.caption.weight(.semibold)).lineLimit(2)
            HStack {
                if let year = movie.year { Text(year).font(.caption2).foregroundStyle(.secondary) }
                if let rating = movie.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill").font(.caption2).foregroundStyle(.yellow) }
            }
            BadgeRow(badges: movie.badges)
        }
    }
}

struct MovieDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @EnvironmentObject private var player: PlaybackManager
    let movie: Movie

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ZStack(alignment: .bottomLeading) {
                    PosterImage(urlString: movie.backdropURL ?? movie.posterURL, aspect: 16/9, corner: 0)
                        .frame(maxWidth: .infinity)
                        .opacity(0.8)
                    LinearGradient(colors: [.clear, Brand.background], startPoint: .top, endPoint: .bottom)
                    HStack(alignment: .bottom, spacing: 18) {
                        PosterImage(urlString: movie.posterURL).frame(width: 132)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(movie.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                            HStack {
                                if let year = movie.year { Text(year) }
                                if let rating = movie.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow) }
                                if let duration = movie.durationSec { Text("\(duration / 60) Min.") }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            BadgeRow(badges: movie.badges)
                        }
                    }
                    .padding()
                }
                HStack(spacing: 12) {
                    Button { play() } label: {
                        Label("Abspielen", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent.primary)
                    .foregroundStyle(.black)
                    Button(movie.favorite ? "Favorit entfernen" : "Favorit") { store.toggleFavorite(movie: movie) }
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal)
                if let progress = store.progress[PlaybackProgress.movieKey(movie.id)], progress.fraction > 0.02 {
                    VStack(alignment: .leading) {
                        Text("Fortschritt: \(Int(progress.fraction * 100)) %")
                            .font(.caption)
                        ProgressBar(fraction: progress.fraction)
                    }
                    .padding(.horizontal)
                }
                if let plot = movie.plot, !plot.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Handlung").font(.title3.weight(.bold))
                        Text(plot).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                }
            }
        }
        .navigationTitle(movie.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await store.enrichMovie(movie) }
    }

    private func play() {
        let key = PlaybackProgress.movieKey(movie.id)
        player.play(PlaybackItem(
            id: movie.id,
            title: movie.name,
            subtitle: movie.year,
            streamURL: movie.streamURL,
            accountID: movie.accountID,
            contentKey: key,
            startPosition: store.progress[key]?.position ?? 0
        ))
    }
}

struct SeriesView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private let columns = [GridItem(.adaptive(minimum: 120), spacing: 14)]

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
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
                VStack(spacing: 0) {
                    CategoryChips(categories: store.seriesCategories, selectedID: $selectedCategoryID, favoritesOnly: $favoritesOnly)
                    seriesGrid
                }
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
    }

    private var seriesGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(filtered) { show in
                    NavigationLink { SeriesDetailView(series: show) } label: { SeriesCard(series: show) }
                        .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding()
        }
        .task(id: filtered.prefix(24).map(\.id)) {
            guard store.settings.preloadImages else { return }
            await ImageCache.shared.prefetch(filtered.prefix(24).compactMap(\.posterURL), maxPixelSize: 500)
        }
        .searchable(text: $searchText, prompt: "Serien suchen")
        .navigationTitle(selectedCategoryName)
        .overlay {
            if filtered.isEmpty { EmptyState(icon: "tv.inset.filled", title: "Keine Serien", message: "Aktualisiere den Zugang oder wähle eine andere Kategorie.") }
        }
    }

    private var selectedCategoryName: String {
        if favoritesOnly { return "Lieblingsserien" }
        return store.categories.first(where: { $0.id == selectedCategoryID })?.name ?? "Serien"
    }

    private var filtered: [Series] {
        guard store.activeAccount != nil else { return [] }
        var rows = store.visibleSeries
        if favoritesOnly { rows = rows.filter(\.favorite) }
        if let selectedCategoryID { rows = rows.filter { $0.categoryID == selectedCategoryID } }
        if !searchText.isEmpty {
            let q = searchText.normalizedSearchText
            rows = rows.filter { $0.name.normalizedSearchText.contains(q) }
        }
        return rows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct SeriesCard: View {
    let series: Series
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PosterImage(urlString: series.posterURL)
            Text(series.name).font(.caption.weight(.semibold)).lineLimit(2)
            HStack {
                if let year = series.year { Text(year).font(.caption2).foregroundStyle(.secondary) }
                if let rating = series.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill").font(.caption2).foregroundStyle(.yellow) }
            }
            BadgeRow(badges: series.badges)
        }
    }
}

struct SeriesDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @EnvironmentObject private var player: PlaybackManager
    let series: Series
    @State private var episodes: [Episode] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedSeason: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                HStack(spacing: 12) {
                    if let first = nextEpisode ?? episodes.first {
                        Button { play(first) } label: {
                            Label(nextEpisode == nil ? "Abspielen" : "Weiterschauen", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent.primary)
                        .foregroundStyle(.black)
                    }
                    Button(series.favorite ? "Favorit entfernen" : "Favorit") { store.toggleFavorite(series: series) }
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal)
                if let plot = series.plot, !plot.isEmpty {
                    Text(plot).foregroundStyle(.secondary).padding(.horizontal)
                }
                if isLoading {
                    HStack { ProgressView(); Text("Folgen werden geladen…") }.padding(.horizontal)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red).padding(.horizontal) }
                seasonPicker
                episodeList
            }
        }
        .navigationTitle(series.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            async let enrichment: () = store.enrichSeries(series)
            async let episodesLoad: () = load()
            _ = await (enrichment, episodesLoad)
        }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            PosterImage(urlString: series.backdropURL ?? series.posterURL, aspect: 16/9, corner: 0).opacity(0.8)
            LinearGradient(colors: [.clear, Brand.background], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 18) {
                PosterImage(urlString: series.posterURL).frame(width: 132)
                VStack(alignment: .leading, spacing: 8) {
                    Text(series.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                    HStack {
                        if let year = series.year { Text(year) }
                        if let rating = series.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow) }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    BadgeRow(badges: series.badges)
                }
            }
            .padding()
        }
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
                            .buttonStyle(.bordered)
                            .tint((selectedSeason ?? seasons.first) == season ? accent.primary : .gray)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var episodeList: some View {
        let selected = selectedSeason ?? seasons.first ?? 1
        let rows = episodes.filter { $0.season == selected }
        return LazyVStack(spacing: 12) {
            ForEach(rows) { episode in
                EpisodeRow(episode: episode) { play(episode) }
            }
        }
        .padding(.horizontal)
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
            errorMessage = error.localizedDescription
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

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomLeading) {
                    PosterImage(urlString: episode.imageURL, aspect: 16/9).frame(width: 140)
                    if let progress = store.progress[PlaybackProgress.episodeKey(episode.id)], progress.fraction > 0 {
                        ProgressBar(fraction: progress.fraction).padding(4)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(episode.code) · \(episode.title)").font(.headline).lineLimit(2)
                    if let plot = episode.plot {
                        Text(plot).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    if let duration = episode.durationSec {
                        Text("\(duration / 60) Minuten").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(accent.primary)
            }
            .padding(8)
            .background(Brand.panel, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(GuevenCardButtonStyle())
    }
}
