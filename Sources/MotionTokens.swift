import SwiftUI
import QuartzCore

/// Zentrale Bewegungs-Presets. Federn sind in SwiftUI von Haus aus unterbrechbar (neue Zielwerte starten ab dem aktuellen Zustand).
enum Motion {
    enum Preset: Sendable { case snappy, smooth, gentle }

    /// Reine Funktion (testbar): `nil` = keine Animation (Bewegung reduzieren), Leistung = kurzer Ausblender statt Feder.
    static func resolve(_ preset: Preset, quality: VisualQuality, reduceMotion: Bool) -> Animation? {
        if reduceMotion { return nil }
        if quality == .performance { return .easeOut(duration: 0.12) }
        switch preset {
        case .snappy: return .spring(response: 0.28, dampingFraction: 0.78)
        case .smooth: return .spring(response: 0.42, dampingFraction: 0.86)
        case .gentle: return .spring(response: 0.70, dampingFraction: 0.90)
        }
    }

    /// Gestaffeltes Erscheinen: höchstens 6 Elemente, 35 ms je Element (Obergrenze 175 ms).
    static func staggerDelay(index: Int) -> Double { Double(max(0, min(index, 5))) * 0.035 }

    /// Schnelles Durchscrollen: liegt der letzte Fokuswechsel weniger als 0,14 s zurück, entfällt die Feder.
    static let fastNavigationWindow: TimeInterval = 0.14
    static func isFastNavigation(now: TimeInterval, last: TimeInterval) -> Bool { now - last < fastNavigationWindow }
}

/// Merkt sich den letzten Fokuswechsel (nur Hauptthread), damit Fokus-Animationen bei gedrückter Richtungstaste gedrosselt werden.
@MainActor
enum FocusPace {
    private static var last: TimeInterval = 0
    /// Aufruf bei jedem Fokuswechsel; liefert, ob gerade schnell navigiert wird.
    static func noteFocusChange() -> Bool {
        let now = CACurrentMediaTime()
        defer { last = now }
        return Motion.isFastNavigation(now: now, last: last)
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality
    let preset: Motion.Preset
    let value: V

    func body(content: Content) -> some View {
        content.animation(Motion.resolve(preset, quality: quality, reduceMotion: reduceMotion), value: value)
    }
}

extension View {
    /// Ersetzt `.animation(.spring(...), value:)`: Preset, Qualitätsstufe und „Bewegung reduzieren“ greifen automatisch.
    func motion<V: Equatable>(_ preset: Motion.Preset, value: V) -> some View {
        modifier(MotionModifier(preset: preset, value: value))
    }
}
