import Foundation

/// ATS ist wegen unverschlüsselter IPTV-Anbieter aus; die Sperre „HTTP erlauben" gilt je Zugang im App-Code.
/// Eine Weiterleitung von https auf http würde sie umgehen (Zugangsdaten stünden dann im Klartext in der URL).
/// Deshalb wird so eine Weiterleitung nie gefolgt; die Antwort (3xx) landet als Fehler beim Aufrufer.
final class NoDowngradeRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoDowngradeRedirect()

    static func isDowngrade(from original: URL?, to target: URL?) -> Bool {
        original?.scheme?.lowercased() == "https" && target?.scheme?.lowercased() == "http"
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.isDowngrade(from: task.currentRequest?.url ?? task.originalRequest?.url, to: request.url) ? nil : request)
    }
}
