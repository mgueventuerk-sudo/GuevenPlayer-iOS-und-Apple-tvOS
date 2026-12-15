import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var type: AccountType = .xtream
    @State private var name = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var m3uURL = ""
    @State private var epgURL = ""
    @State private var allowHTTP = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var failCount = 0
    @State private var showPassword = false
    @State private var confirmDiscard = false
    @State private var showQRSetup = {
        #if os(tvOS) && DEBUG
        return ProcessInfo.processInfo.environment["UITEST_OPEN"] == "qr"   // nur Screenshot-Test
        #else
        return false
        #endif
    }()
    @State private var showCountryStep = false
    @State private var accountSaved = false
    @State private var isFinishing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showQRSetup = true } label: {
                        Label("Per QR-Code am Handy koppeln", systemImage: "qrcode")
                    }
                } footer: { Text("Am Fernseher musst du nichts eingeben: Scanne den Code, gib die Daten am Handy ein, fertig.") }

                Section {
                    Picker("Art", selection: $type) {
                        ForEach(AccountType.allCases) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Zugang") }

                Section("Name") {
                    HStack {
                        TextField("z. B. Familie, Wohnzimmer oder Anbieter", text: $name)
                        QRFieldButton(title: "Name", secret: false, text: $name)
                    }
                }

                if type == .xtream {
                    Section {
                        HStack {
                            TextField("Server-Adresse", text: $serverURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            QRFieldButton(title: "Server-Adresse", secret: false, text: $serverURL)
                        }
                        schemeHint(for: serverURL)
                        HStack {
                            TextField("Benutzername", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            QRFieldButton(title: "Benutzername", secret: false, text: $username)
                        }
                        HStack {
                            if showPassword {
                                TextField("Passwort", text: $password)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else {
                                SecureField("Passwort", text: $password)
                            }
                            QRFieldButton(title: "Passwort", secret: true, text: $password)
                        }
                        Toggle("Passwort anzeigen", isOn: $showPassword)
                    } header: { Text("Xtream Codes") } footer: { Text(verbatim: "Beispiel für die Server-Adresse: http://server:8080") }
                } else {
                    Section("M3U") {
                        HStack {
                            TextField("M3U-Adresse", text: $m3uURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            QRFieldButton(title: "M3U-Adresse", secret: false, text: $m3uURL)
                        }
                        schemeHint(for: m3uURL)
                        HStack {
                            TextField("Eigene EPG-Adresse (optional)", text: $epgURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            QRFieldButton(title: "EPG-Adresse", secret: false, text: $epgURL)
                        }
                    }
                }

                Section {
                    Toggle("Unsicheres HTTP für diesen Zugang erlauben", isOn: $allowHTTP)
                    if insecureWarning {
                        Label("HTTP überträgt Zugangsdaten unverschlüsselt", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Brand.errorText)
                            .font(.tvSmall)
                    }
                } header: { Text("Sicherheit") }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Brand.errorText)
                        Button("Erneut versuchen") { Task { await save() } }
                    }
                }
            }
        .glassForm()
            .onChange(of: serverURL) { _, _ in errorMessage = nil }
            .onChange(of: m3uURL) { _, _ in errorMessage = nil }
            .onChange(of: type) { _, _ in errorMessage = nil }
            .confirmationDialog("Eingaben verwerfen?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) { dismiss() }
                Button("Weiter bearbeiten", role: .cancel) {}
            } message: { Text("Die bereits eingetippten Angaben für diesen Zugang gehen verloren.") }
            .appSheet(isPresented: $showQRSetup) { QRSetupView() }
            .appSheet(isPresented: $showCountryStep) {
                CountryOnboardingView().environmentObject(store)
            }
            .onChange(of: showCountryStep) { _, shown in
                if !shown && accountSaved { Task { await finishSetup() } }
            }
            .navigationTitle("Zugang einrichten")
            #if os(tvOS)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) { tvHeader }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !store.accounts.isEmpty { Button("Abbrechen") { cancel() }.disabled(isSaving) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving { HStack { ProgressView(); Text("Speichert …") } } else { Text("Speichern") }
                    }
                    .disabled(isSaving || !valid)
                }
            }
            #endif
        }
    }

    #if os(tvOS)
    /// Eigene Kopfzeile: die System-Toolbar rendert im Vollbild-Dialog unlesbare Glaskapseln.
    private var tvHeader: some View {
        HStack {
            if !store.accounts.isEmpty {
                Button { cancel() } label: {
                    Text("Abbrechen")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28).padding(.vertical, 12)
                        .background(Brand.panelLight, in: Capsule())
                }
                .buttonStyle(GuevenCardButtonStyle())
            }
            Spacer()
            VStack(spacing: 4) {
                Text("Zugang einrichten")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                if let hint = missingHint {
                    Text(hint).font(.callout).foregroundStyle(Color.white.opacity(0.75))
                }
            }
            Spacer()
            Button { Task { await save() } } label: {
                Group {
                    if isSaving { HStack { ProgressView(); Text("Speichert …") } } else { Text("Speichern") }
                }
                .font(.title3.weight(.bold))
                .foregroundStyle(isSaving || !valid ? Color.white.opacity(0.55) : Color(red: 0.07, green: 0.07, blue: 0.07))
                .padding(.horizontal, 34).padding(.vertical, 12)
                .background(isSaving || !valid ? Brand.panelLight : Color.white, in: Capsule())
            }
            .buttonStyle(GuevenCardButtonStyle())
            .disabled(isSaving || !valid)
        }
        .padding(.horizontal, 42)
        .padding(.vertical, 14)
        .background(Brand.background)
    }
    #endif

    /// Nach der Länderwahl: Inhalte laden (Xtream) bzw. bei „gar nicht laden“ ohne die ausgeblendeten Länder neu importieren.
    private func finishSetup() async {
        guard !isFinishing else { return }
        isFinishing = true
        isSaving = true
        defer { isSaving = false }
        if let account = store.accounts.last {
            let needsImport = account.type == .xtream
                || (store.settings.dropHiddenCountriesOnImport && !store.settings.hiddenCountries.isEmpty)
            if needsImport {
                do { try await store.refresh(account: account) } catch { store.lastError = "Der Zugang konnte nicht geladen werden (\(error.localizedDescription)). Prüfe Adresse und Zugangsdaten und versuche es erneut." }
            }
        }
        dismiss()
    }

    private var valid: Bool {
        if type == .xtream { return !serverURL.isEmpty && !username.isEmpty && !password.isEmpty && !insecureWarning }
        return !m3uURL.isEmpty && !insecureWarning
    }

    /// Warum „Speichern“ gesperrt ist – statt einer stummen Abblendung.
    private var missingHint: String? {
        guard !isSaving, !valid else { return nil }
        if insecureWarning { return "HTTP ist gesperrt – erlaube es unter „Sicherheit“ oder nutze https." }
        var missing: [String] = []
        if type == .xtream {
            if serverURL.isEmpty { missing.append("Server") }
            if username.isEmpty { missing.append("Benutzername") }
            if password.isEmpty { missing.append("Passwort") }
        } else if m3uURL.isEmpty { missing.append("M3U-Adresse") }
        return missing.isEmpty ? nil : "Es fehlen: " + missing.joined(separator: ", ")
    }

    private var hasInput: Bool {
        !name.isEmpty || !serverURL.isEmpty || !username.isEmpty || !password.isEmpty || !m3uURL.isEmpty || !epgURL.isEmpty
    }

    private func cancel() {
        if hasInput { confirmDiscard = true } else { dismiss() }
    }

    @ViewBuilder
    private func schemeHint(for value: String) -> some View {
        if !value.isEmpty && !value.contains("://") {
            Text("Ohne Angabe wird http:// (unverschlüsselt) verwendet. Besser mit https:// beginnen.")
                .font(.tvSmall).foregroundStyle(.secondary)
        }
    }

    private var insecureWarning: Bool {
        let raw = type == .xtream ? serverURL : m3uURL
        return raw.lowercased().hasPrefix("http://") && !allowHTTP
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store.addAccount(
                name: name,
                type: type,
                serverURL: serverURL,
                username: username,
                password: password,
                m3uURL: m3uURL,
                epgURL: epgURL,
                allowHTTP: allowHTTP,
                importNow: type == .m3u
            )
            accountSaved = true
            // Xtream: erst nur Gruppen laden und nach den Ländern fragen, danach der volle Import.
            // M3U: Gruppen sind nur im Download enthalten, dort liegt der Import zwangsläufig davor.
            if store.categories.contains(where: { $0.name.countryHint != nil }) {
                showCountryStep = true
            } else {
                await finishSetup()
            }
        } catch {
            failCount += 1
            var text = UserMessage.text(error, "Der Zugang konnte nicht eingerichtet werden")
            if failCount >= 3 { text += " Tipp: Prüfe beim Anbieter Adresse (mit Port), Benutzername und Passwort." }
            errorMessage = text
        }
    }
}

