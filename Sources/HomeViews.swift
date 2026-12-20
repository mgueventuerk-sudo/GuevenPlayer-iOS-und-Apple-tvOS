import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.guevenReduceEffects) private var reduceEffects
    @EnvironmentObject private var player: PlaybackManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PlatformLayout.isTV ? 28 : 24) {
                #if os(tvOS)
                HStack {
                    Text("Start").font(.largeTitle.weight(.bold))
                    Spacer()
                    AccountSwitcher()
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
                #endif
                hero
                if store.isImporting {
                    HStack {
                        ProgressView()
                        Text(store.importMessage).font(.subheadline)
                    }
                    .padding(.horizontal, PlatformLayout.screenPadding)
                }
                // Reihenfolge wie Android (StreamingHomeScreen): Jetzt live → Heute Abend → Weiterschauen → TMDB → Bibliothek → Meine Liste.
                if !store.visibleChannels.isEmpty {
                    SectionHeader(title: "Jetzt live")
                    channelsRow(liveNow.isEmpty ? Array(store.visibleChannels.prefix(18)) : liveNow)
                        .staggeredReveal(index: 1)
                }
                if !tonight.isEmpty {
                    SectionHeader(title: "Heute Abend für dich")
                    tonightRow
                        .staggeredReveal(index: 2)
                }
                if !store.continueWatching.isEmpty {
                    SectionHeader(title: "Weiterschauen")
                    continueRow
                        .staggeredReveal(index: 3)
                }
                tmdbRow("Neueste Filme", "movie.newest")
                tmdbRow("Top-bewertete Filme", "movie.topRated")
                tmdbRow("Neueste Serien", "tv.newest")
                tmdbRow("Top-bewertete Serien", "tv.topRated")
                if !store.visibleMovies.isEmpty {
                    SectionHeader(title: "Filme aus deiner Bibliothek")
                    moviesRow(Array(store.visibleMovies.prefix(18)))
                }
                if !store.visibleSeries.isEmpty {
                    SectionHeader(title: "Serien aus deiner Bibliothek")
                    seriesRow(Array(store.visibleSeries.prefix(18)))
                }
                if !favoriteMovies.isEmpty {
                    SectionHeader(title: "Meine Liste · Filme")
                    moviesRow(favoriteMovies)
                }
                if !favoriteSeries.isEmpty {
                    SectionHeader(title: "Meine Liste · Serien")
                    seriesRow(favoriteSeries)
                }
                if !favoriteChannels.isEmpty {
                    SectionHeader(title: "Lieblingssender")
                    channelsRow(favoriteChannels)
                }
            }
            .padding(.vertical)
        }
        .task(id: "\(store.epgPrograms.count)-\(store.visibleChannels.count)") {
            // Nicht im body: Der EPG-Abgleich über alle Sender ist teuer.
            tonight = AppLog.shared.timed("Home: Heute Abend") { store.tonightPicks() }
            await Task.yield()   // Fokus/Rendering zwischen den zwei schweren Läufen bedienen
            liveNow = AppLog.shared.timed("Home: Jetzt live") { store.liveNowChannels() }
        }
        .task(id: "\(store.progress.count)-\(store.visibleMovies.count)-\(store.visibleSeries.count)-\(store.visibleChannels.count)") {
            featured = AppLog.shared.timed("Home: Hervorgehoben") { pickFeatured() }
        }
        .task(id: store.visibleMovies.count + store.visibleSeries.count) {
            AppLog.shared.log("Start", "Home: TMDB-Reihen laden")
            let rows = await store.tmdbHomeRows()
            AppLog.shared.log("Ende", "Home: TMDB-Reihen (\(rows.values.reduce(0) { $0 + $1.count }) Einträge)")
            tmdbRows = rows
            // Der Abgleich mit der Bibliothek ist teuer (Titel zerlegen): einmal abseits des Hauptthreads, nicht in jedem body.
            let recs = Array(rows.values.joined())
            let movies = store.visibleMovies, series = store.visibleSeries
            let found = await Task.detached(priority: .utility) { TmdbCatalog.matches(recs, movies: movies, series: series) }.value
            if !Task.isCancelled { tmdbCopies = found }
        }
        .navigationTitle("Start")
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AccountSwitcher() } }
        #endif
        .overlay {
            if store.accounts.isEmpty {
                EmptyState(icon: "tv.badge.wifi", title: "Willkommen bei GuevenPlayer", message: "Richte zuerst einen Xtream- oder M3U-Zugang ein.")
            } else if store.loadFailure != nil && store.channels.isEmpty {
                EmptyState(icon: "wifi.exclamationmark", title: "Laden fehlgeschlagen", message: "Die Mediathek konnte nicht geladen werden.",
                           actionTitle: "Erneut laden") { Task { await store.refreshActiveAccount() } }
            }
        }
    }

    @State private var tonight: [(channel: Channel, title: String, start: Date)] = []
    @State private var liveNow: [Channel] = []
    @State private var tmdbRows: [String: [TmdbRecommendation]] = [:]
    @State private var tmdbCopies: [String: TmdbCatalog.Copy] = [:]

    @ViewBuilder
    private func tmdbRow(_ title: String, _ key: String) -> some View {
        if let rows = tmdbRows[key], !rows.isEmpty {
            SectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PlatformLayout.cardGap) {
                    ForEach(rows) { rec in tmdbCard(rec) }
                }
                .padding(.horizontal, PlatformLayout.screenPadding)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder
    private func tmdbCard(_ rec: TmdbRecommendation) -> some View {
        let copy = tmdbCopies[rec.id]
        let label = VStack(alignment: .leading, spacing: 6) {
            PosterImage(urlString: rec.posterURL).frame(width: PlatformLayout.posterWidth)
                .opacity(copy == nil ? 0.55 : 1)
            Text(rec.title).font(.tvSmall).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
            Text(copy == nil ? "Nicht im Zugang" : (copy?.approximate == true ? "Ähnlicher Titel im Zugang" : "Im Zugang"))
                .font(.tvTiny).foregroundStyle(copy == nil ? .secondary : Color.green)
        }
        if let movie = copy?.movie {
            Button { playMovie(movie) } label: { label }.buttonStyle(GuevenCardButtonStyle())
        } else if let show = copy?.series {
            NavigationLink { SeriesDetailView(series: show) } label: { label }.buttonStyle(GuevenCardButtonStyle())
        } else {
            label
        }
    }

    private var tonightRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PlatformLayout.cardGap) {
                ForEach(tonight, id: \.channel.id) { pick in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pick.start.formatted(date: .omitted, time: .shortened)).font(.tvSmall.weight(.bold)).foregroundStyle(accent.primary)
                        ChannelCard(channel: pick.channel) { playChannel(pick.channel) }
                        Text(pick.title).font(.tvSmall).lineLimit(2).foregroundStyle(Color.dimText)
                    }
                    .frame(width: PlatformLayout.channelCardWidth, alignment: .leading)
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
        }
        .scrollClipDisabled()
    }

    private enum Featured {
        case movie(Movie, resume: TimeInterval)
        case series(Series)
        case channel(Channel)
    }

    @State private var featured: Featured?

    /// Wie Android: zuerst Weiterschauen (Film, dann Serie), dann Bibliothek, dann ein Sender.
    private func pickFeatured() -> Featured? {
        let continuing = store.continueWatching
        for item in continuing where item.key.hasPrefix("movie:") {
            if let movie = store.movies.first(where: { PlaybackProgress.movieKey($0.id) == item.key }) {
                return .movie(movie, resume: item.progress.position)
            }
        }
        for item in continuing where item.key.hasPrefix("episode:") {
            if let episode = store.episodes.first(where: { PlaybackProgress.episodeKey($0.id) == item.key }),
               let show = store.series.first(where: { $0.id == episode.seriesID }) {
                return .series(show)
            }
        }
        if let movie = store.visibleMovies.first(where: { $0.backdropURL != nil }) ?? store.visibleMovies.first { return .movie(movie, resume: 0) }
        if let show = store.visibleSeries.first { return .series(show) }
        if let channel = store.visibleChannels.first { return .channel(channel) }
        return nil
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Brand.panel, Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url = heroImage {
                PosterImage(urlString: url, aspect: 16 / 9, corner: 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.72), .black.opacity(0.96)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: PlatformLayout.isTV ? 20 : 10) {
                Text("Für dich").font(.headline.weight(.semibold)).foregroundStyle(accent.primary)
                heroTexts
                heroButtons
            }
            .padding(PlatformLayout.isTV ? 68 : 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: PlatformLayout.heroHeight + 80)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .specularEdge(in: RoundedRectangle(cornerRadius: 24, style: .continuous), intensity: 0.8)
        .background { AmbientGlow(urlString: heroImage).padding(-90) }
        .padding(.horizontal, PlatformLayout.screenPadding)
        .staggeredReveal(index: 0)
    }

    private var heroImage: String? {
        switch featured {
        case .movie(let m, _): return m.backdropURL ?? m.posterURL
        case .series(let s): return s.backdropURL ?? s.posterURL
        default: return nil
        }
    }

    @ViewBuilder
    private var heroTexts: some View {
        switch featured {
        case .movie(let m, _):
            heroText(m.name, subtitle: [m.year, m.rating.map { String(format: "★ %.1f", $0) }].compactMap { $0 }.joined(separator: " · "), body: m.plot)
        case .series(let s):
            heroText(s.name, subtitle: [s.year, s.rating.map { String(format: "★ %.1f", $0) }].compactMap { $0 }.joined(separator: " · "), body: s.plot)
        case .channel(let c):
            heroText(c.name, subtitle: nil, body: store.nowNext(for: c).now?.title)
        case nil:
            if store.isImporting {
                heroText("Deine Startseite", subtitle: nil, body: "Inhalte werden geladen …")
            } else if store.accounts.isEmpty {
                heroText("Deine Startseite", subtitle: nil, body: "Füge einen Zugang hinzu, damit hier Filme, Serien und Live-Sender erscheinen.")
            } else {
                heroText("Dein nächster Lieblingsinhalt", subtitle: nil, body: "Sobald deine Bibliothek Inhalte enthält, findest du sie hier.")
            }
        }
    }

    private func heroText(_ title: String, subtitle: String?, body: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.subheadline.weight(.semibold)).foregroundStyle(accent.primary) }
            Text(title)
                .font(.guevenDisplay(PlatformLayout.isTV ? 54 : 30, relativeTo: .largeTitle))
                .lineLimit(2)
            if let body, !body.isEmpty {
                Text(body).font(PlatformLayout.isTV ? .system(size: 28) : .subheadline).foregroundStyle(Color.dimText).lineLimit(3)
            }
        }
        .frame(maxWidth: 900, alignment: .leading)
    }

    @ViewBuilder
    private var heroButtons: some View {
        HStack(spacing: 14) {
            switch featured {
            case .movie(let m, let resume):
                Button { playMovie(m, position: resume > 1 ? resume : nil) } label: { Label("Abspielen", systemImage: "play.fill") }
                NavigationLink { MovieDetailView(movie: m) } label: { Label("Mehr Infos", systemImage: "info.circle") }
                Button { store.toggleFavorite(movie: m); featured = pickFeatured() } label: {
                    Label(m.favorite ? "Entfernen" : "Zur Liste", systemImage: m.favorite ? "heart.fill" : "heart")
                }
            case .series(let s):
                NavigationLink { SeriesDetailView(series: s) } label: { Label("Folge wählen", systemImage: "play.fill") }
                Button { store.toggleFavorite(series: s); featured = pickFeatured() } label: {
                    Label(s.favorite ? "Entfernen" : "Zur Liste", systemImage: s.favorite ? "heart.fill" : "heart")
                }
            case .channel(let c):
                Button { playChannel(c) } label: { Label("Live ansehen", systemImage: "play.fill") }
            case nil:
                EmptyView()
            }
        }
        #if os(tvOS)
        .buttonStyle(TVInlineActionButtonStyle())
        #else
        .buttonStyle(.bordered)
        #endif
    }

    private func singularLabel(_ value: Int, _ label: String) -> String {
        guard value == 1 else { return label }
        if label == "Filme" { return "Film" }
        if label == "Serien" { return "Serie" }
        return label
    }

    private func stat(icon: String, value: Int, label: String) -> some View {
        Label("\(value) \(singularLabel(value, label))", systemImage: icon)
            .font(.tvSmall.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(reduceEffects ? AnyShapeStyle(Brand.panel) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
    }

    private var continueRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(store.continueWatching.prefix(12), id: \.key) { item in
                    continueCard(key: item.key, progress: item.progress)
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private func continueCard(key: String, progress: PlaybackProgress) -> some View {
        if key.hasPrefix("movie:"), let movie = store.movies.first(where: { PlaybackProgress.movieKey($0.id) == key }) {
            Button {
                playMovie(movie, position: progress.position)
            } label: {
                VStack(alignment: .leading) {
                    PosterImage(urlString: movie.posterURL).frame(width: PlatformLayout.posterWidth)
                    ProgressBar(fraction: progress.fraction)
                    Text(movie.name).font(.tvSmall).lineLimit(1)
                }
                .frame(width: PlatformLayout.posterWidth)
            }
            .buttonStyle(GuevenCardButtonStyle())
        } else if key.hasPrefix("episode:"), let episode = store.episodes.first(where: { PlaybackProgress.episodeKey($0.id) == key }) {
            Button {
                playEpisode(episode, position: progress.position)
            } label: {
                VStack(alignment: .leading) {
                    PosterImage(urlString: episode.imageURL, aspect: 16/9).frame(width: PlatformLayout.episodeCardWidth)
                    ProgressBar(fraction: progress.fraction)
                    Text("\(episode.code) · \(episode.title)").font(.tvSmall).lineLimit(1)
                }
                .frame(width: PlatformLayout.episodeCardWidth)
            }
            .buttonStyle(GuevenCardButtonStyle())
        }
    }

    private var favoriteChannels: [Channel] {
        store.orderedFavorites(store.visibleChannels.filter(\.favorite))
    }

    private var favoriteMovies: [Movie] {
        store.orderedFavorites(store.visibleMovies.filter(\.favorite))
    }

    private var favoriteSeries: [Series] {
        store.orderedFavorites(store.visibleSeries.filter(\.favorite))
    }

    private func channelsRow(_ rows: [Channel]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PlatformLayout.cardGap) {
                ForEach(rows) { channel in
                    ChannelCard(channel: channel) {
                        playChannel(channel)
                    }
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
        }
        .scrollClipDisabled()
    }

    private func moviesRow(_ rows: [Movie]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PlatformLayout.cardGap) {
                ForEach(rows) { movie in
                    Button { playMovie(movie) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PosterImage(urlString: movie.posterURL).frame(width: PlatformLayout.posterWidth)
                            Text(movie.name).font(.tvSmall).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
                            BadgeRow(badges: movie.badges)
                        }
                    }
                    .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
        }
        .scrollClipDisabled()
    }

    private func seriesRow(_ rows: [Series]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PlatformLayout.cardGap) {
                ForEach(rows) { show in
                    NavigationLink {
                        SeriesDetailView(series: show)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PosterImage(urlString: show.posterURL).frame(width: PlatformLayout.posterWidth)
                            Text(show.name).font(.tvSmall).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
                            BadgeRow(badges: show.badges)
                        }
                    }
                    .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
        }
        .scrollClipDisabled()
    }

    private func playChannel(_ channel: Channel) {
        player.playLive(channel, store: store)
    }

    private func playMovie(_ movie: Movie, position: TimeInterval? = nil) {
        let saved = store.progress[PlaybackProgress.movieKey(movie.id)]
        var item = store.playbackItem(for: movie)
        item.startPosition = position ?? saved?.position ?? 0
        player.play(item)
    }

    private func playEpisode(_ episode: Episode, position: TimeInterval? = nil) {
        let saved = store.progress[PlaybackProgress.episodeKey(episode.id)]
        var item = store.playbackItem(for: episode)
        item.startPosition = position ?? saved?.position ?? 0
        player.play(item)
    }
}

