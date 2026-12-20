import Foundation

enum AccountType: String, Codable, CaseIterable, Identifiable, Sendable {
    case xtream
    case m3u
    var id: String { rawValue }
    var title: String { self == .xtream ? "Xtream Codes" : "M3U-Liste" }
}

enum ContentType: String, Codable, CaseIterable, Identifiable, Sendable {
    case live
    case movie
    case series
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: "Live-TV"
        case .movie: "Filme"
        case .series: "Serien"
        }
    }
}

struct PlaylistAccount: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var type: AccountType
    var serverURL: String = ""
    var username: String = ""
    var passwordKey: String = ""
    var m3uURL: String = ""
    var customEpgURL: String = ""
    var headerEpgURL: String = ""
    var lastUpdated: Date? = nil
    var allowInsecureHTTP: Bool = false
    var autoRefreshDays: Int = 0
    var epgShiftHours: Int = 0
    var countries: [String] = []
    var activeConnections: Int? = nil
    var maxConnections: Int? = nil
    var expiresAt: Date? = nil

    var credentialKey: String { "account.\(id.uuidString).password" }
    var displayHost: String {
        let raw = type == .xtream ? serverURL : m3uURL
        return URL(string: raw)?.host ?? raw.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }
}

struct MediaCategory: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var type: ContentType
    var accountID: UUID
    var locked: Bool = false
    var pinned: Bool = false
    var hidden: Bool = false
    /// Eigene Reihenfolge (Pfeile in „Kategorien verwalten“); nil = alphabetisch.
    var order: Int? = nil
    /// Nur bei „Alle Zugänge“ zusammengelegten Gruppen: die IDs der Mitglieder (nie gespeichert).
    var memberIDs: [String]? = nil
}

extension MediaCategory {
    /// Reihenfolge der Länder: Deutschsprachige zuerst, dann Türkei, übrige Länder A–Z, Gruppen ohne Land zuletzt.
    private static let countryPriority = ["DE": 0, "AT": 1, "CH": 2, "TR": 3]

    /// Feste Reihenfolge statt reiner A–Z: erst nach Land, innerhalb eines Landes nach Rubrik
    /// (Neuheiten, Vollprogramm, Nachrichten, Sport, Kinder … Erwachsene zuletzt), dann nach Name.
    private static func smartSorted(_ rows: [MediaCategory]) -> [MediaCategory] {
        struct Key { let bucket: Int; let country: String; let topic: Int; let name: String; let id: String }
        let keyed = rows.map { row -> (key: Key, row: MediaCategory) in
            let info = CategoryTopics.classify(row.type.rawValue, row.name)
            let bucket: Int
            if let country = info.country { bucket = countryPriority[country] ?? 10 } else { bucket = 20 }
            let label = info.country.map { CountryDetector.info($0).label } ?? ""
            let name = row.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return (Key(bucket: bucket, country: label.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil),
                        topic: CategoryTopics.displayRank(info.topic), name: name, id: row.id), row)
        }
        return keyed.sorted { a, b in
            if a.key.bucket != b.key.bucket { return a.key.bucket < b.key.bucket }
            if a.key.country != b.key.country { return a.key.country < b.key.country }
            if a.key.topic != b.key.topic { return a.key.topic < b.key.topic }
            if a.key.name != b.key.name { return a.key.name < b.key.name }
            return a.key.id < b.key.id
        }.map(\.row)
    }

    /// Favorit-Gruppen oben; darin und darunter erst die eigene Reihenfolge, dann die feste Land/Rubrik-Reihenfolge.
    static func displaySorted(_ rows: [MediaCategory]) -> [MediaCategory] {
        let byName = smartSorted(rows)
        func arranged(_ group: [MediaCategory]) -> [MediaCategory] {
            let custom = group.filter { $0.order != nil }.sorted { ($0.order ?? 0) < ($1.order ?? 0) }
            return custom + group.filter { $0.order == nil }
        }
        return arranged(byName.filter(\.pinned)) + arranged(byName.filter { !$0.pinned })
    }
}

