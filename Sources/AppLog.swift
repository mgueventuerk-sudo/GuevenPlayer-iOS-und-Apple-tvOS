import Foundation
import SwiftUI
import os
#if canImport(UIKit)
import UIKit
#endif

/// Letzte Sicherung vor dem Weitergeben des Protokolls (Port von LogRedactor.kt): Zugangsdaten, Schlüssel, Tokens und
/// E-Mail-Adressen werden geschwärzt.
enum LogRedactor {
    private static let mask = "***"
    private static let keywords = "user(?:name)?|pass(?:word)?|pwd|token|api_?key|api_?token|key|auth|sig(?:nature)?|secret|code|session|jwt|hdnea|wmsauthsign|(?:access|refresh|id|client)[_-]?(?:token|secret|key)"

    private static let rules: [(NSRegularExpression, String)] = {
        let list: [(String, String)] = [
            ("\\b(\(keywords))=([^&\\s\"']+)", "$1=\(mask)"),
            ("/(live|movie|series|timeshift)/[^/\\s]+/[^/\\s]+/", "/$1/\(mask)/\(mask)/"),
            ("(https?://[^/\\s]+)/[^/\\s]+/[^/\\s]+/(\\d+\\.\\w+)", "$1/\(mask)/\(mask)/$2"),
            ("(https?://)[^/\\s:@]+:[^/\\s@]+@", "$1\(mask)@"),
            ("(PrivateKey|PresharedKey)\\s*=\\s*\\S+", "$1 = \(mask)"),
            ("(Bearer|Token)\\s+[A-Za-z0-9._\\-+/=]{8,}", "$1 \(mask)"),
            ("\\b(Authorization|Cookie|Set-Cookie)\\s*:\\s*\\S[^\\r\\n]*", "$1: \(mask)"),
            ("\\b(\(keywords))\\s*:\\s*\\S[^\\r\\n]*", "$1: \(mask)"),
            ("\"(\(keywords))\"\\s*:\\s*\"([^\"]*)\"", "\"$1\":\"\(mask)\""),
            ("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}", mask),
        ]
        return list.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { ($0, template) }
        }
    }()

    static func redact(_ text: String) -> String {
        rules.reduce(text) { acc, rule in
            rule.0.stringByReplacingMatches(in: acc, range: NSRange(acc.startIndex..., in: acc), withTemplate: rule.1)
        }
    }
}

