import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("sportmonks.leagues") private var sportmonksLeagues = ""
    /// Schlüsselbund-Werte lösen kein SwiftUI-Update aus; dieser Zähler zwingt das Feld nach dem Schreiben zum Neuzeichnen.
    @State private var keychainRefresh = 0
    @State private var matchStats: CombinedStats?
    @State private var showPINSetup = false
    @State private var showBackup = false
    @State private var showPhoneBackup = false
    @State private var showPhoneRestore = false
    @State private var showRestore = false
    @State private var showLog = false
    @State private var confirmRemovePIN = false
    @State private var showRemovePINPrompt = false
    @State private var removePINInput = ""
    @State private var removePINFailed = false
    @State private var confirmClearLog = false
    @State private var checkProgress: String?
    @State private var checkResult: String?

    private static func initialPage() -> Page {
        #if os(tvOS) && DEBUG
        return Page(rawValue: ProcessInfo.processInfo.environment["UITEST_SETTINGS_PAGE"] ?? "") ?? .accounts
        #else
        return .accounts
        #endif
    }

    var body: some View {
        Group {
            #if os(tvOS)
            HStack(alignment: .top, spacing: 40) {
                sidebar
                pageContent(page)
            }
            #else
            List(Page.allCases) { item in
                NavigationLink {
                    pageContent(item).navigationTitle(item.label)
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(item.label)
                            Text(status(item)).font(.tvSmall).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: item.icon) }
                }
            }
            #endif
        }
        .navigationTitle("Einstellungen")
        #if os(tvOS)
        .navigationBarHidden(true)
        .padding(.horizontal, PlatformLayout.screenPadding)
        .padding(.top, 8)
        #endif
        .onChange(of: store.settings) { _, _ in store.save([.settings]) }
        .appSheet(isPresented: $showPINSetup) { PINSetupView() }
        .appSheet(isPresented: $showLog) { ErrorLogView() }
        .confirmationDialog("PIN entfernen?", isPresented: $confirmRemovePIN, titleVisibility: .visible) {
            Button("Weiter", role: .destructive) { removePINInput = ""; removePINFailed = false; showRemovePINPrompt = true }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Gesperrte Kategorien und die App-Sperre sind danach ohne PIN zugänglich. Zur Bestätigung ist die aktuelle PIN nötig.") }
        .alert(removePINFailed ? "PIN falsch oder gesperrt" : "Aktuelle PIN", isPresented: $showRemovePINPrompt) {
            SecureField("PIN", text: $removePINInput)
            Button("PIN entfernen", role: .destructive) {
                if !store.removePIN(current: removePINInput) {
                    removePINInput = ""
                    removePINFailed = true
                    showRemovePINPrompt = true
                }
            }
            Button("Abbrechen", role: .cancel) {}
        }
        .confirmationDialog("Fehlerprotokoll löschen?", isPresented: $confirmClearLog, titleVisibility: .visible) {
            Button("Erst per QR-Code sichern") { showLog = true }
            Button("Protokoll löschen", role: .destructive) { AppLog.shared.clear(); AppLog.shared.log("App", "Protokoll gelöscht") }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Das Protokoll hilft bei der Fehlersuche. Du kannst es vorher aufs Handy übertragen.")
        }
        .alert("Favoriten prüfen", isPresented: Binding(get: { checkResult != nil }, set: { if !$0 { checkResult = nil } })) {
            Button("OK") { checkResult = nil }
        } message: { Text(checkResult ?? "") }
        #if os(tvOS)
        .appSheet(isPresented: $showPhoneBackup) { PhoneBackupView() }
        .appSheet(isPresented: $showPhoneRestore) { PhoneRestoreView() }
        #endif
        #if os(iOS)
        .appSheet(isPresented: $showBackup) { BackupExportView() }
        .appSheet(isPresented: $showRestore) { BackupImportView() }
        #endif
    }

    // MARK: Bereiche (wie Android: SettingsPage)

    private enum Page: String, CaseIterable, Identifiable {
        case accounts, playback, content, sport, security, look, system
        var id: String { rawValue }
        var label: String {
            switch self {
            case .accounts: "Zugänge"
            case .playback: "Wiedergabe"
            case .content: "Inhalte"
            case .sport: "Sport"
            case .security: "Sicherheit"
            case .look: "Darstellung"
            case .system: "System"
            }
        }
        var lead: String {
            switch self {
            case .accounts: "Playlists verwalten und aktualisieren"
            case .playback: "Player, Serien, Bild und Ton"
            case .content: "Kategorien, Favoriten und Länder"
            case .sport: "Ligen und Sender für die Sport-Übersicht"
            case .security: "Kindersicherung und Datenschutz"
            case .look: "Farben, Schrift und Effekte"
            case .system: "Sicherung, Protokoll, Hilfe"
            }
        }
        var icon: String {
            switch self {
            case .accounts: "person.2"
            case .playback: "play.circle"
            case .content: "square.grid.2x2"
            case .sport: "sportscourt"
            case .security: "lock.shield"
            case .look: "paintpalette"
            case .system: "externaldrive"
            }
        }
    }

    @State private var page: Page = SettingsView.initialPage()

    private func status(_ page: Page) -> String {
        switch page {
        case .accounts: "\(store.accounts.count) Zugang\(store.accounts.count == 1 ? "" : "e")"
        case .playback: store.settings.playbackSupervisor ? "Wächter an" : "Wächter aus"
        case .content: "\(store.favoriteKeys.count) Favoriten"
        case .sport: store.settings.sportGuide ? "Aktiv" : "Aus"
        case .security: settingsHasPIN ? "PIN gesetzt" : "Keine PIN"
        case .look: store.settings.themeMode.label
        case .system: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Einstellungen").font(.largeTitle.weight(.bold)).padding(.bottom, 8)
            ForEach(Page.allCases) { item in
                Button { page = item } label: {
                    HStack(spacing: 18) {
                        Image(systemName: item.icon).font(.system(size: 26, weight: .medium)).frame(width: 56, height: 48)
                            .background(page == item ? Color.white.opacity(0.18) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label).font(.headline).lineLimit(1)
                            Text(status(item)).font(.tvSmall).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(TVRowButtonStyle(selected: page == item))
            }
            Spacer()
        }
        .frame(width: TV.Layout.sidebarWidth)
        .tvFocusSection()
    }

    @ViewBuilder
    private func pageContent(_ page: Page) -> some View {
        Form {
            Section { Text(page.lead).font(.callout).foregroundStyle(.secondary).listRowBackground(Color.clear) }
            switch page {
            case .accounts:
Section("Zugänge") {
                NavigationLink("Zugänge verwalten") { AccountManagementView() }
                Button("Alle Zugänge aktualisieren") { Task { await store.refreshAllAccounts() } }
                    .disabled(store.isImporting)
                if store.isImporting { HStack { ProgressView(); Text(store.importMessage) } }
            }
            case .playback:
Section("Wiedergabe") {
                Picker("Live-Player", selection: $store.settings.liveEngine) {
                    ForEach(PlayerEngineChoice.selectable) { Text($0.label).tag($0) }
                }
                Picker("Film/Serien-Player", selection: $store.settings.vodEngine) {
                    ForEach(PlayerEngineChoice.selectable) { Text($0.label).tag($0) }
                }
                Picker("Puffer", selection: $store.settings.bufferProfile) {
                    ForEach(BufferProfile.allCases) { Text($0.label).tag($0) }
                }
                CompatibleStepper("Live-Puffer: \(store.settings.liveCushionSeconds) s", value: $store.settings.liveCushionSeconds, in: 0...12)
                Toggle("Automatische Optimierung", isOn: $store.settings.automaticOptimization)
                Picker("Mobile Qualität", selection: $store.settings.mobileQuality) {
                    Text("Aus").tag("Aus")
                    Text("Hoch (bis 1080p)").tag("Hoch")
                    Text("Mittel (bis 720p)").tag("Mittel")
                    Text("Niedrig (bis 480p)").tag("Niedrig")
                }
                Picker("Intro überspringen", selection: $store.settings.introSkipMode) {
                    Text("Button einblenden").tag("Button einblenden")
                    Text("Automatisch").tag("Automatisch")
                    Text("Aus").tag("Aus")
                }
                Toggle("Wiedergabe-Wächter", isOn: $store.settings.playbackSupervisor)
                Toggle("Vorladen: Live, Filme, Serien (nur über zweiten Zugang)", isOn: $store.settings.standbyPreload)
                if ExternalEngineKind.allCases.contains(where: \.isAvailable) {
                    Picker("Zusatz-Engine (MKV, AVI, Notfall)", selection: $store.settings.externalEngine) {
                        ForEach(ExternalEnginePreference.allCases.filter { !$0.order.isEmpty }) { Text($0.label).tag($0) }
                    }
                }
                Toggle("Nächste Folge automatisch", isOn: $store.settings.autoPlayNext)
                CompatibleStepper("Intro überspringen nach \(store.settings.introSkipSeconds) s", value: $store.settings.introSkipSeconds, in: 10...180, step: 5)
                Toggle("Mit zuletzt gesehenem Sender starten", isOn: $store.settings.startWithLastChannel)
            }
            case .content:
Section("Länder & Kategorien") {
                NavigationLink("Länderfilter") { CountryFilterView() }
                NavigationLink("Favoriten ordnen") { FavoriteOrderView() }
                NavigationLink("Favoriten reparieren") { FavoriteRepairView() }
                Toggle("Intelligente Gruppen (Land · Rubrik)", isOn: $store.settings.smartGroups)
                NavigationLink("Kategorien verwalten") { CategoryManagementView() }
            }

Section("Favoriten") {
                Button(checkProgress ?? "Favoriten prüfen") { runFavoriteCheck() }
                    .disabled(checkProgress != nil || store.activeAccount == nil)
                Text("Öffnet nacheinander kurz jeden Favoriten-Sender des aktiven Zugangs und prüft, ob der Anbieter Daten liefert. Nichts wird gelöscht.")
                    .font(.tvSmall)
                    .foregroundStyle(.secondary)
            }
            case .sport:
Section("Sport & Online-Zusatzinfos") {
                Toggle("Online-Zusatzinfos", isOn: $store.settings.onlineExtras)
                Toggle("Sport-Programm aus dem Internet", isOn: $store.settings.sportGuide)
                Toggle("TMDB-Infos", isOn: $store.settings.tmdbEnabled)
                HStack { SecureField("TMDB API-Schlüssel", text: tmdbKeyBinding); QRFieldButton(title: "TMDB API-Schlüssel", secret: true, text: tmdbKeyBinding) }
                HStack {
                    TextField("Trailer-Server (Invidious, https://…)", text: $store.settings.trailerInstanceURL).autocorrectionDisabled()
                    QRFieldButton(title: "Trailer-Server", text: $store.settings.trailerInstanceURL)
                }
                Text("tvOS hat kein WebKit. Trailer laufen deshalb über einen Invidious-Server deiner Wahl (https) als MP4. Ohne Eintrag gibt es keinen Trailer-Knopf.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                HStack { SecureField("Bzzoiro-Schlüssel (TV-Sender je Spiel)", text: keyBinding("settings.bzzoiro.apiKey")); QRFieldButton(title: "Bzzoiro-Schlüssel", secret: true, text: keyBinding("settings.bzzoiro.apiKey")) }
                HStack { SecureField("Sportmonks-Schlüssel (Spiele)", text: keyBinding("settings.sportmonks.apiKey")); QRFieldButton(title: "Sportmonks-Schlüssel", secret: true, text: keyBinding("settings.sportmonks.apiKey")) }
                HStack { TextField("Sportmonks-Liga-Kennungen (z. B. 82, 8)", text: $sportmonksLeagues); QRFieldButton(title: "Liga-Kennungen", text: $sportmonksLeagues) }
                NavigationLink("Ligen wählen") { SportLeagueSelectionView() }
                Button("Sport jetzt aktualisieren") { Task { await store.refreshSportIfNeeded(force: true) } }
                    .disabled(!store.settings.onlineExtras)
                if !store.settings.onlineExtras { Text("Gesperrt, solange „Online-Zusatzinfos“ aus ist.").font(.tvSmall).foregroundStyle(.secondary) }
            }
            case .security:
Section("Sicherheit & Datenschutz") {
                Button(settingsHasPIN ? "PIN ändern" : "PIN einrichten") { showPINSetup = true }
                if settingsHasPIN {
                    Toggle("App-Sperre", isOn: $store.settings.appLock)
                    Button("PIN entfernen", role: .destructive) { confirmRemovePIN = true }
                }
                Toggle("Ohne Verlauf", isOn: $store.settings.noHistory)
                Text("Gesperrte Kategorien und PIN wirken nur innerhalb dieser App.")
                    .font(.tvSmall)
                    .foregroundStyle(.secondary)
            }
            case .look:
Section("Oberfläche") {
                Picker("Erscheinungsbild", selection: $store.settings.themeMode) {
                    ForEach(ThemeMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Akzent", selection: $store.settings.accent) {
                    ForEach(AccentChoice.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Große Schrift", isOn: $store.settings.largeText)
                Picker("Darstellungsqualität", selection: $store.settings.visualQuality) {
                    ForEach(VisualQuality.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Effekte reduzieren", isOn: $store.settings.reducedEffects)
                Toggle("TV-Guide ausblenden", isOn: $store.settings.hideGuide)
                Toggle("Bilder vorladen", isOn: $store.settings.preloadImages)
                Picker("Vorladen speichern in (Bilder, Live-Puffer)", selection: $store.settings.preloadStorage) {
                    ForEach(PreloadStorage.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Alle Zugänge gemeinsam anzeigen", isOn: $store.settings.showAllAccounts)
                Toggle("Folgen aus anderen Zugängen als Ersatz", isOn: $store.settings.episodeAlternates)
                Text("Fällt eine Folge aus, spielt die App dieselbe Folge aus einem anderen Zugang. Lädt dafür auch deren Folgenlisten (mehr Datenverkehr). Wirkt nur bei „Alle Zugänge gemeinsam anzeigen“.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                Picker("Reihenfolge der Sender", selection: $store.settings.groupSort) {
                    ForEach(SortPolicy.all, id: \.self) { Text($0).tag($0) }
                }
            }
            if store.settings.showAllAccounts, store.accounts.count > 1 {
                Section {
                    Button {
                        Task { await store.rebuildCombined(); matchStats = CombinedStatsBox.latest }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text("Automatische Zuordnung"); Spacer(); Text("Neu zuordnen").foregroundStyle(.secondary) }
                            Text(matchStats?.summary ?? CombinedStats.idleText).font(.tvSmall).foregroundStyle(.secondary)
                        }
                    }
                    .onAppear { matchStats = CombinedStatsBox.latest }
                } footer: {
                    Text("Kein Prüfen von Hand nötig: Die Zuordnung läuft nach jeder Aktualisierung von selbst. Der Senderkatalog (iptv-org) wird wöchentlich mit dem Internet abgeglichen – nur die öffentliche Liste wird geladen, nichts gesendet. " + CombinedStats.catalogLine(ChannelCatalogUpdate.lastUpdate()))
                }
                Section {
                    Toggle("Automatisch zur nächsten Quelle", isOn: $store.settings.combinedAutoSwitch)
                    Text(store.settings.combinedAutoSwitch ? "Klappt eine Quelle nicht, startet sofort die nächste – auch in einem anderen Zugang" : "Es werden nur Quellen desselben Zugangs als Ersatz genutzt")
                        .font(.tvSmall).foregroundStyle(.secondary)
                    Toggle("Kategorien nach Zugang trennen", isOn: $store.settings.combinedByAccount)
                    Text(store.settings.combinedByAccount ? "Gruppen je Zugang, jeder Inhalt einmal" : "Gleiche Gruppen werden zusammengelegt („Deutschland · Sport“)")
                        .font(.tvSmall).foregroundStyle(.secondary)
                }
                Section {
                    let ranked = CombinedConfig.ranked(order: store.settings.combinedOrder, all: store.accounts.map(\.id)).filter { !store.settings.combinedExcluded.contains($0) }
                    ForEach(store.accounts) { account in
                        let included = !store.settings.combinedExcluded.contains(account.id)
                        Toggle(isOn: Binding(
                            get: { included },
                            set: { on in
                                if on { store.settings.combinedExcluded.removeAll { $0 == account.id } } else if included { store.settings.combinedExcluded.append(account.id) }
                            }
                        )) {
                            VStack(alignment: .leading) {
                                Text(account.name)
                                Text(included ? "Rang \((ranked.firstIndex(of: account.id) ?? 0) + 1)" : "Fließt nicht ein").font(.tvSmall).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if ranked.count > 1 {
                        Button("Zweiten Zugang nach vorn") {
                            store.settings.combinedOrder = CombinedConfig.movedForward(ranked[1], order: store.settings.combinedOrder, all: store.accounts.map(\.id))
                        }
                        Text(ranked.enumerated().map { index, id in "\(index + 1). \(store.accounts.first(where: { $0.id == id })?.name ?? "")" }.joined(separator: "  ·  "))
                            .font(.tvSmall).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Zugänge und Rangfolge")
                } footer: {
                    Text("Bei gleicher Qualität zählt zuerst der freieste Zugang, dann diese Rangfolge.")
                }
            }
            case .system:
            #if os(tvOS)
            Section("Sicherung") {
                Button("Sicherung aufs Handy laden") { showPhoneBackup = true }
                Button("Sicherung vom Handy wiederherstellen") { showPhoneRestore = true }
                Text("Das Handy holt bzw. liefert die verschlüsselte Datei im selben WLAN; das Kennwort gibst du nur am Fernseher ein.")
                    .font(.tvSmall)
                    .foregroundStyle(.secondary)
            }
            #endif
            #if os(iOS)
            Section("Sicherung") {
                Button("Verschlüsselte Sicherung erstellen") { showBackup = true }
                Button("Sicherung wiederherstellen") { showRestore = true }
                Text("Sicherungen enthalten Zugänge, Zugangsdaten, Einstellungen, Favoriten und Fortschritt – vollständig mit dem Sicherungs-Kennwort verschlüsselt.")
                    .font(.tvSmall)
                    .foregroundStyle(.secondary)
            }
            #endif

Section("Fehlerprotokoll") {
                Text("Zeigt, was die App zuletzt getan hat – hilfreich bei Abstürzen. Per QR-Code aufs Handy übertragbar.").font(.tvSmall).foregroundStyle(.secondary)
                Button("Protokoll ansehen") { showLog = true }
                Button("Protokoll löschen", role: .destructive) { confirmClearLog = true }
            }

Section("Plattform-Hinweise") {
                NavigationLink("Dokumentierte Abweichungen (iOS/tvOS)") { DeviationsView() }
            }

Section("App") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0").foregroundStyle(.secondary)
                }
                Button("EPG neu laden") { Task { do { try await store.importEPGFromActiveXtream() } catch { store.lastError = UserMessage.text(error, "Das Programm (EPG) konnte nicht geladen werden") } } }
            }

            }
        }
        .glassForm()
    }

    private func runFavoriteCheck() {
        guard let account = store.activeAccount else { return }
        checkProgress = "startet …"
        Task {
            let report = await store.checkFavorites(accountID: account.id) { done, total in
                Task { @MainActor in checkProgress = "\(done)/\(total)" }
            }
            checkProgress = nil
            checkResult = report.summary()
        }
    }

    private var settingsHasPIN: Bool { store.settings.parentalPinHash != nil }

    private func keyBinding(_ name: String) -> Binding<String> {
        Binding(
            get: { _ = keychainRefresh; return KeychainStore.get(name) ?? "" },
            set: { newValue in
                if newValue.isEmpty { KeychainStore.delete(name) } else { KeychainStore.set(newValue, key: name) }
                keychainRefresh &+= 1
            }
        )
    }

    private var tmdbKeyBinding: Binding<String> {
        Binding(
            get: { _ = keychainRefresh; return KeychainStore.get("settings.tmdb.apiKey") ?? "" },
            set: { newValue in
                if newValue.isEmpty { KeychainStore.delete("settings.tmdb.apiKey") }
                else { KeychainStore.set(newValue, key: "settings.tmdb.apiKey") }
                keychainRefresh &+= 1
            }
        )
    }
}

struct PINSetupView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var repeatPIN = ""
    @State private var error = false

    var body: some View {
        NavigationStack {
            Form {
                HStack { SecureField("Neue PIN", text: $pin).keyboardType(.numberPad); QRFieldButton(title: "Neue PIN", secret: true, text: $pin) }
                HStack { SecureField("PIN wiederholen", text: $repeatPIN).keyboardType(.numberPad); QRFieldButton(title: "PIN wiederholen", secret: true, text: $repeatPIN) }
                if error { Text("PINs stimmen nicht überein oder sind kürzer als 6 Ziffern").foregroundStyle(Brand.errorText) }
                Text("Die PIN wird als PBKDF2-HMAC-SHA256 mit 100.000 Runden gespeichert.")
                    .font(.tvSmall)
                    .foregroundStyle(.secondary)
            }
        .glassForm()
            .navigationTitle("PIN einrichten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        if pin.count >= 6 && pin == repeatPIN {
                            store.setPIN(pin)
                            dismiss()
                        } else { error = true }
                    }
                }
            }
        }
    }
}

#if os(iOS)
struct BackupExportView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var exportData: Data?
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            Form {
                HStack { SecureField("Sicherungs-Kennwort", text: $password); QRFieldButton(title: "Sicherungs-Kennwort", secret: true, text: $password) }
                Text("Mindestens 10 Zeichen; ideal ist ein langes, eindeutiges Kennwort.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                Text("Die Datei wird mit PBKDF2 und AES-256-GCM verschlüsselt.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                if let errorMessage { Text(errorMessage).foregroundStyle(Brand.errorText) }
            }
        .glassForm()
            .navigationTitle("Sicherung erstellen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Erstellen") { export() }.disabled(password.count < 10)
                }
            }
            .appSheet(isPresented: $showShare) {
                if let exportData { ShareSheet(data: exportData, filename: "GuevenPlayer.gpbackup") }
            }
        }
    }

    private func export() {
        do {
            exportData = try store.exportBackup(password: password)
            showShare = true
        } catch { errorMessage = UserMessage.text(error, "Die Sicherung konnte nicht erstellt werden") }
    }
}

struct BackupImportView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var showPicker = false
    @State private var errorMessage: String?
    @State private var success = false

    var body: some View {
        NavigationStack {
            Form {
                HStack { SecureField("Sicherungs-Kennwort", text: $password); QRFieldButton(title: "Sicherungs-Kennwort", secret: true, text: $password) }
                Button("Datei wählen") { showPicker = true }.disabled(password.count < 10)
                if password.count < 10 { Text("Das Kennwort der Sicherung eingeben (mindestens 10 Zeichen), dann die Datei wählen.").font(.tvSmall).foregroundStyle(.secondary) }
                if let errorMessage { Text(errorMessage).foregroundStyle(Brand.errorText) }
                if success { Text("Sicherung wiederhergestellt").foregroundStyle(.green) }
            }
        .glassForm()
            .navigationTitle("Sicherung wiederherstellen")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    try store.importBackup(data: data, password: password)
                    success = true
                } catch { errorMessage = UserMessage.text(error, "Die Sicherung konnte nicht eingelesen werden. Stimmen Datei und Sicherungs-Kennwort?") }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let data: Data
    let filename: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? data.write(to: url)
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#endif


struct SportLeagueSelectionView: View {
    @EnvironmentObject private var store: AppStore
    private let groups: [(key: String, label: String)] = [
        ("soccer", "Fußball"), ("fighting", "Kampfsport"), ("motorsport", "Motorsport"), ("us-sports", "US-Sport")
    ]

    var body: some View {
        List {
            ForEach(groups, id: \.key) { group in
                Section(group.label) {
                    ForEach(SportCatalog.all.filter { $0.group == group.key }) { league in
                        Toggle(league.label, isOn: Binding(
                            get: { SportCatalog.followed(store.settings.sportLeagues).contains(league.key) },
                            set: { enabled in
                                var keys = SportCatalog.followed(store.settings.sportLeagues)
                                if enabled { keys.insert(league.key) } else { keys.remove(league.key) }
                                store.settings.sportLeagues = SportCatalog.stored(keys)
                                store.save([.settings])
                                Task { await store.refreshSportIfNeeded(force: true) }
                            }
                        ))
                    }
                }
            }
            Section("TV-Programm (ohne Spielplan)") {
                ForEach(GuideSeries.all, id: \.key) { series in
                    Toggle(series.label, isOn: Binding(
                        get: { SportCatalog.followed(store.settings.sportLeagues).contains(series.key) },
                        set: { enabled in
                            var keys = SportCatalog.followed(store.settings.sportLeagues)
                            if enabled { keys.insert(series.key) } else { keys.remove(series.key) }
                            store.settings.sportLeagues = SportCatalog.stored(keys)
                            store.save([.settings])
                            Task { await store.refreshSportIfNeeded(force: true) }
                        }
                    ))
                }
            }
        }
        .navigationTitle("Ligen wählen")
    }
}

struct CountryFilterView: View {
    /// Im Einrichtungsschritt liefert der Aufrufer die Überschrift selbst.
    var showsHeader = true

    init(showsHeader: Bool = true) { self.showsHeader = showsHeader }
    @EnvironmentObject private var store: AppStore
    /// Nur Länder, die in den geladenen Gruppen wirklich vorkommen (wie Android), plus bereits ausgeblendete; ohne Daten alle bekannten.
    /// Einmal je Gruppenliste berechnet (nicht je Neuzeichnung): die Erkennung läuft für tausende Gruppen.
    @State private var groupCounts: [String: Int] = [:]
    private var countries: [CountryOption] {
        var counts = groupCounts
        for code in store.settings.hiddenCountries where code != CountryFilter.other && counts[code] == nil { counts[code] = 0 }
        let codes = counts.isEmpty ? CountryDetector.countryList.map(\.0) : counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var options = codes.map { CountryOption(code: $0, name: CountryDetector.info($0).label, flag: Self.flag($0)) }
        // Immer am Ende: alles, was keinem Land zugeordnet werden kann.
        options.append(CountryOption(code: CountryFilter.other, name: "Sonstige Länder", flag: "🌐"))
        return options
    }

    private static func flag(_ code: String) -> String {
        let special = ["UK": "🇬🇧", "EN": "🇬🇧", "AR": "🌍", "KU": "🌍", "FA": "🇮🇷", "LATAM": "🌎", "BALKAN": "🌍", "NORDIC": "🌍", "AFRICA": "🌍", "ASIA": "🌏"]
        if let flag = special[code] { return flag }
        guard code.count == 2 else { return "🌍" }
        return String(code.unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }.map(Character.init))
    }

    var body: some View {
        Group {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if showsHeader {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Länderfilter")
                            .font(.largeTitle.weight(.bold))
                        Text("Wähle groß und übersichtlich aus, welche Länder in Live-TV, Guide, Filmen und Serien angezeigt werden.")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Ausgeblendete Länder beim Aktualisieren gar nicht laden (spart Speicher)", isOn: $store.settings.dropHiddenCountriesOnImport)
                    .onChange(of: store.settings.dropHiddenCountriesOnImport) { _, _ in store.save([.settings]) }
                Text("Wieder eingeblendete Inhalte erscheinen erst nach dem nächsten Aktualisieren der Playlist.")
                    .font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 24)], spacing: 24) {
                    ForEach(countries) { country in
                        Button { toggle(country.code) } label: {
                            CountryCard(country: country, visible: !store.settings.hiddenCountries.contains(country.code))
                        }
                        .buttonStyle(TVCountryCardButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 42)
            .padding(.vertical, 18)
        }
        #else
        List {
            Section {
                Text("Ausgeblendete Länder erscheinen weder in Live-TV, Guide, Filmen noch Serien.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                Toggle("Beim Aktualisieren gar nicht laden (spart Speicher)", isOn: $store.settings.dropHiddenCountriesOnImport)
                Text("Wieder eingeblendete Inhalte erscheinen erst nach dem nächsten Aktualisieren der Playlist.")
                    .font(.tvSmall).foregroundStyle(.secondary)
            }
            ForEach(countries) { country in
                Toggle(isOn: Binding(
                    get: { !store.settings.hiddenCountries.contains(country.code) },
                    set: { _ in toggle(country.code) }
                )) {
                    HStack(spacing: 14) {
                        Text(country.flag).font(.title)
                        VStack(alignment: .leading) {
                            Text(country.name).font(.headline)
                            Text(country.code).font(.tvSmall).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        #endif
        }
        .navigationTitle("Länder & Sprachen")
        #if os(tvOS)
        .navigationBarHidden(true)
        #endif
        .task(id: store.categoriesRevision) {
            let names = store.categories.map(\.name)
            groupCounts = await Task.detached(priority: .userInitiated) {
                var counts: [String: Int] = [:]
                for name in names { if let code = name.countryHint { counts[code, default: 0] += 1 } }
                return counts
            }.value
        }
    }

    private func toggle(_ country: String) {
        if store.settings.hiddenCountries.contains(country) {
            store.settings.hiddenCountries.removeAll { $0 == country }
        } else {
            store.settings.hiddenCountries.append(country)
        }
        store.save([.settings])
    }
}

private struct CountryOption: Identifiable {
    let code: String
    let name: String
    let flag: String
    var id: String { code }
}

#if os(tvOS)
private struct CountryCard: View {
    let country: CountryOption
    let visible: Bool

    var body: some View {
        VStack(spacing: 14) {
            Text(country.flag)
                .font(.system(size: 78))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            VStack(spacing: 4) {
                Text(country.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.75)
                Text(country.code == CountryFilter.other ? "nicht erkannt" : country.code)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Text(visible ? "Sichtbar" : "Ausgeblendet")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(visible ? .green : .red)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background((visible ? Color.green : Color.red).opacity(0.16), in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

private struct TVCountryCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(10)
            .background(isFocused ? Color.white.opacity(0.96) : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .foregroundStyle(isFocused ? .black : .white)
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(isFocused ? Color.white.opacity(0.28) : Color.white.opacity(0.08), lineWidth: 2)
            }
            .scaleEffect(isFocused ? 1.055 : 1)
            .shadow(color: isFocused ? .black.opacity(0.38) : .clear, radius: 20, y: 8)
            .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}
#endif


struct DeviationsView: View {
    var body: some View {
        List {
            Section("Nicht 1:1 möglich auf iOS") {
                deviation("WireGuard/per-App-VPN", "iOS erfordert eine Network-Extension, Apple-Entitlement und signierte Distribution; im unsignierten Build nicht enthalten.")
                deviation("Externe Player", "iOS erlaubt keine frei installierbaren Player-Engines wie LibVLC/ExoPlayer im selben Integrationsgrad; AVPlayer ist der Systempfad.")
                deviation("Aufnahmen im Hintergrund", "Dauerhafte Hintergrund-Streamaufzeichnung ist durch iOS stark eingeschränkt; diese Version kann best-effort im Vordergrund aufzeichnen, aber nicht zuverlässig im Hintergrund.")
                deviation("Android-TV-Fokus", "Android-spezifische Launcher-Fokusintegration wird durch die native tvOS Focus Engine und Siri-Remote-Navigation ersetzt; die iOS-Version verwendet Touch-Navigation.")
                deviation("Watch Next / Launcher", "Android-TV-Startleistenintegration existiert auf iOS nicht.")
                deviation("Screenshot-Schutz", "Vollständiger Screenshot-Schutz ist auf iOS nicht zuverlässig erzwingbar.")
                deviation("Picture-in-Picture", "Systemweites PiP ist auf iOS über AVPictureInPictureController integriert, sofern das Gerät und die signierte Installation es zulassen; auf tvOS steht diese iOS-Funktion nicht zur Verfügung.")
                deviation("HTTP-Streams", "HTTP bleibt nur für ausdrücklich freigegebene Zugänge aktiviert. Wegen dynamischer IPTV-Server muss ATS global geöffnet werden; HTTPS ist weiterhin die sichere Empfehlung.")
                deviation("Backups auf tvOS", "tvOS hat keinen Datei-/Teilen-Dialog. Die Sicherung läuft deshalb über das Handy im selben WLAN (wie bei Android): Der Fernseher stellt die verschlüsselte Datei bereit bzw. nimmt sie an, das Kennwort wird nur am Fernseher eingegeben.")
            }
            Section("Umgesetzte Kernfunktionen") {
                implemented("Xtream- und M3U-Zugänge mit Schnellwechsel und Verbindungsanzeige")
                implemented("Live-TV, Kategorien, Favoriten, EPG/Guide und Catch-up-Adressen")
                implemented("Filme, Serien, Episoden, Fortschritt und Weiterschauen")
                implemented("Suche über alle Inhalte und Zugänge")
                implemented("Wiedergabe-Wächter mit erneuten Verbindungsversuchen")
                implemented("PIN/App-Sperre, Länderfilter, verschlüsselte Sicherung, Erinnerungen")
                implemented("Sportübersicht über öffentliche ESPN-Daten")
            }
        }
        .navigationTitle("Abweichungen")
    }

    private func deviation(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.tvSmall).foregroundStyle(.secondary)
        }
    }

    private func implemented(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    }
}

struct CategoryManagementView: View {
    @EnvironmentObject private var store: AppStore
    @State private var type: ContentType = .live
    @State private var confirmReset = false
    @State private var allAccounts = false
    @State private var chosenAccount: UUID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("Mit den Pfeilen verschieben. Favoriten stehen oben, ausgeblendete verschwinden aus allen Listen. Zum Sperren zuerst in den Einstellungen eine PIN festlegen.")
                    .font(.tvSmall).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    ForEach(ContentType.allCases) { option in
                        Button { type = option } label: {
                            Text(option.title).font(.headline).padding(.horizontal, 18)
                        }
                        .detailSecondaryButton()
                        .tint(type == option ? Brand.violet : nil)
                    }
                    Button { confirmReset = true } label: {
                        Label("Standard", systemImage: "arrow.counterclockwise").font(.headline).padding(.horizontal, 18)
                    }
                    .detailSecondaryButton()
                }
                .tvFocusSection()
                if store.accounts.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            Button { allAccounts = true } label: {
                                Label("Alle Zugänge", systemImage: "square.stack.3d.up").font(.headline).padding(.horizontal, 18)
                            }
                            .detailSecondaryButton()
                            .tint(allAccounts ? Brand.violet : nil)
                            ForEach(store.accounts) { account in
                                Button { allAccounts = false; chosenAccount = account.id } label: {
                                    Text(account.name).font(.headline).lineLimit(1).padding(.horizontal, 18)
                                }
                                .detailSecondaryButton()
                                .tint(!allAccounts && managedAccountID == account.id ? Brand.violet : nil)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .tvFocusSection()
                }
                let list = rows
                if list.isEmpty {
                    Text("Keine Gruppen für \(type.title) gefunden. Zugang unter „Zugänge“ aktualisieren, danach erscheinen sie hier.")
                        .font(.tvSmall).foregroundStyle(.secondary).padding(.top, 24)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { position, category in
                    row(category, isFirst: position == 0 || list[position - 1].pinned != category.pinned,
                        isLast: position == list.count - 1 || list[position + 1].pinned != category.pinned)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .navigationTitle("Kategorien verwalten")
        .onAppear { allAccounts = store.settings.showAllAccounts && store.accounts.count > 1 }
        .confirmationDialog("\(type.title): Reihenfolge, Favoriten und Ausblenden zurücksetzen?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Zurücksetzen", role: .destructive) { store.resetCategories(type: type, account: managedAccountID) }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    /// Zugang, dessen Gruppen verwaltet werden: der aktive, sonst der erste mit Gruppen (sonst blieb die Seite leer,
    /// wenn der aktive Zugang noch keine Gruppen geladen hatte).
    private var managedAccountID: UUID? {
        if allAccounts { return nil }   // „Alle Zugänge“: Gruppen aller Zugänge
        let active = chosenAccount ?? store.activeAccount?.id
        let withCategories = Set(store.categories.map(\.accountID))
        if let active, withCategories.contains(active) { return active }
        return store.accounts.first(where: { withCategories.contains($0.id) })?.id ?? active
    }

    private var rows: [MediaCategory] {
        // Wie Android: nur die Gruppen eines Zugangs (sonst stehen dieselben Gruppen mehrerer Zugänge durcheinander).
        let account = managedAccountID
        return MediaCategory.displaySorted(store.categories.filter { $0.type == type && (account == nil || $0.accountID == account) })
    }

    private func row(_ category: MediaCategory, isFirst: Bool, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.name).font(.headline).lineLimit(1)
                    if allAccounts, let owner = store.accounts.first(where: { $0.id == category.accountID }) {
                        Text(owner.name).font(.tvSmall).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button { if !isFirst { store.moveCategory(id: category.id, type: type, by: -1, account: managedAccountID) } } label: { Image(systemName: "chevron.up") }
                    .detailSecondaryButton().opacity(isFirst ? 0.4 : 1).accessibilityLabel("Nach oben")
                Button { if !isLast { store.moveCategory(id: category.id, type: type, by: 1, account: managedAccountID) } } label: { Image(systemName: "chevron.down") }
                    .detailSecondaryButton().opacity(isLast ? 0.4 : 1).accessibilityLabel("Nach unten")
            }
            HStack(spacing: 12) {
                Button { store.togglePinned(category: category) } label: {
                    Label(category.pinned ? "Angeheftet" : "Anheften", systemImage: category.pinned ? "star.fill" : "star")
                }
                .detailSecondaryButton().tint(category.pinned ? Brand.violet : nil)
                Button { toggle(category, \.hidden) } label: {
                    Label(category.hidden ? "Ausgeblendet" : "Ausblenden", systemImage: category.hidden ? "eye.slash.fill" : "eye.slash")
                }
                .detailSecondaryButton().tint(category.hidden ? Brand.red : nil)
                Button { toggle(category, \.locked) } label: {
                    Label(category.locked ? "Gesperrt" : "Sperren", systemImage: category.locked ? "lock.fill" : "lock.open")
                }
                .detailSecondaryButton()
            }
            .font(.tvSmall)
        }
        .padding(18)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
        .tvFocusSection()
    }

    private func toggle(_ category: MediaCategory, _ keyPath: WritableKeyPath<MediaCategory, Bool>) {
        guard let index = store.categories.firstIndex(where: { $0.id == category.id }) else { return }
        store.categories[index][keyPath: keyPath].toggle()
        store.save()
    }
}
