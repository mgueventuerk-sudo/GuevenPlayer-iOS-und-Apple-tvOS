import Foundation
import Network

/// Port von Android `MobileQuality`/`MobileQualityOrder`: Höhengrenze nur über Mobilfunk, nie wird eine Variante entfernt.
enum MobileQualityLevel: Equatable, CaseIterable {
    case off, high, medium, low

    var maxHeight: Int? {
        switch self {
        case .off: return nil
        case .high: return 1080
        case .medium: return 720
        case .low: return 480
        }
    }

    /// Gespeichert wird der Anzeigetext. Alte iOS-Werte: „Daten sparen“ → Niedrig, „HD bevorzugen“ → Mittel.
    init(setting: String) {
        switch setting {
        case "Hoch": self = .high
        case "Mittel", "HD bevorzugen": self = .medium
        case "Niedrig", "Daten sparen": self = .low
        default: self = .off
        }
    }
}

enum MobileQualityOrder {
    static let height4K = 2160, height8K = 4320

    /// Die Stufe gilt nur über Mobilfunk (bei VPN zählt das Netz darunter, so meldet es `TransportMonitor`).
    static func effective(_ level: MobileQualityLevel, cellular: Bool) -> MobileQualityLevel { cellular ? level : .off }

    /// Bildhöhe nach der Qualitätsangabe des Anbieters; ohne Angabe wird HD angenommen.
    static func height(of quality: String?) -> Int {
        switch quality {
        case "8K": return height8K
        case "4K": return height4K
        case "FHD": return 1080
        case "HD": return 720
        case "SD": return 480
        default: return 720
        }
    }

    /// Qualitätsangabe aus dem Sendernamen (gleiche Stufen wie `qualityRank`); ohne Angabe nil.
    static func label(forName name: String) -> String? {
        switch qualityRank(name) {
        case 50: return "4K"
        case 40: return "FHD"
        case 30, 35: return "HD"
        case 10: return "SD"
        default: return nil
        }
    }

    /// Passt eine Variante in die Grenze, kommt die höchste davon zuerst (gleiche Höhe: bisherige Reihenfolge); danach die größeren, kleinste zuerst.
    static func order<T>(_ items: [T], level: MobileQualityLevel, quality: (T) -> String?) -> [T] {
        guard let cap = level.maxHeight, items.count >= 2 else { return items }
        let indexed = items.enumerated().map { (index: $0.offset, item: $0.element, height: height(of: quality($0.element))) }
        let fits = indexed.filter { $0.height <= cap }.sorted { $0.height != $1.height ? $0.height > $1.height : $0.index < $1.index }
        let over = indexed.filter { $0.height > cap }.sorted { $0.height != $1.height ? $0.height < $1.height : $0.index < $1.index }
        return (fits + over).map(\.item)
    }
}

/// Meldet, ob das Gerät gerade über Mobilfunk online ist (WLAN/LAN gewinnen). Auf dem Apple TV immer false.
final class TransportMonitor: @unchecked Sendable {
    static let shared = TransportMonitor()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var cellular = false

    var isCellular: Bool { lock.lock(); defer { lock.unlock() }; return cellular }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let value = path.status == .satisfied && path.usesInterfaceType(.cellular)
                && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            self?.lock.lock(); self?.cellular = value; self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "guevenplayer.transport", qos: .utility))
    }
}