struct Channel: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var accountID: UUID
    var name: String
    var originalName: String
    var logoURL: String?
    var streamURL: String
    var categoryID: String
    var epgKey: String
    var catchupDays: Int = 0
    var catchupType: String?
    var catchupSource: String?
    var headers: [String: String] = [:]
    var groupKey: String = ""
    var quality: String?
    var listPosition: Int = -1
    var favorite: Bool = false
    var lastWatchedAt: Date? = nil

    var hasArchive: Bool { catchupDays > 0 }

    /// Roher Anbietername (mit Tags/Länderkürzel) – für Länderhinweis und Qualitätsrang.
    var rawName: String { originalName.isEmpty ? name : originalName }

    /// Nur die native Qualität (SD/HD/FHD/4K …), nie mehrere Kürzel.
    var qualityBadges: [String] {
        if let stored = NameCleaning.resolution(fromStored: quality) { return [stored] }
        return MediaTitle.parse(rawName).resolution.map { [$0] } ?? []
    }
}

struct Movie: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var accountID: UUID
    var name: String
    /// Roher Anbietername, nur wenn er vom bereinigten `name` abweicht.
    var originalName: String? = nil
    var posterURL: String?
    var backdropURL: String?
    var rating: Double?
    var year: String?
    var streamURL: String
    var plot: String?
    var durationSec: Int?
    var remoteID: String
    var categoryID: String
    var badges: [String] = []
    var headers: [String: String] = [:]
    var favorite: Bool = false

    init(id: String, accountID: UUID, name: String, posterURL: String?, backdropURL: String?, rating: Double?, year: String?, streamURL: String, plot: String?, durationSec: Int?, remoteID: String, categoryID: String, badges: [String] = [], headers: [String: String] = [:], favorite: Bool = false, originalName: String? = nil) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.originalName = originalName
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.rating = rating
        self.year = year
        self.streamURL = streamURL
        self.plot = plot
        self.durationSec = durationSec
        self.remoteID = remoteID
        self.categoryID = categoryID
        self.badges = badges
        self.headers = headers
        self.favorite = favorite
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        accountID = try container.decode(UUID.self, forKey: .accountID)
        name = try container.decode(String.self, forKey: .name)
        originalName = try container.decodeIfPresent(String.self, forKey: .originalName)
        posterURL = try container.decodeIfPresent(String.self, forKey: .posterURL)
        backdropURL = try container.decodeIfPresent(String.self, forKey: .backdropURL)
        rating = try container.decodeIfPresent(Double.self, forKey: .rating)
        year = try container.decodeIfPresent(String.self, forKey: .year)
        streamURL = try container.decode(String.self, forKey: .streamURL)
        plot = try container.decodeIfPresent(String.self, forKey: .plot)
        durationSec = try container.decodeIfPresent(Int.self, forKey: .durationSec)
        remoteID = try container.decode(String.self, forKey: .remoteID)
        categoryID = try container.decode(String.self, forKey: .categoryID)
        badges = try container.decodeIfPresent([String].self, forKey: .badges) ?? []
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
    }

    var rawName: String { originalName ?? name }
}

struct Series: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var accountID: UUID
    var name: String
    var originalName: String? = nil
    var posterURL: String?
    var backdropURL: String?
    var rating: Double?
    var year: String?
    var plot: String?
    var remoteID: String
    var categoryID: String
    var badges: [String] = []
    var favorite: Bool = false

    var rawName: String { originalName ?? name }
}

struct Episode: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var accountID: UUID
    var seriesID: String
    var season: Int
    var episode: Int
    var title: String
    var streamURL: String
    var imageURL: String?
    var plot: String?
    var durationSec: Int?
    var containerExtension: String = "mp4"
    var headers: [String: String] = [:]

    var code: String { String(format: "S%02dE%02d", season, episode) }

    init(id: String, accountID: UUID, seriesID: String, season: Int, episode: Int, title: String, streamURL: String, imageURL: String?, plot: String?, durationSec: Int?, containerExtension: String = "mp4", headers: [String: String] = [:]) {
        self.id = id
        self.accountID = accountID
        self.seriesID = seriesID
        self.season = season
        self.episode = episode
        self.title = title
        self.streamURL = streamURL
        self.imageURL = imageURL
        self.plot = plot
        self.durationSec = durationSec
        self.containerExtension = containerExtension
        self.headers = headers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        accountID = try container.decode(UUID.self, forKey: .accountID)
        seriesID = try container.decode(String.self, forKey: .seriesID)
        season = try container.decode(Int.self, forKey: .season)
        episode = try container.decode(Int.self, forKey: .episode)
        title = try container.decode(String.self, forKey: .title)
        streamURL = try container.decode(String.self, forKey: .streamURL)
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL)
        plot = try container.decodeIfPresent(String.self, forKey: .plot)
        durationSec = try container.decodeIfPresent(Int.self, forKey: .durationSec)
        containerExtension = try container.decodeIfPresent(String.self, forKey: .containerExtension) ?? "mp4"
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
    }
}

