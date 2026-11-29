import CoreImage.CIFilterBuiltins
import SwiftUI

/// Was das Handy geschickt hat.
struct SetupSubmission: Sendable, Equatable {
    var name: String
    var type: AccountType
    var serverURL: String
    var username: String
    var password: String
    var m3uURL: String
    var epgURL: String

    var isComplete: Bool {
        type == .xtream ? !serverURL.isEmpty && !username.isEmpty && !password.isEmpty : !m3uURL.isEmpty
    }
}

enum SetupDelivery: Sendable {
    case accepted
    case notReady
    case rejected(String)
}

/// Einrichtung per Smartphone (Port von QrSetupServer.kt): Das Handy öffnet nach dem Scannen ein Formular und schickt die
/// Zugangsdaten verschlüsselt an den Fernseher.
final class QRSetupController: @unchecked Sendable {
    private let key = ShareKey()
    private let server = LocalHTTPServer()
    private let deliver: @Sendable (SetupSubmission) async -> SetupDelivery

    init(deliver: @escaping @Sendable (SetupSubmission) async -> SetupDelivery) {
        self.deliver = deliver
        server.setHandler { [weak self] request in
            guard let self else { return .html(503, SetupPage.message("Fernseher nicht bereit", "Bitte am Fernseher die Einrichtung öffnen.")) }
            return await self.handle(request)
        }
    }

    /// Adresse für den QR-Code oder nil ohne WLAN/LAN.
    func start() async -> String? {
        guard let base = await server.start() else { return nil }
        return "\(base)/?t=\(server.token)#k=\(key.fragment)"
    }

    func stop() { server.stop() }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/"): return .html(200, SetupPage.form(token: request.param("t") ?? ""))
        case ("POST", "/submit"): return await submit(request)
        default: return .html(404, SetupPage.message("Nicht gefunden", "Diese Seite gibt es nicht."))
        }
    }

    private func submit(_ request: HTTPRequest) async -> HTTPResponse {
        // Zugangsdaten kommen im Browser verschlüsselt (ChaCha20-Poly1305), nie im Klartext übers WLAN.
        guard let (text, _) = key.open(request.body) else {
            return .html(400, SetupPage.message("Nicht lesbar", "Bitte scanne den QR-Code am Fernseher erneut."))
        }
        let form = Self.parseForm(text)
        guard server.isAuthorized(form["t"]) else {
            return .html(403, SetupPage.message("Abgelehnt", "Bitte scanne den QR-Code am Fernseher erneut."))
        }
        func field(_ name: String) -> String { (form[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let submission = SetupSubmission(
            name: field("name"), type: form["type"] == "m3u" ? .m3u : .xtream, serverURL: field("server"),
            username: field("user"), password: field("pass"), m3uURL: field("m3u"), epgURL: field("epg")
        )
        guard submission.isComplete else {
            return .html(400, SetupPage.message("Unvollständig", "Bitte fülle alle Pflichtfelder aus und sende erneut."))
        }
        switch await deliver(submission) {
        case .accepted:
            return .html(200, SetupPage.message("Gesendet ✓", "Die Daten sind auf dem Fernseher angekommen. Du kannst diese Seite schließen."))
        case .notReady:
            return .html(503, SetupPage.message("Fernseher nicht bereit", "Bitte am Fernseher die Einrichtung öffnen und danach noch einmal senden."))
        case .rejected(let reason):
            return .html(400, SetupPage.message("Nicht übernommen", reason))
        }
    }

    /// application/x-www-form-urlencoded → Dictionary
    static func parseForm(_ body: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in body.split(separator: "&") where !pair.isEmpty {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ s: Substring) -> String {
                let plus = s.replacingOccurrences(of: "+", with: " ")
                return plus.removingPercentEncoding ?? plus
            }
            let k = decode(parts[0])
            if out[k] == nil { out[k] = parts.count > 1 ? decode(parts[1]) : "" }
        }
        return out
    }
}

enum QRCode {
    /// QR-Code als Bild; skaliert ohne Weichzeichnen.
    static func image(_ text: String, scale: CGFloat = 10) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return Image(decorative: cg, scale: 1).interpolation(.none)
    }
}

