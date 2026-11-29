import Foundation

/// HTML-Seiten fürs Handy: Sicherung laden/hochladen und Suchtext tippen (Port von SharePages.kt).
enum SharePages {
    static let maxSearchChars = 120

    private static let style = """
        *{box-sizing:border-box}body{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#07090f;color:#f4f5fa}
        main{max-width:480px;margin:0 auto;padding:24px 16px 48px}h1{font-size:22px;margin:8px 0 4px}
        p{color:#a2a8b8;line-height:1.5}input{width:100%;margin-top:10px;padding:14px;border-radius:10px;border:1px solid #262b3b;background:#10131c;color:#fff;font-size:16px}
        button{width:100%;margin-top:20px;padding:16px;border:0;border-radius:10px;background:linear-gradient(90deg,#5b5cf6,#22d3ee);color:#fff;font-size:17px;font-weight:600}
        #status{margin-top:16px;color:#e8eaf0}
        """

    private static func escape(_ v: String) -> String { SetupPage.escape(v) }

    static func message(_ title: String, _ text: String) -> String { SetupPage.message(title, text) }

    static func backupPage(token: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>Sicherung herunterladen</title>
        <style>\(style)</style></head><body><main>
        <h1>Sicherung herunterladen</h1>
        <p>Die Datei ist mit dem Kennwort verschlüsselt, das du am Fernseher festgelegt hast. Ohne dieses Kennwort
        lässt sie sich nicht wiederherstellen – bitte gut merken.</p>
        <a href="/backup/file?t=\(escape(token))"><button type="button">Verschlüsselte Sicherung herunterladen</button></a>
        </main></body></html>
        """
    }

    /// Fehlerprotokoll als Text (bereits geschwärzt) mit Download-Knopf.
    static func logPage(token: String, text: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>Fehlerprotokoll</title>
        <style>\(style) pre{white-space:pre-wrap;word-break:break-word;font-size:12px;color:#e8eaf0}</style></head><body><main>
        <h1>Fehlerprotokoll</h1>
        <a href="/log/file?t=\(escape(token))"><button type="button">Als Datei herunterladen</button></a>
        <pre>\(escape(text))</pre>
        </main></body></html>
        """
    }

    /// Die Sicherung ist binär: Der Browser schickt sie als Base64 ({"backup": "…"}).
    static func restoreForm(token: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>Sicherung wiederherstellen</title>
        <style>\(style)</style></head><body><main>
        <h1>Sicherung wiederherstellen</h1>
        <p>Wähle die Datei <b>GuevenPlayer.gpbackup</b>. Das Kennwort gibst du danach am Fernseher ein –
        es wird nicht übers Netzwerk geschickt. Achtung: Die Zugänge und Einstellungen auf dem Fernseher werden ersetzt.</p>
        <input id="file" type="file">
        <button id="send">An Fernseher senden</button>
        <div id="status"></div>
        </main>
        <script>
        document.getElementById('send').onclick=function(){
          var f=document.getElementById('file').files[0];var st=document.getElementById('status');
          if(!f){st.textContent='Bitte zuerst eine Datei wählen.';return;}
          st.textContent='Wird gesendet…';
          var r=new FileReader();
          r.onload=function(){
            var b64=String(r.result).split(',')[1]||'';
            fetch('/restore?t=\(escape(token))',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({backup:b64})})
              .then(function(res){return res.text();})
              .then(function(html){document.open();document.write(html);document.close();})
              .catch(function(){st.textContent='Senden fehlgeschlagen. Sind Handy und Fernseher im selben WLAN?';});
          };
          r.readAsDataURL(f);
        };
        </script>
        </body></html>
        """
    }

    /// „Mit Handy tippen“: ein Textfeld, das den Suchbegriff am Fernseher ins Suchfeld setzt.
    static func typeForm(token: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>Suche</title>
        <style>\(style) input[type=text]{width:100%;padding:14px;border-radius:10px;border:1px solid #262b3b;background:#10131c;color:#fff;font-size:18px;margin-top:10px}</style>
        </head><body><main>
        <h1>Suche am Fernseher</h1>
        <p>Tippe hier den Suchbegriff ein – er erscheint im Suchfeld am Fernseher.</p>
        <input id="q" type="text" maxlength="\(maxSearchChars)" autocomplete="off" autofocus placeholder="Sender, Film oder Serie">
        <button id="send">An Fernseher senden</button>
        <div id="status"></div>
        </main>
        <script>
        document.getElementById('send').onclick=function(){
          var q=document.getElementById('q').value;var st=document.getElementById('status');
          if(!q.trim()){st.textContent='Bitte zuerst einen Suchbegriff eintippen.';return;}
          fetch('/type?t=\(escape(token))',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({q:q})})
            .then(function(res){return res.text();})
            .then(function(html){document.open();document.write(html);document.close();})
            .catch(function(){st.textContent='Senden fehlgeschlagen. Sind Handy und Fernseher im selben WLAN?';});
        };
        </script>
        </body></html>
        """
    }
}

/// Stellt Dateien fürs Handy bereit bzw. nimmt sie entgegen (Port von DeviceShareServer.kt): Sicherung laden und hochladen,
/// Suchtext tippen. Das Kennwort der Sicherung wird ausschließlich am Fernseher eingegeben; übers Netz geht nur die
/// verschlüsselte Datei.
final class DeviceShareController: @unchecked Sendable {
    struct Reply: Sendable {
        var ok: Bool
        var title: String
        var text: String
    }