/// Erster Schritt nach dem Hinzufügen eines Zugangs: Länder wählen, die angezeigt werden sollen.
struct CountryOnboardingView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Welche Länder möchtest du?")
                            .font(.title.weight(.bold))
                        Text("Wähle ein Land aus, um es ein- oder auszublenden. Ausgeblendete Länder erscheinen nirgends. Das lässt sich später unter Einstellungen → Länderfilter ändern.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { finish() } label: {
                        Text("Fertig")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(Color(red: 0.07, green: 0.07, blue: 0.07))
                            .padding(.horizontal, 34)
                            .padding(.vertical, 14)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(GuevenCardButtonStyle())
                }
                .padding(.horizontal, 42)
                .padding(.top, 18)
                CountryFilterView(showsHeader: false)
            }
        }
    }

    private func finish() {
        // Wer nur einzelne Länder wählt, will den Rest nicht im Speicher haben: sonst lädt der Import alles und die Apple TV beendet die App.
        if !store.settings.hiddenCountries.isEmpty, !store.settings.dropHiddenCountriesOnImport {
            store.settings.dropHiddenCountriesOnImport = true
            store.save([.settings])
        }
        dismiss()
    }
}

struct AccountManagementView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showSetup = false
    @State private var accountToDelete: PlaylistAccount?
    @State private var accountActionTarget: PlaylistAccount?
    @State private var passwordTarget: PlaylistAccount?
    @State private var newPassword = ""

    var body: some View {
        List {
            ForEach(store.accounts) { account in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(account.name).font(.headline)
                        Spacer()
                        if account.id == store.activeAccount?.id {
                            Text("Aktiv").font(.tvSmall.weight(.bold)).foregroundStyle(.green)
                        }
                    }
                    Text("\(account.type.title) · \(account.displayHost)")
                        .font(.tvSmall)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if let active = account.activeConnections, let max = account.maxConnections {
                            Label("\(active)/\(max) Verbindungen", systemImage: "person.2")
                        }
                        if let updated = account.lastUpdated {
                            Label(updated.formatted(date: .abbreviated, time: .shortened), systemImage: "arrow.clockwise")
                        }
                    }
                    .font(.tvTiny)
                    .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Aktivieren") { store.switchAccount(account) }
                            .buttonStyle(TVInlineActionButtonStyle())
                            .lineLimit(1)
                        NavigationLink("Details") { AccountDetailView(account: account) }
                            .buttonStyle(TVInlineActionButtonStyle())
                            .lineLimit(1)
                        Spacer()
                        Button {
                            accountActionTarget = account
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.headline.weight(.bold))
                                .frame(width: 28, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(TVInlineActionButtonStyle())
                        .accessibilityLabel("Weitere Aktionen für \(account.name)")
                    }
                }
                .padding(.vertical, 5)
            }
        }
        .navigationTitle("Zugänge")
        .toolbar {
            Button { showSetup = true } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Zugang hinzufügen")
        }
        .appSheet(isPresented: $showSetup) { SetupView().environmentObject(store) }
        .confirmationDialog("Zugangsaktion", isPresented: Binding(get: { accountActionTarget != nil }, set: { if !$0 { accountActionTarget = nil } })) {
            if let accountActionTarget {
                Button("Aktualisieren") {
                    Task {
                        do { try await store.refresh(account: accountActionTarget) }
                        catch { store.lastError = "Der Zugang konnte nicht geladen werden (\(error.localizedDescription)). Prüfe Adresse und Zugangsdaten und versuche es erneut." }
                    }
                }
                Button("Passwort neu eingeben") {
                    newPassword = ""
                    passwordTarget = accountActionTarget
                }
                Button("Zugang löschen", role: .destructive) {
                    accountToDelete = accountActionTarget
                }
                Button("Abbrechen", role: .cancel) {}
            }
        }
        .alert("Passwort neu eingeben", isPresented: Binding(get: { passwordTarget != nil }, set: { if !$0 { passwordTarget = nil } })) {
            SecureField("Passwort", text: $newPassword)
            Button("Speichern") {
                if let target = passwordTarget {
                    let value = newPassword
                    Task {
                        do { try await store.updatePassword(value, for: target) }
                        catch { store.lastError = "Passwort nicht gespeichert (\(error.localizedDescription)). Prüfe die Eingabe." }
                    }
                }
                newPassword = ""
            }
            Button("Abbrechen", role: .cancel) { newPassword = "" }
        } message: {
            Text("Zugang „\(passwordTarget?.name ?? "")“. Das Passwort wird beim Anbieter geprüft und im Schlüsselbund gespeichert.")
        }
        .confirmationDialog("Zugang „\(accountToDelete?.name ?? "")“ löschen?", isPresented: Binding(get: { accountToDelete != nil }, set: { if !$0 { accountToDelete = nil } }), titleVisibility: .visible) {
            Button("Zugang löschen", role: .destructive) {
                if let accountToDelete { store.deleteAccount(accountToDelete) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            let id = accountToDelete?.id
            Text("Der Zugang, seine importierten Inhalte (\(store.channels.filter { $0.accountID == id }.count.formatted()) Sender, \(store.movies.filter { $0.accountID == id }.count.formatted()) Filme, \(store.series.filter { $0.accountID == id }.count.formatted()) Serien) und die gespeicherten Zugangsdaten werden von diesem Gerät entfernt. Mit neuen Zugangsdaten lässt sich alles wieder laden.")
        }
    }
}

