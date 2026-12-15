import Foundation

/// Merkt den Sender, auf dem man wirklich geblieben ist (nicht nur durchgezappt hat), damit „Mehr“ dorthin zurückführt –
/// auch nach mehreren Zwischenstationen (Android: ReturnAnchor). „Vorheriger Sender“ springt dagegen nur einen Schritt zurück.
struct ReturnAnchor: Equatable, Sendable {
    /// So lange muss ein Sender laufen, um als Ankerpunkt zu gelten.
    static let settleSeconds: TimeInterval = 3

    private(set) var id: String?
    private(set) var name: String?

    mutating func settled(id: String, name: String) { self.id = id; self.name = name }

    /// Ziel für „Zurück zu …“; nil, solange man ohnehin auf dem Anker steht oder noch keiner gemerkt ist.
    func target(current: String?) -> String? { id.flatMap { $0 == current ? nil : $0 } }

    func name(current: String?) -> String? { target(current: current) == nil ? nil : name }
}
