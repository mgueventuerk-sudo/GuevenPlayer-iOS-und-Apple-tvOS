import SwiftUI

@main
struct GuevenPlayerApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var playback = PlaybackManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var uiTestShowCountries = false

    init() {
        CleanInstall.run(hasLocalData: {
            [guevenPersistedStorageFolder(), guevenLegacyStorageFolder()].compactMap { $0 }.contains { CleanInstall.appHasLocalData(folder: $0) }
        })
        #if os(tvOS)
        UITabBarItem.appearance().setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 24, weight: .medium)], for: .normal)
        UITabBarItem.appearance().setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 24, weight: .semibold)], for: .focused)
        #endif
        AppLog.shared.installCrashHandler(); AppLog.shared.installSignalHandlers(); AppLog.shared.startDiagnostics() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(playback)
                .preferredColorScheme(preferredScheme)
                .tint(accentColor)
                .environment(\.accentPalette, accentPalette)
                .onAppear { playback.store = store }
                .appSheet(isPresented: $store.showSetup) {
                    SetupView().environmentObject(store)
                }
                #if os(tvOS) && DEBUG
                // Nur für die Screenshot-Tests: Dialog direkt öffnen (UITEST_OPEN=setup|countries).
                .appSheet(isPresented: $uiTestShowCountries) {
                    CountryOnboardingView().environmentObject(store)
                }
                .onAppear {
                    switch ProcessInfo.processInfo.environment["UITEST_OPEN"] {
                    case "setup", "qr": store.showSetup = true
                    case "countries": uiTestShowCountries = true
                    default: break
                    }
                }
                #endif
                .fullScreenCover(isPresented: playbackPresented) {
                    PlayerView(manager: playback)
                        .environmentObject(store)
                }
                .crashReportHost()
                .task { store.startActivityLog() }
                .onChange(of: scenePhase) { _, phase in
                    AppLog.shared.sessionActive(phase == .active)
                    AppLog.shared.log("App", "Szene → \(phase)")
                    if phase == .background {
                        if store.settings.appLock { store.unlockedUntil = nil }
                        if !store.unlockedCategoryIDs.isEmpty { store.unlockedCategoryIDs = [] }
                        store.flushSave()
                        if playback.isPreviewing { playback.stop() } else { playback.suspendForBackground() }
                    } else if phase == .active, playback.presentationItem == nil {
                        Task { await store.performResumeMaintenanceIfDue() }
                    }
                }
        }
    }

    // Stabile Identität: Umschalten (Zap, nächste Folge) darf den Player nicht schließen und neu öffnen.
    private var playbackPresented: Binding<Bool> {
        Binding(
            get: { playback.presentationItem != nil },
            set: { if !$0 { playback.presentationItem = nil } }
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
    @State private var selection: AppTab = RootView.initialSelection()
    @State private var startupDone = false
    /// Nach dem ersten Zurück auf „Start“: kurz scharf, ein zweites Zurück beendet die App (system-Standard).
    @State private var exitArmed = false
    @StateObject private var navDepth = NavDepth()
    @Namespace private var tabFocusScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var network = NetworkMonitor()

    private static func initialSelection() -> AppTab {
        #if os(tvOS)
        let raw = ProcessInfo.processInfo.environment["UITEST_INITIAL_TAB"] ?? ""
        if let tab = AppTab(rawValue: raw) { return tab }
        // Produktiv startet die App direkt im Live-TV; UI-Tests (-demoData) beginnen weiter auf „Start“.
        return ProcessInfo.processInfo.arguments.contains("-demoData") ? .home : .live
        #else
        return .home
        #endif
    }

    /// Zurück: erst IMMER eine Ebene zurück (gepushte Seiten, egal ob markiert), dann nach „Start“, dort erst warnen, dann beenden
    /// (nil = System beendet die App – nur auf „Start“ nach der Warnung).
    private var rootBackAction: (() -> Void)? {
        let nested = navDepth.count > 0 || navDepth.covered.contains(selection.rawValue)
        if !nested && selection == .home && exitArmed { return nil }
        return {
            #if os(tvOS)
            if SystemBack.popTopmost() { return }
            #endif
            if selection != .home {
                selection = .home
                return
            }
            exitArmed = true
            store.showNotice("Zum Beenden nochmals Zurück drücken", kind: .info)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                exitArmed = false
            }
        }
    }

    enum AppTab: String, CaseIterable, Identifiable {
        case home = "Start"
        case live = "Live-TV"
        case guide = "Guide"
        case movies = "Filme"
        case series = "Serien"
        case search = "Suche"
        case more = "Mehr"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            #if os(tvOS)
            BrandBackdrop()
            #else
            BrandBackdrop()
            #endif
            if !store.isLibraryLoaded {
                VStack(spacing: 22) {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(Brand.yellow)
                    Text("GuevenPlayer")
                        .font(.title.weight(.bold))
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Mediathek wird geladen…")
                            .foregroundStyle(Color.dimText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isLocked {
                PinGate()
            } else {
                tabContainer {
                    tab(.home) { NavigationStack { HomeView().rootBack("Start") } }
                    tab(.live) { LiveView() }
                    if !store.settings.hideGuide {
                        tab(.guide) { NavigationStack { GuideView().rootBack("Guide") } }
                    }
                    tab(.movies) { MoviesView() }
                    #if os(tvOS)
                    tab(.series) { NavigationStack { SeriesView().rootBack("Serien") } }
                    // Suche direkt neben Filme/Serien: durchsucht Live-TV, Filme und Serien aller Zugänge.
                    tab(.search) { NavigationStack { SearchView().rootBack("Suche") } }
                    #endif
                    tab(.more) { NavigationStack { MoreView().rootBack("Mehr") } }
                }
                .overlay(alignment: .bottom) { StatusStack(network: network) }
                .environmentObject(navDepth)
                .environment(\.rootBack, rootBackAction)
                #if os(tvOS)
                // Auch wenn der Fokus in der Tab-Leiste liegt (dort greifen die Handler der Inhalte nicht).
                .onExitCommand(perform: rootBackAction)
                .logSafeAreaOnce()
                #endif
                #if os(tvOS)
                .toggleStyle(GuevenToggleStyle())
                #endif
                .onChange(of: selection) { _, newValue in
                    AppLog.shared.log("Ansicht", "Tab → \(newValue)")
                    if newValue != .live, playback.isPreviewing { playback.stop() }
                }
                .id(store.settings.hideGuide ? "tabs-without-guide" : "tabs-with-guide")
                .largeTextIfEnabled(store.settings.largeText)
                .environment(\.guevenReduceEffects, store.settings.reducedEffects)
                .onChange(of: store.lastError) { _, message in
                    guard let message else { return }
                    store.lastError = nil
                    if store.loadFailure != nil {
                        store.showNotice(message, kind: .error, actionTitle: "Erneut versuchen") { Task { await store.refreshActiveAccount() } }
                    } else {
                        store.showNotice(message, kind: .error)
                    }
                }
                .task(id: store.isLibraryLoaded) {
                    guard store.isLibraryLoaded else { return }
                    // Start nur einmal; die Schleife läuft nach einer App-Sperre (Task wird neu gestartet) weiter.
                    if !startupDone {
                        startupDone = true
                        await store.performStartupMaintenance()
                        await store.refreshConnectionStatuses()
                        store.recoverInterruptedRecordings()
                        store.processDueRecordings()
                        store.processDueReminders()
                        if ProcessInfo.processInfo.environment["UITEST_PLAYER"] == "1", let first = store.channels.first(where: { $0.id == ProcessInfo.processInfo.environment["UITEST_PLAYER_CHANNEL"] }) ?? store.channels.first {
                            playback.play(store.playbackItem(for: first))
                        } else if store.settings.startWithLastChannel,
                           let id = store.settings.lastChannelID,
                           let channel = store.channels.first(where: { $0.id == id }) {
                            playback.play(store.playbackItem(for: channel))
                        }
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
            #if os(tvOS)
            // Studio: Sekundärtext hell genug (≥ 4,5:1 auf #0A0C12). Nur im Inhalt – am TabView färbt es die Tab-Symbole um.
            .foregroundStyle(.primary, Color.white.opacity(0.72))
            #endif
            .tabItem { Label(item.rawValue, systemImage: icon(item)) }
            .tag(item)
            .onAppear { AppLog.shared.log("Ansicht", "erscheint: \(item.rawValue)") }
    }

    /// iOS: System-TabView. tvOS: eigene schmale Leiste oben (die System-Leiste ist nicht anpassbar und schnitt „Mehr“ ab).
    /// Start-Fokus wie beim System-TabView: auf dem gewählten Tab der Leiste (Tests und Bedienung gehen davon aus).
    @ViewBuilder
    private func tabContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        VStack(spacing: 12) {   // Inhalt ab y≈168 pt = Dimens.ContentTop 84 dp
            TVTabBar(tabs: AppTab.allCases.filter { $0 != .guide || !store.settings.hideGuide }, selection: $selection, focusScope: tabFocusScope, icon: icon)
            tvTabContent
                .id(selection)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selection)
        .focusScope(tabFocusScope)
        #else
        TabView(selection: $selection) { content() }
        #endif
    }

    #if os(tvOS)
    @ViewBuilder
    private var tvTabContent: some View {
        switch selection {
        case .home: tab(.home) { NavigationStack { HomeView().rootBack("Start") } }
        case .live: tab(.live) { LiveView() }
        case .guide:
            if store.settings.hideGuide { tab(.home) { NavigationStack { HomeView().rootBack("Start") } } }
            else { tab(.guide) { NavigationStack { GuideView().rootBack("Guide") } } }
        case .movies: tab(.movies) { MoviesView() }
        case .series: tab(.series) { NavigationStack { SeriesView().rootBack("Serien") } }
        case .search: tab(.search) { NavigationStack { SearchView().rootBack("Suche") } }
        case .more: tab(.more) { NavigationStack { MoreView().rootBack("Mehr") } }
        }
    }
    #endif

    private func icon(_ tab: AppTab) -> String {
        switch tab {
        case .home: "house.fill"
        case .live: "tv.fill"
        case .guide: "calendar"
        case .movies: "film.fill"
        case .series: "tv.inset.filled"
        case .search: "magnifyingglass"
        case .more: "ellipsis.circle.fill"
        }
    }
}


struct MoreView: View {
    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mehr")
                        .font(.largeTitle.weight(.bold))
                    Text("Sport, Aufnahmen und Einstellungen")
                        .font(.headline)
                        .foregroundStyle(Color.dimText)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36, alignment: .top), count: 3), spacing: 36) {
                    NavigationLink { SportView().detailBack() } label: {
                        TVMoreCard(icon: "sportscourt.fill", title: "Sport", subtitle: "Live-Spiele und Sportprogramm")
                    }
                    .buttonStyle(TVMoreCardButtonStyle())
                    NavigationLink { RecordingsView().detailBack() } label: {
                        TVMoreCard(icon: "record.circle", title: "Aufnahmen", subtitle: "Geplante und fertige Aufnahmen")
                    }
                    .buttonStyle(TVMoreCardButtonStyle())
                    NavigationLink { SettingsView().detailBack() } label: {
                        TVMoreCard(icon: "gearshape.fill", title: "Einstellungen", subtitle: "Player, Oberfläche und Filter")
                    }
                    .buttonStyle(TVMoreCardButtonStyle())
                }
            }
            .padding(.horizontal, PlatformLayout.screenPadding)
            .padding(.vertical, 18)
        }
        .navigationTitle("Mehr")
        .navigationBarHidden(true)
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

#if os(tvOS)
private struct TVMoreCard: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: icon)
                .font(.system(size: 42, weight: .semibold))
                .frame(width: 72, height: 72)
                .background(Brand.panelLight, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Color.dimText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 126)
    }
}