struct AccountDetailView: View {
    @EnvironmentObject private var store: AppStore
    let account: PlaylistAccount

    var body: some View {
        Form {
            Section("Zugang") {
                LabeledContent("Name", value: account.name)
                LabeledContent("Art", value: account.type.title)
                LabeledContent("Server", value: account.displayHost)
                if let status = ConnectionStatus(account: account) {
                    LabeledContent("Verbindungen", value: status.description)
                    if let notice = status.subscriptionNotice(now: Date()) {
                        Text(notice.text).foregroundStyle(notice.expired ? .red : (notice.warning ? .yellow : .secondary))
                    }
                } else if let expires = account.expiresAt {
                    LabeledContent("Läuft ab", value: expires.formatted(date: .abbreviated, time: .omitted))
                }
            }
            Section("Aktualisierung") {
                CompatibleStepper("Automatisch alle \(current.autoRefreshDays) Tage", value: binding(\.autoRefreshDays), in: 0...30)
                CompatibleStepper("EPG-Verschiebung: \(current.epgShiftHours) h", value: binding(\.epgShiftHours), in: -12...12)
                Toggle("HTTP erlauben", isOn: boolBinding(\.allowInsecureHTTP))
            }
            Section("EPG") {
                HStack {
                    TextField("Eigene XMLTV-Adresse", text: stringBinding(\.customEpgURL))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    QRFieldButton(title: "XMLTV-Adresse", secret: false, text: stringBinding(\.customEpgURL))
                }
                if current.type == .xtream { epgShiftCheckRow }
                Button("EPG jetzt laden") {
                    Task {
                        do {
                            if !current.customEpgURL.isEmpty { try await store.importEPG(urlString: current.customEpgURL, shiftHours: current.epgShiftHours, accountID: current.id) }
                            else { try await store.importEPG(account: current) }
                        } catch { store.lastError = "Der Zugang konnte nicht geladen werden (\(error.localizedDescription)). Prüfe Adresse und Zugangsdaten und versuche es erneut." }
                    }
                }
            }
            providerScoreSection
        }
        .glassForm()
        .navigationTitle(account.name)
        #if os(tvOS)
        .navigationBarHidden(true)
        .padding(.horizontal, 42)
        .padding(.top, 8)
        #endif
    }