struct EpgProgram: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var accountID: UUID? = nil
    var channelKey: String
    var title: String
    var description: String?
    var start: Date
    var end: Date

    var isLive: Bool {
        let now = Date()
        return start <= now && end > now
    }
}

struct PlaybackProgress: Codable, Hashable, Sendable {
    var contentKey: String
    var position: TimeInterval
    var duration: TimeInterval
    var watched: Bool
    var updatedAt: Date

    var fraction: Double {
        if watched { return 1 }
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    static func movieKey(_ id: String) -> String { "movie:\(id)" }
    static func episodeKey(_ id: String) -> String { "episode:\(id)" }
    static func channelKey(_ id: String) -> String { "live:\(id)" }
}

struct SearchHit: Identifiable, Hashable, Sendable {
    var id: String
    var type: ContentType
    var title: String
    var imageURL: String?
    var subtitle: String?
    var badges: [String]
    var rating: Double?
    var accountID: UUID
    var source: String?
}


func canonicalSportGroup(sport: String, league: String = "") -> String {
    let text = (sport + " " + league).lowercased()
    if text.contains("soccer") || text.contains("bundesliga") || text.contains("premier league") || text.contains("champions") || text.contains("europa") || text.contains("laliga") || text.contains("serie a") || text.contains("ligue 1") || text.contains("dfb") || text.contains("süper lig") { return "soccer" }
    if text.contains("mma") || text.contains("ufc") || text.contains("boxing") { return "fighting" }
    if text.contains("racing") || text.contains("formula") || text.contains("f1") || text.contains("motogp") { return "motorsport" }
    if text.contains("nfl") || text.contains("nba") || text.contains("nhl") || text.contains("football") || text.contains("basketball") || text.contains("hockey") { return "us-sports" }
    if text.contains("tennis") { return "tennis" }
    return "other"
}

struct SportEvent: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var league: String
    var sport: String
    var title: String
    var homeTeam: String
    var awayTeam: String
    var start: Date
    var status: String
    var channelHint: String?
    var homeScore: String?
    var awayScore: String?
    /// Quelle und Liga, z. B. „espn:soccer/ger.1“ – für die Rechte-Tabelle.
    var leagueKey: String? = nil
    /// Ende laut Quelle (Programm-Events); sonst geschätzt.
    var end: Date? = nil

    var isLive: Bool {
        let s = status.lowercased()
        return s.contains("live") || s.contains("in progress") || s.contains("halftime") || s.contains("1st") || s.contains("2nd")
    }
}

struct RecordingItem: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var title: String
    var channelName: String
    var sourceURL: String
    var accountID: UUID?
    var localPath: String?
    var scheduledStart: Date
    var scheduledEnd: Date
    var createdAt: Date = Date()
    var state: String = "Geplant"
    var errorMessage: String? = nil

    /// Gespeicherter Pfad, falls die Datei dort noch liegt; sonst derselbe Dateiname im aktuellen Aufnahmeordner
    /// (der App-Container-Pfad ändert sich z. B. nach Updates oder einer Neuinstallation).
    var resolvedPath: String? {
        guard let localPath else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: localPath) { return localPath }
        guard let base = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return localPath }
        let candidate = base.appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent((localPath as NSString).lastPathComponent).path
        return fm.fileExists(atPath: candidate) ? candidate : localPath
    }
}

struct ReminderItem: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var title: String
    var channelID: String
    var fireDate: Date
    var createdAt: Date = Date()
}