private struct TVMoreCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isFocused ? Color.white : Brand.panel, in: RoundedRectangle(cornerRadius: Studio.radius + 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Studio.radius + 4, style: .continuous).strokeBorder(GlassStyle.stroke, lineWidth: isFocused ? 0 : 1))
            .foregroundStyle(isFocused ? GlassStyle.ink : .white)
            .scaleEffect(isFocused ? 1.04 : 1)
            .shadow(color: isFocused ? .black.opacity(0.34) : .clear, radius: 18, y: 8)
            .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}
#endif


#if os(tvOS)
/// Schmale, volle Breite nutzende Tab-Leiste (tvOS): Fokus = gelb, gewählter Tab = hellere Fläche mit Akzentleiste.
struct TVTabBar: View {
    static let height: CGFloat = 96
    let tabs: [RootView.AppTab]
    @Binding var selection: RootView.AppTab
    let focusScope: Namespace.ID
    let icon: (RootView.AppTab) -> String
    /// Fokus-Wechsel schaltet Tabs erst, nachdem der Fokus einmal auf dem gewählten Tab lag (sonst springt der Starttab-Fokus weg).
    @State private var focusSwitchArmed = false

    var body: some View {
        HStack(spacing: 8) {
            ForEach(tabs) { item in
                Button { selection = item } label: {
                    Label(item.rawValue, systemImage: icon(item))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minHeight: 34)
                }
                .buttonStyle(GlassPillButtonStyle(prominent: selection == item, compact: true, onFocus: { if selection == item { focusSwitchArmed = true } else if focusSwitchArmed { selection = item } }))
                .prefersDefaultFocus(selection == item, in: focusScope)
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(GlassStyle.stroke, lineWidth: 1))
        .padding(.top, 8)
        .frame(height: Self.height, alignment: .center)
        .frame(maxWidth: .infinity)
        .tvFocusSection()
    }
}
#endif
