import SwiftUI

@main
struct GuevenPlayerApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var playback = PlaybackManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(playback)
                .preferredColorScheme(preferredScheme)
                .tint(accentColor)
                .environment(\.accentPalette, accentPalette)
                .onAppear { playback.store = store }
                .sheet(isPresented: $store.showSetup) {
                    SetupView().environmentObject(store)
                }
                .fullScreenCover(item: playbackItemBinding) { _ in
                    PlayerView(manager: playback)
                        .environmentObject(store)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        if store.settings.appLock { store.unlockedUntil = nil }
                        store.flushSave()
                    }
                }
        }
    }

    private var playbackItemBinding: Binding<PlaybackItem?> {
        Binding(
            get: { playback.presentationItem },
            set: { newValue in
                if newValue == nil { playback.presentationItem = nil }
            }
        )
    }

    private var accentColor: Color {
        switch store.settings.accent {
        case .brand: Brand.yellow
        case .blue: Color(red: 0.18, green: 0.48, blue: 1.0)
        case .violet: Color(red: 0.55, green: 0.36, blue: 0.96)
        case .teal: Color(red: 0.08, green: 0.72, blue: 0.65)
        case .orange: Color(red: 1.0, green: 0.48, blue: 0.1)
        case .rose: Color(red: 0.96, green: 0.26, blue: 0.49)
        }
    }

    private var accentPalette: AccentPalette {
        switch store.settings.accent {
        case .brand: AccentPalette.brand
        case .blue: AccentPalette(primary: Color(red: 0.18, green: 0.48, blue: 1.0), secondary: Color(red: 0.04, green: 0.78, blue: 0.95))
        case .violet: AccentPalette(primary: Color(red: 0.55, green: 0.36, blue: 0.96), secondary: Color(red: 0.85, green: 0.35, blue: 0.95))
        case .teal: AccentPalette(primary: Color(red: 0.08, green: 0.72, blue: 0.65), secondary: Color(red: 0.05, green: 0.48, blue: 0.72))
        case .orange: AccentPalette(primary: Color(red: 1.0, green: 0.48, blue: 0.1), secondary: Color(red: 0.92, green: 0.16, blue: 0.12))
        case .rose: AccentPalette(primary: Color(red: 0.96, green: 0.26, blue: 0.49), secondary: Color(red: 0.72, green: 0.16, blue: 0.38))
        }
    }

    private var preferredScheme: ColorScheme? {
        switch store.settings.themeMode {
        case .dark: return .dark
        case .light: return .light
        case .automatic: return nil
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var playback: PlaybackManager
    @State private var selection: AppTab = .home
    @State private var startupDone = false

    enum AppTab: String, CaseIterable, Identifiable {
        case home = "Start"
        case live = "Live-TV"
        case guide = "Guide"
        case movies = "Filme"
        case series = "Serien"
        case more = "Mehr"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            Brand.background.ignoresSafeArea()
            if store.isLocked {
                PinGate()
            } else {
                TabView(selection: $selection) {
                    tab(.home) { NavigationStack { HomeView() } }
                    tab(.live) { LiveView() }
                    if !store.settings.hideGuide {
                        tab(.guide) { NavigationStack { GuideView() } }
                    }
                    tab(.movies) { MoviesView() }
                    #if os(tvOS)
                    tab(.series) { NavigationStack { SeriesView() } }
                    #endif
                    tab(.more) { NavigationStack { MoreView() } }
                }
                .onChange(of: selection) { _, newValue in
                    if newValue != .live, playback.isPreviewing { playback.stop() }
                }
                .id(store.settings.hideGuide ? "tabs-without-guide" : "tabs-with-guide")
                .largeTextIfEnabled(store.settings.largeText)
                .environment(\.guevenReduceEffects, store.settings.reducedEffects)
                .alert("Hinweis", isPresented: Binding(
                    get: { store.lastError != nil },
                    set: { if !$0 { store.lastError = nil } }
                )) {
                    Button("OK") { store.lastError = nil }
                } message: {
                    Text(store.lastError ?? "")
                }
                .task {
                    guard !startupDone else { return }
                    startupDone = true
                    await store.performStartupMaintenance()
                    await store.refreshConnectionStatuses()
                    store.recoverInterruptedRecordings()
                    store.processDueRecordings()
                    store.processDueReminders()
                    if store.settings.startWithLastChannel,
                       let id = store.settings.lastChannelID,
                       let channel = store.channels.first(where: { $0.id == id }) {
                        playback.play(store.playbackItem(for: channel))
                    }
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 30_000_000_000)
                        guard !Task.isCancelled else { break }
                        store.processDueRecordings()
                        store.processDueReminders()
                        await store.refreshConnectionStatuses()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tab<Content: View>(_ item: AppTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .tabItem { Label(item.rawValue, systemImage: icon(item)) }
            .tag(item)
    }

    private func icon(_ tab: AppTab) -> String {
        switch tab {
        case .home: "house.fill"
        case .live: "tv.fill"
        case .guide: "calendar"
        case .movies: "film.fill"
        case .series: "tv.inset.filled"
        case .more: "ellipsis.circle.fill"
        }
    }
}


struct MoreView: View {
    var body: some View {
        #if os(tvOS)
        HStack(alignment: .top) {
            List {
                NavigationLink { SearchView() } label: { Label("Suche", systemImage: "magnifyingglass") }
                NavigationLink { SportView() } label: { Label("Sport", systemImage: "sportscourt.fill") }
                NavigationLink { RecordingsView() } label: { Label("Aufnahmen", systemImage: "record.circle") }
                NavigationLink { SettingsView() } label: { Label("Einstellungen", systemImage: "gearshape.fill") }
            }
            .frame(width: 720)
            Spacer()
        }
        .padding(.leading, 42)
        .navigationTitle("Mehr")
        #else
        List {
            NavigationLink { SeriesView() } label: { Label("Serien", systemImage: "tv.inset.filled") }
            NavigationLink { SearchView() } label: { Label("Suche", systemImage: "magnifyingglass") }
            NavigationLink { SportView() } label: { Label("Sport", systemImage: "sportscourt.fill") }
            NavigationLink { RecordingsView() } label: { Label("Aufnahmen", systemImage: "record.circle") }
            NavigationLink { SettingsView() } label: { Label("Einstellungen", systemImage: "gearshape.fill") }
        }
        .navigationTitle("Mehr")
        #endif
    }
}