enum PlayerEngineChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case avplayer
    case system
    case vlc
    case mpv
    var id: String { rawValue }
    var label: String {
        switch self {
        case .avplayer: "AVPlayer (integriert)"
        case .system: "System-Player"
        case .vlc: "VLC"
        case .mpv: "mpv"
        }
    }
    /// Zusatz-Engine, die zuerst versucht wird; nil = AVPlayer-Weg.
    nonisolated var externalKind: ExternalEngineKind? {
        switch self {
        case .vlc: .vlc
        case .mpv: .mpv
        case .avplayer, .system: nil
        }
    }
    /// Nur Engines anbieten, die in dieser App enthalten sind (VLC/mpv fehlen z. B. im Test-Build).
    static var selectable: [PlayerEngineChoice] { allCases.filter { $0.externalKind?.isAvailable ?? true } }
}

enum BufferProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast
    case standard
    case stable
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: "Schnell"
        case .standard: "Standard"
        case .stable: "Stabil"
        }
    }
}

enum ThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case dark
    case light
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: "Automatisch"
        case .dark: "Dunkel"
        case .light: "Hell"
        }
    }
}

enum PreloadStorage: String, Codable, CaseIterable, Identifiable, Sendable {
    case memory, disk
    var id: String { rawValue }
    var label: String { self == .memory ? "Arbeitsspeicher" : "Interner Speicher" }
}

enum AccentChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case brand
    case blue
    case violet
    case teal
    case orange
    case rose
    var id: String { rawValue }
    var label: String {
        switch self {
        case .brand: "Gelb-Rot"
        case .blue: "Blau"
        case .violet: "Violett"
        case .teal: "Türkis"
        case .orange: "Orange"
        case .rose: "Rosé"
        }
    }
}

/// Reihenfolge der Sender in Gruppen (Android SortPolicy): „Automatisch“ = A–Z nur in „Alle Zugänge“, bei einem Zugang die Reihenfolge des Anbieters.
enum SortPolicy {
    static let auto = "Automatisch"
    static let alphabetical = "A–Z"
    static let provider = "Wie beim Anbieter"
    static let all = [auto, alphabetical, provider]

    static func isAlphabetical(_ choice: String, allAccounts: Bool) -> Bool {
        switch choice {
        case alphabetical: return true
        case provider: return false
        default: return allAccounts
        }
    }
}

struct AppSettings: Codable, Hashable, Sendable {
    var hideGuide: Bool = false
    var automaticOptimization: Bool = true
    var liveEngine: PlayerEngineChoice = .avplayer
    var vodEngine: PlayerEngineChoice = .avplayer
    var introSkipMode: String = "Button einblenden"
    var introSkipSeconds: Int = 85
    var autoPlayNext: Bool = true
    var nextEpisodeTriggerSeconds: Int = 30
    var bufferProfile: BufferProfile = .standard
    var liveCushionSeconds: Int = 4
    var startWithLastChannel: Bool = false
    var activePlaylistID: UUID? = nil
    var lastChannelID: String? = nil
    var lastChannelCategoryID: String? = nil
    var parentalPinHash: String? = nil
    var tmdbAPIKey: String = ""
    var tmdbEnabled: Bool = true
    var themeMode: ThemeMode = .automatic
    var accent: AccentChoice = .brand
    var playbackSupervisor: Bool = true
    var standbyPreload: Bool = true
    var externalEngine: ExternalEnginePreference = .auto
    var groupSort: String = "Automatisch"
    var sportLeagues: [String] = ["soccer", "motorsport", "fighting", "us-sports", "tennis"]
    var onlineExtras: Bool = true
    var sportGuide: Bool = true
    var noHistory: Bool = false
    var appLock: Bool = false
    var largeText: Bool = false
    var reducedEffects: Bool = false
    var visualQuality: VisualQuality = .balanced
    var preloadImages: Bool = true
    var preloadStorage: PreloadStorage = .memory
    var smartGroups: Bool = true
    var mobileQuality: String = "Aus"
    var recentSearches: [String] = []
    var hiddenCountries: [String] = []
    /// Optionaler Invidious-Server (https), über den Trailer ohne WebKit als MP4 abgespielt werden. Leer = keine Trailer.
    var trailerInstanceURL: String = ""
    /// Spart Speicher: Inhalte ausgeblendeter Länder werden beim Import gar nicht erst übernommen (Anzeige erst nach erneutem Aktualisieren wieder möglich).
    var dropHiddenCountriesOnImport: Bool = false
    var showAllAccounts: Bool = false
    /// Folgen derselben Serie aus anderen Zugängen als Ersatzquelle nutzen („Alle Zugänge“); lädt dafür deren Folgenlisten mit. Standard: aus.
    var episodeAlternates: Bool = false
    /// „Alle Zugänge“ (Android `CombinedConfig`): bei Ausfall automatisch zur Quelle eines anderen Zugangs (Standard an).
    var combinedAutoSwitch: Bool = true
    /// Kategorien je Zugang getrennt statt zusammengelegt.
    var combinedByAccount: Bool = false
    /// Zugänge, die nicht einfließen.
    var combinedExcluded: [UUID] = []
    /// Rangfolge der Zugänge (leer = Reihenfolge der Zugänge).
    var combinedOrder: [UUID] = []
    var workingStreamURLs: [String: Date] = [:]
    var trackSelections: [String: String] = [:]
    var httpWarningAccepted: Bool = false
    /// Sport „Sender korrigieren“: Liga (`leagueKey`) → von Hand gewählter Ersatzsender (Kanal-ID).
    var sportManualChannels: [String: String] = [:]
    /// Sport „Falscher Sender“: Liga → Kanal-IDs, die für diese Liga nicht mehr vorgeschlagen werden.
    var sportWrongChannels: [String: [String]] = [:]

