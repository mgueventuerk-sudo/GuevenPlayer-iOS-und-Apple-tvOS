import SwiftUI

/// Qualitätsstufe der Oberfläche: steuert Blur, Ambient-Licht, Parallax und Federn zentral (nie pro Ansicht entscheiden).
enum VisualQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case high, balanced, performance
    var id: String { rawValue }
    var label: String {
        switch self {
        case .high: "Hoch"
        case .balanced: "Ausgewogen"
        case .performance: "Leistung"
        }
    }

    /// Wirksame Stufe: „Effekte reduzieren“ (alt) und systemweites „Bewegung reduzieren“ drücken die Stufe nach unten, nie nach oben.
    static func effective(chosen: VisualQuality, reducedEffects: Bool, reduceMotion: Bool) -> VisualQuality {
        if reducedEffects { return .performance }
        if reduceMotion, chosen == .high { return .balanced }
        return chosen
    }

    var allowsRealtimeBlur: Bool { self != .performance }
    var allowsAmbientGlow: Bool { self == .high }
    var allowsParallax: Bool { self == .high }
    var allowsShimmer: Bool { self != .performance }
    /// Zeitfaktor für Übergänge (Leistung: kürzer).
    var durationScale: Double { self == .performance ? 0.6 : 1.0 }
}

struct VisualQualityKey: EnvironmentKey {
    static let defaultValue = VisualQuality.balanced
}

extension EnvironmentValues {
    var visualQuality: VisualQuality {
        get { self[VisualQualityKey.self] }
        set { self[VisualQualityKey.self] = newValue }
    }
}
