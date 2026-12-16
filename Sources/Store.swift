import Foundation
import Combine
import SwiftUI
#if os(iOS)
import UserNotifications
#endif
import AVFoundation

/// Fehlertexte für Anwender: was nicht geklappt hat, der technische Grund in Klammern und der nächste Schritt.
enum UserMessage {
    static func text(_ error: Error, _ what: String) -> String {
        "\(what) (\(error.localizedDescription)). Prüfe die Verbindung und versuche es erneut."
    }
}

enum PersistedSection: Hashable, Sendable {
    case accounts, settings, categories, channels, movies, series, episodes, epg, recordings, reminders, progress, favorites, watchCounts, lastWatched

    static let all: [PersistedSection] = [.accounts, .settings, .categories, .channels, .movies, .series, .episodes, .epg, .recordings, .reminders, .progress, .favorites, .watchCounts, .lastWatched]
}

private struct StoredLibrarySnapshot: Sendable {
    var accounts: [PlaylistAccount]
    var settings: AppSettings
    var categories: [MediaCategory]
    var channels: [Channel]
    var movies: [Movie]
    var series: [Series]
    var episodes: [Episode]
    var epgPrograms: [EpgProgram]
    var recordings: [RecordingItem]
    var reminders: [ReminderItem]
    var progress: [String: PlaybackProgress]
    var watchCounts: [String: Int]
    var lastWatched: [String: Date]
    var favoriteKeys: Set<String>

    static func load() -> StoredLibrarySnapshot {
        StoredLibrarySnapshot(
            accounts: readPersistedArray(PlaylistAccount.self, name: "accounts.json") ?? [],
            settings: readPersistedJSON(AppSettings.self, name: "settings.json") ?? AppSettings(),
            categories: readPersistedArray(MediaCategory.self, name: "categories.json") ?? [],
            channels: readPersistedArray(Channel.self, name: "channels.json") ?? [],
            movies: readPersistedArray(Movie.self, name: "movies.json") ?? [],
            series: readPersistedArray(Series.self, name: "series.json") ?? [],
            episodes: readPersistedArray(Episode.self, name: "episodes.json") ?? [],
            epgPrograms: readPersistedArray(EpgProgram.self, name: "epg.json") ?? [],
            recordings: readPersistedArray(RecordingItem.self, name: "recordings.json") ?? [],
            reminders: readPersistedArray(ReminderItem.self, name: "reminders.json") ?? [],
            progress: readPersistedJSON([String: PlaybackProgress].self, name: "progress.json") ?? [:],
            watchCounts: readPersistedJSON([String: Int].self, name: "watchCounts.json") ?? [:],
            lastWatched: readPersistedJSON([String: Date].self, name: "lastWatched.json") ?? [:],
            favoriteKeys: Set(readPersistedJSON([String].self, name: "favorites.json") ?? [])
        )
    }

    static func persistedLibraryByteSize() -> Int {
        let names = ["accounts.json", "settings.json", "categories.json", "channels.json", "movies.json", "series.json", "episodes.json", "epg.json", "recordings.json", "reminders.json", "progress.json", "watchCounts.json", "lastWatched.json", "favorites.json"]
        var total = 0
        for name in names {
            let url = guevenPersistedStorageFolder().appendingPathComponent(name)
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int { total += size }
        }
        return total
    }
}

func guevenPersistedStorageFolder() -> URL {
    #if os(tvOS)
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("GuevenPlayer", isDirectory: true)
    #else
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    #endif
}

func guevenLegacyStorageFolder() -> URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
}

/// Ein defekter Eintrag darf nicht die ganze Liste kosten: Elemente einzeln dekodieren und fehlerhafte überspringen.
private struct LossyElement<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

private func readPersistedArray<T: Decodable>(_ type: T.Type, name: String) -> [T]? {
    readPersistedJSON([LossyElement<T>].self, name: name).map { rows in rows.compactMap(\.value) }
}

private func readPersistedJSON<T: Decodable>(_ type: T.Type, name: String) -> T? {
    let url = guevenPersistedStorageFolder().appendingPathComponent(name)
    if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
        if let value = try? JSONDecoder.gueven.decode(T.self, from: data) { return value }
        // Nicht lesbar: Datei als „.corrupt“ sichern, bevor der nächste Speichervorgang sie überschreibt.
        let backup = url.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: url, to: backup)
        AppLog.shared.log("Speicher", "\(name) nicht lesbar, Kopie als .corrupt gesichert")
        return nil
    }
    #if os(tvOS)
    if let legacy = guevenLegacyStorageFolder()?.appendingPathComponent(name),
       let data = try? Data(contentsOf: legacy, options: .mappedIfSafe) {
        return try? JSONDecoder.gueven.decode(T.self, from: data)
    }
    #endif
    return nil
}

private func makeEPGStorageKey(accountID: UUID?, channelKey: String) -> String {
    (accountID?.uuidString ?? "legacy") + "|" + channelKey
}

private func buildEPGIndexes(_ programs: [EpgProgram]) -> (index: [String: [EpgProgram]], normalizedKeys: [String: String]) {
    // Pro Sender (nicht pro Programmzeile) normalisieren: bei Millionen Zeilen sonst Millionen Folding-Aufrufe.
    let grouped = Dictionary(grouping: programs, by: { makeEPGStorageKey(accountID: $0.accountID, channelKey: $0.channelKey) })
    var index = [String: [EpgProgram]](minimumCapacity: grouped.count)
    var normalized = [String: String](minimumCapacity: grouped.count)
    for (key, rows) in grouped {
        index[key] = rows.sorted { $0.start < $1.start }
        let first = rows[0]
        let normalizedKey = makeEPGStorageKey(accountID: first.accountID, channelKey: first.channelKey.normalizedMatchKey)
        if let old = normalized[normalizedKey], old <= key { continue }   // deterministisch, unabhängig von der Dictionary-Reihenfolge
        normalized[normalizedKey] = key
    }
    return (index, normalized)
}


final class TimeoutResumeBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?

    func setContinuation(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: T?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}

enum DerivedLibraryComputer {
    private struct Context {
        let settings: AppSettings
        let activeAccount: PlaylistAccount?
        let categoryIndex: [String: MediaCategory]
        let unlockedCategoryIDs: Set<String>
        let favoriteKeys: Set<String>
        /// Land je Gruppe einmal bestimmen (nicht je Sender).
        let categoryCountries: [String: String]

        func categoryAccessible(_ categoryID: String) -> Bool {
            guard let category = categoryIndex[categoryID] else { return true }
            guard !category.hidden else { return false }
            return !category.locked || unlockedCategoryIDs.contains(categoryID)
        }

        func countryVisible(name: String, categoryID: String) -> Bool {
            guard !settings.hiddenCountries.isEmpty else { return true }
            // Wie Android: zuerst die Gruppe, erst ohne Gruppen-Hinweis der Name.
            let country = categoryCountries[categoryID] ?? name.countryHint
            return !settings.hiddenCountries.contains(country ?? CountryFilter.other)
        }

        func categoryCountryVisible(_ category: MediaCategory) -> Bool {
            guard !settings.hiddenCountries.isEmpty else { return true }
            return !settings.hiddenCountries.contains(category.name.countryHint ?? CountryFilter.other)
        }
    }

    private static func context(settings: AppSettings, activeAccount: PlaylistAccount?, categories: [MediaCategory], unlockedCategoryIDs: Set<String>, favoriteKeys: Set<String> = []) -> Context {
        Context(
            settings: settings,
            activeAccount: activeAccount,
            categoryIndex: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            unlockedCategoryIDs: unlockedCategoryIDs,
            favoriteKeys: favoriteKeys,
            categoryCountries: settings.hiddenCountries.isEmpty ? [:] : Dictionary(categories.compactMap { c in c.name.countryHint.map { (c.id, $0) } }, uniquingKeysWith: { first, _ in first })
        )
    }