    private enum CodingKeys: String, CodingKey {
        case hideGuide, automaticOptimization, liveEngine, vodEngine, introSkipMode, introSkipSeconds, autoPlayNext, nextEpisodeTriggerSeconds, bufferProfile, liveCushionSeconds, startWithLastChannel, activePlaylistID, lastChannelID, lastChannelCategoryID, parentalPinHash, tmdbAPIKey, tmdbEnabled, themeMode, accent, playbackSupervisor, standbyPreload, externalEngine, groupSort, sportLeagues, onlineExtras, sportGuide, noHistory, appLock, largeText, reducedEffects, visualQuality, preloadImages, preloadStorage, smartGroups, mobileQuality, recentSearches, hiddenCountries, trailerInstanceURL, dropHiddenCountriesOnImport, showAllAccounts, episodeAlternates, combinedAutoSwitch, combinedByAccount, combinedExcluded, combinedOrder, channelsAlphabetical, workingStreamURLs, trackSelections, httpWarningAccepted, sportManualChannels, sportWrongChannels
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hideGuide = try container.decodeIfPresent(Bool.self, forKey: .hideGuide) ?? false
        automaticOptimization = try container.decodeIfPresent(Bool.self, forKey: .automaticOptimization) ?? true
        liveEngine = try container.decodeIfPresent(PlayerEngineChoice.self, forKey: .liveEngine) ?? .avplayer
        vodEngine = try container.decodeIfPresent(PlayerEngineChoice.self, forKey: .vodEngine) ?? .avplayer
        introSkipMode = try container.decodeIfPresent(String.self, forKey: .introSkipMode) ?? "Button einblenden"
        introSkipSeconds = try container.decodeIfPresent(Int.self, forKey: .introSkipSeconds) ?? 85
        autoPlayNext = try container.decodeIfPresent(Bool.self, forKey: .autoPlayNext) ?? true
        nextEpisodeTriggerSeconds = try container.decodeIfPresent(Int.self, forKey: .nextEpisodeTriggerSeconds) ?? 30
        bufferProfile = try container.decodeIfPresent(BufferProfile.self, forKey: .bufferProfile) ?? .standard
        liveCushionSeconds = try container.decodeIfPresent(Int.self, forKey: .liveCushionSeconds) ?? 4
        startWithLastChannel = try container.decodeIfPresent(Bool.self, forKey: .startWithLastChannel) ?? false
        activePlaylistID = try container.decodeIfPresent(UUID.self, forKey: .activePlaylistID)
        lastChannelID = try container.decodeIfPresent(String.self, forKey: .lastChannelID)
        lastChannelCategoryID = try container.decodeIfPresent(String.self, forKey: .lastChannelCategoryID)
        parentalPinHash = try container.decodeIfPresent(String.self, forKey: .parentalPinHash)
        tmdbAPIKey = try container.decodeIfPresent(String.self, forKey: .tmdbAPIKey) ?? ""
        tmdbEnabled = try container.decodeIfPresent(Bool.self, forKey: .tmdbEnabled) ?? true
        themeMode = try container.decodeIfPresent(ThemeMode.self, forKey: .themeMode) ?? .automatic
        accent = try container.decodeIfPresent(AccentChoice.self, forKey: .accent) ?? .brand
        playbackSupervisor = try container.decodeIfPresent(Bool.self, forKey: .playbackSupervisor) ?? true
        standbyPreload = try container.decodeIfPresent(Bool.self, forKey: .standbyPreload) ?? true
        externalEngine = try container.decodeIfPresent(ExternalEnginePreference.self, forKey: .externalEngine) ?? .auto
        groupSort = try container.decodeIfPresent(String.self, forKey: .groupSort) ?? "Automatisch"
        sportLeagues = try container.decodeIfPresent([String].self, forKey: .sportLeagues) ?? ["soccer", "motorsport", "fighting", "us-sports", "tennis"]
        onlineExtras = try container.decodeIfPresent(Bool.self, forKey: .onlineExtras) ?? true
        sportGuide = try container.decodeIfPresent(Bool.self, forKey: .sportGuide) ?? true
        noHistory = try container.decodeIfPresent(Bool.self, forKey: .noHistory) ?? false
        appLock = try container.decodeIfPresent(Bool.self, forKey: .appLock) ?? false
        largeText = try container.decodeIfPresent(Bool.self, forKey: .largeText) ?? false
        reducedEffects = try container.decodeIfPresent(Bool.self, forKey: .reducedEffects) ?? false
        visualQuality = (try? container.decodeIfPresent(VisualQuality.self, forKey: .visualQuality)) ?? .balanced
        preloadImages = try container.decodeIfPresent(Bool.self, forKey: .preloadImages) ?? true
        preloadStorage = try container.decodeIfPresent(PreloadStorage.self, forKey: .preloadStorage) ?? .memory
        smartGroups = try container.decodeIfPresent(Bool.self, forKey: .smartGroups) ?? true
        // Alte Werte „Daten sparen“/„HD bevorzugen“ → Niedrig/Mittel (Picker kennt nur die neuen Texte).
        let storedQuality = try container.decodeIfPresent(String.self, forKey: .mobileQuality) ?? "Aus"
        mobileQuality = ["Daten sparen": "Niedrig", "HD bevorzugen": "Mittel"][storedQuality] ?? storedQuality
        recentSearches = try container.decodeIfPresent([String].self, forKey: .recentSearches) ?? []
        hiddenCountries = try container.decodeIfPresent([String].self, forKey: .hiddenCountries) ?? []
        trailerInstanceURL = try container.decodeIfPresent(String.self, forKey: .trailerInstanceURL) ?? ""
        dropHiddenCountriesOnImport = try container.decodeIfPresent(Bool.self, forKey: .dropHiddenCountriesOnImport) ?? false
        showAllAccounts = try container.decodeIfPresent(Bool.self, forKey: .showAllAccounts) ?? false
        episodeAlternates = try container.decodeIfPresent(Bool.self, forKey: .episodeAlternates) ?? false
        combinedAutoSwitch = try container.decodeIfPresent(Bool.self, forKey: .combinedAutoSwitch) ?? true
        combinedByAccount = try container.decodeIfPresent(Bool.self, forKey: .combinedByAccount) ?? false
        combinedExcluded = try container.decodeIfPresent([UUID].self, forKey: .combinedExcluded) ?? []
        combinedOrder = try container.decodeIfPresent([UUID].self, forKey: .combinedOrder) ?? []
        // Früherer Schalter „Sender A–Z“ (aus) → „Wie beim Anbieter“, sofern die Sortierung nicht schon gewählt wurde.
        if try container.decodeIfPresent(Bool.self, forKey: .channelsAlphabetical) == false, groupSort == SortPolicy.auto {
            groupSort = SortPolicy.provider
        }
        workingStreamURLs = try container.decodeIfPresent([String: Date].self, forKey: .workingStreamURLs) ?? [:]
        trackSelections = try container.decodeIfPresent([String: String].self, forKey: .trackSelections) ?? [:]
        httpWarningAccepted = try container.decodeIfPresent(Bool.self, forKey: .httpWarningAccepted) ?? false
        sportManualChannels = try container.decodeIfPresent([String: String].self, forKey: .sportManualChannels) ?? [:]
        sportWrongChannels = try container.decodeIfPresent([String: [String]].self, forKey: .sportWrongChannels) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hideGuide, forKey: .hideGuide)
        try container.encode(automaticOptimization, forKey: .automaticOptimization)
        try container.encode(liveEngine, forKey: .liveEngine)
        try container.encode(vodEngine, forKey: .vodEngine)
        try container.encode(introSkipMode, forKey: .introSkipMode)
        try container.encode(introSkipSeconds, forKey: .introSkipSeconds)
        try container.encode(autoPlayNext, forKey: .autoPlayNext)
        try container.encode(nextEpisodeTriggerSeconds, forKey: .nextEpisodeTriggerSeconds)
        try container.encode(bufferProfile, forKey: .bufferProfile)
        try container.encode(liveCushionSeconds, forKey: .liveCushionSeconds)
        try container.encode(startWithLastChannel, forKey: .startWithLastChannel)
        try container.encodeIfPresent(activePlaylistID, forKey: .activePlaylistID)
        try container.encodeIfPresent(lastChannelID, forKey: .lastChannelID)
        try container.encodeIfPresent(lastChannelCategoryID, forKey: .lastChannelCategoryID)
        try container.encodeIfPresent(parentalPinHash, forKey: .parentalPinHash)
        try container.encode(tmdbEnabled, forKey: .tmdbEnabled)
        try container.encode(themeMode, forKey: .themeMode)
        try container.encode(accent, forKey: .accent)
        try container.encode(playbackSupervisor, forKey: .playbackSupervisor)
        try container.encode(standbyPreload, forKey: .standbyPreload)
        try container.encode(externalEngine, forKey: .externalEngine)
        try container.encode(groupSort, forKey: .groupSort)
        try container.encode(sportLeagues, forKey: .sportLeagues)
        try container.encode(onlineExtras, forKey: .onlineExtras)
        try container.encode(sportGuide, forKey: .sportGuide)
        try container.encode(noHistory, forKey: .noHistory)
        try container.encode(appLock, forKey: .appLock)
        try container.encode(largeText, forKey: .largeText)
        try container.encode(reducedEffects, forKey: .reducedEffects)
        try container.encode(visualQuality, forKey: .visualQuality)
        try container.encode(preloadImages, forKey: .preloadImages)
        try container.encode(preloadStorage, forKey: .preloadStorage)
        try container.encode(smartGroups, forKey: .smartGroups)
        try container.encode(mobileQuality, forKey: .mobileQuality)
        try container.encode(recentSearches, forKey: .recentSearches)
        try container.encode(hiddenCountries, forKey: .hiddenCountries)
        try container.encode(trailerInstanceURL, forKey: .trailerInstanceURL)
        try container.encode(dropHiddenCountriesOnImport, forKey: .dropHiddenCountriesOnImport)
        try container.encode(showAllAccounts, forKey: .showAllAccounts)
        try container.encode(episodeAlternates, forKey: .episodeAlternates)
        try container.encode(combinedAutoSwitch, forKey: .combinedAutoSwitch)
        try container.encode(combinedByAccount, forKey: .combinedByAccount)
        try container.encode(combinedExcluded, forKey: .combinedExcluded)
        try container.encode(combinedOrder, forKey: .combinedOrder)
        try container.encode(workingStreamURLs, forKey: .workingStreamURLs)
        try container.encode(trackSelections, forKey: .trackSelections)
        try container.encode(httpWarningAccepted, forKey: .httpWarningAccepted)
        try container.encode(sportManualChannels, forKey: .sportManualChannels)
        try container.encode(sportWrongChannels, forKey: .sportWrongChannels)
    }
}

struct BackupPayload: Codable, Sendable {
    var accounts: [PlaylistAccount]
    var settings: AppSettings
    var favorites: [String]
    var passwords: [String: String]
    var progress: [String: PlaybackProgress]
    var exportedAt: Date
    /// Eigene Smart-Gruppen (je eine codierte Zeile) und gemerkte Versätze („delay.…“); fehlen in älteren Sicherungen.
    var smartGroups: [String]? = nil
    var delays: [String: String]? = nil
}

enum AppError: LocalizedError, Sendable {
    case invalidInput(String)
    case network(String)
    case decoding(String)
    case credentialsRejected
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message), .network(let message), .decoding(let message), .unsupported(let message): message
        case .credentialsRejected: "Server lehnt die Anmeldung ab – Server-Adresse, Benutzername und Passwort prüfen."
        }
    }
}
