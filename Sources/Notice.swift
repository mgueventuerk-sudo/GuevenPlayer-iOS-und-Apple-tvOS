import SwiftUI
import Network

/// Ruhige Rückmeldung am Bildschirmrand (statt modalem Dialog): nimmt den Fokus nicht, Fehler bleiben bis zum Schließen,
/// Erfolg und „Rückgängig“ verschwinden nach mindestens 10 s.
struct AppNotice: Identifiable {
    enum Kind { case info, success, error }
    let id = UUID()
    let text: String
    let kind: Kind
    var actionTitle: String? = nil
    var action: (@MainActor () -> Void)? = nil
}

extension AppStore {
    func showNotice(_ text: String, kind: AppNotice.Kind = .info, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        let item = AppNotice(text: text, kind: kind, actionTitle: actionTitle, action: action)
        notice = item
        AppLog.shared.log("Meldung", "\(kind): \(text)")
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: text)
        #endif
        guard kind != .error else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if self?.notice?.id == item.id { self?.notice = nil }
        }
    }
}

@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
                AppLog.shared.log("Netz", online ? "Verbindung wieder da" : "Keine Verbindung")
            }
        }
        monitor.start(queue: DispatchQueue(label: "GuevenPlayer.NetworkMonitor"))
    }
}

/// Statuszeilen unten: Import, Meldung, fehlendes Netz.
struct StatusStack: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var network: NetworkMonitor

    var body: some View {
        VStack(spacing: 10) {
            if !network.isOnline {
                pill {
                    Image(systemName: "wifi.slash").foregroundStyle(.orange)
                    Text("Keine Verbindung – sobald das Netz zurück ist, geht es weiter.").lineLimit(2)
                }
            }
            if store.isImporting {
                pill {
                    ProgressView().accessibilityLabel("Inhalte werden aktualisiert")
                    Text(store.importMessage.isEmpty ? "Inhalte werden aktualisiert …" : store.importMessage).lineLimit(1)
                }
            }
            if let notice = store.notice {
                pill {
                    Image(systemName: notice.kind == .error ? "exclamationmark.triangle.fill" : (notice.kind == .success ? "checkmark.circle.fill" : "info.circle.fill"))
                        .foregroundStyle(notice.kind == .error ? Brand.errorText : (notice.kind == .success ? Color.green : Color.secondary))
                    Text(notice.text).lineLimit(3)
                    if let title = notice.actionTitle, let action = notice.action {
                        Button(title) { store.notice = nil; action() }
                    }
                    Button { store.notice = nil } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Meldung schließen")
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 24)
    }

    private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .font(.footnote)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityElement(children: .contain)
    }
}