struct ChannelCard: View {
    @EnvironmentObject private var store: AppStore
    let channel: Channel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    LogoImage(urlString: channel.logoURL, size: PlatformLayout.isTV ? 74 : 52)
                    Spacer()
                    if channel.favorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
                }
                Text(channel.name)
                    .font(PlatformLayout.isTV ? .headline.weight(.bold) : .subheadline.weight(.semibold))
                    .lineLimit(1)
                if let now = store.nowNext(for: channel).now {
                    Text(now.title)
                        .font(PlatformLayout.isTV ? .subheadline : .caption2)
                        .foregroundStyle(Color.dimText)
                        .lineLimit(1)
                } else {
                    Text(store.categoryName(for: channel.categoryID))
                        .font(PlatformLayout.isTV ? .subheadline : .caption2)
                        .foregroundStyle(Color.dimText)
                        .lineLimit(1)
                }
                BadgeRow(badges: channel.qualityBadges)
            }
            .padding(PlatformLayout.isTV ? 14 : 10)
            .frame(width: PlatformLayout.channelCardWidth, height: PlatformLayout.channelCardHeight, alignment: .topLeading)
            .background(
                LinearGradient(colors: [Brand.panelLight.opacity(0.82), Brand.panel], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: PlatformLayout.isTV ? 24 : 16, style: .continuous)
            )
            .specularEdge(in: RoundedRectangle(cornerRadius: PlatformLayout.isTV ? 24 : 16, style: .continuous), intensity: 0.6)
        }
        .buttonStyle(GuevenCardButtonStyle())
        .contextMenu {
            Button(channel.favorite ? "Favorit entfernen" : "Als Favorit markieren") {
                store.toggleFavorite(channel: channel)
            }
        }
    }
}