/// Bildschirm „Mit dem Handy einrichten“: QR-Code scannen, Formular am Handy ausfüllen, Zugang erscheint am Fernseher.
struct QRSetupView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var address: String?
    @State private var failed = false
    @State private var allowHTTP = false
    @State private var message: String?
    @State private var controller: QRSetupController?
    @State private var showCountryStep = false
    @State private var savedAccountID: UUID?

    var body: some View {
        VStack(spacing: 24) {
            Text("Mit dem Handy einrichten").font(.title2.bold())
            if let address, let image = QRCode.image(address) {
                image.resizable().frame(width: 360, height: 360).padding(16).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("QR-Code zur Einrichtung")
                Text("Scanne den Code mit der Kamera deines Handys. Handy und Fernseher müssen im selben WLAN sein.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            } else if failed {
                Label("Kein Heimnetz gefunden. Verbinde den Fernseher mit WLAN oder LAN und öffne diese Seite erneut.", systemImage: "wifi.slash")
                    .foregroundStyle(Brand.errorText).multilineTextAlignment(.center)
            } else {
                ProgressView("Starte Einrichtung …")
            }
            Toggle("Unsicheres HTTP für diesen Zugang erlauben", isOn: $allowHTTP)
            if let message { Text(message).foregroundStyle(.green) }
            Button("Fertig") { dismiss() }
        }
        .padding(40)
        .task { await start() }
        .onDisappear { controller?.stop() }
        // Wie bei der Eingabe am Fernseher: nach dem Speichern nach den Ländern fragen, danach der volle Import.
        .appSheet(isPresented: $showCountryStep) { CountryOnboardingView().environmentObject(store) }
        .onChange(of: showCountryStep) { _, shown in
            if !shown, let id = savedAccountID { savedAccountID = nil; Task { await finishImport(accountID: id) } }
        }
    }

    private func finishImport(accountID: UUID) async {
        guard let account = store.accounts.first(where: { $0.id == accountID }) else { return }
        let needsImport = account.type == .xtream
            || (store.settings.dropHiddenCountriesOnImport && !store.settings.hiddenCountries.isEmpty)
        guard needsImport else { return }
        do { try await store.refresh(account: account) } catch { store.lastError = UserMessage.text(error, "Der Zugang konnte nicht aktualisiert werden") }
    }

    private func start() async {
        let allow = { @MainActor in self.allowHTTP }
        let ctrl = QRSetupController { submission in
            let http = await allow()
            let insecure = (submission.type == .xtream ? submission.serverURL : submission.m3uURL).lowercased().hasPrefix("http://")
            if insecure && !http {
                return .rejected("Die Adresse nutzt unverschlüsseltes HTTP. Erlaube es am Fernseher für diesen Zugang und sende erneut.")
            }
            do {
                try await store.addAccount(name: submission.name, type: submission.type, serverURL: submission.serverURL,
                                           username: submission.username, password: submission.password,
                                           m3uURL: submission.m3uURL, epgURL: submission.epgURL, allowHTTP: http,
                                           importNow: submission.type == .m3u)
                await MainActor.run {
                    message = "Zugang \(submission.name.isEmpty ? "" : "„\(submission.name)“ ")wurde hinzugefügt."
                    if let account = store.accounts.last {
                        savedAccountID = account.id
                        if store.categories.contains(where: { $0.name.countryHint != nil }) { showCountryStep = true }
                        else { savedAccountID = nil; Task { await finishImport(accountID: account.id) } }
                    }
                }
                return .accepted
            } catch {
                return .rejected(error.localizedDescription)
            }
        }
        controller = ctrl
        if let url = await ctrl.start() { address = url } else { failed = true }
    }
}