    static func visibleChannels(channels: [Channel], categories: [MediaCategory], settings: AppSettings, activeAccount: PlaylistAccount?, unlockedCategoryIDs: Set<String>, favoriteKeys: Set<String>, epgPrograms: [EpgProgram] = []) -> [Channel] {
        let context = context(settings: settings, activeAccount: activeAccount, categories: categories, unlockedCategoryIDs: unlockedCategoryIDs, favoriteKeys: favoriteKeys)
        let scopedAccount = settings.showAllAccounts ? nil : activeAccount
        let excluded = Set(settings.combinedExcluded)
        struct GroupAggregate {
            var representative: Channel
            var favorite: Bool
            var lastWatchedAt: Date?
        }
        var grouped: [String: GroupAggregate] = [:]
        grouped.reserveCapacity(min(channels.count, 20_000))
        for channel in channels {
            guard scopedAccount == nil ? !excluded.contains(channel.accountID) : channel.accountID == scopedAccount?.id else { continue }
            guard context.categoryAccessible(channel.categoryID) else { continue }
            guard context.countryVisible(name: channel.rawName, categoryID: channel.categoryID) else { continue }
            let groupKey = channel.groupKey.isEmpty ? channel.name.normalizedChannelGroupKey : channel.groupKey
            let key = channel.categoryID + "|" + groupKey
            let favorite = channel.favorite || favoriteKeys.contains(channel.id)
            if var existing = grouped[key] {
                existing.favorite = existing.favorite || favorite
                if let date = channel.lastWatchedAt, date > (existing.lastWatchedAt ?? .distantPast) { existing.lastWatchedAt = date }
                let existingRank = qualityRank(existing.representative.rawName)
                let channelRank = qualityRank(channel.rawName)
                if channelRank > existingRank || (channelRank == existingRank && channel.listPosition < existing.representative.listPosition) {
                    existing.representative = channel
                }
                grouped[key] = existing
            } else {
                grouped[key] = GroupAggregate(representative: channel, favorite: favorite, lastWatchedAt: channel.lastWatchedAt)
            }
        }
        let result = grouped.values.map { aggregate -> Channel in
            var copy = aggregate.representative
            copy.favorite = aggregate.favorite
            copy.lastWatchedAt = aggregate.lastWatchedAt
            return copy
        }
        // „Alle Zugänge“: gleiche Sender verschiedener Zugänge zu einem Eintrag zusammenführen (Android-Clusterer).
        let combined = scopedAccount == nil ? CombinedChannels.merge(result, epg: epgPrograms, accountOrder: settings.combinedOrder).channels : result
        // A–Z nach Android-NameSort (ohne Länder-Vorsätze und Qualität, Zahlen als Zahl); sonst Anbieter-Reihenfolge (SortPolicy).
        if SortPolicy.isAlphabetical(settings.groupSort, allAccounts: scopedAccount == nil) { return NameSort.sorted(combined, name: \.name) }
        // Schlüssel einmal berechnen statt ICU-Vergleich pro Paar (bei 100 000+ Sendern ein Vielfaches schneller).
        var keyed = combined.map { (key: $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil), row: $0) }
        keyed.sort { lhs, rhs in
            if lhs.row.listPosition >= 0 && rhs.row.listPosition >= 0 { return lhs.row.listPosition < rhs.row.listPosition }
            return lhs.key < rhs.key
        }
        return keyed.map(\.row)
    }

    static func visibleMovies(movies: [Movie], categories: [MediaCategory], settings: AppSettings, activeAccount: PlaylistAccount?, unlockedCategoryIDs: Set<String>) -> [Movie] {
        let context = context(settings: settings, activeAccount: activeAccount, categories: categories, unlockedCategoryIDs: unlockedCategoryIDs)
        if let account = settings.showAllAccounts ? nil : activeAccount {
            return movies.filter { $0.accountID == account.id && context.categoryAccessible($0.categoryID) && context.countryVisible(name: $0.rawName, categoryID: $0.categoryID) }
        }
        let excluded = Set(settings.combinedExcluded)
        return CombinedVod.mergeMovies(movies.filter { !excluded.contains($0.accountID) && context.categoryAccessible($0.categoryID) && context.countryVisible(name: $0.rawName, categoryID: $0.categoryID) }, accountOrder: settings.combinedOrder)
    }

    static func visibleSeries(series: [Series], categories: [MediaCategory], settings: AppSettings, activeAccount: PlaylistAccount?, unlockedCategoryIDs: Set<String>) -> [Series] {
        let context = context(settings: settings, activeAccount: activeAccount, categories: categories, unlockedCategoryIDs: unlockedCategoryIDs)
        if let account = settings.showAllAccounts ? nil : activeAccount {
            return series.filter { $0.accountID == account.id && context.categoryAccessible($0.categoryID) && context.countryVisible(name: $0.rawName, categoryID: $0.categoryID) }
        }
        let excluded = Set(settings.combinedExcluded)
        return CombinedVod.mergeSeries(series.filter { !excluded.contains($0.accountID) && context.categoryAccessible($0.categoryID) && context.countryVisible(name: $0.rawName, categoryID: $0.categoryID) }, accountOrder: settings.combinedOrder)
    }

    static func categories(_ categories: [MediaCategory], type: ContentType, settings: AppSettings, activeAccount: PlaylistAccount?, unlockedCategoryIDs: Set<String>, accountCount: Int) -> [MediaCategory] {
        let context = context(settings: settings, activeAccount: activeAccount, categories: categories, unlockedCategoryIDs: unlockedCategoryIDs)
        let scopedAccount = settings.showAllAccounts ? nil : activeAccount
        guard scopedAccount != nil || settings.showAllAccounts else { return [] }
        let excluded = Set(settings.combinedExcluded)
        let visible = categories.filter { $0.type == type && (scopedAccount == nil ? !excluded.contains($0.accountID) : $0.accountID == scopedAccount?.id) && !$0.hidden && context.categoryCountryVisible($0) }
        // „Kategorien nach Zugang trennen“ (Android `byAccount`): Gruppen bleiben je Zugang.
        let combined = scopedAccount == nil && !settings.combinedByAccount ? CategoryMerge.merge(visible, accountCount: max(1, accountCount - excluded.count)) : visible
        return MediaCategory.displaySorted(combined)
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var accounts: [PlaylistAccount] = [] {
        didSet {
            // Nur Zugangs-Metadaten (lastUpdated, Verbindungen …) ändern keine Listen: nicht neu berechnen (100 000+ Zeilen auf dem Hauptthread).
            guard oldValue.map(\.id) != accounts.map(\.id) else { return }
            invalidateDerivedCaches()
        }
    }
    @Published var settings = AppSettings() {
        didSet {
            logSettingsChange(oldValue, settings)
            if oldValue.preloadStorage != settings.preloadStorage {
                let storage = settings.preloadStorage
                Task { await ImageCache.shared.configure(storage) }
            }
            // Nur Felder, aus denen die gefilterten Listen entstehen (sonst rechnet z. B. jedes "zuletzt funktionierte URL" alles neu).
            guard oldValue.hiddenCountries != settings.hiddenCountries
                || oldValue.showAllAccounts != settings.showAllAccounts
                || oldValue.combinedByAccount != settings.combinedByAccount
                || oldValue.combinedExcluded != settings.combinedExcluded
                || oldValue.combinedOrder != settings.combinedOrder
                || oldValue.activePlaylistID != settings.activePlaylistID
                || oldValue.groupSort != settings.groupSort else { return }
            invalidateDerivedCaches()
        }
    }
    @Published var categories: [MediaCategory] = [] {
        didSet {
            categoryIndex = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            categoriesRevision &+= 1
            invalidateDerivedCaches()
        }
    }
    /// Zählt jede Änderung der Gruppenliste (Ansichten, die daraus etwas ableiten, starten damit neu).
    private(set) var categoriesRevision = 0
    @Published var channels: [Channel] = [] { didSet { invalidateDerivedCaches() } }
    @Published var movies: [Movie] = [] { didSet { invalidateDerivedCaches() } }
    @Published var series: [Series] = [] { didSet { invalidateDerivedCaches() } }
    @Published var episodes: [Episode] = [] { didSet { continueCache = nil } }
    @Published var epgPrograms: [EpgProgram] = [] { didSet { rebuildEPGIndex() } }
    @Published var recordings: [RecordingItem] = []
    @Published var reminders: [ReminderItem] = []
    /// Fortschritt wird während der Wiedergabe alle 5 s gespeichert: dann keine Neuzeichnung aller Ansichten (sonst Ruckeln).
    var progress: [String: PlaybackProgress] = [:] {
        willSet { if !quietProgress { objectWillChange.send() } }
        didSet { progressRevision &+= 1 }
    }
    private var progressRevision = 0
    private var continueCache: (progress: Int, derived: Int, value: [(key: String, progress: PlaybackProgress)])?
    private var quietProgress = false
    func setQuietProgress(_ on: Bool) {
        guard quietProgress != on else { return }
        quietProgress = on
        if !on { objectWillChange.send() }
    }
    @Published var watchCounts: [String: Int] = [:]
    /// Zuletzt gesehen je Sender in eigener kleiner Datei – ein Umschalten schreibt so nicht mehr die komplette Senderliste (channels.json) neu.
    private var lastWatchedDates: [String: Date] = [:]
    @Published var favoriteKeys: Set<String> = []
    @Published var isLibraryLoaded = false
    @Published var isImporting = false {
        didSet { if isImporting != oldValue { AppLog.shared.log("Import", isImporting ? "läuft" : "beendet") } }
    }
    @Published var importMessage = ""
    @Published var notice: AppNotice?
    @Published var lastError: String? {
        didSet { if let lastError, lastError != oldValue { AppLog.shared.log("Fehler", lastError) } }
    }
    @Published var showSetup: Bool = false
    @Published var sportEvents: [SportEvent] = []
    @Published var isLoadingSport = false
    private(set) var sportAnalysis: SportAnalysis?
    private let guideStore = SportGuideStore()
    @Published var unlockedUntil: Date? = nil
    @Published var unlockedCategoryIDs: Set<String> = [] { didSet { invalidateDerivedCaches() } }

    private let xtream = XtreamService()
    private let sport = SportService()
    private let tmdb = TMDBService()
    private let tmdbCatalog = TmdbCatalogService()
    private let bzzoiro = BzzoiroService()
    private let sportmonks = SportmonksService()
    private let fileManager = FileManager.default
    private var categoryIndex: [String: MediaCategory] = [:]
    private var epgIndex: [String: [EpgProgram]] = [:]
    private var epgNormalizedKeys: [String: String] = [:]
    private var saveTask: Task<Void, Never>?
    private var persistenceWriteTask: Task<Void, Never>?
    private var dirtySections: Set<PersistedSection> = []
    private var recordingTasks: [UUID: Task<Void, Never>] = [:]
    private var visibleChannelsCache: [Channel]?
    private var visibleMoviesCache: [Movie]?
    private var visibleSeriesCache: [Series]?
    private var liveCategoriesCache: [MediaCategory]?
    private var movieCategoriesCache: [MediaCategory]?
    private var seriesCategoriesCache: [MediaCategory]?
    private var channelLookupCache: [String: Channel]?
    private var derivedRevision = 0
    /// Zählt hoch, sobald die abgeleiteten Listen neu aufgebaut wurden (Ansichten laden dann neu).
    @Published private(set) var derivedGeneration = 0
    private var epgIndexTask: Task<Void, Never>?
    private var normalizedTextCache: [String: String] = [:]

    /// Während reiner Verlaufs-Schreibzugriffe (zuletzt gesehen) bleiben die gefilterten Listen gültig.
    private var holdCacheInvalidation = false

    private var activityTokens: [AnyCancellable] = []
    private var activityStarted = false

    /// Schreibt jede Änderung der Daten, Einstellungen und Fenster ins Protokoll und zählt Aktualisierungswellen.
    func startActivityLog() {
        guard !activityStarted else { return }
        activityStarted = true
        func count<T>(_ name: String, _ publisher: Published<[T]>.Publisher) {
            activityTokens.append(publisher.dropFirst().sink { AppLog.shared.log("Daten", "\(name): \($0.count)") })
        }
        count("Zugänge", $accounts); count("Gruppen", $categories); count("Sender", $channels); count("Filme", $movies)
        count("Serien", $series); count("Folgen", $episodes); count("EPG-Sendungen", $epgPrograms)
        count("Aufnahmen", $recordings); count("Erinnerungen", $reminders)
        activityTokens.append($favoriteKeys.dropFirst().sink { AppLog.shared.log("Daten", "Favoriten: \($0.count)") })
        activityTokens.append($watchCounts.dropFirst().sink { AppLog.shared.log("Daten", "Zähler gesehen: \($0.count)") })
        activityTokens.append($unlockedCategoryIDs.dropFirst().sink { AppLog.shared.log("Daten", "Entsperrte Gruppen: \($0.count)") })
        activityTokens.append($importMessage.dropFirst().sink { if !$0.isEmpty { AppLog.shared.log("Import", $0) } })
        activityTokens.append($showSetup.dropFirst().sink { AppLog.shared.log("Ansicht", "Einrichtung \($0 ? "geöffnet" : "geschlossen")") })
        activityTokens.append(objectWillChange.sink { AppLog.shared.countUpdate() })
    }

    private func logSettingsChange(_ old: AppSettings, _ new: AppSettings) {
        let encoder = JSONEncoder()
        guard let a = (try? encoder.encode(old)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let b = (try? encoder.encode(new)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return }
        let secret: Set<String> = ["parentalPinHash", "tmdbAPIKey", "trailerInstanceURL", "workingStreamURLs"]
        for key in b.keys.sorted() where !secret.contains(key) {
            if "\(String(describing: a[key]))" != "\(String(describing: b[key]))" {
                AppLog.shared.log("Einstellung", "\(key) → \(String(String(describing: b[key] ?? "nil").prefix(80)))")
            }
        }
    }

    private func invalidateDerivedCaches() {
        if holdCacheInvalidation { return }
        AppLog.shared.log("Listen", "Zwischenspeicher verworfen (Revision \(derivedRevision + 1))")
        derivedRevision += 1
        visibleChannelsCache = nil
        visibleMoviesCache = nil
        visibleSeriesCache = nil
        liveCategoriesCache = nil
        movieCategoriesCache = nil
        seriesCategoriesCache = nil
        channelLookupCache = nil
    }

    private func warmDerivedCaches() async {
        let revision = derivedRevision
        let snapshotChannels = channels
        let snapshotMovies = movies
        let snapshotSeries = series
        let snapshotCategories = categories
        let snapshotSettings = settings
        let snapshotAccount = activeAccount
        let snapshotUnlocked = unlockedCategoryIDs
        let snapshotFavorites = favoriteKeys
        let snapshotEpg = settings.showAllAccounts ? epgPrograms : []
        let accountCount = accounts.count
        let warmStart = Date()
        AppLog.shared.log("Listen", "Aufbau startet: \(snapshotChannels.count) Sender, \(snapshotMovies.count) Filme, \(snapshotSeries.count) Serien")
        let warmed = await Task.detached(priority: .userInitiated) {
            let visibleChannels = DerivedLibraryComputer.visibleChannels(
                channels: snapshotChannels,
                categories: snapshotCategories,
                settings: snapshotSettings,
                activeAccount: snapshotAccount,
                unlockedCategoryIDs: snapshotUnlocked,
                favoriteKeys: snapshotFavorites,
                epgPrograms: snapshotEpg
            )
            let visibleMovies = DerivedLibraryComputer.visibleMovies(
                movies: snapshotMovies,
                categories: snapshotCategories,
                settings: snapshotSettings,
                activeAccount: snapshotAccount,
                unlockedCategoryIDs: snapshotUnlocked
            )
            let visibleSeries = DerivedLibraryComputer.visibleSeries(
                series: snapshotSeries,
                categories: snapshotCategories,
                settings: snapshotSettings,
                activeAccount: snapshotAccount,
                unlockedCategoryIDs: snapshotUnlocked
            )
            let live = DerivedLibraryComputer.categories(snapshotCategories, type: .live, settings: snapshotSettings, activeAccount: snapshotAccount, unlockedCategoryIDs: snapshotUnlocked, accountCount: accountCount)
            let movie = DerivedLibraryComputer.categories(snapshotCategories, type: .movie, settings: snapshotSettings, activeAccount: snapshotAccount, unlockedCategoryIDs: snapshotUnlocked, accountCount: accountCount)
            let series = DerivedLibraryComputer.categories(snapshotCategories, type: .series, settings: snapshotSettings, activeAccount: snapshotAccount, unlockedCategoryIDs: snapshotUnlocked, accountCount: accountCount)
            return (visibleChannels, visibleMovies, visibleSeries, live, movie, series)
        }.value
        let warmSeconds = String(format: "%.1f", Date().timeIntervalSince(warmStart))
        guard revision == derivedRevision else {
            AppLog.shared.log("Listen", "Aufbau nach \(warmSeconds) s verworfen (veraltet)")
            return
        }
        AppLog.shared.log("Listen", "Aufbau fertig nach \(warmSeconds) s: \(warmed.0.count) Sender, \(warmed.1.count) Filme, \(warmed.2.count) Serien sichtbar")
        visibleChannelsCache = warmed.0
        visibleMoviesCache = warmed.1
        visibleSeriesCache = warmed.2
        liveCategoriesCache = warmed.3
        movieCategoriesCache = warmed.4
        seriesCategoriesCache = warmed.5
        derivedGeneration += 1
    }

    init() {
        if ProcessInfo.processInfo.arguments.contains("-demoData") {
            seedDemoData()
            if ProcessInfo.processInfo.arguments.contains("-demoDataLarge") { seedLargeDemoData() }
            if ProcessInfo.processInfo.arguments.contains("-demoDataStress") { seedStressDemoData() }
            if ProcessInfo.processInfo.arguments.contains("-demoGrid") { seedGridDemoData() }
            if let base = ProcessInfo.processInfo.environment["UITEST_MOCK_BASE"] { seedMockStreams(base: base) }
            isLibraryLoaded = true
        } else if StoredLibrarySnapshot.persistedLibraryByteSize() < 2_000_000 {
            load()
            isLibraryLoaded = true
            if accounts.isEmpty { showSetup = true }
        } else {
            Task.detached(priority: .userInitiated) { [weak self] in
                let snapshot = StoredLibrarySnapshot.load()
                await MainActor.run {
                    guard let self else { return }
                    self.applyLoadedSnapshot(snapshot)
                }
                guard let self else { return }
                await self.warmDerivedCaches()
                await MainActor.run {
                    self.isLibraryLoaded = true
                    if self.accounts.isEmpty { self.showSetup = true }
                }
            }
        }
        Task { await refreshSportIfNeeded() }
        // Senderkatalog (iptv-org) höchstens wöchentlich; wirksam ab dem nächsten Start.
        if settings.onlineExtras { Task.detached(priority: .utility) { _ = await ChannelCatalogUpdate.refresh() } }
    }

    private func seedDemoData() {
        let account = PlaylistAccount(name: "Demo", type: .m3u, serverURL: "", username: "", m3uURL: "https://example.com/demo.m3u", lastUpdated: Date(), allowInsecureHTTP: true)
        accounts = [account]
        settings.activePlaylistID = account.id
        categories = [
            MediaCategory(id: "live.news", name: "DE | Nachrichten", type: .live, accountID: account.id),
            MediaCategory(id: "movie.demo", name: "Filme", type: .movie, accountID: account.id),
            MediaCategory(id: "series.demo", name: "Serien", type: .series, accountID: account.id)
        ]
        channels = [
            Channel(id: "demo-live-1", accountID: account.id, name: "Demo Sender HD", originalName: "Demo Sender HD", logoURL: nil, streamURL: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8", categoryID: "live.news", epgKey: "demo", listPosition: 0, favorite: true),
            Channel(id: "demo-live-2", accountID: account.id, name: "Demo Sender UHD", originalName: "Demo Sender UHD", logoURL: nil, streamURL: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8", categoryID: "live.news", epgKey: "demo", listPosition: 1)
        ]
        let bundledDemoMovie = Bundle.main.url(forResource: "demo_big_buck_bunny", withExtension: "mp4")?.absoluteString
            ?? "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4"
        movies = [
            Movie(id: "demo-movie-1", accountID: account.id, name: "Demo Film", posterURL: nil, backdropURL: nil, rating: 7.5, year: "2026", streamURL: bundledDemoMovie, plot: "Ein Testfilm für die Oberfläche.", durationSec: 10, remoteID: "", categoryID: "movie.demo", badges: ["HD"], favorite: true)
        ]
        series = [Series(id: "demo-series-1", accountID: account.id, name: "Demo Serie", posterURL: nil, backdropURL: nil, rating: 8.2, year: "2026", plot: "Eine Testserie.", remoteID: "", categoryID: "series.demo", badges: ["HD"], favorite: false)]
        episodes = [
            Episode(id: "demo-episode-1", accountID: account.id, seriesID: "demo-series-1", season: 1, episode: 1, title: "Pilot", streamURL: movies[0].streamURL, imageURL: nil, plot: "Erste Folge", durationSec: 10),
            Episode(id: "demo-episode-2", accountID: account.id, seriesID: "demo-series-1", season: 1, episode: 2, title: "Zweite Folge", streamURL: movies[0].streamURL, imageURL: nil, plot: "Zweite Folge", durationSec: 10)
        ]
        let now = Date()
        epgPrograms = [
            EpgProgram(id: "demo-epg-1", channelKey: "demo", title: "Demo-Nachrichten", description: "Aktuelle Testsendung", start: now.addingTimeInterval(-900), end: now.addingTimeInterval(2700)),
            EpgProgram(id: "demo-epg-2", channelKey: "demo", title: "Demo-Magazin", description: "Nächste Sendung", start: now.addingTimeInterval(2700), end: now.addingTimeInterval(6300))
        ]
        progress[PlaybackProgress.movieKey("demo-movie-1")] = PlaybackProgress(contentKey: PlaybackProgress.movieKey("demo-movie-1"), position: 2, duration: 10, watched: false, updatedAt: now)
    }

    /// Nur für den Stream-Simulationstest (`UITEST_MOCK_BASE`): Sender, die auf einen lokalen Mock-Server (scripts/mock_stream_server.py) zeigen.
    private func seedMockStreams(base: String) {
        guard let account = accounts.first else { return }
        let items: [(String, String)] = [("mock-ok", "ok"), ("mock-404", "404"), ("mock-empty", "empty"), ("mock-garbage", "garbage"), ("mock-slow", "slow"), ("mock-flap", "flap")]
        for (index, item) in items.enumerated() {
            channels.insert(Channel(id: item.0, accountID: account.id, name: "Mock \(item.1)", originalName: "Mock \(item.1)", logoURL: nil, streamURL: "\(base)/\(item.1).m3u8", categoryID: "live.news", epgKey: "", listPosition: -10 + index), at: index)
        }
    }

    /// Nur für Screenshots (`-demoGrid`): 20 Filme und 12 Serien, damit Raster, Spalten und Ränder mit echter Füllung prüfbar sind.
    private func seedGridDemoData() {
        guard let account = accounts.first, let url = movies.first?.streamURL else { return }
        for i in 2...20 {
            movies.append(Movie(id: "demo-movie-\(i)", accountID: account.id, name: "Demo Film \(i)", posterURL: nil, backdropURL: nil, rating: 5 + Double(i % 5), year: "\(2000 + i)", streamURL: url, plot: "", durationSec: 10, remoteID: "", categoryID: "movie.demo", badges: i % 2 == 0 ? ["HD"] : []))
        }
        for i in 2...12 {
            series.append(Series(id: "demo-series-\(i)", accountID: account.id, name: "Demo Serie \(i)", posterURL: nil, backdropURL: nil, rating: 5 + Double(i % 5), year: "\(2010 + i)", plot: "", remoteID: "", categoryID: "series.demo", badges: i % 2 == 0 ? ["HD"] : [], favorite: false))
        }
    }

    /// Nur für den Layout-Audit (`-demoDataStress`): lange, mehrsprachige Namen, viele Gruppen, lange EPG-Titel.
    private func seedStressDemoData() {
        guard let account = accounts.first else { return }
        let longNames = ["#RealityHigh", "Eine außergewöhnlich lange Bezeichnung die über mehrere Zeilen laufen muss", "ملعب الأبطال الدوري الإسباني مباشر", "Arabisch · Vollprogramm International", "A", "Sport 1 HD+ Bundesliga Konferenz Samstag", "SuperLongSingleWordWithoutAnySpacesToBreakTheLayoutAtAll"]
        for i in 0..<30 {
            let n = longNames[i % longNames.count]
            categories.append(MediaCategory(id: "sl.\(i)", name: "\(n) \(i)", type: .live, accountID: account.id))
            categories.append(MediaCategory(id: "sm.\(i)", name: "\(n) \(i)", type: .movie, accountID: account.id))
            categories.append(MediaCategory(id: "ss.\(i)", name: "\(n) \(i)", type: .series, accountID: account.id))
        }
        // Mit Mock-Server (CI): Stress-Sender spielen wirklich, damit Player-Overlays mit langen Titeln gemessen werden.
        let url = ProcessInfo.processInfo.environment["UITEST_MOCK_BASE"].map { "\($0)/ok.m3u8" } ?? "https://example.com/stream.m3u8"
        let now = Date()
        for i in 0..<60 {
            let n = longNames[i % longNames.count]
            channels.append(Channel(id: "st-live-\(i)", accountID: account.id, name: "\(n)", originalName: "\(n) FHD", logoURL: nil, streamURL: url, categoryID: "sl.\(i % 30)", epgKey: "st\(i % 5)", listPosition: 100 + i, favorite: i % 4 == 0))
        }
        for k in 0..<5 {
            for j in 0..<8 {
                epgPrograms.append(EpgProgram(id: "st-epg-\(k)-\(j)", channelKey: "st\(k)", title: longNames[(k + j) % longNames.count], description: String(repeating: "Sehr lange Beschreibung der Sendung. ", count: 12), start: now.addingTimeInterval(Double(j - 1) * 3600), end: now.addingTimeInterval(Double(j) * 3600)))
            }
        }
        for i in 0..<80 {
            movies.append(Movie(id: "st-movie-\(i)", accountID: account.id, name: longNames[i % longNames.count], posterURL: nil, backdropURL: nil, rating: i % 3 == 0 ? 0 : 6.3, year: "2026", streamURL: url, plot: String(repeating: "Handlung ", count: 80), durationSec: 5400, remoteID: "", categoryID: "sm.\(i % 30)", badges: ["4K", "HD", "HDR"]))
        }
        for i in 0..<40 {
            series.append(Series(id: "st-series-\(i)", accountID: account.id, name: longNames[i % longNames.count], posterURL: nil, backdropURL: nil, rating: 7.9, year: "2025", plot: nil, remoteID: "", categoryID: "ss.\(i % 30)", badges: ["4K"], favorite: false))
        }
    }

    /// Nur für UI-Lasttests (`-demoDataLarge`): 40.000 Sender, 60.000 Filme, 20.000 Serien in je 40 Kategorien.
    private func seedLargeDemoData() {
        guard let account = accounts.first else { return }
        for i in 0..<40 {
            categories.append(MediaCategory(id: "live.\(i)", name: "Live Gruppe \(i)", type: .live, accountID: account.id))
            categories.append(MediaCategory(id: "movie.\(i)", name: "Film Gruppe \(i)", type: .movie, accountID: account.id))
            categories.append(MediaCategory(id: "series.\(i)", name: "Serien Gruppe \(i)", type: .series, accountID: account.id))
        }
        let url = "https://example.com/stream.m3u8"
        channels += (0..<40_000).map { i in
            Channel(id: "big-live-\(i)", accountID: account.id, name: "Kanal \(i)", originalName: "Kanal \(i) FHD", logoURL: nil, streamURL: url, categoryID: "live.\(i % 40)", epgKey: "", listPosition: i + 2)
        }
        movies += (0..<60_000).map { i in
            Movie(id: "big-movie-\(i)", accountID: account.id, name: "Spielfilm \(i)", posterURL: nil, backdropURL: nil, rating: 6, year: "2025", streamURL: url, plot: nil, durationSec: 5400, remoteID: "", categoryID: "movie.\(i % 40)")
        }
        series += (0..<20_000).map { i in
            Series(id: "big-series-\(i)", accountID: account.id, name: "Staffel Serie \(i)", posterURL: nil, backdropURL: nil, rating: 7, year: "2025", plot: nil, remoteID: "", categoryID: "series.\(i % 40)", badges: [], favorite: false)
        }
    }

    var activeAccount: PlaylistAccount? {
        if let id = settings.activePlaylistID, let account = accounts.first(where: { $0.id == id }) { return account }
        return accounts.first
    }

    /// Reihenfolge der zuletzt gestarteten Senderliste (wie Android `channelIds`): Hoch/Runter zappt genau in dieser Liste.
    var zapIDs: [String] = []

    /// Nächster/vorheriger Sender mit Umbruch (Android `LiveSession.zap`). `number` = Position in der Liste ab 1.
    func zapChannel(from currentID: String, delta: Int) -> (channel: Channel, number: Int)? {
        var ids = zapIDs
        if !ids.contains(currentID) { ids = visibleChannels.map(\.id) }
        guard let target = ZapOrder.target(ids: ids, current: currentID, delta: delta),
              let channel = channel(withID: ids[target]) else { return nil }
        return (channel, target + 1)
    }

    /// Liste des Schnellzappers: genau die Reihenfolge, in der Hoch/Runter springt (`zapIDs`), sonst alle sichtbaren Sender.
    func quickZapChannels(current: String?) -> [Channel] {
        guard let current, zapIDs.contains(current) else { return visibleChannels }
        return zapIDs.compactMap { channel(withID: $0) }
    }

    func channel(withID id: String) -> Channel? {
        if channelLookupCache == nil {
            channelLookupCache = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return channelLookupCache?[id]
    }

    var isLocked: Bool {
        guard settings.appLock, settings.parentalPinHash != nil else { return false }
        guard let unlockedUntil else { return true }
        return unlockedUntil < Date()
    }

    func isCategoryUnlocked(_ categoryID: String) -> Bool {
        guard let category = categoryIndex[categoryID], category.locked else { return true }
        return unlockedCategoryIDs.contains(categoryID)
    }

    private func isCategoryAccessible(_ categoryID: String) -> Bool {
        guard let category = categoryIndex[categoryID] else { return true }
        guard !category.hidden else { return false }
        return !category.locked || unlockedCategoryIDs.contains(categoryID)
    }

    private func isCategoryCountryVisible(_ category: MediaCategory) -> Bool {
        guard !settings.hiddenCountries.isEmpty else { return true }
        return !settings.hiddenCountries.contains(category.name.countryHint ?? CountryFilter.other)
    }

    var visibleChannels: [Channel] {
        if let visibleChannelsCache { return visibleChannelsCache }
        let result = AppLog.shared.timed("visibleChannels ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.visibleChannels(
                channels: channels,
                categories: categories,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs,
                favoriteKeys: favoriteKeys,
                epgPrograms: settings.showAllAccounts ? epgPrograms : []
            )
        }
        visibleChannelsCache = result
        return result
    }

    var visibleMovies: [Movie] {
        if let visibleMoviesCache { return visibleMoviesCache }
        let result = AppLog.shared.timed("visibleMovies ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.visibleMovies(
                movies: movies,
                categories: categories,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs
            )
        }
        visibleMoviesCache = result
        return result
    }

    var visibleSeries: [Series] {
        if let visibleSeriesCache { return visibleSeriesCache }
        let result = AppLog.shared.timed("visibleSeries ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.visibleSeries(
                series: series,
                categories: categories,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs
            )
        }
        visibleSeriesCache = result
        return result
    }

    /// Kategorie-IDs der Auswahl (bei zusammengelegten Gruppen alle Mitglieder); nil = keine Auswahl.
    func categoryIDs(for selected: String?) -> Set<String>? {
        guard let selected else { return nil }
        return CategoryMerge.memberIDs(of: selected, in: liveCategories + movieCategories + seriesCategories)
    }

    var liveCategories: [MediaCategory] {
        if let liveCategoriesCache { return liveCategoriesCache }
        let result = AppLog.shared.timed("liveCategories ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.categories(
                categories,
                type: .live,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs,
                accountCount: accounts.count
            )
        }
        liveCategoriesCache = result
        return result
    }

    var movieCategories: [MediaCategory] {
        if let movieCategoriesCache { return movieCategoriesCache }
        let result = AppLog.shared.timed("movieCategories ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.categories(
                categories,
                type: .movie,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs,
                accountCount: accounts.count
            )
        }
        movieCategoriesCache = result
        return result
    }

    var seriesCategories: [MediaCategory] {
        if let seriesCategoriesCache { return seriesCategoriesCache }
        let result = AppLog.shared.timed("seriesCategories ohne Zwischenspeicher berechnet") {
            DerivedLibraryComputer.categories(
                categories,
                type: .series,
                settings: settings,
                activeAccount: activeAccount,
                unlockedCategoryIDs: unlockedCategoryIDs,
                accountCount: accounts.count
            )
        }
        seriesCategoriesCache = result
        return result
    }

    var continueWatching: [(key: String, progress: PlaybackProgress)] {
        if let cache = continueCache, cache.progress == progressRevision, cache.derived == derivedRevision { return cache.value }
        let candidates = progress.filter { _, value in !value.watched && value.fraction > 0.03 && value.fraction < 0.97 }
        var result: [(key: String, progress: PlaybackProgress)] = []
        if !candidates.isEmpty {
            // Einmal indizieren statt je Eintrag den ganzen Katalog zu durchsuchen.
            var movieCategory: [String: String] = [:]
            var episodeSeries: [String: String] = [:]
            var seriesCategory: [String: String] = [:]
            var channelCategory: [String: String] = [:]
            if candidates.keys.contains(where: { $0.hasPrefix("movie:") }) {
                for m in movies { movieCategory[PlaybackProgress.movieKey(m.id)] = m.categoryID }
            }
            if candidates.keys.contains(where: { $0.hasPrefix("episode:") }) {
                for e in episodes { episodeSeries[PlaybackProgress.episodeKey(e.id)] = e.seriesID }
                for sr in series { seriesCategory[sr.id] = sr.categoryID }
            }
            if candidates.keys.contains(where: { $0.hasPrefix("live:") }) {
                for c in channels { channelCategory[PlaybackProgress.channelKey(c.id)] = c.categoryID }
            }
            for (key, value) in candidates {
                if key.hasPrefix("movie:"), let category = movieCategory[key], !isCategoryAccessible(category) { continue }
                if key.hasPrefix("episode:"), let seriesID = episodeSeries[key], let category = seriesCategory[seriesID], !isCategoryAccessible(category) { continue }
                if key.hasPrefix("live:"), let category = channelCategory[key], !isCategoryAccessible(category) { continue }
                result.append((key, value))
            }
            result.sort { $0.progress.updatedAt > $1.progress.updatedAt }
        }
        continueCache = (progressRevision, derivedRevision, result)
        return result
    }

    func addAccount(name: String, type: AccountType, serverURL: String, username: String, password: String, m3uURL: String, epgURL: String, allowHTTP: Bool, importNow: Bool = true) async throws {
        var account = PlaylistAccount(
            name: name.isEmpty ? (type == .xtream ? username : "M3U-Zugang") : name,
            type: type,
            serverURL: type == .xtream ? try sanitizeBaseURL(serverURL) : "",
            username: username,
            m3uURL: m3uURL.trimmingCharacters(in: .whitespacesAndNewlines),
            customEpgURL: epgURL.trimmingCharacters(in: .whitespacesAndNewlines),
            allowInsecureHTTP: allowHTTP
        )
        if type == .xtream {
            guard !username.isEmpty, !password.isEmpty else { throw AppError.invalidInput("Benutzername und Passwort fehlen") }
            let status = try await xtream.verify(account: account, password: password)
            account.activeConnections = status.active
            account.maxConnections = status.max
            account.expiresAt = status.expires
        } else {
            guard URL(string: account.m3uURL) != nil else { throw AppError.invalidInput("M3U-Adresse ist ungültig") }
            if let credentials = credentialsFromM3U(account.m3uURL) {
                account.serverURL = credentials.baseURL
                account.username = credentials.username
                account.m3uURL = maskCredentials(in: account.m3uURL, username: credentials.username, password: credentials.password)
            }
        }
        let effectivePassword = type == .m3u && password.isEmpty ? (credentialsFromM3U(m3uURL)?.password ?? "") : password
        if !effectivePassword.isEmpty {
            let status = KeychainStore.set(effectivePassword, key: account.credentialKey)
            guard status == errSecSuccess else { throw AppError.network("Zugangsdaten konnten nicht sicher in der Keychain gespeichert werden") }
        }
        accounts.append(account)
        if settings.activePlaylistID == nil { settings.activePlaylistID = account.id }
        save([.accounts, .settings])
        if importNow {
            do { try await refresh(account: account) } catch {
                // Kein halber Zugang: sonst legt „Speichern" beim zweiten Versuch einen Doppelgänger an.
                deleteAccount(account)
                throw error
            }
        } else if type == .xtream {
            // Erst nur die Gruppen laden; der volle Import folgt nach der Länderwahl.
            categories.removeAll { $0.accountID == account.id }
            categories += await xtream.previewCategories(account: account, password: effectivePassword)
        }
    }

    func deleteAccount(_ account: PlaylistAccount) {
        let removedCounts = (channels.filter { $0.accountID == account.id }.count, movies.filter { $0.accountID == account.id }.count, series.filter { $0.accountID == account.id }.count)
        accounts.removeAll { $0.id == account.id }
        categories.removeAll { $0.accountID == account.id }
        channels.removeAll { $0.accountID == account.id }
        movies.removeAll { $0.accountID == account.id }
        series.removeAll { $0.accountID == account.id }
        episodes.removeAll { $0.accountID == account.id }
        epgPrograms.removeAll { $0.accountID == account.id }
        KeychainStore.delete(account.credentialKey)
        providerScorecard.forget(account.id.uuidString)
        if settings.activePlaylistID == account.id { settings.activePlaylistID = accounts.first?.id }
        save()
        showNotice("Zugang „\(account.name)“ gelöscht (\(removedCounts.0.formatted()) Sender, \(removedCounts.1.formatted()) Filme, \(removedCounts.2.formatted()) Serien).", kind: .success)
    }

    func switchAccount(_ account: PlaylistAccount) {
        settings.activePlaylistID = account.id
        save([.settings])
    }

    func refreshActiveAccount() async {
        if settings.showAllAccounts, accounts.count > 1 {
            var failed = 0
            for account in accounts {
                do { try await refresh(account: account) } catch { failed += 1; lastError = UserMessage.text(error, "Der Zugang „\(account.name)“ konnte nicht aktualisiert werden") }
            }
            if failed == 0 { showNotice("Alle Zugänge sind aktualisiert.", kind: .success) }
            return
        }
        guard let account = activeAccount else { return }
        do {
            try await refresh(account: account)
            showNotice("„\(account.name)“ ist aktualisiert.", kind: .success)
        } catch { lastError = UserMessage.text(error, "Der Zugang konnte nicht aktualisiert werden") }
    }

    /// „Neu zuordnen“ (Android `rebuildCombined`): erst den Senderkatalog abgleichen, dann „Alle Zugänge“ neu zusammenführen.
    func rebuildCombined() async {
        showNotice("Senderkatalog wird abgeglichen …", kind: .info)
        let outcome = await ChannelCatalogUpdate.refresh(force: true)
        CombinedChannels.reloadCatalog()
        invalidateDerivedCaches()
        switch outcome {
        case .updated(let count): showNotice("Katalog aktuell (\(count.formatted()) Sender) – alle Zugänge werden neu zusammengeführt", kind: .success)
        case .failed: showNotice("Internetabgleich nicht möglich – es wird mit dem bisherigen Katalog zusammengeführt", kind: .info)
        case .notDue: showNotice("Alle Zugänge werden neu zusammengeführt", kind: .info)
        }
    }

    func refreshAllAccounts() async {
        for account in accounts {
            do { try await refresh(account: account) } catch { lastError = UserMessage.text(error, "Der Zugang konnte nicht aktualisiert werden") }
        }
    }

    private var epgOverrides = EpgOverrides()
    private static let epgDefaults = UserDefaults.standard
    private var maintenanceRunning = false
    private var lastMaintenance = Date()

    /// EPG nachladen, wenn es fehlt oder veraltet ist (Zeitplan wie Android, `EpgSchedule`).
    func performEpgMaintenance() async {
        for account in accounts {
            let hasSource = account.type == .xtream || !account.customEpgURL.isEmpty
            guard hasSource else { continue }
            let key = "epg_attempt." + account.id.uuidString
            let defaults = Self.epgDefaults
            let has = epgPrograms.contains { $0.accountID == account.id }
            let due = EpgSchedule.shouldLoad(
                hasPrograms: has,
                lastAttempt: defaults.object(forKey: key) as? Date,
                lastSuccess: defaults.object(forKey: key + ".ok") as? Date,
                now: Date(),
                attemptedFormat: defaults.object(forKey: key + ".fmt") as? Int ?? 1
            )
            guard due, !isImporting else { continue }
            defaults.set(Date(), forKey: key)
            defaults.set(EpgSchedule.format, forKey: key + ".fmt")
            do {
                if account.type == .xtream { try await importEPG(account: account) }
                else { try await importEPG(urlString: account.customEpgURL, shiftHours: account.epgShiftHours, accountID: account.id) }
                defaults.set(Date(), forKey: key + ".ok")
            } catch {
                AppLog.shared.error("EPG", "Automatisches Laden fehlgeschlagen (\(account.name))", error)
            }
        }
    }

    /// Programmdaten eines anderen Senders für `channel` wählen; `source == nil` = zurück zur Automatik.
    func useEpg(of source: Channel?, for channel: Channel) {
        if let source {
            guard !source.epgKey.isEmpty else { return }
            let before = epgOverrides.get(channel.id)
            epgOverrides.set(channel.id, .init(key: source.epgKey, original: before?.original ?? channel.epgKey))
        } else {
            epgOverrides.clear(channel.id)
        }
        objectWillChange.send()
    }

    /// „Zurück zur Automatik“ mit Rückgängig.
    func resetEpg(for channel: Channel) {
        let before = epgOverrides.get(channel.id)
        useEpg(of: nil, for: channel)
        guard let before else { return }
        showNotice("Programmdaten von „\(channel.name)“ wieder automatisch.", kind: .success, actionTitle: "Rückgängig") { [weak self] in
            self?.epgOverrides.set(channel.id, before)
            self?.objectWillChange.send()
        }
    }

    func hasEpgOverride(_ channel: Channel) -> Bool { epgOverrides.get(channel.id) != nil }

    /// Andere Sender mit EPG und ähnlichem Namen (zum Wählen der Programmdaten), höchstens 12.
    func epgChoices(for channel: Channel) -> [Channel] {
        let name = SearchText.words(channel.name).joined()
        guard !name.isEmpty else { return [] }
        let prefix = String(name.prefix(6))
        func hit(_ c: Channel, _ needle: String) -> Bool {
            c.id != channel.id && !c.epgKey.isEmpty && SearchText.words(c.name).joined().contains(needle)
        }
        var rows = visibleChannels.filter { hit($0, name) }
        if rows.isEmpty, name.count > 6 { rows = visibleChannels.filter { hit($0, prefix) } }
        return Array(rows.prefix(12))
    }

    /// „Favoriten prüfen“ für einen Zugang: nacheinander je eine Verbindung, nie bei belegtem Zugang.
    func checkFavorites(accountID: UUID, progress: @escaping @Sendable (Int, Int) -> Void) async -> CheckReport {
        let targets = visibleChannels.filter { $0.favorite && $0.accountID == accountID }
        let account = accounts.first { $0.id == accountID }
        let free: Bool? = account.flatMap { ConnectionStatus(account: $0) }.map { !($0.inUse) }
        // Auflösen auf dem Main-Actor vorab; die Prüfung selbst läuft außerhalb.
        var urls: [String: URL] = [:]
        for channel in targets { if let url = playbackURL(for: channel.streamURL, accountID: channel.accountID)?.url { urls[channel.id] = url } }
        let resolvedURLs = urls
        let check = ChannelCheck(
            resolve: { resolvedURLs[$0.id] },
            probe: { await HTTPStreamProbe.probe($0) },
            accountFree: { free }
        )
        return await check.run(targets: targets, progress: progress)
    }

    /// Einmalig: bereits gespeicherte Rohnamen ("TRT 1 FHD", "DE: Avatar 4K") bereinigen und die native Qualität setzen.
    func migrateCleanNamesIfNeeded() async {
        let flag = "namesCleaned.v2"
        guard !UserDefaults.standard.bool(forKey: flag), isLibraryLoaded else { return }
        let oldChannels = channels, oldMovies = movies, oldSeries = series
        let oldCategories = categories
        let newCategories = await Task.detached(priority: .utility) {
            oldCategories.map { category -> MediaCategory in
                var copy = category
                copy.name = GroupNames.display(category.name)
                return copy
            }
        }.value
        let result = await Task.detached(priority: .utility) { () -> ([Channel], [Movie], [Series]) in
            var newChannels = oldChannels
            for i in newChannels.indices {
                let raw = newChannels[i].rawName
                let cleaned = NameCleaning.clean(raw)
                newChannels[i].originalName = raw
                newChannels[i].name = cleaned.name
                newChannels[i].quality = cleaned.resolution
            }
            var newMovies = oldMovies
            for i in newMovies.indices {
                let cleaned = NameCleaning.clean(newMovies[i].rawName)
                newMovies[i].originalName = cleaned.original
                newMovies[i].name = cleaned.name
                newMovies[i].badges = cleaned.resolution.map { [$0] } ?? []
            }
            var newSeries = oldSeries
            for i in newSeries.indices {
                let cleaned = NameCleaning.clean(newSeries[i].rawName)
                newSeries[i].originalName = cleaned.original
                newSeries[i].name = cleaned.name
                newSeries[i].badges = cleaned.resolution.map { [$0] } ?? []
            }
            return (newChannels, newMovies, newSeries)
        }.value
        // Hat sich der Bestand währenddessen geändert (Import), später erneut versuchen.
        guard channels.count == oldChannels.count, movies.count == oldMovies.count, series.count == oldSeries.count else { return }
        guard categories.count == oldCategories.count else { return }
        categories = newCategories
        channels = result.0
        movies = result.1
        series = result.2
        UserDefaults.standard.set(true, forKey: flag)
        save([.categories, .channels, .movies, .series])
    }

    /// Einmalig: gleiche Sender innerhalb eines Zugangs (andere Schreibweise/Qualität) unter einem Gruppenschlüssel zusammenfassen.
    func migrateUnifyVariantsIfNeeded() async {
        let flag = "variantsUnified.v1"
        guard !UserDefaults.standard.bool(forKey: flag), isLibraryLoaded else { return }
        let old = channels
        let result = await Task.detached(priority: .utility) { VariantUnifier.unify(old) }.value
        guard channels.count == old.count else { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard result.moved > 0 else { return }
        // Per ID zuordnen (Bestand kann sich während der Berechnung geändert haben) und nur umgehängte Zeilen anfassen.
        var newKeys: [String: String] = [:]
        for (before, after) in zip(old, result.channels) where before.groupKey != after.groupKey { newKeys[before.id] = after.groupKey }
        var updated = channels
        for i in updated.indices { if let key = newKeys[updated[i].id] { updated[i].groupKey = key } }
        holdCacheInvalidation = true
        channels = updated
        holdCacheInvalidation = false
        derivedRevision += 1
        await warmDerivedCaches()
        AppLog.shared.log("Gruppen", "\(result.moved) Quellen gleicher Sender zusammengefasst")
        save([.channels])
    }

    func performStartupMaintenance() async {
        guard !maintenanceRunning else { return }
        maintenanceRunning = true
        lastMaintenance = Date()
        defer { maintenanceRunning = false }
        await migrateCleanNamesIfNeeded()
        await migrateUnifyVariantsIfNeeded()
        await performEpgMaintenance()
        await refreshDueAccounts(silent: false)
    }

    /// Wird von der App gesetzt: läuft gerade Wiedergabe? Dann wartet die automatische Aktualisierung (außer stark überfällig).
    var isPlaybackActive: @MainActor () -> Bool = { false }
    private var autoRefreshAttempts: [UUID: Date] = [:]
    private var autoRefreshLoop: Task<Void, Never>?
    private var autoRefreshJob: Task<Void, Error>?

    /// Aktualisiert alle Zugänge, deren „alle N Tage“ abgelaufen sind. `silent`: Fehler nur ins Protokoll (Hintergrundtakt).
    func refreshDueAccounts(silent: Bool) async {
        guard isLibraryLoaded else { return }
        for account in accounts where account.autoRefreshDays > 0 {
            let now = Date()
            guard AutoRefreshSchedule.isDue(days: account.autoRefreshDays, lastUpdated: account.lastUpdated, now: now),
                  AutoRefreshSchedule.retryAllowed(lastAttempt: autoRefreshAttempts[account.id], now: now),
                  AutoRefreshSchedule.mayRun(days: account.autoRefreshDays, lastUpdated: account.lastUpdated, now: now, playbackActive: isPlaybackActive()) else { continue }
            autoRefreshAttempts[account.id] = now
            AppLog.shared.log("Zugang", "Automatische Aktualisierung (alle \(account.autoRefreshDays) Tage): \(account.name)")
            let job = Task { @MainActor in try await self.refresh(account: account) }
            autoRefreshJob = job
            defer { autoRefreshJob = nil }
            do { try await job.value } catch {
                if job.isCancelled || error is CancellationError {
                    // Ein Sender startet: Import abgebrochen, der nächste Takt versucht es erneut.
                    autoRefreshAttempts[account.id] = nil
                    AppLog.shared.log("Zugang", "Automatische Aktualisierung abgebrochen (Wiedergabe startet): \(account.name)")
                    return
                }
                if silent { AppLog.shared.error("Zugang", "Automatische Aktualisierung fehlgeschlagen (\(account.name))", error) }
                else { lastError = UserMessage.text(error, "Der Zugang konnte nicht aktualisiert werden") }
            }
        }
    }

    /// Ein Sender startet: ein laufender automatischer Import würde Netz und CPU belegen und den Stream-Start ausbremsen.
    func cancelAutoRefreshForPlayback() { autoRefreshJob?.cancel() }

    /// Prüft alle 30 Minuten, solange die App läuft: Start und Szenenwechsel allein reichen nicht, wenn sie tagelang offen bleibt.
    func startAutoRefreshLoop() {
        guard autoRefreshLoop == nil else { return }
        autoRefreshLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(AutoRefreshSchedule.tick * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refreshDueAccounts(silent: true)
            }
        }
    }

    /// Beim Zurückkehren in die App (tvOS lässt sie oft tagelang suspendiert): EPG- und Zugangs-Wartung nachholen,
    /// wenn der letzte Lauf über 6 Stunden zurückliegt. Die Einzelschritte sind selbst zeit- bzw. altersgesteuert.
    func performResumeMaintenanceIfDue() async {
        guard isLibraryLoaded, !maintenanceRunning, Date().timeIntervalSince(lastMaintenance) > 6 * 3600 else { return }
        await performStartupMaintenance()
        processDueRecordings()
        processDueReminders()
    }

    /// Letzter Ladefehler der Listen (bleibt stehen, bis ein Laden gelingt) – leere Listen zeigen ihn mit „Erneut laden“.
    @Published var loadFailure: String?
    @Published var sportLoadFailed = false

    func refresh(account: PlaylistAccount) async throws {
        do {
            try await performRefresh(account: account)
            loadFailure = nil
        } catch {
            loadFailure = UserMessage.text(error, "Die Inhalte konnten nicht geladen werden")
            throw error
        }
    }

    private func performRefresh(account: PlaylistAccount) async throws {
        let waitStart = Date()
        while isImporting {
            guard Date().timeIntervalSince(waitStart) < 90 else {
                throw AppError.network("Ein Import läuft bereits – bitte später erneut versuchen")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        isImporting = true
        AppLog.shared.mark("Aktualisierung gestartet (\(account.type == .xtream ? "Xtream" : "M3U"))")
        importMessage = "Aktualisiere \(account.name)…"
        defer {
            isImporting = false
            importMessage = ""
        }
        if account.type == .xtream {
            guard let password = KeychainStore.get(account.credentialKey), !password.isEmpty else {
                throw AppError.invalidInput("Passwort fehlt – Zugang bitte neu anlegen")
            }
            async let statusTask = try? xtream.verify(account: account, password: password)
            let hiddenOnImport = settings.dropHiddenCountriesOnImport ? Set(settings.hiddenCountries) : []
            let result = try await xtream.importContent(account: account, password: password, hiddenCountries: hiddenOnImport)
            // Ein fehlgeschlagener Abschnitt darf die vorhandene Bibliothek nicht leeren: alte Zeilen behalten.
            var newCategories = result.categories
            var newChannels = result.channels
            var newMovies = result.movies
            var newSeries = result.series
            for type in result.failed {
                // Nur Gruppen ergänzen, die der Import nicht schon geliefert hat (sonst erscheinen sie doppelt und vermehren sich).
                let delivered = Set(newCategories.map(\.id))
                newCategories += categories.filter { $0.accountID == account.id && $0.type == type && !delivered.contains($0.id) }
                switch type {
                case .live: newChannels = channels.filter { $0.accountID == account.id }
                case .movie: newMovies = movies.filter { $0.accountID == account.id }
                case .series: newSeries = series.filter { $0.accountID == account.id }
                }
            }
            AppLog.shared.mark("Import fertig: \(newChannels.count) Sender, \(newMovies.count) Filme, \(newSeries.count) Serien")
            await replaceContent(accountID: account.id, categories: newCategories, channels: newChannels, movies: newMovies, series: newSeries)
            AppLog.shared.mark("Inhalt übernommen")
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                accounts[index].lastUpdated = Date()
                if let status = await statusTask {
                    accounts[index].activeConnections = status.active
                    accounts[index].maxConnections = status.max
                    accounts[index].expiresAt = status.expires
                }
            }
            if !result.warnings.isEmpty { lastError = result.warnings.joined(separator: "\n") }
            if !account.customEpgURL.isEmpty {
                do {
                    try await importEPG(urlString: account.customEpgURL, shiftHours: account.epgShiftHours, accountID: account.id)
                } catch {
                    lastError = "EPG konnte nicht geladen werden: \(error.localizedDescription)"
                }
            }
        } else {
            try await importM3U(account: account)
            if !account.serverURL.isEmpty, !account.username.isEmpty,
               let password = KeychainStore.get(account.credentialKey), !password.isEmpty,
               let status = try? await xtream.verify(account: account, password: password),
               let index = accounts.firstIndex(where: { $0.id == account.id }) {
                accounts[index].activeConnections = status.active
                accounts[index].maxConnections = status.max
                accounts[index].expiresAt = status.expires
            }
        }
        AppLog.shared.mark("Listen werden aufgebaut")
        await warmDerivedCaches()
        AppLog.shared.mark("Speichern")
        save([.accounts, .categories, .channels, .movies, .series, .episodes])
        AppLog.shared.mark("Aktualisierung abgeschlossen")
    }

    /// Zusammenführen von 100 000+ Zeilen passiert abseits des Hauptthreads; nur das Zuweisen läuft auf dem Main-Actor.
    func replaceContent(accountID: UUID, categories newCategories: [MediaCategory], channels newChannels: [Channel], movies newMovies: [Movie], series newSeries: [Series], episodes newEpisodes: [Episode] = []) async {
        let oldCategories = categories, oldChannels = channels, oldMovies = movies, oldSeries = series, oldEpisodes = episodes
        let favorites = favoriteKeys
        let hidden = settings.dropHiddenCountriesOnImport ? Set(settings.hiddenCountries) : []
        let smartGroups = settings.smartGroups
        let accountExisted = accounts.contains { $0.id == accountID }
        let mergeStart = Date()
        AppLog.shared.log("Import", "Zusammenführen startet: \(newChannels.count) Sender, \(newMovies.count) Filme, \(newSeries.count) Serien, \(newEpisodes.count) Folgen")
        let merged = await Task.detached(priority: .userInitiated) { () -> (categories: [MediaCategory], channels: [Channel], movies: [Movie], series: [Series], episodes: [Episode]) in
            let oldFavoriteChannels = Set(oldChannels.lazy.filter(\.favorite).map(\.id))
            let oldFavoriteMovies = Set(oldMovies.lazy.filter(\.favorite).map(\.id))
            let oldFavoriteSeries = Set(oldSeries.lazy.filter(\.favorite).map(\.id))
            // Sperre/Fixierung/Ausblenden gehören dem Nutzer und müssen eine Aktualisierung überleben.
            let oldFlags = Dictionary(oldCategories.filter { $0.accountID == accountID }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Sammelgruppen („DE“, „EU“) in „Land · Rubrik“ aufteilen, bevor Nutzer-Markierungen übernommen werden.
            var newCategories = newCategories, newChannels = newChannels
            if smartGroups {
                let moved = SmartGroups.apply(accountID: accountID, categories: &newCategories, channels: &newChannels).movedChannels
                if moved > 0 { AppLog.shared.log("Import", "Intelligente Gruppen: \(moved) Sender in Land/Rubrik einsortiert") }
            }
            let carried = newCategories.map { category -> MediaCategory in
                var category = category
                category.name = GroupNames.display(category.name)
                guard let old = oldFlags[category.id] else { return category }
                var copy = category
                copy.locked = old.locked
                copy.pinned = old.pinned
                copy.hidden = old.hidden
                copy.order = old.order
                return copy
            }
            // Optional: Inhalte ausgeblendeter Länder nicht übernehmen (Speicher bei mehreren 180k-Playlists).
            var newMovies = newMovies, newSeries = newSeries, newEpisodes = newEpisodes
            var keptCategories = carried
            if !hidden.isEmpty {
                let names = Dictionary(keptCategories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                func dropped(_ name: String, _ categoryID: String) -> Bool {
                    hidden.contains(names[categoryID]?.countryHint ?? name.countryHint ?? CountryFilter.other)
                }
                newChannels.removeAll { dropped($0.rawName, $0.categoryID) }
                newMovies.removeAll { dropped($0.rawName, $0.categoryID) }
                newSeries.removeAll { dropped($0.rawName, $0.categoryID) }
                let keptSeries = Set(newSeries.map(\.id))
                newEpisodes.removeAll { $0.accountID == accountID && !keptSeries.contains($0.seriesID) }
                keptCategories.removeAll { category in hidden.contains(category.name.countryHint ?? CountryFilter.other) }
            }
            newChannels.removeAll { ChannelNoise.isSeparator($0.rawName) }
            newChannels = VariantUnifier.unify(newChannels).channels
            // Reihenfolge stabil halten: Anbieter liefern die Liste bei jeder Aktualisierung anders sortiert.
            // Bekannte Sender behalten ihre bisherige Position, neue kommen in Anbieter-Reihenfolge ans Ende.
            func orderKey(_ c: Channel) -> String { c.categoryID + "|" + (c.groupKey.isEmpty ? c.name.normalizedChannelGroupKey : c.groupKey) }
            var knownPosition: [String: Int] = [:]
            for old in oldChannels where old.accountID == accountID && old.listPosition >= 0 {
                let key = orderKey(old)
                if let existing = knownPosition[key], existing <= old.listPosition { continue }
                knownPosition[key] = old.listPosition
            }
            if !knownPosition.isEmpty {
                let base = (knownPosition.values.max() ?? 0) + 1
                for index in newChannels.indices {
                    newChannels[index].listPosition = knownPosition[orderKey(newChannels[index])] ?? (base + max(newChannels[index].listPosition, 0))
                }
            }
            // Leere Gruppen (ohne einen einzigen Eintrag) gar nicht erst anlegen.
            let usedLive = Set(newChannels.map(\.categoryID)), usedMovie = Set(newMovies.map(\.categoryID)), usedSeries = Set(newSeries.map(\.categoryID))
            keptCategories.removeAll { category in
                switch category.type {
                case .live: return !usedLive.contains(category.id)
                case .movie: return !usedMovie.contains(category.id)
                case .series: return !usedSeries.contains(category.id)
                }
            }
            var channels = oldChannels.filter { $0.accountID != accountID }
            channels.reserveCapacity(channels.count + newChannels.count)
            for var c in newChannels { c.favorite = oldFavoriteChannels.contains(c.id) || favorites.contains(c.id); channels.append(c) }
            var movies = oldMovies.filter { $0.accountID != accountID }
            movies.reserveCapacity(movies.count + newMovies.count)
            for var m in newMovies { m.favorite = oldFavoriteMovies.contains(m.id) || favorites.contains(m.id); movies.append(m) }
            var series = oldSeries.filter { $0.accountID != accountID }
            series.reserveCapacity(series.count + newSeries.count)
            for var s in newSeries { s.favorite = oldFavoriteSeries.contains(s.id) || favorites.contains(s.id); series.append(s) }
            return (oldCategories.filter { $0.accountID != accountID } + keptCategories, channels, movies, series, oldEpisodes.filter { $0.accountID != accountID } + newEpisodes)
        }.value
        // Während des Zusammenführens kann der Zugang gelöscht oder ein anderer Zugang geändert worden sein:
        // nur die Zeilen dieses Zugangs übernehmen, den Rest aus dem aktuellen Stand behalten.
        if accountExisted && !accounts.contains(where: { $0.id == accountID }) { return }
        // Die abgeleiteten Listen (visibleMovies …) bleiben beim Zuweisen stehen (alter Stand), sonst berechnen die Ansichten
        // sie bei 100 000+ Zeilen auf dem Hauptthread neu (Watchdog-Kill). Der neue Stand wird abseits des Hauptthreads gebaut.
        AppLog.shared.log("Import", "Zusammenführen fertig nach \(String(format: "%.1f", Date().timeIntervalSince(mergeStart))) s, Zuweisen startet")
        holdCacheInvalidation = true
        categories = categories.filter { $0.accountID != accountID } + merged.categories.filter { $0.accountID == accountID }
        channels = channels.filter { $0.accountID != accountID } + merged.channels.filter { $0.accountID == accountID }
        movies = movies.filter { $0.accountID != accountID } + merged.movies.filter { $0.accountID == accountID }
        series = series.filter { $0.accountID != accountID } + merged.series.filter { $0.accountID == accountID }
        episodes = episodes.filter { $0.accountID != accountID } + merged.episodes.filter { $0.accountID == accountID }
        holdCacheInvalidation = false
        AppLog.shared.log("Import", "Zuweisen fertig")
        derivedRevision += 1
        await warmDerivedCaches()
    }

    private func importM3U(account: PlaylistAccount) async throws {
        let storedPassword = KeychainStore.get(account.credentialKey) ?? ""
        let downloadURLString = revealCredentials(in: account.m3uURL, username: account.username, password: storedPassword)
        guard let url = URL(string: downloadURLString) else { throw AppError.invalidInput("M3U-Adresse ist ungültig") }
        if url.isInsecureHTTP && !account.allowInsecureHTTP { throw AppError.network("HTTP ist für diesen Zugang gesperrt") }

        let snapshot: M3UImportSnapshot
        if url.pathExtension.lowercased() == "gz" {
            var request = URLRequest(url: url)
            request.timeoutInterval = 90
            let (downloadedURL, response) = try await URLSession.shared.download(for: request, delegate: NoDowngradeRedirect.shared)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw AppError.network("Server antwortet mit HTTP \(http.statusCode)")
            }
            let localURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m3u.gz")
            try FileManager.default.moveItem(at: downloadedURL, to: localURL)
            defer { try? FileManager.default.removeItem(at: localURL) }
            snapshot = try await Task.detached(priority: .userInitiated) {
                let playlistURL = try GzipDecoder.decompressFileIfNeeded(localURL)
                defer {
                    if playlistURL != localURL { try? FileManager.default.removeItem(at: playlistURL) }
                }
                return try M3UImportWorker.snapshot(fileURL: playlistURL, accountID: account.id, username: account.username, password: storedPassword)
            }.value
        } else {
            snapshot = try await M3UImportWorker.stream(url: url, accountID: account.id, username: account.username, password: storedPassword)
        }

        await replaceContent(accountID: account.id, categories: snapshot.categories, channels: snapshot.channels, movies: snapshot.movies, series: snapshot.series, episodes: snapshot.episodes)
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index].lastUpdated = Date()
            accounts[index].headerEpgURL = snapshot.headerEPG ?? ""
        }
        let epgURL = snapshot.headerEPG?.isEmpty == false ? snapshot.headerEPG : (account.customEpgURL.isEmpty ? nil : account.customEpgURL)
        if let epgURL {
            do {
                try await importEPG(urlString: epgURL, shiftHours: account.epgShiftHours, accountID: account.id)
            } catch {
                lastError = "EPG konnte nicht geladen werden: \(error.localizedDescription)"
            }
        }
    }

    func importEPG(urlString: String, shiftHours: Int = 0, accountID: UUID? = nil) async throws {
        guard let url = URL(string: urlString) else { return }
        if let accountID, let account = accounts.first(where: { $0.id == accountID }), url.isInsecureHTTP && !account.allowInsecureHTTP {
            throw AppError.network("HTTP ist für diesen Zugang gesperrt")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let (downloadedURL, response) = try await URLSession.shared.download(for: request, delegate: NoDowngradeRedirect.shared)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError.network("EPG-Server antwortet mit HTTP \(http.statusCode)")
        }
        let localURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xmltv-download")
        try FileManager.default.moveItem(at: downloadedURL, to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }
        // Nur Sender dieses Zugangs und nur ein Zeitfenster (−24 h … +3 Tage) behalten; das Filtern passiert abseits des Hauptthreads.
        let ownChannels = channels
        let window = Date().addingTimeInterval(-24 * 3600)...Date().addingTimeInterval(3 * 86_400)
        let result = try await Task.detached(priority: .userInitiated) { () throws -> (programs: [EpgProgram], displayNames: [String: [String]]) in
            // Schlüssel (roh/normalisiert) plus bereinigte IDs und Namen: Sender ohne passende EPG-ID werden über den XMLTV-Anzeigenamen gefunden.
            let (wanted, wantedNames): (Set<String>?, Set<String>?) = {
                let relevant = ownChannels.filter { accountID == nil || $0.accountID == accountID }
                var keys = Set<String>(), names = Set<String>()
                for c in relevant {
                    if !c.epgKey.isEmpty {
                        keys.insert(c.epgKey); keys.insert(c.epgKey.normalizedMatchKey)
                        let id = NameNormalizer.normalizeEpgId(c.epgKey)
                        if !id.isEmpty { names.insert(id) }
                    }
                    let name = NameNormalizer.normalize(c.name)
                    if !name.isEmpty { names.insert(name) }
                }
                return (keys.isEmpty && names.isEmpty) ? (nil, nil) : (keys, names)
            }()
            let xmlURL = try GzipDecoder.decompressFileIfNeeded(localURL)
            defer {
                if xmlURL != localURL { try? FileManager.default.removeItem(at: xmlURL) }
            }
            guard let stream = InputStream(url: xmlURL) else { throw AppError.decoding("EPG-Datei konnte nicht gelesen werden") }
            let parser = XMLTVParser()
            let feed = parser.parse(stream: stream, wantedChannels: wanted, wantedNames: wantedNames, window: window)
            return (feed.programs, parser.displayNames)
        }.value
        let current = epgPrograms
        let parsed = result.programs
        let combined = await Task.detached(priority: .userInitiated) { () -> [EpgProgram] in
            let delta = TimeInterval(shiftHours * 3600)
            var imported = parsed
            if shiftHours != 0 {
                for i in imported.indices {
                    imported[i].start = imported[i].start.addingTimeInterval(delta)
                    imported[i].end = imported[i].end.addingTimeInterval(delta)
                }
            }
            var kept: [EpgProgram]
            if let accountID {
                for i in imported.indices { imported[i].accountID = accountID }
                // Ersatz-Programm (id „fb:“) bleibt bis zur nächsten Drosselung stehen, außer der Anbieter liefert den Sender jetzt selbst.
                let covered = Set(imported.lazy.map(\.channelKey))
                kept = current.filter { !($0.accountID == accountID && (!$0.id.hasPrefix("fb:") || covered.contains($0.channelKey))) }
            } else {
                kept = current.filter { $0.accountID != nil }
            }
            kept.append(contentsOf: imported)
            return kept
        }.value
        epgPrograms = combined
        save([.epg])
        if let accountID {
            // Sender ohne passende EPG-ID über bereinigte ID/Anzeigename zuordnen (Android `matchRow`), danach erst der Ersatz-EPG.
            let covered = Set(parsed.map(\.channelKey))
            let rows = channels.filter { $0.accountID == accountID }.map { EpgNameMatcher.Row(id: $0.id, name: $0.name, epgKey: $0.epgKey) }
            let names = result.displayNames
            let matches = await Task.detached(priority: .userInitiated) { EpgNameMatcher.match(rows: rows, displayNames: names, keysWithPrograms: covered) }.value
            applyEpgKeys(matches)
            await importFallbackEPG(accountID: accountID)
            // „Alle Zugänge“: die Programm-Fingerabdrücke wirken erst, wenn die Zusammenführung neu berechnet wird.
            if settings.showAllAccounts, accounts.count > 1 { invalidateDerivedCaches() }
        }
    }

    /// Übernimmt zugeordnete EPG-Schlüssel in die Senderliste (gilt bis zur nächsten Playlist-Aktualisierung, dann ordnet der nächste Import neu zu).
    private func applyEpgKeys(_ keys: [String: String]) {
        guard !keys.isEmpty else { return }
        var updated = channels
        var changed = 0
        for index in updated.indices {
            if let key = keys[updated[index].id], updated[index].epgKey != key { updated[index].epgKey = key; changed += 1 }
        }
        guard changed > 0 else { return }
        channels = updated
        AppLog.shared.log("EPG", "\(changed) Sender über ID/Namen dem Programm zugeordnet")
        save([.channels])
    }

    /// Ersatzquelle: Sender ohne Programm (Abdeckung < 60 %) aus einer öffentlichen XMLTV-Liste füllen, gedrosselt.
    func importFallbackEPG(accountID: UUID) async {
        // Sender ohne EPG-ID bekommen einen Schlüssel aus dem bereinigten Namen, damit auch sie Ersatz-Programm erhalten.
        func fallbackKey(_ c: Channel) -> String? {
            if !c.epgKey.isEmpty { return c.epgKey }
            let name = NameNormalizer.normalize(c.name)
            return name.isEmpty ? nil : "fbn:" + name
        }
        let mine = channels.filter { $0.accountID == accountID && fallbackKey($0) != nil }
        guard !mine.isEmpty else { return }
        let have = Set(epgPrograms.lazy.filter { $0.accountID == accountID }.map(\.channelKey))
        let unmatched = mine.filter { !have.contains(fallbackKey($0) ?? "") }
        guard !unmatched.isEmpty, Double(mine.count - unmatched.count) / Double(mine.count) < FallbackEpg.threshold else { return }
        let signature = FallbackEpg.signature(unmatched.map(\.id))
        let gate = FallbackEpgGate()
        let now = Date()
        guard gate.allowed(account: accountID.uuidString, signature: signature, now: now),
              let url = URL(string: FallbackEpg.sourceURL(country: Locale.current.region?.identifier ?? "", language: Locale.current.language.languageCode?.identifier ?? "")) else { return }
        var matched: Int?
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 90
            let (downloaded, response) = try await URLSession.shared.download(for: request, delegate: NoDowngradeRedirect.shared)
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xmltv-fallback")
            try FileManager.default.moveItem(at: downloaded, to: local)
            defer { try? FileManager.default.removeItem(at: local) }
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { throw AppError.network("Ersatz-EPG nicht erreichbar") }
            let wanted = unmatched.map { (id: $0.id, name: $0.name) }
            let result = try await Task.detached(priority: .utility) { () -> ([EpgProgram], [String: String]) in
                let xml = try GzipDecoder.decompressFileIfNeeded(local)
                defer { if xml != local { try? FileManager.default.removeItem(at: xml) } }
                guard let stream = InputStream(url: xml) else { throw AppError.decoding("Ersatz-EPG nicht lesbar") }
                let parsed = XMLTVParser().parse(stream: stream, maxPrograms: 400_000, window: Date().addingTimeInterval(-24 * 3600)...Date().addingTimeInterval(3 * 86_400))
                let map = FallbackEpg.match(unmatched: wanted, xmltv: parsed.channels)
                return (parsed.programs.filter { p in map.values.contains(p.channelKey) }, map)
            }.value
            let byKey = Dictionary(grouping: result.0, by: \.channelKey)
            var added: [EpgProgram] = []
            var count = 0
            var assigned: [String: String] = [:]
            for channel in unmatched {
                guard let key = result.1[channel.id], let rows = byKey[key], let target = fallbackKey(channel) else { continue }
                count += 1
                if channel.epgKey.isEmpty { assigned[channel.id] = target }
                added += rows.map { var r = $0; r.accountID = accountID; r.channelKey = target; r.id = "fb:\(r.id):\(target)"; return r }
            }
            if !added.isEmpty { epgPrograms.append(contentsOf: added); applyEpgKeys(assigned); save([.epg]) }
            matched = count
        } catch {
            AppLog.shared.error("EPG", "Ersatzquelle", error)
        }
        gate.record(account: accountID.uuidString, signature: signature, now: now, matched: matched)
    }

    /// TMDB-Startseitenlisten; leer ohne Schlüssel oder bei ausgeschalteten Online-Zusatzinfos.
    /// Die Reihenfolge richtet sich nach den häufigsten Genres der Favoriten (über die Titel-Treffer in der Bibliothek).
    func tmdbHomeRows() async -> [String: [TmdbRecommendation]] {
        guard settings.onlineExtras && settings.tmdbEnabled,
              let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else { return [:] }
        var rows = await tmdbCatalog.load(apiKey: apiKey)
        let favoriteTitles = visibleMovies.filter(\.favorite).map(\.name) + visibleSeries.filter(\.favorite).map(\.name)
        guard !favoriteTitles.isEmpty else { return rows }
        let all = rows.values.joined()
        let genresPerFavorite = favoriteTitles.compactMap { name -> [String]? in
            all.first { rec in
                TmdbTitleMatcher.compare(catalogTitles: [rec.title] + (rec.originalTitle.map { [$0] } ?? []), libraryTitle: name) == .exact
            }?.genres
        }
        let preferred = GenreRanking.preferredGenres(genresPerFavorite)
        for key in rows.keys { rows[key] = GenreRanking.rank(rows[key] ?? [], preferred: preferred, genres: { $0.genres }) }
        return rows
    }

    private func shift(_ rows: [EpgProgram], hours: Int) -> [EpgProgram] {
        guard hours != 0 else { return rows }
        let delta = TimeInterval(hours * 3600)
        return rows.map { row in
            var copy = row
            copy.start = row.start.addingTimeInterval(delta)
            copy.end = row.end.addingTimeInterval(delta)
            return copy
        }
    }

    func importEPG(account: PlaylistAccount) async throws {
        guard account.type == .xtream, let password = KeychainStore.get(account.credentialKey) else { return }
        try await importEPG(urlString: xtream.xmltvURL(account: account, password: password), shiftHours: account.epgShiftHours, accountID: account.id)
    }

    /// Vergleicht gespeichertes EPG und Kurz-EPG des Anbieters an einigen Sendern. Ändert nichts; liefert den Vorschlag (zusätzliche Stunden).
    func detectEPGShift(account: PlaylistAccount) async -> EpgOffsetFinding? {
        guard account.type == .xtream, let password = KeychainStore.get(account.credentialKey) else { return nil }
        let now = Date()
        let window = now.addingTimeInterval(-EpgOffsetDetector.windowSeconds)...now.addingTimeInterval(EpgOffsetDetector.windowSeconds)
        var byKey: [String: [EpgProgram]] = [:]
        for p in epgPrograms where p.accountID == account.id && window.contains(p.start) { byKey[p.channelKey.normalizedMatchKey, default: []].append(p) }
        var votes: [Int] = []
        for channel in channels where channel.accountID == account.id && !channel.epgKey.isEmpty {
            if votes.count >= EpgOffsetDetector.sampleChannels { break }
            guard let streamID = channel.id.components(separatedBy: ":live:").last, streamID != channel.id,
                  let stored = byKey[channel.epgKey.normalizedMatchKey], !stored.isEmpty,
                  let live = try? await xtream.shortEpg(account: account, password: password, streamID: streamID) else { continue }
            if let vote = EpgOffsetDetector.vote(stored: stored.map { EpgShow(title: $0.title, start: $0.start) }, live: live, maxHours: 12) { votes.append(vote) }
        }
        return EpgOffsetDetector.suggest(votes: votes)
    }

    func importEPGFromActiveXtream() async throws {
        if settings.showAllAccounts, accounts.count > 1 {
            for account in accounts { try? await importEPG(account: account) }
            return
        }
        guard let account = activeAccount else { return }
        try await importEPG(account: account)
    }

    func enrichMovie(_ movie: Movie) async {
        guard let index = movies.firstIndex(where: { $0.id == movie.id }) else { return }
        var enriched = movie
        if movie.remoteID.isEmpty == false,
           let account = accounts.first(where: { $0.id == movie.accountID }),
           account.type == .xtream,
           let password = KeychainStore.get(account.credentialKey),
           let providerEnriched = try? await xtream.vodInfo(account: account, password: password, movie: movie) {
            enriched = providerEnriched
        }
        if settings.onlineExtras && settings.tmdbEnabled,
           let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty,
           let metadata = try? await tmdb.searchMovie(title: searchableTitle(enriched.name), year: enriched.year, apiKey: apiKey) {
            if enriched.posterURL == nil { enriched.posterURL = metadata.posterURL }
            if enriched.backdropURL == nil { enriched.backdropURL = metadata.backdropURL }
            if enriched.plot == nil { enriched.plot = metadata.overview }
            if enriched.rating == nil { enriched.rating = metadata.rating }
            if enriched.year == nil { enriched.year = metadata.year }
        }
        if enriched != movie {
            // Index nach den Netzwerkaufrufen neu bestimmen (Aktualisierung/Konto löschen kann das Array verändert haben).
            guard let current = movies.firstIndex(where: { $0.id == movie.id }) else { return }
            enriched.favorite = movies[current].favorite
            movies[current] = enriched
            save([.movies])
        }
    }

    func enrichSeries(_ series: Series) async {
        guard settings.onlineExtras && settings.tmdbEnabled,
              let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty,
              let index = self.series.firstIndex(where: { $0.id == series.id }),
              let metadata = try? await tmdb.searchSeries(title: searchableTitle(series.name), year: series.year, apiKey: apiKey) else { return }
        var enriched = series
        // Alte Einträge können eine unbrauchbare Liste als Text enthalten – dann gilt das Bild als fehlend.
        enriched.posterURL = ImageURL.clean(enriched.posterURL)
        enriched.backdropURL = ImageURL.clean(enriched.backdropURL)
        if enriched.posterURL == nil { enriched.posterURL = metadata.posterURL }
        if enriched.backdropURL == nil { enriched.backdropURL = metadata.backdropURL }
        if enriched.plot == nil { enriched.plot = metadata.overview }
        if enriched.rating == nil { enriched.rating = metadata.rating }
        if enriched.year == nil { enriched.year = metadata.year }
        if enriched != series {
            guard let current = self.series.firstIndex(where: { $0.id == series.id }) else { return }
            enriched.favorite = self.series[current].favorite
            self.series[current] = enriched
            save([.series])
        }
    }

    /// Handauswahl: TMDB-Treffer zu einem Suchtext (nur mit Schlüssel und eingeschalteten Online-Zusatzinfos).
    func tmdbCandidates(series: Bool, query: String) async throws -> [TmdbCandidate] {
        guard settings.onlineExtras && settings.tmdbEnabled,
              let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else {
            throw AppError.invalidInput("TMDB ist aus oder es fehlt der API-Schlüssel (Einstellungen → Sport & Online-Zusatzinfos)")
        }
        return try await tmdb.candidates(series: series, query: query, apiKey: apiKey)
    }

    /// Gewählten Treffer übernehmen – anders als die automatische Anreicherung überschreibt das vorhandene Werte.
    func applyTmdb(_ candidate: TmdbCandidate, movieID: String? = nil, seriesID: String? = nil) {
        let m = candidate.metadata
        if let movieID, let i = movies.firstIndex(where: { $0.id == movieID }) {
            if let v = m.posterURL { movies[i].posterURL = v }
            if let v = m.backdropURL { movies[i].backdropURL = v }
            if let v = m.overview { movies[i].plot = v }
            if let v = m.rating { movies[i].rating = v }
            if let v = m.year { movies[i].year = v }
            save([.movies])
        } else if let seriesID, let i = series.firstIndex(where: { $0.id == seriesID }) {
            if let v = m.posterURL { series[i].posterURL = v }
            if let v = m.backdropURL { series[i].backdropURL = v }
            if let v = m.overview { series[i].plot = v }
            if let v = m.rating { series[i].rating = v }
            if let v = m.year { series[i].year = v }
            save([.series])
        }
    }

    private func searchableTitle(_ title: String) -> String {
        TitleCleaner.clean(MediaTitle.parse(title).title).title
    }

    func loadEpisodes(for series: Series) async throws -> [Episode] {
        let result = try await loadOwnEpisodes(for: series)
        prefetchAlternateEpisodes(for: series)
        return result
    }

    private func loadOwnEpisodes(for series: Series) async throws -> [Episode] {
        if let cached = episodesForSeries(series.id), !cached.isEmpty { return cached }
        guard let account = accounts.first(where: { $0.id == series.accountID }), account.type == .xtream,
              let password = KeychainStore.get(account.credentialKey) else { return [] }
        let result = try await xtream.seriesEpisodes(account: account, password: password, series: series)
        episodes.removeAll { $0.seriesID == series.id }
        episodes.append(contentsOf: result)
        save([.episodes])
        return result
    }

    func episodesForSeries(_ seriesID: String) -> [Episode]? {
        let rows = episodes.filter { $0.seriesID == seriesID }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        return rows.isEmpty ? nil : rows
    }

    func playbackItem(for channel: Channel, includeNowTitle: Bool = true) -> PlaybackItem {
        let preferred = preferredVariant(for: channel)
        let sources = orderedSources(for: channel, preferred: preferred)
        return PlaybackItem(
            id: channel.id,
            title: channel.name,
            subtitle: includeNowTitle ? nowNext(for: channel).now?.title : nil,
            streamURL: preferred.streamURL,
            accountID: channel.accountID,
            contentKey: PlaybackProgress.channelKey(channel.id),
            isLive: true,
            headers: preferred.headers,
            fallbackStreamURLs: sources.dropFirst().map(\.streamURL),
            sourceNames: sources.map { $0.rawName.isEmpty ? $0.name : $0.rawName }
        )
    }

    /// Quellen eines Inhalts aus „Alle Zugänge“ nach Android-`SourceRanker`, danach Mobilfunk-Schutz; bei einer einzigen Quelle unverändert.
    private func rankedByRanker<T>(_ all: [T], account: (T) -> UUID, id: (T) -> String, name: (T) -> String, streamURL: (T) -> String, preferredAccount: UUID? = nil) -> [T] {
        guard all.count > 1 else { return all }
        let cutoff = Date().addingTimeInterval(-3 * 24 * 3600)
        let remembered = all.first { (settings.workingStreamURLs[streamURL($0)] ?? .distantPast) > cutoff }
        let statuses = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, ConnectionStatus(account: $0)) })
        var context = SourceRanker.Context()
        context.rememberedID = remembered.map(id)
        context.preferredAccount = preferredAccount
        context.isFull = { statuses[$0]??.full ?? false }
        context.freeSlots = { accountID in
            guard let status = statuses[accountID] ?? nil else { return nil }
            return status.max <= 0 ? 1_000 : Swift.max(0, status.max - status.active)
        }
        let order = combinedAccountOrder
        context.accountRank = { order.firstIndex(of: $0) ?? Int.max }
        let candidates = all.map { item in
            SourceRanker.Candidate(item: item, id: id(item), account: account(item), quality: MobileQualityOrder.label(forName: name(item)), qualityRank: -qualityRank(name(item)), language: nil)
        }
        let ranked = SourceRanker.rank(candidates, context)
        return MobileQualityOrder.order(ranked, level: mobileLevel()) { MobileQualityOrder.label(forName: name($0)) }
    }

    func rankedSources(for movie: Movie) -> [Movie] {
        let all = [movie] + CombinedVod.alternates(forMovie: movie.id).filter { $0.streamURL != movie.streamURL }
        return sameAccountUnlessAutoSwitch(rankedByRanker(all, account: \.accountID, id: \.id, name: \.name, streamURL: \.streamURL), own: movie.accountID, account: \.accountID)
    }

    /// Dieselbe Folge in anderen Zugängen (nur wenn „Folgen aus anderen Zugängen“ an ist und deren Folgenlisten geladen sind).
    func rankedSources(for episode: Episode, preferredAccount: UUID? = nil) -> [Episode] {
        guard settings.episodeAlternates else { return [episode] }
        let lists = CombinedVod.alternates(forSeries: episode.seriesID).compactMap { episodesForSeries($0.id) }
        let all = [episode] + EpisodeAlternates.match(season: episode.season, episode: episode.episode, in: lists).filter { $0.streamURL != episode.streamURL }
        return sameAccountUnlessAutoSwitch(rankedByRanker(all, account: \.accountID, id: \.id, name: \.title, streamURL: \.streamURL, preferredAccount: preferredAccount), own: episode.accountID, account: \.accountID)
    }

    /// Folgenlisten der Doppelgänger-Serien anderer Zugänge im Hintergrund laden (nur bei eingeschalteter Option).
    private func prefetchAlternateEpisodes(for series: Series) {
        guard settings.episodeAlternates else { return }
        let others = CombinedVod.alternates(forSeries: series.id)
        guard !others.isEmpty else { return }
        Task { for other in others { _ = try? await loadEpisodes(for: other) } }
    }

    func playbackItem(for movie: Movie) -> PlaybackItem {
        let key = PlaybackProgress.movieKey(movie.id)
        let sources = rankedSources(for: movie)
        let head = sources.first ?? movie
        return PlaybackItem(
            id: movie.id,
            title: movie.name,
            subtitle: movie.year,
            streamURL: head.streamURL,
            accountID: head.accountID,
            contentKey: key,
            startPosition: progress[key]?.position ?? 0,
            headers: head.headers,
            fallbackStreamURLs: [].appendingMissing(sources.dropFirst().map(\.streamURL).filter { $0 != head.streamURL })
        )
    }

    func playbackItem(for episode: Episode, preferredAccount: UUID? = nil) -> PlaybackItem {
        let seriesName = series.first(where: { $0.id == episode.seriesID })?.name
        let key = PlaybackProgress.episodeKey(episode.id)
        let sources = rankedSources(for: episode, preferredAccount: preferredAccount)
        let head = sources.first ?? episode
        return PlaybackItem(
            id: episode.id,
            title: episode.title,
            subtitle: [seriesName, episode.code].compactMap { $0 }.joined(separator: " · "),
            streamURL: head.streamURL,
            accountID: head.accountID,
            contentKey: key,
            startPosition: progress[key]?.position ?? 0,
            headers: head.headers,
            fallbackStreamURLs: sources.dropFirst().map(\.streamURL).filter { $0 != head.streamURL },
            seriesID: episode.seriesID,
            season: episode.season,
            episode: episode.episode
        )
    }

    func nextPlaybackItem(after item: PlaybackItem?) -> PlaybackItem? {
        guard let item, let seriesID = item.seriesID, let season = item.season, let episode = item.episode else { return nil }
        let rows = episodes.filter { $0.seriesID == seriesID }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        guard let next = rows.first(where: { ($0.season, $0.episode) > (season, episode) }) else { return nil }
        return playbackItem(for: next, preferredAccount: item.accountID)
    }

    func variants(for channel: Channel) -> [Channel] {
        let key = channel.groupKey.isEmpty ? channel.name.normalizedChannelGroupKey : channel.groupKey
        return channels.filter { row in
            guard row.accountID == channel.accountID && row.categoryID == channel.categoryID else { return false }
            let rowKey = row.groupKey.isEmpty ? row.name.normalizedChannelGroupKey : row.groupKey
            return rowKey == key || row.id == channel.id
        }
            .sorted { qualityRank($0.name) > qualityRank($1.name) }
    }

    /// Quellen eines Senders in Wechselreihenfolge: Zugang A Quelle 1, Zugang B Quelle 1, Zugang A Quelle 2, Zugang B Quelle 2 …
    /// Zugangs-IDs in der gewählten Rangfolge („Alle Zugänge“).
    var combinedAccountOrder: [UUID] { CombinedConfig.ranked(order: settings.combinedOrder, all: accounts.map(\.id)) }

    /// „Automatisch zur nächsten Quelle“ aus: nur Quellen desselben Zugangs als Ausweichquellen.
    private func sameAccountUnlessAutoSwitch<T>(_ items: [T], own: UUID, account: (T) -> UUID) -> [T] {
        settings.combinedAutoSwitch ? items : items.filter { account($0) == own }
    }

    func orderedSources(for channel: Channel, preferred: Channel) -> [Channel] {
        var seen = Set<String>()
        var rows: [Channel] = []
        let alternates = CombinedChannels.alternates(for: preferred.id) + CombinedChannels.alternates(for: channel.id)
        for row in [preferred] + variants(for: preferred) + alternates where seen.insert(row.streamURL).inserted {
            rows.append(row)
        }
        let order = combinedAccountOrder
        let ordered = PlaylistSources.order(rows, account: \.accountID) { order.firstIndex(of: $0) ?? Int.max }
        return sameAccountUnlessAutoSwitch(MobileQualityOrder.order(ordered, level: mobileLevel()) { MobileQualityOrder.label(forName: $0.name) }, own: preferred.accountID, account: \.accountID)
    }

    func fallbackStreamURLs(for channel: Channel) -> [String] {
        var urls = variants(for: channel).filter { $0.streamURL != channel.streamURL }.map(\.streamURL)
        // Gleicher Sender in anderen Zugängen („Alle Zugänge“) als weitere Ausweichquellen.
        for other in CombinedChannels.alternates(for: channel.id) where (settings.combinedAutoSwitch || other.accountID == channel.accountID) && other.streamURL != channel.streamURL && !urls.contains(other.streamURL) {
            urls.append(other.streamURL)
        }
        return urls
    }

    /// Mobilfunk-Schutz (Android `MobileQualityOrder`): gilt nur über Mobilfunk, entfernt nie eine Variante.
    private func mobileLevel() -> MobileQualityLevel {
        MobileQualityOrder.effective(MobileQualityLevel(setting: settings.mobileQuality), cellular: TransportMonitor.shared.isCellular)
    }

    private func preferredVariant(for channel: Channel) -> Channel {
        var rows = variants(for: channel)
        let cutoff = Date().addingTimeInterval(-3 * 24 * 3600)
        let remembered = rows.first(where: { row in
            guard let date = settings.workingStreamURLs[row.streamURL] else { return false }
            return date > cutoff
        })
        guard settings.automaticOptimization else { return remembered ?? channel }
        let level = mobileLevel()
        guard level != .off else { return remembered ?? channel }
        // Gleiche Höhe behält die bisherige Reihenfolge: bewährte Adresse zuerst, dann nach Qualität.
        if let remembered, let index = rows.firstIndex(where: { $0.id == remembered.id }) {
            rows.insert(rows.remove(at: index), at: 0)
        }
        return MobileQualityOrder.order(rows, level: level) { MobileQualityOrder.label(forName: $0.name) }.first ?? channel
    }

    func recordWorkingStream(_ item: PlaybackItem) {
        // Höchstens alle 6 h je Adresse: Jede Änderung an `settings` zeichnet sonst alle Ansichten neu und filtert die Senderliste.
        if let last = settings.workingStreamURLs[item.streamURL], Date().timeIntervalSince(last) < 6 * 3600 { return }
        settings.workingStreamURLs[item.streamURL] = Date()
        if settings.workingStreamURLs.count > 400 {
            settings.workingStreamURLs = settings.workingStreamURLs.filter { $0.value > Date().addingTimeInterval(-14 * 24 * 3600) }
        }
        save([.settings])
    }

    /// Passwort aus dem Schlüsselbund; fehlt es, übernimmt der Zugang es von einem Doppelgänger (gleicher Server + Benutzer).
    func storedPassword(for account: PlaylistAccount) -> String? {
        if let own = KeychainStore.get(account.credentialKey), !own.isEmpty { return own }
        for other in accounts where other.id != account.id && other.type == account.type
            && other.username == account.username && other.serverURL == account.serverURL {
            if let shared = KeychainStore.get(other.credentialKey), !shared.isEmpty {
                KeychainStore.set(shared, key: account.credentialKey)
                AppLog.shared.log("Schlüsselbund", "Passwort von gleichem Zugang übernommen")
                return shared
            }
        }
        return nil
    }

    /// Neues Passwort für einen bestehenden Zugang (Xtream wird vorher beim Server geprüft).
    func updatePassword(_ password: String, for account: PlaylistAccount) async throws {
        guard !password.isEmpty else { throw AppError.invalidInput("Passwort fehlt") }
        // Erst speichern, dann prüfen: Eine fehlgeschlagene Anbieter-Prüfung (Verbindungslimit, Netz, Ablauf) darf ein richtiges Passwort nicht verwerfen.
        guard KeychainStore.set(password, key: account.credentialKey) == errSecSuccess else {
            throw AppError.network("Zugangsdaten konnten nicht sicher in der Keychain gespeichert werden")
        }
        guard account.type == .xtream else {
            showNotice("Passwort für „\(account.name)“ gespeichert.", kind: .success)
            return
        }
        do {
            _ = try await xtream.verify(account: account, password: password)
            showNotice("Passwort für „\(account.name)“ gespeichert.", kind: .success)
        } catch {
            showNotice("Passwort für „\(account.name)“ gespeichert, aber der Anbieter hat es nicht bestätigt: \(UserMessage.text(error, "Prüfung fehlgeschlagen"))", kind: .error)
        }
    }

    func playbackURL(for streamURL: String, accountID: UUID) -> (url: URL, headers: [String: String])? {
        if streamURL.hasPrefix("/") {
            return (URL(fileURLWithPath: streamURL), [:])
        }
        // Ausweichquellen aus anderen Zugängen („Alle Zugänge“): die Adresse trägt ihren eigenen Zugang (xt://<Zugangs-ID>/…).
        let accountID = Self.owningAccountID(of: streamURL) ?? accountID
        if streamURL.hasPrefix("xt://") {
            guard let account = accounts.first(where: { $0.id == accountID }),
                  let password = storedPassword(for: account),
                  let resolved = xtreamResolve(account: account, password: password, placeholder: streamURL),
                  let url = URL(string: resolved),
                  !url.isInsecureHTTP || account.allowInsecureHTTP else { return nil }
            return (url, [:])
        }
        guard let account = accounts.first(where: { $0.id == accountID }) else { return nil }
        let password = KeychainStore.get(account.credentialKey) ?? ""
        let revealed = revealCredentials(in: streamURL, username: account.username, password: password)
        guard let url = URL(string: revealed) else { return nil }
        guard !url.isInsecureHTTP || account.allowInsecureHTTP else { return nil }
        let channel = channels.first { $0.streamURL == streamURL && $0.accountID == accountID }
        return (url, channel?.headers ?? [:])
    }

    nonisolated static func owningAccountID(of streamURL: String) -> UUID? {
        guard streamURL.hasPrefix("xt://") else { return nil }
        let first = streamURL.dropFirst(5).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first
        return first.flatMap { UUID(uuidString: String($0)) }
    }

    /// Warum `playbackURL` nichts liefert – damit die Meldung die Ursache nennt statt „nicht aufgelöst“.
    func playbackURLFailureReason(for streamURL: String, accountID: UUID) -> String {
        let accountID = Self.owningAccountID(of: streamURL) ?? accountID
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            return "Der Zugang dieses Senders existiert nicht mehr. Aktualisiere die Liste."
        }
        if streamURL.hasPrefix("xt://"), (storedPassword(for: account) ?? "").isEmpty {
            return "Das Passwort für „\(account.name)“ ist nicht im Schlüsselbund. Einstellungen → Zugänge → ⋯ → „Passwort neu eingeben“."
        }
        let revealed = revealCredentials(in: streamURL, username: account.username, password: KeychainStore.get(account.credentialKey) ?? "")
        if let url = URL(string: revealed), url.isInsecureHTTP, !account.allowInsecureHTTP {
            return "„\(account.name)“ nutzt HTTP ohne Verschlüsselung. Erlaube das im Zugang, wenn du dem Anbieter vertraust."
        }
        return "Die Stream-Adresse von „\(account.name)“ ist ungültig. Liste aktualisieren oder Zugang prüfen."
    }

    private func xtreamResolve(account: PlaylistAccount, password: String, placeholder: String) -> String? {
        xtream.resolveStreamURL(account: account, password: password, placeholder: placeholder)
    }

    private func epgStorageKey(accountID: UUID?, channelKey: String) -> String {
        makeEPGStorageKey(accountID: accountID, channelKey: channelKey)
    }

    private var epgIndexGeneration = 0

    private func rebuildEPGIndex() {
        let programs = epgPrograms
        epgIndexGeneration &+= 1
        let generation = epgIndexGeneration
        guard programs.count >= 1_000 else {
            let built = buildEPGIndexes(programs)
            epgIndex = built.index
            epgNormalizedKeys = built.normalizedKeys
            return
        }
        epgIndexTask?.cancel()
        epgIndexTask = Task.detached(priority: .utility) { [weak self] in
            let built = buildEPGIndexes(programs)
            await MainActor.run {
                guard let self, self.epgIndexGeneration == generation else { return }
                self.epgIndex = built.index
                self.epgNormalizedKeys = built.normalizedKeys
            }
        }
    }

    /// Sender ohne EPG laufen bei jedem Zeilenaufbau durch den Fallback-Pfad; Folding nur einmal je Schlüssel.
    private var epgNormalizedKeyMemo: [String: String] = [:]

    private func normalizedEPGKey(_ key: String) -> String {
        if let hit = epgNormalizedKeyMemo[key] { return hit }
        if epgNormalizedKeyMemo.count > 50_000 { epgNormalizedKeyMemo.removeAll(keepingCapacity: true) }
        let value = key.normalizedMatchKey
        epgNormalizedKeyMemo[key] = value
        return value
    }

    private func epgRows(for channel: Channel) -> [EpgProgram] {
        var channel = channel
        if let chosen = epgOverrides.get(channel.id) { channel.epgKey = chosen.key }
        if let rows = epgIndex[epgStorageKey(accountID: channel.accountID, channelKey: channel.epgKey)] { return rows }
        if let rows = epgIndex[epgStorageKey(accountID: nil, channelKey: channel.epgKey)] { return rows }
        let matchKey = normalizedEPGKey(channel.epgKey)
        let normalizedKey = epgStorageKey(accountID: channel.accountID, channelKey: matchKey)
        if let storageKey = epgNormalizedKeys[normalizedKey], let rows = epgIndex[storageKey] { return rows }
        let legacyNormalizedKey = epgStorageKey(accountID: nil, channelKey: matchKey)
        if let storageKey = epgNormalizedKeys[legacyNormalizedKey], let rows = epgIndex[storageKey] { return rows }
        return []
    }

    func programs(for channel: Channel) -> [EpgProgram] {
        epgRows(for: channel)
    }

    func nowNext(for channel: Channel) -> (now: EpgProgram?, next: EpgProgram?) {
        let rows = epgRows(for: channel)
        let nowDate = Date()
        return (rows.first(where: { $0.start <= nowDate && $0.end > nowDate }), rows.first(where: { $0.start > nowDate }))
    }

    /// „Heute Abend für dich“: Gewohnheit = zuletzt gesehene Sender (iOS zählt keine Abend-Häufigkeit), dazu Favoriten.
    func tonightPicks(now: Date = Date()) -> [(channel: Channel, title: String, start: Date)] {
        let range = TonightPlan.range(now: now)
        let habit = visibleChannels.filter { $0.lastWatchedAt != nil || (watchCounts[$0.id] ?? 0) > 0 }
            .sorted { a, b in
                let ca = watchCounts[a.id] ?? 0, cb = watchCounts[b.id] ?? 0
                if ca != cb { return ca > cb }
                return (a.lastWatchedAt ?? .distantPast) > (b.lastWatchedAt ?? .distantPast)
            }
        let candidates = Array((habit + visibleChannels.filter(\.favorite)).prefix(120))
        var slots: [TonightSlot] = []
        var byID: [String: Channel] = [:]
        for channel in candidates where !channel.epgKey.isEmpty && byID[channel.id] == nil {
            byID[channel.id] = channel
            for p in epgRows(for: channel) where p.start >= range.from && p.start < range.to {
                slots.append(TonightSlot(channelID: channel.id, groupKey: channel.groupKey, title: p.title, start: p.start, end: p.end))
            }
        }
        return TonightPlan.pick(from: range.from, to: range.to, habitOrder: habit.map(\.id),
                                favorites: Set(candidates.filter(\.favorite).map(\.id)), slots: slots)
            .compactMap { slot in byID[slot.channelID].map { ($0, slot.title, slot.start) } }
    }

    /// Sender, auf denen laut EPG gerade etwas läuft (Favoriten und zuletzt gesehene zuerst).
    func liveNowChannels(limit: Int = 18) -> [Channel] {
        let live = visibleChannels.filter { !$0.epgKey.isEmpty && nowNext(for: $0).now != nil }
        let ordered = live.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            return (a.lastWatchedAt ?? .distantPast) > (b.lastWatchedAt ?? .distantPast)
        }
        return Array(ordered.prefix(limit))
    }

    /// Zeilen für ein Zeitfenster (Android: GuideViewModel.loadPrograms je Fenster).
    func guideRows(channels: [Channel], from: Date, to: Date) -> [(channel: Channel, programs: [EpgProgram])] {
        channels.map { channel in
            (channel, epgRows(for: channel).filter { $0.end > from && $0.start < to })
        }
    }

    func guideRows(for date: Date = Date(), limit: Int? = nil) -> [(channel: Channel, programs: [EpgProgram])] {
        let dayStart = Calendar.current.startOfDay(for: date)
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let source = limit.map { Array(visibleChannels.prefix($0)) } ?? visibleChannels
        return source.map { channel in
            (channel, epgRows(for: channel).filter { $0.end > dayStart && $0.start < dayEnd })
        }
    }

    func search(_ query: String) -> [SearchHit] {
        let result = SearchEngine.run(query: query, channels: visibleChannels, movies: visibleMovies, series: visibleSeries,
                                      names: accountNames(), cache: normalizedTextCache)
        mergeNormalized(result.added)
        return result.hits
    }

    /// Wie `search`, aber abseits des Main-Threads (große Mediatheken blockierten sonst den Fokus beim Tippen).
    func searchAsync(_ query: String) async -> [SearchHit] {
        let channels = visibleChannels, movies = visibleMovies, series = visibleSeries
        let names = accountNames(), cache = normalizedTextCache
        let task = Task.detached(priority: .userInitiated) {
            SearchEngine.run(query: query, channels: channels, movies: movies, series: series, names: names, cache: cache)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return [] }
        mergeNormalized(result.added)
        return result.hits
    }

    private func accountNames() -> [UUID: String] {
        Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func mergeNormalized(_ added: [String: String]) {
        guard !added.isEmpty else { return }
        if normalizedTextCache.count + added.count > 120_000 { normalizedTextCache.removeAll(keepingCapacity: true) }
        normalizedTextCache.merge(added) { _, new in new }
    }

    func rememberSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        settings.recentSearches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        settings.recentSearches.insert(q, at: 0)
        settings.recentSearches = Array(settings.recentSearches.prefix(12))
        save([.settings])
    }

    func accountName(_ id: UUID) -> String? {
        accounts.first(where: { $0.id == id })?.name
    }

    func categoryName(for id: String) -> String {
        categoryIndex[id]?.name ?? ""
    }

    /// Eigene Reihenfolge der Favoriten je Sparte (IDs, oben zuerst); neue Favoriten stehen oben (Android: je ContentType).
    private static func favoriteOrderKey(_ type: ContentType) -> String {
        switch type {
        case .live: return "favorite_order"
        case .movie: return "favorite_order_movie"
        case .series: return "favorite_order_series"
        }
    }

    func favoriteOrder(for type: ContentType) -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.favoriteOrderKey(type)) ?? []
    }

    var favoriteOrder: [String] {
        get { favoriteOrder(for: .live) }
        set { UserDefaults.standard.set(newValue, forKey: Self.favoriteOrderKey(.live)) }
    }

    func orderedFavorites(_ channels: [Channel]) -> [Channel] {
        FavoriteOrder.apply(favoriteOrder, to: channels, id: \.id)
    }

    func orderedFavorites(_ movies: [Movie]) -> [Movie] {
        FavoriteOrder.apply(favoriteOrder(for: .movie), to: movies, id: \.id)
    }

    func orderedFavorites(_ series: [Series]) -> [Series] {
        FavoriteOrder.apply(favoriteOrder(for: .series), to: series, id: \.id)
    }

    func saveFavoriteOrder(_ ids: [String], type: ContentType = .live) {
        UserDefaults.standard.set(ids, forKey: Self.favoriteOrderKey(type))
        objectWillChange.send()
    }

    func toggleFavorite(channel: Channel) {
        let groupKey = channel.groupKey.isEmpty ? channel.name.normalizedChannelGroupKey : channel.groupKey
        let siblings = channels.filter { row in
            guard row.accountID == channel.accountID && row.categoryID == channel.categoryID else { return false }
            let rowKey = row.groupKey.isEmpty ? row.name.normalizedChannelGroupKey : row.groupKey
            return rowKey == groupKey
        }
        let currentlyFavorite = siblings.contains { $0.favorite || favoriteKeys.contains($0.id) }
        for sibling in siblings {
            guard let index = channels.firstIndex(where: { $0.id == sibling.id }) else { continue }
            channels[index].favorite = !currentlyFavorite && sibling.id == channel.id
            if channels[index].favorite { favoriteKeys.insert(sibling.id) } else { favoriteKeys.remove(sibling.id) }
        }
        if let marked = channels.first(where: { $0.id == channel.id }), marked.favorite { rememberFavorite(marked) }
        save([.favorites])
    }

    func toggleFavorite(movie: Movie) {
        guard let index = movies.firstIndex(where: { $0.id == movie.id }) else { return }
        movies[index].favorite.toggle()
        if movies[index].favorite { favoriteKeys.insert(movie.id) } else { favoriteKeys.remove(movie.id) }
        save([.favorites])
    }

    func toggleFavorite(series: Series) {
        guard let index = self.series.firstIndex(where: { $0.id == series.id }) else { return }
        self.series[index].favorite.toggle()
        if self.series[index].favorite { favoriteKeys.insert(series.id) } else { favoriteKeys.remove(series.id) }
        save([.favorites])
    }

    /// Ganze Gruppe als Favorit markieren: Favorit-Gruppen stehen oben in der Gruppenliste (zusammengelegte Gruppen: alle Mitglieder).
    func togglePinned(category: MediaCategory) {
        let ids = Set(category.memberIDs ?? [category.id])
        let pin = !category.pinned
        var changed = false
        for index in categories.indices where ids.contains(categories[index].id) && categories[index].pinned != pin {
            categories[index].pinned = pin
            changed = true
        }
        guard changed else { return }
        AppLog.shared.log("Daten", "Favorit-Gruppe \(pin ? "gesetzt" : "entfernt"): \(category.name)")
        save([.categories])
    }

    /// Gruppe in der Liste um eine Stelle verschieben (nur innerhalb von Favoriten bzw. Rest).
    func moveCategory(id: String, type: ContentType, by delta: Int, account: UUID? = nil) {
        var rows = MediaCategory.displaySorted(categories.filter { $0.type == type && (account == nil || $0.accountID == account) })
        guard let from = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(from + delta),
              rows[from + delta].pinned == rows[from].pinned else { return }
        rows.swapAt(from, from + delta)
        let position = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for index in categories.indices where categories[index].type == type && (account == nil || categories[index].accountID == account) {
            categories[index].order = position[categories[index].id]
        }
        save([.categories])
    }

    /// Eigene Reihenfolge, Favorit-Gruppen und Ausblenden einer Sparte zurücksetzen (Sperre bleibt).
    func resetCategories(type: ContentType, account: UUID? = nil) {
        for index in categories.indices where categories[index].type == type && (account == nil || categories[index].accountID == account) {
            categories[index].order = nil
            categories[index].pinned = false
            categories[index].hidden = false
        }
        save([.categories])
    }

    func markChannelWatched(_ channel: Channel) {
        guard !settings.noHistory else { return }
        holdCacheInvalidation = true
        defer { holdCacheInvalidation = false }
        settings.lastChannelID = channel.id
        settings.lastChannelCategoryID = channel.categoryID
        let now = Date()
        if let index = channels.firstIndex(where: { $0.id == channel.id }) {
            channels[index].lastWatchedAt = now
        }
        if var cached = visibleChannelsCache, let i = cached.firstIndex(where: { $0.id == channel.id }) {
            cached[i].lastWatchedAt = now
            visibleChannelsCache = cached
        }
        watchCounts[channel.id, default: 0] += 1
        lastWatchedDates[channel.id] = now
        if lastWatchedDates.count > 500 {
            let keep = lastWatchedDates.sorted { $0.value > $1.value }.prefix(300)
            lastWatchedDates = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        save([.settings, .lastWatched, .watchCounts])
    }

    func saveProgress(key: String, position: TimeInterval, duration: TimeInterval, watched: Bool = false) {
        guard !settings.noHistory else { return }
        let old = progress[key]
        // Ein Nullstand (Player noch nicht bereit) darf gespeicherten Fortschritt oder „gesehen“ nicht überschreiben.
        if position <= 0, let old, old.position > 0 || old.watched || duration <= 0 { return }
        progress[key] = PlaybackProgress(contentKey: key, position: position, duration: duration > 0 ? duration : (old?.duration ?? 0),
                                         watched: watched || (old?.watched == true && position <= 0), updatedAt: Date())
        save([.progress])
    }

    func scheduleReminder(title: String, channelID: String, date: Date) async {
        guard date > Date() else {
            lastError = "Erinnerungen müssen in der Zukunft liegen"
            return
        }
        let item = ReminderItem(title: title, channelID: channelID, fireDate: date)
        #if os(tvOS)
        reminders.append(item)
        save([.reminders])
        #else
        let center = UNUserNotificationCenter.current()
        do {
            let authorized = try await center.requestAuthorization(options: [.alert, .sound])
            guard authorized else {
                lastError = "Mitteilungen wurden nicht erlaubt"
                return
            }
            reminders.append(item)
            save([.reminders])
            let content = UNMutableNotificationContent()
            content.title = "GuevenPlayer Erinnerung"
            content.body = title
            content.sound = .default
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: trigger)
            try await center.add(request)
        } catch {
            lastError = "Erinnerung konnte nicht geplant werden: \(error.localizedDescription)"
        }
        #endif
    }

    func scheduleRecording(title: String, channelName: String, sourceURL: String, start: Date, end: Date) {
        recordings.append(RecordingItem(title: title, channelName: channelName, sourceURL: sourceURL, accountID: activeAccount?.id, scheduledStart: start, scheduledEnd: end))
        save([.recordings])
    }

    func recoverInterruptedRecordings() {
        let now = Date()
        var changed = false
        for index in recordings.indices where recordings[index].state == "Läuft" {
            recordings[index].state = recordings[index].scheduledEnd < now ? "Unterbrochen" : "Geplant"
            changed = true
        }
        if changed { save([.recordings]) }
    }

    func processDueRecordings() {
        let now = Date()
        for recording in recordings where recording.state == "Geplant" && recording.scheduledStart <= now && recording.scheduledEnd > now {
            guard recordingTasks[recording.id] == nil else { continue }
            guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { continue }
            recordings[index].state = "Läuft"
            save([.recordings])
            let task = Task { [weak self] in
                guard let self else { return }
                defer { self.recordingTasks[recording.id] = nil }
                guard let accountID = recording.accountID,
                      let source = self.playbackURL(for: recording.sourceURL, accountID: accountID) else {
                    self.finishRecording(recording, path: nil, state: "Fehlgeschlagen", errorMessage: "Stream-Adresse konnte nicht aufgelöst werden")
                    return
                }
                let result = await RecordingEngine.shared.record(url: source.url, headers: source.headers, title: recording.title, end: recording.scheduledEnd)
                if Task.isCancelled {
                    self.finishRecording(recording, path: nil, state: "Abgebrochen", errorMessage: nil)
                } else {
                    self.finishRecording(recording, path: result.path, state: result.state, errorMessage: result.error)
                }
            }
            recordingTasks[recording.id] = task
        }
    }

    func cancelRecording(_ recording: RecordingItem) {
        recordingTasks[recording.id]?.cancel()
        recordingTasks[recording.id] = nil
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        if recordings[index].state == "Geplant" || recordings[index].state == "Läuft" {
            recordings[index].state = "Abgebrochen"
            save([.recordings])
        }
    }

    func deleteRecording(_ recording: RecordingItem) {
        cancelRecording(recording)
        if let path = recording.resolvedPath { try? FileManager.default.removeItem(atPath: path) }
        recordings.removeAll { $0.id == recording.id }
        save([.recordings])
    }

    func deleteReminder(_ reminder: ReminderItem) {
        defer {
            showNotice("Erinnerung „\(reminder.title)“ gelöscht.", kind: .success, actionTitle: "Rückgängig") { [weak self] in
                Task { await self?.scheduleReminder(title: reminder.title, channelID: reminder.channelID, date: reminder.fireDate) }
            }
        }
        #if os(iOS)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminder.id.uuidString])
        #endif
        reminders.removeAll { $0.id == reminder.id }
        save([.reminders])
    }

    private func finishRecording(_ recording: RecordingItem, path: String?, state: String, errorMessage: String?) {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        recordings[index].localPath = path
        recordings[index].state = state
        recordings[index].errorMessage = errorMessage
        save([.recordings])
    }

    func processDueReminders() {
        #if os(tvOS)
        let now = Date()
        let due = reminders.filter { $0.fireDate <= now }.sorted { $0.fireDate < $1.fireDate }
        guard let first = due.first else { return }
        reminders.removeAll { $0.id == first.id }
        lastError = "Erinnerung: \(first.title)"
        save([.reminders])
        #endif
    }

    private var connectionBackoff = ConnectionBackoff()
    let sourceStats = SourceStats(defaults: .standard)
    let providerScorecard = ProviderScorecard(defaults: .standard)

    private let smartGroupStore = UserSmartGroupStore(defaults: .standard)
    @Published private(set) var userSmartGroups: [UserSmartGroup] = UserSmartGroupStore(defaults: .standard).load()

    @discardableResult
    func addSmartGroup(_ group: UserSmartGroup) -> Bool {
        guard group.isValid, userSmartGroups.count < UserSmartGroup.maxGroups else { return false }
        userSmartGroups.append(group)
        smartGroupStore.save(userSmartGroups)
        return true
    }

    func removeSmartGroup(_ id: UUID) {
        userSmartGroups.removeAll { $0.id == id }
        smartGroupStore.save(userSmartGroups)
    }

    func refreshConnectionStatuses(force: Bool = false) async {
        var changed = false
        for account in accounts where account.type == .xtream {
            guard let password = KeychainStore.get(account.credentialKey) else { continue }
            guard connectionBackoff.shouldFetch(account.id, now: Date(), force: force) else { continue }
            guard let status = try? await xtream.verify(account: account, password: password) else {
                connectionBackoff.record(account.id, success: false)
                continue
            }
            connectionBackoff.record(account.id, success: true)
            if let index = accounts.firstIndex(where: { $0.id == account.id }),
               accounts[index].activeConnections != status.active || accounts[index].maxConnections != status.max || accounts[index].expiresAt != status.expires {
                accounts[index].activeConnections = status.active
                accounts[index].maxConnections = status.max
                accounts[index].expiresAt = status.expires
                changed = true
            }
        }
        // Nur bei echter Änderung veröffentlichen und speichern (sonst alle 30 s Neuberechnung und Schreibvorgang).
        if changed { save([.accounts]) }
    }

    func refreshSportIfNeeded(force: Bool = false) async {
        guard settings.onlineExtras && settings.sportGuide else { return }
        guard force || sportEvents.isEmpty else { return }
        guard !isLoadingSport else { return }
        isLoadingSport = true
        defer { isLoadingSport = false }
        let service = sport
        let followed = SportCatalog.followed(settings.sportLeagues)
        let fetched = await withTimeout(seconds: 12) { await service.fetchEvents(keys: followed) }
        // fetchEvents liefert bei Netzfehlern „leer“ statt nil; ohne diese Prüfung erschien nie „Laden fehlgeschlagen“.
        sportLoadFailed = fetched?.isEmpty ?? true
        let rows = fetched ?? []
        var filtered = rows
        // Optional: TV-Sender je Spiel von Bzzoiro (eigener Schlüssel); ergänzt, überschreibt keine vorhandene Senderangabe.
        if let key = KeychainStore.get("settings.bzzoiro.apiKey"), !key.isEmpty {
            let service = bzzoiro
            let snapshot = filtered
            let stations = await withTimeout(seconds: 25) { await service.stations(for: snapshot, key: key) } ?? [:]
            for i in filtered.indices where (filtered[i].channelHint ?? "").isEmpty {
                if let names = stations[filtered[i].id] { filtered[i].channelHint = names.joined(separator: ", ") }
            }
        }
        // Optional: Sportmonks-Spiele für eigene Liga-Kennungen (UserDefaults „sportmonks.leagues“, z. B. „82,8“).
        if let key = KeychainStore.get("settings.sportmonks.apiKey"), !key.isEmpty {
            let ids = (UserDefaults.standard.string(forKey: "sportmonks.leagues") ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let service = sportmonks
            let extra = await withTimeout(seconds: 25) { await service.fixtures(leagueIDs: ids, key: key) } ?? []
            let known = Set(filtered.map(\.id))
            filtered += extra.filter { !known.contains($0.id) }
            filtered.sort { $0.start < $1.start }
        }
        sportEvents = filtered
        await refreshSportAnalysis(followed: followed)
    }

    /// Sport-Guide laden (Länder der eigenen Sportsender), Serien-Events aus dem Programm ergänzen und alle Spiele den Sendern zuordnen.
    private func refreshSportAnalysis(followed: Set<String>) async {
        let channels = visibleChannels
        let categoryNames = Dictionary(categories.map { ("\($0.accountID.uuidString)|\($0.id)", $0.name) }, uniquingKeysWith: { a, _ in a })
        let sportRows = Self.indexRows(channels, categoryNames: categoryNames) { SportChannelIndex.isSportRow($0) }
        let countries = GuideCatalog.countriesToLoad(SportChannelIndex(rows: sportRows).sportCountries)
        let guide = await guideStore.guide(countries: countries)
        var events = sportEvents
        let now = Date()
        for series in GuideSeries.all where followed.contains(series.key) {
            events += GuideSeries.events(series: series, guide: guide, from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(8 * 86400))
        }
        if events.count != sportEvents.count { sportEvents = events.sorted { $0.start < $1.start } }
        let all = sportEvents
        let sportIDs = Set(sportRows.map(\.id))
        sportAnalysis = await Task.detached(priority: .utility) {
            let wanted = Self.wantedKeys(guide: guide, stations: all.flatMap { SportAnalysis.stations($0) })
            let extra = Self.indexRows(channels, categoryNames: categoryNames) { !sportIDs.contains($0.id) && wanted.matches($0) }
            return SportAnalysis.analyze(events: all, index: SportChannelIndex(rows: sportRows + extra), guide: guide)
        }.value
    }

    private struct WantedKeys: Sendable {
        let tvg: Set<String>, keys: Set<String>, loose: Set<String>
        func matches(_ row: ChannelIndexRow) -> Bool {
            if !row.epgChannelID.isEmpty, tvg.contains(row.epgChannelID.lowercased()) { return true }
            let key = GuideNames.nameKey(row.name)
            return keys.contains(key) || { let l = GuideCatalog.looseKey(key); return l.count >= 6 && loose.contains(l) }()
        }
    }

    nonisolated private static func wantedKeys(guide: SportGuide, stations: [String]) -> WantedKeys {
        var tvg = Set<String>(), keys = Set<String>()
        for c in guide.channels.values { tvg.insert(c.id.lowercased()); keys.insert(GuideCatalog.idKey(c.id)); keys.insert(GuideNames.nameKey(c.name)) }
        for s in stations { keys.insert(GuideNames.nameKey(s)) }
        keys = keys.filter { $0.count >= 2 }
        return WantedKeys(tvg: tvg, keys: keys, loose: Set(keys.map(GuideCatalog.looseKey)))
    }

    nonisolated private static func indexRows(_ channels: [Channel], categoryNames: [String: String], keep: (ChannelIndexRow) -> Bool) -> [ChannelIndexRow] {
        var out: [ChannelIndexRow] = []
        for (i, c) in channels.enumerated() {
            let row = ChannelIndexRow(id: c.id, name: c.rawName, epgChannelID: c.epgKey, playlistID: c.accountID.uuidString,
                                      categoryName: categoryNames["\(c.accountID.uuidString)|\(c.categoryID)"] ?? "",
                                      qualityRank: qualityRank(c.rawName), sortIndex: c.listPosition >= 0 ? c.listPosition : i)
            if keep(row) { out.append(row) }
        }
        return out
    }

    /// Sender laut Programm („Sky Sport Premier League“), auch wenn der Zugang ihn nicht hat.
    func sportBroadcasters(for event: SportEvent) -> [String] { sportAnalysis?.broadcasters(eventID: event.id) ?? [] }

    nonisolated private func withTimeout<T: Sendable>(seconds: UInt64, operation: @escaping @Sendable () async -> T) async -> T? {
        let box = TimeoutResumeBox<T>()
        return await withCheckedContinuation { continuation in
            box.setContinuation(continuation)
            Task.detached {
                let value = await operation()
                box.resume(value)
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                box.resume(nil)
            }
        }
    }

    /// Kanäle mit Herkunft der Zuordnung, sicherste zuerst; Funde unter der Anzeigegrenze fehlen.
    func scoredChannels(for event: SportEvent) -> [(channel: Channel, source: MatchSource)] {
        let from = event.start.addingTimeInterval(-SportMatching.window)
        let to = event.start.addingTimeInterval(SportMatching.window)
        let nearby = epgPrograms.filter { $0.start >= from && $0.start <= to }
        var scored = SportMatching.match(event: event, channels: visibleChannels, programs: nearby)
        // Öffentliches Sport-Programm und Online-Sendernamen (Score 92–96 bzw. 85); Event-Sender (40) bleiben unter der Anzeigegrenze.
        if let analysis = sportAnalysis {
            for (row, score) in analysis.matches(event) where score >= MatchSource.displayMin {
                guard let channel = visibleChannels.first(where: { $0.id == row.id }) else { continue }
                let checked = SportMatching.rightsChecked(event, channel, score)
                if let i = scored.firstIndex(where: { $0.channel.id == channel.id }) {
                    if scored[i].score < checked { scored[i] = (channel, checked) }
                } else {
                    scored.append((channel, checked))
                }
            }
        }
        let key = event.leagueKey ?? event.league
        // „Falscher Sender“ fällt für diese Liga weg; ein von Hand gewählter Ersatzsender kommt (Score 50) dazu.
        if let wrong = settings.sportWrongChannels[key], !wrong.isEmpty { scored.removeAll { wrong.contains($0.channel.id) } }
        if let manualID = settings.sportManualChannels[key], !scored.contains(where: { $0.channel.id == manualID }),
           let manual = visibleChannels.first(where: { $0.id == manualID }) {
            scored.append((manual, SportScore.manual))
        }
        // Zeitfenster-Gedächtnis: Sender, die in diesem Fenster schon zweimal bewiesen wurden (Score 88).
        for station in sourceStats.slotStations(league: key, start: event.start) {
            for c in SportMatching.stationChannels(station, in: visibleChannels) where !scored.contains(where: { $0.channel.id == c.id }) {
                scored.append((c, 88))
            }
        }
        // Kontrolle vor Anstoß: Was meldet das Programm des Senders zur Anstoßzeit?
        let window = epgPrograms.filter { $0.start <= event.start.addingTimeInterval(20 * 60) && $0.end > event.start }
        scored = scored.map { (entry: (channel: Channel, score: Int)) -> (channel: Channel, score: Int) in
            guard entry.score >= MatchSource.displayMin, entry.score < KickoffCheck.confirmed,
                  entry.score != MatchSource.rightsConflict, entry.score != SportScore.manual else { return entry }
            let own = window.filter { $0.accountID == entry.channel.accountID && $0.channelKey == entry.channel.epgKey }
            let verdict = KickoffCheck.verdict(event: event, programs: own)
            if let next = KickoffCheck.adjusted(score: entry.score, verdict: verdict) {
                if verdict == .confirmed { learnProof(event: event, channel: entry.channel) }
                return (entry.channel, next)
            }
            return entry
        }
        // Türkisches Spiel → türkische Sender zuerst (Land des Wettbewerbs), dann nach Sicherheit.
        return scored.filter { $0.score >= MatchSource.displayMin }
            .sorted {
                let a = SportMatching.countryRank(event: event, channel: $0.channel)
                let b = SportMatching.countryRank(event: event, channel: $1.channel)
                return a != b ? a < b : $0.score > $1.score
            }
            .map { ($0.channel, MatchSource.of(score: $0.score)) }
    }

    /// Sport „Sender korrigieren“: `channelID` nil entfernt die Zuordnung der Liga.
    func assignSportChannel(leagueKey: String, channelID: String?) {
        if let channelID { settings.sportManualChannels[leagueKey] = channelID } else { settings.sportManualChannels[leagueKey] = nil }
        save([.settings])
    }

    /// Sport „Falscher Sender“: Der Sender wird für diese Liga nicht mehr vorgeschlagen.
    func markSportChannelWrong(event: SportEvent, channelID: String) {
        let key = event.leagueKey ?? event.league
        var list = settings.sportWrongChannels[key] ?? []
        if !list.contains(channelID) { list.append(channelID) }
        settings.sportWrongChannels[key] = list
        if settings.sportManualChannels[key] == channelID { settings.sportManualChannels[key] = nil }
        save([.settings])
    }

    /// Bestätigtes Spiel (Programm nennt es zur Anstoßzeit) in die Trefferquote und das Zeitfenster-Gedächtnis eintragen.
    private func learnProof(event: SportEvent, channel: Channel) {
        let key = event.leagueKey ?? event.league
        let playlist = channel.accountID.uuidString
        sourceStats.learn(eventID: event.id, league: key, start: event.start, provenStation: NameNormalizer.normalize(channel.name),
                          guesses: [SourceStats.Guess(source: .epg, playlist: playlist, hit: true)])
    }

    /// Sperrzeit nach zu vielen Fehlversuchen (gilt für App-Sperre und gesperrte Kategorien gleichermaßen).
    @Published private(set) var pinLockedUntil: Date? = PINThrottle().lockedUntil
    private var pinThrottle = PINThrottle()

    func unlock(with pin: String) -> Bool {
        guard let hash = settings.parentalPinHash else { return true }
        if pinThrottle.remaining() > 0 { return false }
        if PINHasher.verify(pin, stored: hash) {
            pinThrottle.reset()
            pinLockedUntil = nil
            unlockedUntil = Date().addingTimeInterval(15 * 60)
            return true
        }
        pinThrottle.recordFailure()
        pinLockedUntil = pinThrottle.lockedUntil
        return false
    }

    /// Entfernt die PIN nur mit korrekter aktueller PIN (gleiche Drosselung wie beim Entsperren).
    func removePIN(current: String) -> Bool {
        guard settings.parentalPinHash != nil else { return true }
        guard unlock(with: current) else { return false }
        setPIN("")
        return true
    }

    func setPIN(_ pin: String) {
        if pin.isEmpty {
            settings.parentalPinHash = nil
            settings.appLock = false
        } else {
            guard let hash = PINHasher.hash(pin) else {
                lastError = "PIN konnte nicht sicher gespeichert werden"
                return
            }
            settings.parentalPinHash = hash
        }
        save([.settings])
    }

    private func migrateSensitiveSettings() {
        guard !settings.tmdbAPIKey.isEmpty else { return }
        KeychainStore.set(settings.tmdbAPIKey, key: "settings.tmdb.apiKey")
        settings.tmdbAPIKey = ""
    }

    func flushSave() {
        guard isLibraryLoaded else { return }
        saveTask?.cancel()
        saveTask = nil
        writePersistedFiles()
    }

    func exportBackup(password: String) throws -> Data {
        var passwords: [String: String] = [:]
        for account in accounts {
            if let value = KeychainStore.get(account.credentialKey), !value.isEmpty {
                passwords[account.credentialKey] = value
            }
        }
        if let smKey = KeychainStore.get("settings.sportmonks.apiKey"), !smKey.isEmpty {
            passwords["settings.sportmonks.apiKey"] = smKey
        }
        if let bzKey = KeychainStore.get("settings.bzzoiro.apiKey"), !bzKey.isEmpty {
            passwords["settings.bzzoiro.apiKey"] = bzKey
        }
        if let tmdbKey = KeychainStore.get("settings.tmdb.apiKey"), !tmdbKey.isEmpty {
            passwords["settings.tmdb.apiKey"] = tmdbKey
        }
        let payload = BackupPayload(accounts: accounts, settings: settings, favorites: Array(favoriteKeys), passwords: passwords, progress: progress, exportedAt: Date(),
                                    smartGroups: userSmartGroups.map(\.encoded),
                                    delays: DelayBackup.snapshot(UserDefaults.standard.dictionaryRepresentation()))
        return try BackupCrypto.encrypt(payload, password: password)
    }

    func importBackup(data: Data, password: String) throws {
        let payload = try BackupCrypto.decrypt(data, password: password)
        // Inhalte von Zugängen, die es im Backup nicht gibt, würden sonst als Waisen in der Mediathek bleiben.
        let keep = Set(payload.accounts.map(\.id))
        categories.removeAll { !keep.contains($0.accountID) }
        channels.removeAll { !keep.contains($0.accountID) }
        movies.removeAll { !keep.contains($0.accountID) }
        series.removeAll { !keep.contains($0.accountID) }
        episodes.removeAll { !keep.contains($0.accountID) }
        epgPrograms.removeAll { $0.accountID.map { !keep.contains($0) } ?? false }
        accounts = payload.accounts
        // Eine Wiederherstellung darf eine bestehende PIN nicht ersetzen oder abschalten (sonst umgeht man damit den Jugendschutz).
        let existingPIN = settings.parentalPinHash, existingAppLock = settings.appLock
        settings = payload.settings
        if existingPIN != nil { settings.parentalPinHash = existingPIN; settings.appLock = existingAppLock }
        if let active = settings.activePlaylistID, !keep.contains(active) { settings.activePlaylistID = accounts.first?.id }
        migrateSensitiveSettings()
        favoriteKeys = Set(payload.favorites)
        holdCacheInvalidation = true   // sonst verwirft jede der ~55 000 Zuweisungen die abgeleiteten Listen
        for i in channels.indices { channels[i].favorite = favoriteKeys.contains(channels[i].id) }
        for i in movies.indices { movies[i].favorite = favoriteKeys.contains(movies[i].id) }
        for i in series.indices { series[i].favorite = favoriteKeys.contains(series[i].id) }
        holdCacheInvalidation = false
        invalidateDerivedCaches()
        progress = payload.progress
        for (key, value) in payload.passwords { KeychainStore.set(value, key: key) }
        // Ältere Sicherungen ohne diese Abschnitte lassen den bisherigen Stand unangetastet.
        if let lines = payload.smartGroups {
            userSmartGroups = Array(lines.compactMap(UserSmartGroup.decode).prefix(UserSmartGroup.maxGroups))
            smartGroupStore.save(userSmartGroups)
        }
        if let delays = payload.delays { DelayBackup.restore(delays, into: .standard) }
        save()
    }

    func save(_ sections: [PersistedSection] = PersistedSection.all) {
        guard isLibraryLoaded else { return }
        dirtySections.formUnion(sections)
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.writePersistedFiles()
        }
    }

    private func writePersistedFiles() {
        let sections = dirtySections
        dirtySections.removeAll()
        AppLog.shared.log("Speichern", "Schreiben startet: \(sections.map { "\($0)" }.sorted().joined(separator: ", "))")
        let folder = storageFolder()
        let snapshot = (
            accounts: accounts,
            settings: settings,
            categories: categories,
            channels: channels,
            movies: movies,
            series: series,
            episodes: episodes,
            epgPrograms: epgPrograms,
            recordings: recordings,
            reminders: reminders,
            progress: progress,
            watchCounts: watchCounts,
            lastWatched: lastWatchedDates,
            favoriteKeys: favoriteKeys
        )
        let previousWrite = persistenceWriteTask
        persistenceWriteTask = Task.detached(priority: .utility) { [weak self] in
            await previousWrite?.value
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
                if sections.contains(.accounts) { try writeJSONArrayFile(snapshot.accounts, url: folder.appendingPathComponent("accounts.json")) }
                if sections.contains(.settings) { try writeJSONFile(snapshot.settings, url: folder.appendingPathComponent("settings.json")) }
                if sections.contains(.categories) { try writeJSONArrayFile(snapshot.categories, url: folder.appendingPathComponent("categories.json")) }
                if sections.contains(.channels) { try writeJSONArrayFile(snapshot.channels, url: folder.appendingPathComponent("channels.json")) }
                if sections.contains(.movies) { try writeJSONArrayFile(snapshot.movies, url: folder.appendingPathComponent("movies.json")) }
                if sections.contains(.series) { try writeJSONArrayFile(snapshot.series, url: folder.appendingPathComponent("series.json")) }
                if sections.contains(.episodes) { try writeJSONArrayFile(snapshot.episodes, url: folder.appendingPathComponent("episodes.json")) }
                if sections.contains(.epg) { try writeJSONArrayFile(snapshot.epgPrograms, url: folder.appendingPathComponent("epg.json")) }
                if sections.contains(.recordings) { try writeJSONArrayFile(snapshot.recordings, url: folder.appendingPathComponent("recordings.json")) }
                if sections.contains(.reminders) { try writeJSONArrayFile(snapshot.reminders, url: folder.appendingPathComponent("reminders.json")) }
                if sections.contains(.progress) { try writeJSONFile(snapshot.progress, url: folder.appendingPathComponent("progress.json")) }
                if sections.contains(.watchCounts) { try writeJSONFile(snapshot.watchCounts, url: folder.appendingPathComponent("watchCounts.json")) }
                if sections.contains(.lastWatched) { try writeJSONFile(snapshot.lastWatched, url: folder.appendingPathComponent("lastWatched.json")) }
                if sections.contains(.favorites) { try writeJSONArrayFile(Array(snapshot.favoriteKeys), url: folder.appendingPathComponent("favorites.json")) }
                AppLog.shared.log("Speichern", "Schreiben fertig")
            } catch {
                await MainActor.run {
                    self?.dirtySections.formUnion(sections)
                    self?.lastError = "Speichern fehlgeschlagen: \(error.localizedDescription)"
                }
            }
        }
    }

    private func applyLoadedSnapshot(_ snapshot: StoredLibrarySnapshot) {
        accounts = snapshot.accounts
        settings = snapshot.settings
        migrateSensitiveSettings()
        categories = snapshot.categories
        favoriteKeys = snapshot.favoriteKeys
        channels = snapshot.channels.map { row in
            var copy = row
            copy.favorite = favoriteKeys.contains(copy.id)
            if copy.groupKey.isEmpty { copy.groupKey = copy.name.normalizedChannelGroupKey }
            if let date = snapshot.lastWatched[copy.id], date > (copy.lastWatchedAt ?? .distantPast) { copy.lastWatchedAt = date }
            return copy
        }
        movies = snapshot.movies.map { var row = $0; row.favorite = favoriteKeys.contains(row.id); return row }
        series = snapshot.series.map { var row = $0; row.favorite = favoriteKeys.contains(row.id); return row }
        episodes = snapshot.episodes
        recordings = snapshot.recordings
        reminders = snapshot.reminders
        progress = snapshot.progress
        watchCounts = snapshot.watchCounts
        lastWatchedDates = snapshot.lastWatched
        epgPrograms = snapshot.epgPrograms
    }

    private func load() {
        accounts = readJSON([PlaylistAccount].self, name: "accounts.json") ?? []
        settings = readJSON(AppSettings.self, name: "settings.json") ?? AppSettings()
        migrateSensitiveSettings()
        categories = readJSON([MediaCategory].self, name: "categories.json") ?? []
        channels = readJSON([Channel].self, name: "channels.json") ?? []
        movies = readJSON([Movie].self, name: "movies.json") ?? []
        series = readJSON([Series].self, name: "series.json") ?? []
        episodes = readJSON([Episode].self, name: "episodes.json") ?? []
        epgPrograms = readJSON([EpgProgram].self, name: "epg.json") ?? []
        recordings = readJSON([RecordingItem].self, name: "recordings.json") ?? []
        reminders = readJSON([ReminderItem].self, name: "reminders.json") ?? []
        progress = readJSON([String: PlaybackProgress].self, name: "progress.json") ?? [:]
        watchCounts = readJSON([String: Int].self, name: "watchCounts.json") ?? [:]
        favoriteKeys = Set(readJSON([String].self, name: "favorites.json") ?? [])
        lastWatchedDates = readJSON([String: Date].self, name: "lastWatched.json") ?? [:]
        channels = channels.map { row in
            var copy = row
            copy.favorite = favoriteKeys.contains(copy.id)
            if let date = lastWatchedDates[copy.id], date > (copy.lastWatchedAt ?? .distantPast) { copy.lastWatchedAt = date }
            if copy.groupKey.isEmpty { copy.groupKey = copy.name.normalizedChannelGroupKey }
            return copy
        }
        movies = movies.map { var row = $0; row.favorite = favoriteKeys.contains(row.id); return row }
        series = series.map { var row = $0; row.favorite = favoriteKeys.contains(row.id); return row }
        categoryIndex = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        rebuildEPGIndex()
    }

    private func storageFolder() -> URL {
        guevenPersistedStorageFolder()
    }

    private func legacyStorageFolder() -> URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    private func storeURL(_ name: String) -> URL {
        storageFolder().appendingPathComponent(name)
    }

    private func writeJSON<T: Encodable>(_ value: T, name: String) throws {
        let folder = storageFolder()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
        let data = try JSONEncoder.gueven.encode(value)
        let url = folder.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try data.write(to: url, options: [])
        }
    }

    private func readJSON<T: Decodable>(_ type: T.Type, name: String) -> T? {
        readPersistedJSON(type, name: name)
    }
}


