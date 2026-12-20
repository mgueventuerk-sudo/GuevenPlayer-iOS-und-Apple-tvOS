import SwiftUI

/// „Cinema“-Designwerte: abgestufte Flächen, Kantenlicht, mehrstufige Schatten. Ansichten nutzen nur diese Namen, keine Rohwerte.
enum Cinema {
    enum Surface {
        /// Grundfläche (nie reines Schwarz).
        static let canvas = Color(red: 0.035, green: 0.040, blue: 0.060)
        /// Angehobene Fläche: Karten, Zeilen.
        static let elevated = Color(red: 0.085, green: 0.092, blue: 0.125)
        /// Schwebende Ebene: HUD, Menüs, Dialoge.
        static let overlay = Color(red: 0.125, green: 0.133, blue: 0.175)
    }

    /// Lichtkante: oben links hell, unten rechts schwach (1 pt).
    static func edgeGradient(intensity: Double = 1) -> LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.34 * intensity), Color.white.opacity(0.04 * intensity), Color.white.opacity(0.14 * intensity)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    struct ShadowLayer: Sendable {
        let opacity: Double, radius: CGFloat, y: CGFloat
    }
    /// Mehrstufiger Schatten: nah (Kontakt) + fern (Weichzeichnung). `lifted` = fokussiert.
    static func shadows(lifted: Bool) -> [ShadowLayer] {
        lifted
        ? [ShadowLayer(opacity: 0.50, radius: 10, y: 6), ShadowLayer(opacity: 0.38, radius: 36, y: 22)]
        : [ShadowLayer(opacity: 0.28, radius: 4, y: 2), ShadowLayer(opacity: 0.18, radius: 14, y: 8)]
    }
}

extension View {
    /// Feine Lichtkante in der Form (statt harter Umrandung).
    func specularEdge<S: InsettableShape>(in shape: S, intensity: Double = 1) -> some View {
        overlay { shape.strokeBorder(Cinema.edgeGradient(intensity: intensity), lineWidth: 1) }
    }

    /// Mehrstufiger Schatten aus `Cinema.shadows`.
    func cinemaShadow(lifted: Bool, tint: Color? = nil) -> some View {
        let layers = Cinema.shadows(lifted: lifted)
        return self
            .shadow(color: (tint ?? .black).opacity(layers[0].opacity), radius: layers[0].radius, y: layers[0].y)
            .shadow(color: Color.black.opacity(layers[1].opacity), radius: layers[1].radius, y: layers[1].y)
    }

    /// Zahlen in Laufzeit, EPG-Zeit, Puffer, Bitrate: gleiche Ziffernbreite, kein Zittern beim Hochzählen.
    func tabularNumbers() -> some View { monospacedDigit() }
}