/// Fehlerprotokoll in einer Datei (Port von AppLog.kt): klein gehalten, geschwärzt, mit Absturz- und
/// „unerwartet beendet“-Erkennung für den Hinweis beim nächsten Start.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()

    private let queue = DispatchQueue(label: "guevenplayer.log", qos: .utility)
    private let maxBytes = 4 * 1024 * 1024
    private let reportChars = 60_000
    private let runningKey = "applog.sessionRunning"
    private let fileURL: URL
    private let crashURL: URL
    private let defaults: UserDefaults

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let dir = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        fileURL = dir.appendingPathComponent("guevenplayer.log")
        crashURL = dir.appendingPathComponent("guevenplayer.crash")
        self.defaults = defaults
    }

    func log(_ tag: String, _ message: String) {
        let line = Self.stamp() + "  [\(tag)]  " + LogRedactor.redact(message) + "\n"
        queue.async { self.append(line) }
    }

    /// Misst einen Block und schreibt Anfang und Ende ins Protokoll. Bleibt das Ende aus, hängt der Block (Anfang steht trotzdem da).
    /// Anfang wird synchron geschrieben, damit er auch bei einem Kill durch das System vorhanden ist.
    @discardableResult
    func timed<T>(_ name: String, _ body: () -> T) -> T {
        let thread = Thread.isMainThread ? "Hauptthread" : "Hintergrund"
        queue.sync { self.append(Self.stamp() + "  [Start]  \(name) (\(thread))\n") }
        let started = Date()
        let result = body()
        log("Ende", "\(name) nach \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        return result
    }

    func error(_ tag: String, _ message: String, _ error: Error) {
        log(tag, "\(message): \(type(of: error)): \(error.localizedDescription)")
    }

    func read() -> String { queue.sync { (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" } }

    func clear() { queue.async { try? "".write(to: self.fileURL, atomically: true, encoding: .utf8) } }

    /// Bericht zum Weiterschicken: Gerät, Version und das Ende des Protokolls (geschwärzt).
    /// `limit` nil = das ganze Protokoll (QR-Download); die Anzeige in der App nimmt nur das Ende.
    func report(device: String = AppLog.deviceDescription(), limit: Int? = nil) -> String {
        let text = read()
        let part = limit.map { String(text.suffix($0)) } ?? text
        return device + "\n\n" + LogRedactor.redact(part)
    }

    /// Das Ende für die Anzeige in der App.
    func displayReport() -> String { report(limit: reportChars) }

    /// Absturz oder unerwartetes Ende des letzten Laufs (nur einmal), sonst nil.
    func takeLastProblem() -> String? {
        // UI-Tests beenden die App hart (terminate); das ist kein Absturz.
        if ProcessInfo.processInfo.arguments.contains("-demoData") { return nil }
        if let crash = queue.sync(execute: { () -> String? in
            defer { try? FileManager.default.removeItem(at: crashURL) }
            return (try? String(contentsOf: crashURL, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
        }) { return crash }
        // Flag noch gesetzt: Die App ging nicht über den Hintergrund zu Ende (Absturz, Speicher knapp oder vom System beendet).
        if defaults.bool(forKey: runningKey) {
            defaults.set(false, forKey: runningKey)
            return "Die App wurde beim letzten Mal unerwartet beendet (Absturz oder vom System beendet, z. B. wegen zu wenig Speicher).\nLetzte Phase: \(lastPhase() ?? "unbekannt")"
        }
        return nil
    }

    /// Beim Start der Szene (aktiv) setzen, beim Wechsel in den Hintergrund löschen.
    func sessionActive(_ active: Bool) { defaults.set(active, forKey: runningKey) }

    // MARK: Diagnose (Phasen, Speicher, Hänger) – wird sofort geschrieben, damit nach einem Kill noch etwas da ist

    private let lastPhaseKey = "applog.lastPhase"

    /// Aktueller Speicherstand: belegt und Rest bis zum Limit des Systems (Apple TV beendet die App bei Überschreitung).
    static func memoryDescription() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let used = status == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
        let free = os_proc_available_memory() / 1_048_576
        return "RAM \(used) MB, frei bis Limit \(free) MB"
    }

    /// Meilenstein mit Speicherstand; wird synchron in die Datei geschrieben und für die Meldung beim nächsten Start gemerkt.
    func mark(_ phase: String, remember: Bool = true) {
        let memory = Self.memoryDescription()
        if remember { defaults.set("\(phase) · \(memory)", forKey: lastPhaseKey) }
        let line = Self.stamp() + "  [Phase]  " + phase + " · " + memory + "\n"
        queue.sync { self.append(line) }
    }

    func lastPhase() -> String? { defaults.string(forKey: lastPhaseKey) }

    /// Meldet, wenn der Hauptthread länger als 2 s nicht antwortet (nach 5 s beendet ihn das System).
    func startDiagnostics() {
        log("App", "Start · \(Self.deviceDescription()) · \(Self.memoryDescription())")
        #if canImport(UIKit)
        for (name, text) in [
            (UIApplication.didBecomeActiveNotification, "aktiv"),
            (UIApplication.willResignActiveNotification, "wird inaktiv"),
            (UIApplication.didEnterBackgroundNotification, "im Hintergrund"),
            (UIApplication.willEnterForegroundNotification, "kommt in den Vordergrund"),
            (UIApplication.willTerminateNotification, "wird beendet"),
        ] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.log("App", "\(text) · \(Self.memoryDescription())")
            }
        }
        #endif
        // Speicherverlauf: alle 5 s prüfen, schreiben bei ≥ 25 MB Änderung oder spätestens nach 60 s.
        let memoryThread = Thread { [weak self] in
            var lastMB = -1, lastWrite = Date.distantPast
            while let self {
                let now = Self.memoryDescription()
                let used = Int(now.dropFirst(4).prefix { $0.isNumber }) ?? -1
                if abs(used - lastMB) >= 25 || Date().timeIntervalSince(lastWrite) >= 60 {
                    lastMB = used; lastWrite = Date()
                    self.log("Speicher", now)
                }
                let updates = self.takeUpdateCount()
                if updates >= 30 { self.log("Oberfläche", "\(updates) Aktualisierungen in 5 s (Datenänderungen, die Ansichten neu zeichnen)") }
                Thread.sleep(forTimeInterval: 5)
            }
        }
        memoryThread.qualityOfService = .background
        memoryThread.start()
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.mark("Speicherwarnung")
        }
        #endif
        let sampler = MainThreadSampler()
        let thread = Thread { [weak self] in
            while let self {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                let start = Date()
                var lastReported = 0
                while answered.wait(timeout: .now() + 0.5) == .timedOut {
                    let blocked = Int(Date().timeIntervalSince(start))
                    if blocked >= 2, blocked != lastReported {
                        lastReported = blocked
                        self.mark("Hauptthread blockiert seit \(blocked) s", remember: false)
                        // Aufrufstapel zeigt, welche Funktion den Hauptthread hält (nur wenige Proben: 3, 8, 20, 40 s).
                        if [3, 8, 20, 40].contains(blocked), let stack = sampler?.sample(), !stack.isEmpty {
                            self.mark("Stapel Hauptthread (\(blocked) s):\n" + stack, remember: false)
                        }
                    }
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        thread.qualityOfService = .utility
        thread.start()
    }

    // MARK: Absturzsignale (nur async-signal-sichere Aufrufe im Handler)

    private nonisolated(unsafe) static var signalPath: [CChar] = []
    private nonisolated(unsafe) static let traceBuffer = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)

    func installSignalHandlers() {
        Self.signalPath = Array(fileURL.path.utf8CString)
        for number in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(number) { received in
                let text: StaticString
                switch received {
                case SIGABRT: text = "[Signal]  SIGABRT – Abbruch (z. B. fehlgeschlagene Prüfung oder Speicher)\n"
                case SIGSEGV: text = "[Signal]  SIGSEGV – ungültiger Speicherzugriff\n"
                case SIGBUS: text = "[Signal]  SIGBUS – Busfehler\n"
                case SIGILL: text = "[Signal]  SIGILL – ungültiger Befehl\n"
                case SIGFPE: text = "[Signal]  SIGFPE – Rechenfehler\n"
                default: text = "[Signal]  SIGTRAP – Swift-Laufzeitfehler (Absturz im Code)\n"
                }
                let fd = open(AppLog.signalPath, O_WRONLY | O_APPEND | O_CREAT, 0o644)
                if fd >= 0 {
                    _ = write(fd, text.utf8Start, text.utf8CodeUnitCount)
                    let count = backtrace(AppLog.traceBuffer, 64)
                    if count > 0 { backtrace_symbols_fd(AppLog.traceBuffer, count, fd) }
                    close(fd)
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }

    // MARK: Aktualisierungswellen der Oberfläche

    private let updateLock = NSLock()
    private var updateCount = 0

    func countUpdate() { updateLock.lock(); updateCount += 1; updateLock.unlock() }

    fileprivate func takeUpdateCount() -> Int {
        updateLock.lock(); defer { updateLock.unlock() }
        let n = updateCount; updateCount = 0; return n
    }

    func installCrashHandler() {
        NSSetUncaughtExceptionHandler { exception in
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let target = directory.appendingPathComponent("guevenplayer.crash")
            let trace = exception.callStackSymbols.prefix(12).joined(separator: "\n")
            let text = LogRedactor.redact("\(AppLog.stamp()) · \(exception.name.rawValue): \(exception.reason ?? "")\n\(trace)")
            try? text.write(to: target, atomically: true, encoding: .utf8)
        }
    }

    private func append(_ line: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size]) as? Int, size > maxBytes,
           let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            // Ältere Hälfte verwerfen, damit die Datei klein bleibt.
            try? String(text.suffix(text.count / 2)).write(to: fileURL, atomically: true, encoding: .utf8)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL), let data = line.data(using: .utf8) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE"); f.dateFormat = "dd.MM. HH:mm:ss"
        return f.string(from: Date())
    }

    static func deviceDescription() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return "GuevenPlayer \(version) (\(build)) · \(os)"
    }
}

/// Fragt nach einem Absturz oder unerwarteten Ende beim nächsten Start, ob das Protokoll gezeigt werden soll.
struct CrashReportHost: ViewModifier {
    @State private var problem: String?
    @State private var showLog = false

    func body(content: Content) -> some View {
        content
            .task { problem = AppLog.shared.takeLastProblem() }
            .alert("GuevenPlayer wurde unerwartet beendet", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("Protokoll ansehen") { problem = nil; showLog = true }
                Button("Schließen", role: .cancel) { problem = nil }
            } message: {
                Text((problem ?? "").split(separator: "\n").first.map { String($0.prefix(160)) } ?? "")
            }
            .appSheet(isPresented: $showLog) { ErrorLogView() }
    }
}

struct ErrorLogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showQR = false

    var body: some View {
        if showQR {
            PhoneLogView(onClose: { showQR = false })
        } else {
            logBody
        }
    }

    private var logBody: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "Das Protokoll ist leer." : text).font(.caption.monospaced()).padding()
                    #if os(tvOS)
                    .focusable()
                    #endif
            }
                .navigationTitle("Fehlerprotokoll")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Per QR-Code aufs Handy") { showQR = true } }
                    #if os(iOS)
                    ToolbarItem(placement: .primaryAction) { ShareLink(item: text) }
                    #endif
                }
        }
        .task { text = AppLog.shared.displayReport() }
    }
}

extension View {
    func crashReportHost() -> some View { modifier(CrashReportHost()) }
}
