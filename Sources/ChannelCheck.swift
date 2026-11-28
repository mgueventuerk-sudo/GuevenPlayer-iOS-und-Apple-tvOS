import Foundation

/// Antwort eines Streams auf die Prüfung (Port von ChannelCheck.kt).
enum ProbeAnswer: Sendable, Equatable {
    case ok, dead, noAnswer, refused

    /// `bytes` = so viele Daten kamen nach dem Öffnen (nur bei 2xx gelesen).
    static func fromHTTP(code: Int, bytes: Int) -> ProbeAnswer {
        switch code {
        case 200...299: return bytes > 0 ? .ok : .noAnswer
        case 401, 403, 429, 458, 509: return .refused
        default: return .dead
        }
    }
}

enum CheckStop: String, Sendable {
    case nothing = "Keine Favoriten-Sender in diesem Zugang."
    case accountBusy = "Der Zugang ist gerade belegt – jemand schaut. Bitte später noch einmal prüfen."
    case refused = "Der Anbieter hat die Prüfung abgelehnt oder gebremst. Es wurde nichts als „tot“ gemerkt."
    case noNetwork = "Keine Antwort vom Anbieter – bitte die Verbindung prüfen. Es wurde nichts als „tot“ gemerkt."
}

struct CheckReport: Sendable, Equatable {
    var total: Int
    var ok: Int
    var dead: [String]
    var silent: [String]
    var skipped: Int
    var stop: CheckStop?

    var checked: Int { ok + dead.count + silent.count }

    func summary() -> String {
        var lines: [String] = []
        if let stop { lines.append(stop.rawValue) }
        if checked == 0 && stop != nil { return lines.joined(separator: "\n") }
        var head = "Geprüft: \(checked) von \(total) · antworten: \(ok)"
        if !dead.isEmpty { head += " · tot: \(dead.count)" }
        if !silent.isEmpty { head += " · ohne Daten: \(silent.count)" }
        if skipped > 0 { head += " · nicht prüfbar: \(skipped)" }
        var text = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n") + head
        if !dead.isEmpty { text += "\n\nTot (Anbieter sagt „nicht vorhanden“ oder Serverfehler):\n" + dead.map { "• \($0)" }.joined(separator: "\n") }
        if !silent.isEmpty { text += "\n\nOhne Daten (vielleicht nur kurz gestört):\n" + silent.map { "• \($0)" }.joined(separator: "\n") }
        text += "\n\nGeprüft wird nur, ob der Anbieter Daten liefert – nicht, ob das Bild gut ist."
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// „Favoriten prüfen“: öffnet nacheinander (immer nur eine Verbindung) kurz jeden Favoriten-Sender und liest wenige Bytes.
/// Läuft nur auf Knopfdruck, nie bei belegtem Zugang und bricht bei Ablehnung des Anbieters sofort ab. Nichts wird gelöscht.
struct ChannelCheck: Sendable {
    static let maxChannels = 100
    static let pause: TimeInterval = 0.3
    private static let offlineAfter = 3

    /// Löst die Adresse auf; nil = nicht auflösbar/nicht erlaubt (zählt als übersprungen, nicht als tot).
    var resolve: @Sendable (Channel) -> URL?
    var probe: @Sendable (URL) async -> ProbeAnswer
    /// true = frei, false = voll belegt, nil = unbekannt.
    var accountFree: @Sendable () -> Bool?
    var pause: TimeInterval = ChannelCheck.pause

    func run(targets all: [Channel], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> CheckReport {
        let targets = Array(all.prefix(Self.maxChannels))
        if targets.isEmpty { return CheckReport(total: 0, ok: 0, dead: [], silent: [], skipped: 0, stop: .nothing) }
        if accountFree() == false { return CheckReport(total: targets.count, ok: 0, dead: [], silent: [], skipped: 0, stop: .accountBusy) }

        var ok = 0, skipped = 0, silentInARow = 0
        var dead: [String] = [], silent: [String] = []
        var stop: CheckStop?
        for (index, target) in targets.enumerated() {
            if Task.isCancelled { break }
            progress(index, targets.count)
            guard let url = resolve(target) else { skipped += 1; continue }
            let answer = await probe(url)
            if answer != .noAnswer { silentInARow = 0 }
            switch answer {
            case .ok: ok += 1
            case .dead: dead.append(target.name)
            case .noAnswer:
                silentInARow += 1
                silent.append(target.name)
                // Drei stumme in Folge und noch keiner mit Daten: eher kein Netz als drei tote Sender.
                if ok == 0 && silentInARow >= Self.offlineAfter { stop = .noNetwork }
            case .refused: stop = .refused
            }
            if stop != nil { break }
            if pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
        }
        progress(targets.count, targets.count)
        return CheckReport(total: targets.count, ok: ok, dead: dead, silent: silent, skipped: skipped, stop: stop)
    }
}

/// Öffnet den Stream und liest höchstens ein paar KB (Port von HttpStreamProbe.kt).
enum HTTPStreamProbe {
    static func probe(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 8) async -> ProbeAnswer {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .noAnswer }
            guard (200...299).contains(http.statusCode) else { return .fromHTTP(code: http.statusCode, bytes: 0) }
            var count = 0
            for try await _ in bytes { count += 1; if count >= 1024 { break } }
            return .fromHTTP(code: http.statusCode, bytes: count)
        } catch {
            return .noAnswer
        }
    }
}
