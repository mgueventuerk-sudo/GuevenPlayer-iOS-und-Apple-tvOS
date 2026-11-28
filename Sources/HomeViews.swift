import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.guevenReduceEffects) private var reduceEffects
    @EnvironmentObject private var player: PlaybackManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if store.isImporting {
                    HStack {
                        ProgressView()
                        Text(store.importMessage).font(.subheadline)
                    }
                    .padding(.horizontal)
                }
                if !store.continueWatching.isEmpty {
                    SectionHeader(title: "Weiterschauen")
                    continueRow
                }
                if !favoriteChannels.isEmpty {
                    SectionHeader(title: "Lieblingssender")
                    channelsRow(favoriteChannels)
                }
                if !tonight.isEmpty {
                    SectionHeader(title: "Heute Abend für dich")
                    tonightRow
                }
                if !store.visibleChannels.isEmpty {
                    SectionHeader(title: "Jetzt live")
                    channelsRow(liveNow.isEmpty ? Array(store.visibleChannels.prefix(18)) : liveNow)
                }
                if !favoriteMovies.isEmpty {
                    SectionHeader(title: "Lieblingsfilme")
                    moviesRow(favoriteMovies)
                }
                tmdbRow("Neue Filme (TMDB)", "movie.newest")
                tmdbRow("Bestbewertete Filme (TMDB)", "movie.topRated")
                tmdbRow("Neue Serien (TMDB)", "tv.newest")
                tmdbRow("Bestbewertete Serien (TMDB)", "tv.topRated")
                if !store.visibleMovies.isEmpty {
                    SectionHeader(title: "Filme")
                    moviesRow(Array(store.visibleMovies.prefix(18)))
                }
                if !store.visibleSeries.isEmpty {
                    SectionHeader(title: "Serien")
                    seriesRow(Array(store.visibleSeries.prefix(18)))
                }
            }
            .padding(.vertical)
        }
        .task(id: "\(store.epgPrograms.count)-\(store.visibleChannels.count)") {
            // Nicht im body: Der EPG-Abgleich über alle Sender ist teuer.
            tonight = store.tonightPicks()
            liveNow = store.liveNowChannels()
        }
        .task(id: store.visibleMovies.count + store.visibleSeries.count) {
            tmdbRows = await store.tmdbHomeRows()
        }
        .navigationTitle("Start")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AccountSwitcher() } }
        .overlay {
            if store.accounts.isEmpty {
                EmptyState(icon: "tv.badge.wifi", title: "Willkommen bei GuevenPlayer", message: "Richte zuerst einen Xtream- oder M3U-Zugang ein.")
            }
        }
    }

    @State private var tonight: [(channel: Channel, title: String, start: Date)] = []
    @State private var liveNow: [Channel] = []
    @State private var tmdbRows: [String: [TmdbRecommendation]] = [:]

    @ViewBuilder
    private func tmdbRow(_ title: String, _ key: String) -> some View {
        if let rows = tmdbRows[key], !rows.isEmpty {
            SectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(rows) { rec in tmdbCard(rec) }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private func tmdbCard(_ rec: TmdbRecommendation) -> some View {
        let copy = TmdbCatalog.copy(of: rec, movies: store.visibleMovies, series: store.visibleSeries)
        let label = VStack(alignment: .leading, spacing: 6) {
            PosterImage(urlString: rec.posterURL).frame(width: PlatformLayout.posterWidth)
                .opacity(copy == nil ? 0.55 : 1)
            Text(rec.title).font(.caption).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
            Text(copy == nil ? "Nicht im Zugang" : (copy?.approximate == true ? "Ähnlicher Titel im Zugang" : "Im Zugang"))
                .font(.caption2).foregroundStyle(copy == nil ? .secondary : Color.green)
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
            HStack(spacing: 12) {
                ForEach(tonight, id: \.channel.id) { pick in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pick.start.formatted(date: .omitted, time: .shortened)).font(.caption.weight(.bold)).foregroundStyle(accent.primary)
                        ChannelCard(channel: pick.channel) { playChannel(pick.channel) }
                        Text(pick.title).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                }
            }
            .padding(.horizontal)
        }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [accent.secondary.opacity(0.72), accent.primary.opacity(0.62), Brand.panel], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: PlatformLayout.heroHeight)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                Text("GuevenPlayer")
                    .font(PlatformLayout.posterWidth > 150 ? .guevenDisplay(58, relativeTo: .largeTitle) : .guevenDisplay(34, relativeTo: .largeTitle))
                Text("Live-TV, Filme, Serien und Sport – über alle Zugänge")
                    .font(PlatformLayout.posterWidth > 150 ? .title3 : .subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    stat(icon: "tv", value: store.visibleChannels.count, label: "Sender")
                    stat(icon: "film", value: store.visibleMovies.count, label: "Filme")
                    stat(icon: "tv.inset.filled", value: store.visibleSeries.count, label: "Serien")
                }
            }
            .padding(22)
        }
        .padding(.horizontal)
    }

    private func singularLabel(_ value: Int, _ label: String) -> String {
        guard value == 1 else { return label }
        if label == "Filme" { return "Film" }
        if label == "Serien" { return "Serie" }
        return label
    }

    private func stat(icon: String, value: Int, label: String) -> some View {
        Label("\(value) \(singularLabel(value, label))", systemImage: icon)
            .font(.caption.weight(.semibold))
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
            .padding(.horizontal)
        }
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
                    Text(movie.name).font(.caption).lineLimit(1)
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
                    Text("\(episode.code) · \(episode.title)").font(.caption).lineLimit(1)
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
        store.visibleMovies.filter(\.favorite)
    }

    private func channelsRow(_ rows: [Channel]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(rows) { channel in
                    ChannelCard(channel: channel) {
                        playChannel(channel)
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private func moviesRow(_ rows: [Movie]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(rows) { movie in
                    Button { playMovie(movie) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PosterImage(urlString: movie.posterURL).frame(width: PlatformLayout.posterWidth)
                            Text(movie.name).font(.caption).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
                            BadgeRow(badges: movie.badges)
                        }
                    }
                    .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding(.horizontal)
        }
    }

    private func seriesRow(_ rows: [Series]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(rows) { show in
                    NavigationLink {
                        SeriesDetailView(series: show)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PosterImage(urlString: show.posterURL).frame(width: PlatformLayout.posterWidth)
                            Text(show.name).font(.caption).lineLimit(2).frame(width: PlatformLayout.posterWidth, alignment: .leading)
                            BadgeRow(badges: show.badges)
                        }
                    }
                    .buttonStyle(GuevenCardButtonStyle())
                }
            }
            .padding(.horizontal)
        }
    }

    private func playChannel(_ channel: Channel) {
        store.markChannelWatched(channel)
        player.play(store.playbackItem(for: channel))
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
                    LogoImage(urlString: channel.logoURL, size: PlatformLayout.posterWidth > 150 ? 74 : 52)
                    Spacer()
                    if channel.favorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
                }
                Text(channel.name)
                    .font(PlatformLayout.posterWidth > 150 ? .headline.weight(.bold) : .subheadline.weight(.semibold))
                    .lineLimit(1)
                if let now = store.nowNext(for: channel).now {
                    Text(now.title)
                        .font(PlatformLayout.posterWidth > 150 ? .subheadline : .caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(store.categoryName(for: channel.categoryID))
                        .font(PlatformLayout.posterWidth > 150 ? .subheadline : .caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                BadgeRow(badges: channel.name.qualityBadges)
            }
            .padding(PlatformLayout.posterWidth > 150 ? 14 : 10)
            .frame(width: PlatformLayout.channelCardWidth, height: PlatformLayout.channelCardHeight, alignment: .topLeading)
            .background(
                LinearGradient(colors: [Brand.panelLight.opacity(0.82), Brand.panel], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: PlatformLayout.posterWidth > 150 ? 24 : 16, style: .continuous)
            )
        }
        .buttonStyle(GuevenCardButtonStyle())
        .contextMenu {
            Button(channel.favorite ? "Favorit entfernen" : "Als Favorit markieren") {
                store.toggleFavorite(channel: channel)
            }
        }
    }
}
