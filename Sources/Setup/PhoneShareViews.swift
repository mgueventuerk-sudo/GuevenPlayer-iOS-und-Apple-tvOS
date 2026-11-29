import SwiftUI

/// QR-Code mit Erklärung; gemeinsamer Baustein der Handy-Bildschirme.
private struct QRPanel: View {
    let address: String
    let caption: String

    var body: some View {
        VStack(spacing: 20) {
            if let image = QRCode.image(address) {
                image.resizable().frame(width: 320, height: 320).padding(14).background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityLabel("QR-Code")
            }
            Text(caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
    }
}

/// Startet einen `DeviceShareController` und fasst Start, Fehler und Aufräumen zusammen.
@MainActor
private final class ShareSession: ObservableObject {
    @Published var address: String?
    @Published var failed = false
    private var controller: DeviceShareController?

    func start(path: String, controller: DeviceShareController) async {
        self.controller = controller
        if let base = await controller.start() { address = controller.url(base: base, path: path) } else { failed = true }
    }

    func stop() { controller?.stop(); controller = nil; address = nil }
}

private struct NoNetworkLabel: View {
    var body: some View {
        Label("Kein Heimnetz gefunden. Verbinde den Fernseher mit WLAN oder LAN und öffne diese Seite erneut.", systemImage: "wifi.slash")
            .foregroundStyle(Brand.errorText).multilineTextAlignment(.center)
    }
}

/// Fehlerprotokoll per Handy laden: QR-Code scannen, Text lesen oder als Datei speichern (Protokoll ist bereits geschwärzt).
struct PhoneLogView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ShareSession()
    var onClose: (() -> Void)?

    var body: some View {
        VStack(spacing: 24) {
            Text("Protokoll aufs Handy").font(.title2.bold())
            if let address = session.address {
                QRPanel(address: address, caption: "Scanne den Code mit dem Handy (selbes WLAN). Das Protokoll öffnet sich im Browser und lässt sich als Datei speichern.")
            } else if session.failed {
                NoNetworkLabel()
            } else {
                ProgressView("Starte …")
            }
            Button("Zurück") { if let onClose { onClose() } else { dismiss() } }
        }
        .padding(40)
        .task { await begin() }
        .onDisappear { session.stop() }
    }

    private func begin() async {
        let controller = DeviceShareController(exportLog: { AppLog.shared.report(limit: nil) })
        await session.start(path: "/log", controller: controller)
    }
}

/// Sicherung per Handy herunterladen: Kennwort am Fernseher, die verschlüsselte Datei holt das Handy.
struct PhoneBackupView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ShareSession()
    @State private var password = ""

    var body: some View {
        VStack(spacing: 24) {
            Text("Sicherung aufs Handy").font(.title2.bold())
            if let address = session.address {
                QRPanel(address: address, caption: "Scanne den Code mit dem Handy und lade die verschlüsselte Datei. Das Kennwort brauchst du später zum Wiederherstellen.")
            } else if session.failed {
                NoNetworkLabel()
            } else {
                SecureField("Sicherungs-Kennwort (mindestens 10 Zeichen)", text: $password)
                Text("Das Kennwort gibst du nur hier am Fernseher ein. Es geht nie übers Netzwerk.").font(.caption).foregroundStyle(.secondary)
                Button("QR-Code anzeigen") { Task { await begin() } }.disabled(password.count < 10)
            }
            Button("Fertig") { dismiss() }
        }
        .padding(40)
        .onDisappear { session.stop() }
    }

    private func begin() async {
        let secret = password
        let store = store
        let controller = DeviceShareController(exportBackup: {
            await MainActor.run { try? store.exportBackup(password: secret) }
        })
        await session.start(path: "/backup", controller: controller)
    }
}

/// Sicherung per Handy wiederherstellen: Datei kommt vom Handy, das Kennwort wird am Fernseher eingegeben.
struct PhoneRestoreView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ShareSession()
    @State private var received: Data?
    @State private var password = ""
    @State private var result: String?
    @State private var failedRestore = false

    var body: some View {
        VStack(spacing: 24) {
            Text("Sicherung vom Handy").font(.title2.bold())
            if let received {
                Text("Datei empfangen (\(received.count / 1024) KB). Gib das Kennwort der Sicherung ein.")
                SecureField("Sicherungs-Kennwort", text: $password)
                Button("Wiederherstellen") { restore(received) }.disabled(password.isEmpty)
                Text("Achtung: Zugänge und Einstellungen auf dem Fernseher werden ersetzt.").font(.caption).foregroundStyle(.secondary)
            } else if let address = session.address {
                QRPanel(address: address, caption: "Scanne den Code mit dem Handy und wähle die Sicherungsdatei aus.")
            } else if session.failed {
                NoNetworkLabel()
            } else {
                ProgressView("Starte …")
            }
            if let result { Text(result).foregroundStyle(failedRestore ? .red : .green) }
            Button("Schließen") { dismiss() }
        }
        .padding(40)
        .task { await begin() }
        .onDisappear { session.stop() }
    }

    private func begin() async {
        let controller = DeviceShareController(receiveBackup: { data in
            await MainActor.run { received = data }
            return .init(ok: true, title: "Gesendet ✓", text: "Die Datei ist am Fernseher angekommen. Gib dort jetzt das Kennwort ein.")
        })
        await session.start(path: "/restore", controller: controller)
    }

    private func restore(_ data: Data) {
        do {
            try store.importBackup(data: data, password: password)
            result = "Sicherung wiederhergestellt."
            failedRestore = false
            received = nil
        } catch {
            result = "Das hat nicht geklappt: Kennwort oder Datei stimmen nicht. (\(error.localizedDescription))"
            failedRestore = true
        }
    }
}

/// „Mit Handy tippen“: Der Suchbegriff wird am Handy getippt und erscheint am Fernseher.
struct PhoneTypeView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ShareSession()
    let onText: @Sendable (String) -> Void

    var body: some View {
        VStack(spacing: 24) {
            Text("Mit dem Handy tippen").font(.title2.bold())
            if let address = session.address {
                QRPanel(address: address, caption: "Scanne den Code und tippe den Suchbegriff am Handy. Er erscheint hier automatisch.")
            } else if session.failed {
                NoNetworkLabel()
            } else {
                ProgressView("Starte …")
            }
            Button("Schließen") { dismiss() }
        }
        .padding(40)
        .task {
            let handler = onText
            let controller = DeviceShareController(receiveSearchText: { text in
                await MainActor.run { handler(text) }
                return .init(ok: true, title: "Gesendet ✓", text: "Der Begriff steht jetzt im Suchfeld am Fernseher.")
            })
            await session.start(path: "/type", controller: controller)
        }
        .onDisappear { session.stop() }
    }
}
