import SwiftUI
import UIKit

/// Dominante Akzentfarbe eines Bildes (sättigungsgewichteter Mittelwert über ein 16×16-Raster).
struct AmbientRGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double
    var color: Color { Color(red: r, green: g, blue: b) }
}

enum AmbientColorExtractor {
    /// nil = keine brauchbare Farbe (Graustufen, fast schwarz/weiß).
    static func dominant(of image: UIImage) -> AmbientRGB? {
        guard let cg = image.cgImage else { return nil }
        let n = 16
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        var sr = 0.0, sg = 0.0, sb = 0.0, total = 0.0
        for i in 0..<(n * n) {
            let r = Double(pixels[i * 4]) / 255, g = Double(pixels[i * 4 + 1]) / 255, b = Double(pixels[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            let sat = mx - mn
            guard mx > 0.18 else { continue }   // fast Schwarz trägt keine Farbe
            let weight = sat * sat + 0.001
            sr += r * weight; sg += g * weight; sb += b * weight; total += weight
        }
        guard total > 0.05 else { return nil }
        var r = sr / total, g = sg / total, b = sb / total
        let peak = max(r, g, b)
        guard peak > 0.05 else { return nil }
        // Auf kräftige, aber nicht grelle Helligkeit normieren (Glow soll leuchten, nicht blenden).
        let scale = 0.85 / peak
        r = min(1, r * scale); g = min(1, g * scale); b = min(1, b * scale)
        return AmbientRGB(r: r, g: g, b: b)
    }
}

/// Gecachte, asynchrone Farbermittlung je Bild-Adresse (nutzt den vorhandenen Bild-Cache, klein skaliert).
actor AmbientColorCache {
    static let shared = AmbientColorCache()
    private var cache: [String: AmbientRGB?] = [:]
    private var order: [String] = []

    func color(for urlString: String?) async -> AmbientRGB? {
        guard let urlString, !urlString.isEmpty else { return nil }
        if let hit = cache[urlString] { return hit }
        guard let image = await ImageCache.shared.image(for: urlString, maxPixelSize: 96) else { return nil }
        let result = AmbientColorExtractor.dominant(of: image)
        cache[urlString] = .some(result)
        order.append(urlString)
        if order.count > 200 { cache[order.removeFirst()] = nil }
        return result
    }
}

/// Weich auslaufendes Licht hinter Hero und fokussiertem Inhalt. Nur in „Hoch“ mit Bildfarbe; sonst ruhiger Verlauf in der Akzentfarbe.
struct AmbientGlow: View {
    let urlString: String?
    @Environment(\.visualQuality) private var quality
    @Environment(\.accentPalette) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tint: AmbientRGB?

    var body: some View {
        let base: Color = (quality.allowsAmbientGlow ? tint?.color : nil) ?? accent.primary
        RadialGradient(colors: [base.opacity(0.42), base.opacity(0.14), .clear], center: .center, startRadius: 20, endRadius: 520)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(Motion.resolve(.gentle, quality: quality, reduceMotion: reduceMotion), value: tint)
            .task(id: urlString) {
                guard quality.allowsAmbientGlow else { tint = nil; return }
                tint = await AmbientColorCache.shared.color(for: urlString)
            }
    }
}