    static let smallBody = 256 * 1024
    static let backupBody = 16 * 1024 * 1024

    private let server: LocalHTTPServer
    private let exportBackup: (@Sendable () async -> Data?)?
    private let receiveBackup: (@Sendable (Data) async -> Reply)?
    private let receiveSearchText: (@Sendable (String) async -> Reply)?
    private let exportLog: (@Sendable () async -> String)?

    /// - exportBackup: verschlüsselte Sicherung oder nil, solange am Fernseher noch kein Kennwort festgelegt wurde.
    /// - receiveBackup: hochgeladene Datei; nil = /restore ist zu (nur „Wiederherstellen“ öffnet ihn).
    /// - receiveSearchText: Suchtext vom Handy; nil = /type ist zu.
    init(exportBackup: (@Sendable () async -> Data?)? = nil,
         receiveBackup: (@Sendable (Data) async -> Reply)? = nil,
         receiveSearchText: (@Sendable (String) async -> Reply)? = nil,
         exportLog: (@Sendable () async -> String)? = nil) {
        self.exportLog = exportLog
        self.exportBackup = exportBackup
        self.receiveBackup = receiveBackup
        self.receiveSearchText = receiveSearchText
        server = LocalHTTPServer(maxBody: { $0 == "/restore" ? DeviceShareController.backupBody : DeviceShareController.smallBody })
        server.setHandler { [weak self] request in
            guard let self else { return .html(503, SharePages.message("Fernseher nicht bereit", "Bitte am Fernseher erneut öffnen.")) }
            return await self.handle(request)
        }
    }

    /// Basis-Adresse oder nil ohne Netzwerk.
    func start() async -> String? { await server.start() }
    func stop() { server.stop() }
    func url(base: String, path: String) -> String { "\(base)\(path)?t=\(server.token)" }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard server.isAuthorized(request.param("t")) else {
            return .html(403, SharePages.message("Abgelehnt", "Bitte scanne den QR-Code am Fernseher erneut."))
        }
        let closedRestore = HTTPResponse.html(404, SharePages.message("Nicht verfügbar", "Bitte am Fernseher „Sicherung wiederherstellen“ öffnen."))
        switch (request.method, request.path) {
        case (_, "/restore") where receiveBackup == nil: return closedRestore
        case ("GET", "/log") where exportLog != nil: return .html(200, SharePages.logPage(token: server.token, text: await exportLog?() ?? ""))
        case ("GET", "/log/file") where exportLog != nil:
            return HTTPResponse(code: 200, body: Data((await exportLog?() ?? "").utf8), contentType: "text/plain; charset=utf-8",
                                headers: ["Content-Disposition": "attachment; filename=\"GuevenPlayer-Protokoll.txt\""])
        case ("GET", "/backup") where exportBackup != nil: return .html(200, SharePages.backupPage(token: server.token))
        case ("GET", "/backup/file") where exportBackup != nil: return await backupFile()
        case ("GET", "/restore"): return .html(200, SharePages.restoreForm(token: server.token))
        case ("POST", "/restore"):
            guard let receiveBackup, let data = Self.backupData(request.body) else {
                return .html(400, SharePages.message("Nicht lesbar", "Die Datei konnte nicht gelesen werden. Bitte noch einmal wählen."))
            }
            return Self.page(await receiveBackup(data))
        case (_, "/type") where receiveSearchText == nil:
            return .html(404, SharePages.message("Nicht verfügbar", "Bitte am Fernseher in der Suche „Mit Handy tippen“ öffnen."))
        case ("GET", "/type"): return .html(200, SharePages.typeForm(token: server.token))
        case ("POST", "/type"):
            guard let text = Self.searchText(request.body) else {
                return .html(400, SharePages.message("Leer", "Bitte einen Suchbegriff eintippen."))
            }
            return Self.page(await receiveSearchText?(text) ?? Reply(ok: false, title: "Nicht verfügbar", text: "Bitte am Fernseher erneut öffnen."))
        default: return .html(404, SharePages.message("Nicht gefunden", "Diese Seite gibt es nicht."))
        }
    }

    private func backupFile() async -> HTTPResponse {
        guard let data = await exportBackup?() else {
            return .html(409, SharePages.message("Noch kein Kennwort", "Bitte zuerst am Fernseher ein Kennwort festlegen und dann erneut tippen."))
        }
        return HTTPResponse(code: 200, body: data, contentType: "application/octet-stream",
                            headers: ["Content-Disposition": "attachment; filename=\"GuevenPlayer.gpbackup\""])
    }

    private static func page(_ reply: Reply) -> HTTPResponse {
        .html(reply.ok ? 200 : 400, SharePages.message(reply.title, reply.text))
    }

    /// {"backup": "<Base64>"} → Dateiinhalt; nil bei leerem oder unlesbarem Inhalt.
    static func backupData(_ body: String) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let b64 = obj["backup"] as? String, let data = Data(base64Encoded: b64), !data.isEmpty else { return nil }
        return data
    }

    /// Der Suchtext aus {"q": "..."}: ohne Steuerzeichen, getrimmt, höchstens `maxSearchChars` Zeichen; nil bei leerem Inhalt.
    static func searchText(_ body: String) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any], let raw = obj["q"] as? String else { return nil }
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
        let cut = String(cleaned.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxSearchChars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }

    private static var maxSearchChars: Int { SharePages.maxSearchChars }
}