func writeJSONArrayFile<T: Encodable>(_ values: [T], url: URL) throws {
    let temporaryURL = url.appendingPathExtension("tmp")
    try? FileManager.default.removeItem(at: temporaryURL)
    FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
    let handle = try FileHandle(forWritingTo: temporaryURL)
    do {
        handle.write(Data("[".utf8))
        for (index, value) in values.enumerated() {
            try autoreleasepool {
                if index > 0 { handle.write(Data(",".utf8)) }
                let data = try JSONEncoder.gueven.encode(value)
                handle.write(data)
            }
        }
        handle.write(Data("]".utf8))
        try handle.close()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporaryURL)
        } else {
            try FileManager.default.moveItem(at: temporaryURL, to: url)
        }
    } catch {
        try? handle.close()
        try? FileManager.default.removeItem(at: temporaryURL)
        throw error
    }
}

private func writeJSONFile<T: Encodable>(_ value: T, url: URL) throws {
    let data = try JSONEncoder.gueven.encode(value)
    do {
        try data.write(to: url, options: .atomic)
    } catch {
        try data.write(to: url, options: [])
    }
}


extension Array where Element: Hashable {
    /// Hängt Elemente an, die noch nicht enthalten sind (Reihenfolge bleibt).
    func appendingMissing(_ other: [Element]) -> [Element] {
        var seen = Set(self)
        return self + other.filter { seen.insert($0).inserted }
    }
}
