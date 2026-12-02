import SwiftUI

/// Einzelne Texteingabe per Handy: QR-Code scannen, Wert am Handy tippen, er erscheint im Feld am Fernseher.
/// Gleiche Technik wie die Einrichtung (lokaler Server, Verschlüsselung im Browser), nur mit einem Feld.
final class QRTextController: @unchecked Sendable {
    private let key = ShareKey()
    private let server = LocalHTTPServer()
    private let title: String
    private let secret: Bool
    private let deliver: @Sendable (String) async -> Void

    init(title: String, secret: Bool, deliver: @escaping @Sendable (String) async -> Void) {
        self.title = title
        self.secret = secret
        self.deliver = deliver
        server.setHandler { [weak self] request in
            guard let self else { return .html(503, SetupPage.message("Fernseher nicht bereit", "Bitte am Fernseher die Eingabe öffnen.")) }
            return await self.handle(request)
        }
    }

    func start() async -> String? {
        guard let base = await server.start() else { return nil }
        return "\(base)/?t=\(server.token)#k=\(key.fragment)"
    }

    func stop() { server.stop() }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/"): return .html(200, Self.page(title: title, secret: secret, token: request.param("t") ?? ""))
        case ("POST", "/submit"):
            guard let (text, _) = key.open(request.body) else {
                return .html(400, SetupPage.message("Nicht lesbar", "Bitte scanne den QR-Code am Fernseher erneut."))
            }
            let form = QRSetupController.parseForm(text)
            guard server.isAuthorized(form["t"]) else {
                return .html(403, SetupPage.message("Abgelehnt", "Bitte scanne den QR-Code am Fernseher erneut."))
            }
            await deliver((form["v"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            return .html(200, SetupPage.message("Gesendet ✓", "Der Wert ist auf dem Fernseher angekommen. Du kannst diese Seite schließen."))
        default: return .html(404, SetupPage.message("Nicht gefunden", "Diese Seite gibt es nicht."))
        }
    }

    static func page(title: String, secret: Bool, token: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>\(SetupPage.escape(title))</title>
        <style>body{margin:0;font-family:system-ui,sans-serif;background:#07090f;color:#f4f5fa}main{max-width:480px;margin:0 auto;padding:24px 16px}
        input{width:100%;padding:14px;border-radius:10px;border:1px solid #262b3b;background:#10131c;color:#fff;font-size:16px;box-sizing:border-box}
        button{width:100%;margin-top:24px;padding:16px;border:0;border-radius:10px;background:#5b5cf6;color:#fff;font-size:17px}p{color:#a2a8b8}</style></head><body><main>
        <h1>\(SetupPage.escape(title))</h1><p>Wird im Browser verschlüsselt und direkt an deinen Fernseher gesendet.</p>
        <form id="f"><input type="hidden" name="t" value="\(SetupPage.escape(token))">
        <input name="v" type="\(secret ? "password" : "text")" autocapitalize="off" autocorrect="off" autofocus>
        <button type="submit">An Fernseher senden</button><div id="status"></div></form></main>
        <script>\(SealScript.js)
        var key=shareKey(),st=document.getElementById('status');
        if(!key){st.textContent='Bitte den QR-Code am Fernseher scannen – dieser Link ist unvollständig.';}
        document.getElementById('f').onsubmit=function(e){e.preventDefault();if(!key){return;}
          fetch('/submit?t=\(SetupPage.escape(token))',{method:'POST',headers:{'Content-Type':'application/json'},
          body:JSON.stringify(seal(key,new URLSearchParams(new FormData(this)).toString()))})
          .then(function(r){return r.text();}).then(function(h){document.open();document.write(h);document.close();})
          .catch(function(){st.textContent='Senden fehlgeschlagen. Sind Handy und Fernseher im selben WLAN?';});};</script>
        </body></html>
        """
    }
}

/// Sheet mit QR-Code für genau ein Feld.
struct QRTextInputView: View {
    let title: String
    let secret: Bool
    let onValue: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address: String?
    @State private var failed = false
    @State private var controller: QRTextController?

    var body: some View {
        VStack(spacing: 24) {
            Text("\(title) am Handy eingeben").font(.title2.bold())
            if let address, let image = QRCode.image(address) {
                image.resizable().frame(width: 320, height: 320).padding(16).background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("QR-Code zur Eingabe")
                Text("Code mit der Handy-Kamera scannen. Handy und Fernseher müssen im selben WLAN sein.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            } else if failed {
                Label("Kein Heimnetz gefunden. Verbinde den Fernseher mit WLAN oder LAN.", systemImage: "wifi.slash")
                    .foregroundStyle(Brand.errorText).multilineTextAlignment(.center)
            } else {
                ProgressView("Starte …")
            }
            Button("Abbrechen") { dismiss() }
        }
        .padding(40)
        .task {
            let ctrl = QRTextController(title: title, secret: secret) { value in
                await MainActor.run { onValue(value); dismiss() }
            }
            controller = ctrl
            if let url = await ctrl.start() { address = url } else { failed = true }
        }
        .onDisappear { controller?.stop() }
    }
}

/// Knopf neben einem Textfeld: öffnet den QR-Code und schreibt den Handy-Wert in die Bindung.
struct QRFieldButton: View {
    let title: String
    var secret = false
    @Binding var text: String
    @State private var show = false

    var body: some View {
        Button { show = true } label: { Image(systemName: "qrcode") }
            .accessibilityLabel("\(title) per Handy eingeben")
            .appSheet(isPresented: $show) {
                QRTextInputView(title: title, secret: secret) { text = $0 }
            }
    }
}