    @State private var epgSuggestion: Int?
    @State private var epgCheckInfo: String?
    @State private var epgChecking = false
    @State private var scoreVersion = 0

    /// Prüft das gespeicherte EPG gegen das Kurz-EPG des Anbieters; übernimmt den Vorschlag erst auf Knopfdruck.
    @ViewBuilder private var epgShiftCheckRow: some View {
        if let suggestion = epgSuggestion {
            Button("Vorschlag übernehmen: \(suggestion > 0 ? "+" : "")\(suggestion) h") {
                let value = min(12, max(-12, current.epgShiftHours + suggestion))
                update { $0.epgShiftHours = value }
                epgSuggestion = nil
                epgCheckInfo = "EPG-Verschiebung auf \(value) h gesetzt – „EPG jetzt laden“ wendet sie an"
            }
        } else {
            Button(epgChecking ? "EPG-Zeit wird geprüft …" : "EPG-Zeit prüfen") {
                epgChecking = true
                epgCheckInfo = nil
                Task {
                    let finding = await store.detectEPGShift(account: current)
                    epgChecking = false
                    if let finding {
                        epgSuggestion = finding.hours
                        epgCheckInfo = "Vorschlag: \(finding.hours > 0 ? "+" : "")\(finding.hours) h – \(finding.agreeing) von \(finding.channels) geprüften Sendern stimmen überein"
                    } else {
                        epgCheckInfo = "Keine auffällige Abweichung gefunden (oder zu wenige Sender mit beiden Programmdaten zum Vergleichen)"
                    }
                }
            }
            .disabled(epgChecking)
        }
        if let epgCheckInfo { Text(epgCheckInfo).font(.footnote).foregroundStyle(.secondary) }
    }

    private var providerScoreSection: some View {
        Section("Anbieter-Bewertung") {
            let _ = scoreVersion
            Text(store.providerScorecard.card(current.id.uuidString).summary()).foregroundStyle(.secondary)
            Button("Anbieter-Bewertung zurücksetzen", role: .destructive) {
                store.providerScorecard.forget(current.id.uuidString)
                scoreVersion += 1
            }
        }
    }

    private var current: PlaylistAccount {
        store.accounts.first(where: { $0.id == account.id }) ?? account
    }

    private func binding(_ keyPath: WritableKeyPath<PlaylistAccount, Int>) -> Binding<Int> {
        Binding(
            get: { current[keyPath: keyPath] },
            set: { value in update { $0[keyPath: keyPath] = value } }
        )
    }

    private func boolBinding(_ keyPath: WritableKeyPath<PlaylistAccount, Bool>) -> Binding<Bool> {
        Binding(
            get: { current[keyPath: keyPath] },
            set: { value in update { $0[keyPath: keyPath] = value } }
        )
    }

    private func stringBinding(_ keyPath: WritableKeyPath<PlaylistAccount, String>) -> Binding<String> {
        Binding(
            get: { current[keyPath: keyPath] },
            set: { value in update { $0[keyPath: keyPath] = value } }
        )
    }

    private func update(_ change: (inout PlaylistAccount) -> Void) {
        guard let index = store.accounts.firstIndex(where: { $0.id == account.id }) else { return }
        change(&store.accounts[index])
        store.save()
    }
}
