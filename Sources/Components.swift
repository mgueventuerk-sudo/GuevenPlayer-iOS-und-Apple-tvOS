import SwiftUI
import UIKit
import ImageIO
import AVKit







extension View {
    @ViewBuilder
    func tvFocusSection() -> some View {
        #if os(tvOS)
        self.focusSection()
        #else
        self
        #endif
    }
}

enum PlatformLayout {
    #if os(tvOS)
    static let isTV = true
    static let posterWidth: CGFloat = 264   // Android CardSize.PosterWidth 132 dp; Android-TV-UI = 960×540 dp (1080p, 2,0×), tvOS = 1920×1080 pt → 1 dp = 2 pt
    /// Plakatbreite in den Raster-Listen (Filme, Serien): kleiner als in den Reihen, damit mehr Titel auf einen Blick passen.
    static let gridPosterWidth: CGFloat = 208   // Android PosterGrid minCellWidth 104 dp (Adaptive: Zellen füllen die Breite)
    static let gridCellMax: CGFloat = 400
    static let cardGap: CGFloat = 24            // Spacing.CardGap 12 dp
    static let screenPadding: CGFloat = 16      // Dimens.ScreenPadding 48 dp = 96 pt ab Bildschirmrand: 80 pt tvOS-Sicherheitsrand + 16 (im Screenshot gemessen: Inhalt begann bei x=176)
    static let gridSpacing: CGFloat = 36        // PosterGrid spacing 18 dp
    static let columnGap: CGFloat = 32          // Abstand Sidebar ↔ Inhalt, überall gleich (Live, Filme, Serien)
    static let detailColumnWidth: CGFloat = 1100 // Detailseiten: Fortschritt, Reiter und Infos teilen eine Spalte
    static let cardTitleFont: Font = .system(size: 28, weight: .semibold)   // labelLarge 14 sp
    static let cardMetaFont: Font = .system(size: 22)                       // labelSmall 11 sp
    static let episodeCardWidth: CGFloat = 320
    static let channelCardWidth: CGFloat = 512   // CardSize.LandscapeWidth 256 dp
    static let channelCardHeight: CGFloat = 288  // 16:9
    static let heroHeight: CGFloat = 680   // Hero 440 dp wären 880 pt; ab y≈274 (unter Kopfzeile) passen 760 pt auf den Schirm
    static let detailPosterWidth: CGFloat = 250
    static let primaryActionUsesWhite = true
    #else
    static let isTV = false
    static let gridCellMax: CGFloat = 120
    static let cardGap: CGFloat = 12
    static let screenPadding: CGFloat = 16
    static let posterWidth: CGFloat = 120
    static let gridPosterWidth: CGFloat = 120
    static let gridSpacing: CGFloat = 14
    static let columnGap: CGFloat = 12
    static let detailColumnWidth: CGFloat = .infinity
    static let cardTitleFont: Font = .caption.weight(.semibold)
    static let cardMetaFont: Font = .caption2
    static let episodeCardWidth: CGFloat = 180
    static let channelCardWidth: CGFloat = 150
    static let channelCardHeight: CGFloat = 130
    static let heroHeight: CGFloat = 180
    static let detailPosterWidth: CGFloat = 96
    static let primaryActionUsesWhite = false
    #endif
}

struct AccentPalette {
    var primary: Color
    var secondary: Color
    var gradient: LinearGradient {
        LinearGradient(colors: [primary, secondary], startPoint: .leading, endPoint: .trailing)
    }

    static let brand = AccentPalette(primary: Brand.aurora, secondary: Brand.violetSoft)

    /// Einzige Zuordnung Akzentwahl → Farben (Tint und Verlauf kommen beide hieraus).
    static func palette(for choice: AccentChoice) -> AccentPalette {
        switch choice {
        case .brand: .brand
        case .blue: AccentPalette(primary: Color(red: 0.18, green: 0.48, blue: 1.0), secondary: Color(red: 0.04, green: 0.78, blue: 0.95))
        case .violet: AccentPalette(primary: Color(red: 0.55, green: 0.36, blue: 0.96), secondary: Color(red: 0.85, green: 0.35, blue: 0.95))
        case .teal: AccentPalette(primary: Color(red: 0.08, green: 0.72, blue: 0.65), secondary: Color(red: 0.05, green: 0.48, blue: 0.72))
        case .orange: AccentPalette(primary: Color(red: 1.0, green: 0.48, blue: 0.1), secondary: Color(red: 0.92, green: 0.16, blue: 0.12))
        case .rose: AccentPalette(primary: Color(red: 0.96, green: 0.26, blue: 0.49), secondary: Color(red: 0.72, green: 0.16, blue: 0.38))
        }
    }
}

struct AccentPaletteKey: EnvironmentKey {
    static let defaultValue = AccentPalette.brand
}

extension EnvironmentValues {
    var accentPalette: AccentPalette {
        get { self[AccentPaletteKey.self] }
        set { self[AccentPaletteKey.self] = newValue }
    }
}

struct GuevenReduceEffectsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var guevenReduceEffects: Bool {
        get { self[GuevenReduceEffectsKey.self] }
        set { self[GuevenReduceEffectsKey.self] = newValue }
    }
}

actor ImageCache {
    static let shared = ImageCache()
    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var failedUntil: [String: Date] = [:]

    private var useDisk = false
    private let diskLimit = 300 * 1024 * 1024
    private let diskDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ImagePreload", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        memoryCache.countLimit = 600
        memoryCache.totalCostLimit = 80 * 1024 * 1024
    }

    /// Vorladen im Arbeitsspeicher (nur NSCache) oder zusätzlich im internen Speicher (überlebt App-Neustart).
    func configure(_ storage: PreloadStorage) {
        useDisk = storage == .disk
        if useDisk { trimDisk() } else { clearDisk() }
    }

    nonisolated static func diskKey(_ urlString: String, _ pixels: Int) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in "\(urlString)|\(pixels)".utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 16)
    }

    private func diskURL(_ urlString: String, _ pixels: Int) -> URL {
        diskDirectory.appendingPathComponent(Self.diskKey(urlString, pixels) + ".jpg")
    }

    private func clearDisk() {
        for file in (try? FileManager.default.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Älteste Dateien zuerst entfernen, bis das Limit unterschritten ist.
    private func trimDisk() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: keys)) ?? []).compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }.sorted { $0.1 < $1.1 }
        var total = files.reduce(0) { $0 + $1.2 }
        for file in files where total > diskLimit {
            try? FileManager.default.removeItem(at: file.0)
            total -= file.2
        }
    }

    /// Wartende je Download; fällt der letzte weg (Zelle scrollt aus dem Bild), wird der Download abgebrochen.
    private var waiters: [String: Int] = [:]

    private func awaitFlight(_ task: Task<UIImage?, Never>, _ flightKey: String) async -> UIImage? {
        await withTaskCancellationHandler { await task.value } onCancel: { Task { await self.dropWaiter(flightKey) } }
    }

    private func dropWaiter(_ flightKey: String) {
        let remaining = (waiters[flightKey] ?? 1) - 1
        if remaining > 0 { waiters[flightKey] = remaining; return }
        waiters[flightKey] = nil
        inFlight[flightKey]?.cancel()
        inFlight[flightKey] = nil
    }

    func image(for urlString: String?, maxPixelSize: Int = 500) async -> UIImage? {
        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        // Schlüssel enthält die Zielgröße: Logo (180 px) und Poster (700 px) derselben URL dürfen sich nicht überschreiben.
        let flightKey = "\(urlString)|\(maxPixelSize)"
        let key = flightKey as NSString
        if let cached = memoryCache.object(forKey: key) { return cached }
        if useDisk, let data = try? Data(contentsOf: diskURL(urlString, maxPixelSize)), let image = UIImage(data: data) {
            memoryCache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
            return image
        }
        if let failedAt = failedUntil[flightKey], failedAt > Date() { return nil }
        if let task = inFlight[flightKey] {
            waiters[flightKey, default: 0] += 1
            return await awaitFlight(task, flightKey)
        }
        // Abgekoppelt: Dekodieren blockiert den Actor nicht, und Abbruch erreicht URLSession.
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  data.count <= 12 * 1024 * 1024,
                  let image = Self.downsample(data: data, maxPixelSize: maxPixelSize) else { return nil }
            return image
        }
        inFlight[flightKey] = task
        waiters[flightKey] = 1
        let result = await awaitFlight(task, flightKey)
        inFlight[flightKey] = nil
        waiters[flightKey] = nil
        if let result {
            let cost = Int(result.size.width * result.size.height * result.scale * result.scale * 4)
            memoryCache.setObject(result, forKey: key, cost: cost)
            if useDisk, let jpeg = result.jpegData(compressionQuality: 0.85) {
                try? jpeg.write(to: diskURL(urlString, maxPixelSize), options: .atomic)
            }
            failedUntil[flightKey] = nil
        } else if !task.isCancelled {
            if failedUntil.count > 5_000 {
                let now = Date()
                failedUntil = failedUntil.filter { $0.value > now }
            }
            failedUntil[flightKey] = Date().addingTimeInterval(300)
        }
        return result
    }

    func prefetch(_ urlStrings: [String], maxPixelSize: Int = 500) async {
        await withTaskGroup(of: Void.self) { group in
            for urlString in urlStrings where !urlString.isEmpty {
                group.addTask { _ = await self.image(for: urlString, maxPixelSize: maxPixelSize) }
            }
        }
    }

    nonisolated private static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        let options: CFDictionary = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumbnailOptions: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

extension Font {
    static func guevenDisplay(_ size: CGFloat, weight: String = "Bold", relativeTo textStyle: Font.TextStyle = .title) -> Font {
        .custom("InterDisplay-\(weight)", size: size, relativeTo: textStyle)
    }

}

/// Studio-Designsystem: feste Flächen, klare Rundung, ein Akzent (Gelb). Gemeinsame Werte für alle Ansichten.
enum Studio {
    static let radius: CGFloat = 28
    static let panelPadding: CGFloat = 16
}

enum Brand {
    static let aurora = Color(red: 0.50, green: 0.89, blue: 0.97)   // Aurora-Cyan: Marken-Akzent, dunkle Schrift darauf
    /// Helles Violett: mit dunkler Schrift ≥ 7 : 1; Verlauf Cyan → Violett für gewählte Chips.
    static let violetSoft = Color(red: 0.68, green: 0.60, blue: 0.99)
    static let violet = Color(red: 0.545, green: 0.361, blue: 0.965)   // #8B5CF6
    static let red = Color(red: 0.86, green: 0.08, blue: 0.14)
    /// Fehlertext mit mindestens 4,5 : 1 Kontrast (das kräftige Rot ist nur für Flächen und Symbole).
    static let errorText = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.42, blue: 0.42, alpha: 1) : UIColor(red: 0.70, green: 0.06, blue: 0.10, alpha: 1)
    })
    static let background = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(red: 0.031, green: 0.039, blue: 0.071, alpha: 1) : UIColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 1)
    })
    static let panel = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09) : UIColor(red: 0.98, green: 0.985, blue: 1.0, alpha: 1)
    })
    static let panelLight = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.17) : UIColor(red: 0.88, green: 0.90, blue: 0.95, alpha: 1)
    })

    static var accent: LinearGradient {
        LinearGradient(colors: [violet, Color(red: 0.133, green: 0.827, blue: 0.933)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Stil „Aurora“: tiefes Nachtblau mit violettem, cyanem und rosa Leuchten.
struct BrandBackdrop: View {
    var body: some View {
        ZStack {
            Brand.background
            RadialGradient(colors: [Color(red: 0.486, green: 0.227, blue: 0.929).opacity(0.62), .clear], center: .topTrailing, startRadius: 0, endRadius: 1000)
            RadialGradient(colors: [Color(red: 0.024, green: 0.714, blue: 0.831).opacity(0.50), .clear], center: .bottomLeading, startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color(red: 0.925, green: 0.282, blue: 0.600).opacity(0.28), .clear], center: UnitPoint(x: 0.6, y: 1.05), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
    }
}

extension View {
    @ViewBuilder
    func largeTextIfEnabled(_ enabled: Bool) -> some View {
        if enabled {
            self.environment(\.dynamicTypeSize, .xxxLarge)
        } else {
            self
        }
    }
}



struct GuevenCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        CardFocusBody(content: configuration.label, isPressed: configuration.isPressed)
        #else
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
        #endif
    }
}

#if os(tvOS)
/// Fokus-Darstellung der Karten: nur Transform (Scale), Schatten und Lichtkante, kein Layout. Presse = sichtbare Kompression.
private struct CardFocusBody<Content: View>: View {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality
    @Environment(\.accentPalette) private var accent
    let content: Content
    let isPressed: Bool
    /// Gedrückte Richtungstaste: Feder entfällt, damit die Navigation nie träge wirkt.
    @State private var fast = false

    private var animation: Animation? {
        fast && !reduceMotion ? .easeOut(duration: 0.08) : Motion.resolve(.snappy, quality: quality, reduceMotion: reduceMotion)
    }

    var body: some View {
        let ring = RoundedRectangle(cornerRadius: Studio.radius + 6, style: .continuous)
        content
            // Rahmen und Schatten VOR dem Skalieren: sonst bleibt der Rahmen in der unskalierten Größe, der Inhalt ragt heraus.
            // Der Rahmen sitzt 10 pt außerhalb des Inhalts (Innenabstand und gleich großer negativer Außenabstand), damit Text
            // und Plakat nicht an der Linie kleben; die Layoutgröße der Karte bleibt unverändert.
            .padding(10)
            .overlay {
                ring.stroke(Color.white, lineWidth: isFocused ? 4 : 0)
            }
            .overlay {
                ring.strokeBorder(Cinema.edgeGradient(), lineWidth: 1).opacity(isFocused ? 1 : 0)
            }
            .padding(-10)
            .shadow(color: accent.primary.opacity(isFocused && quality.allowsAmbientGlow ? 0.45 : 0), radius: isFocused ? 34 : 0, y: 10)
            .cinemaShadow(lifted: isFocused, tint: Brand.violet)
            .scaleEffect((isFocused ? TV.Focus.cardScale : 1.0) * (isPressed ? 0.96 : 1.0))
            .animation(animation, value: isFocused)
            .animation(Motion.resolve(.snappy, quality: quality, reduceMotion: reduceMotion), value: isPressed)
            .onChange(of: isFocused) { _, _ in fast = FocusPace.noteFocusChange() }
    }
}
#endif

struct CompatibleStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        #if os(tvOS)
        HStack(spacing: 16) {
            Text(title)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            Button {
                value = max(range.lowerBound, value - step)
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(TVStepperButtonStyle())
            .accessibilityLabel("Wert verringern")
            Button {
                value = min(range.upperBound, value + step)
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(TVStepperButtonStyle())
            .accessibilityLabel("Wert erhöhen")
        }
        .focusSection()
        #else
        Stepper(title, value: $value, in: range, step: step)
        #endif
    }
}

extension View {
    @ViewBuilder
    func compatibleRoundedTextField() -> some View {
        #if os(tvOS)
        self.padding(.horizontal, 22).padding(.vertical, 12)
            .background(Brand.panel, in: Capsule())
            .overlay(Capsule().strokeBorder(GlassStyle.stroke, lineWidth: 1))
        #else
        self.textFieldStyle(.roundedBorder)
        #endif
    }

    @ViewBuilder
    func compatibleSwipeActions<Actions: View>(@ViewBuilder actions: () -> Actions) -> some View {
        #if os(tvOS)
        self
        #else
        self.swipeActions(edge: .leading, content: actions)
        #endif
    }
}

struct PosterImage: View {
    let urlString: String?
    var aspect: CGFloat = 2/3
    var corner: CGFloat = 14
    var maxPixelSize = 500   // gleich dem Vorladen; 220-pt-Karte = 440 px
    /// Ohne Cover steht der Titel auf der Fläche, damit keine Kachel leer wirkt.
    var title: String? = nil

    @State private var loadedImage: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality

    var body: some View {
        // Größe kommt allein von der Zelle (Color.clear + Seitenverhältnis); das Bild füllt nur per Overlay.
        // Sonst fließt die Pixelgröße des geladenen Bildes in die Layouthöhe und Kacheln im Raster überlappen.
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let loadedImage {
                    Image(uiImage: loadedImage).resizable().scaledToFill().transition(.opacity)
                } else {
                    placeholder
                }
            }
            .task(id: urlString) {
                let image = await ImageCache.shared.image(for: urlString, maxPixelSize: maxPixelSize)
                withAnimation(Motion.resolve(.gentle, quality: quality, reduceMotion: reduceMotion)) { loadedImage = image }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .specularEdge(in: RoundedRectangle(cornerRadius: corner, style: .continuous), intensity: 0.6)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Brand.panelLight, Brand.panel], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 10) {
                Image(systemName: "film")
                    .font(title == nil ? .largeTitle : .title2)
                    .foregroundStyle(.secondary.opacity(0.45))
                if let title {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 12)
                }
            }
        }
    }
}

struct LogoImage: View {
    let urlString: String?
    var size: CGFloat = 56

    @State private var loadedImage: UIImage?

    var body: some View {
        Group {
            if let loadedImage {
                Image(uiImage: loadedImage).resizable().scaledToFit()
            } else {
                ZStack {
                    Brand.panelLight
                    Image(systemName: "tv").foregroundStyle(.secondary.opacity(0.55))
                }
            }
        }
        .task(id: urlString) {
            loadedImage = await ImageCache.shared.image(for: urlString, maxPixelSize: 180)
        }
        .frame(width: size, height: size * 0.68)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct BadgeRow: View {
    @Environment(\.accentPalette) private var accent
    let badges: [String]

    /// Studio: Qualität farbcodiert (4K Akzent, FHD grün, HD blau, SD grau), immer gut lesbar.
    private func colors(for badge: String) -> (Color, Color) {
        switch badge.uppercased() {
        case "4K", "UHD": return (Brand.aurora, Color(red: 0.07, green: 0.07, blue: 0.07))
        case "FHD": return (Color(red: 0.22, green: 0.83, blue: 0.62), Color(red: 0.016, green: 0.157, blue: 0.114))
        case "HD": return (Color(red: 0.24, green: 0.48, blue: 1.0), .white)
        case "SD": return (Color(red: 0.35, green: 0.38, blue: 0.47), .white)
        default: return (Brand.aurora, Color(red: 0.07, green: 0.07, blue: 0.07))
        }
    }

    var body: some View {
        if !badges.isEmpty {
            HStack(spacing: 4) {
                ForEach(badges.prefix(4), id: \.self) { badge in
                    let tone = colors(for: badge)
                    Text(badge)
                        .font(.system(size: PlatformLayout.isTV ? 16 : 9, weight: .heavy))
                        .padding(.horizontal, PlatformLayout.isTV ? 9 : 5)
                        .padding(.vertical, PlatformLayout.isTV ? 4 : 2)
                        .background(tone.0, in: RoundedRectangle(cornerRadius: PlatformLayout.isTV ? 7 : 4, style: .continuous))
                        .foregroundStyle(tone.1)
                }
            }
        }
    }
}

struct EmptyState: View {
    @Environment(\.accentPalette) private var accent
    let icon: String
    let title: String
    let message: String
    /// Optionaler Handlungsvorschlag – eine leere Liste soll nie eine Sackgasse sein.
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 42))
                .foregroundStyle(accent.gradient)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.dimText)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    #if os(tvOS)
                    .buttonStyle(TVInlineActionButtonStyle())
                    #else
                    .buttonStyle(.borderedProminent)
                    #endif
                    .padding(.top, 6)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SectionHeader: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        HStack {
            Text(title).font(.guevenDisplay(PlatformLayout.isTV ? 32 : 24, weight: "SemiBold", relativeTo: .title2))
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, PlatformLayout.screenPadding)
    }
}

struct AccountSwitcher: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    private var showsAll: Bool { store.settings.showAllAccounts }
    var body: some View {
        Menu {
            // Wie Android: „Alle Zugänge“ steht im Wechsler selbst (nicht nur in den Einstellungen), sobald es mehrere Zugänge gibt.
            if showsAll || store.accounts.count > 1 {
                Button {
                    store.settings.showAllAccounts = true
                    store.save([.settings])
                } label: {
                    HStack {
                        Text("Alle Zugänge")
                        if showsAll { Image(systemName: "checkmark") }
                    }
                }
            }
            ForEach(store.accounts) { account in
                Button {
                    store.settings.showAllAccounts = false
                    store.switchAccount(account)
                } label: {
                    HStack {
                        Text(account.name)
                        if !showsAll, account.id == store.activeAccount?.id { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(accent.primary)
                    .frame(width: 36, height: 36)
                    .overlay {
                        if showsAll {
                            Image(systemName: "person.2.fill").font(.subheadline.weight(.bold)).foregroundStyle(Color(red: 0.07, green: 0.07, blue: 0.07))
                        } else {
                            Text(String(store.activeAccount?.name.prefix(1).uppercased() ?? "G"))
                                .font(.headline.weight(.bold)).foregroundStyle(Color(red: 0.07, green: 0.07, blue: 0.07))
                        }
                    }
                #if os(tvOS)
                Text(showsAll ? "Alle Zugänge" : (store.activeAccount?.name ?? "Zugang"))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: 220)
                #endif
                if !showsAll, let account = store.activeAccount, let active = account.activeConnections, let max = account.maxConnections {
                    Text("\(active)/\(max)")
                        .font(.tvSmall.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(active >= max ? Color(red: 0.75, green: 0.1, blue: 0.15) : Color(red: 0.1, green: 0.5, blue: 0.25), in: Capsule())
                }
            }
            #if os(tvOS)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Brand.panel, in: Capsule())
            #endif
        }
        #if os(tvOS)
        .buttonStyle(GuevenCardButtonStyle())
        #endif
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("Zugang wechseln")
    }
}

struct PinGate: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @State private var pin = ""
    @State private var failed = false
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var isTemporarilyLocked: Bool {
        store.pinLockedUntil.map { $0 > now } ?? false
    }

    var body: some View {
        ZStack {
            BrandBackdrop()
            VStack(spacing: 22) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(accent.gradient)
                Text("GuevenPlayer ist gesperrt")
                    .font(.title2.weight(.bold))
                SecureField("PIN eingeben", text: $pin)
                    .keyboardType(.numberPad)
                    .compatibleRoundedTextField()
                    .frame(maxWidth: 300)
                    .onSubmit(submit)
                if failed { Text("PIN ist falsch").foregroundStyle(.red) }
                if isTemporarilyLocked, let lockedUntil = store.pinLockedUntil {
                    Text("Zu viele Versuche. Erneut in \(Int(lockedUntil.timeIntervalSince(now).rounded(.up))) s.")
                        .font(.tvSmall)
                        .foregroundStyle(.orange)
                }
                Button("Entsperren", action: submit)
                    .disabled(isTemporarilyLocked)
                    .buttonStyle(.borderedProminent)
                    .tint(accent.primary)
                    .foregroundStyle(.black)
            }
            .padding()
        }
        .onReceive(tick) { now = $0 }
    }

    private func submit() {
        now = Date()
        guard !isTemporarilyLocked else { return }
        if store.unlock(with: pin) {
            pin = ""
            failed = false
        } else {
            failed = !isTemporarilyLocked
            pin = ""
        }
    }
}

struct ProgressBar: View {
    @Environment(\.accentPalette) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fraction: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14))
                // 4 pt hoher Balken: Breite weich nachgeführt (Skalieren würde die runden Enden verzerren).
                Capsule().fill(accent.gradient).frame(width: proxy.size.width * min(max(fraction, 0), 1))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: fraction)
            }
        }
        .frame(height: 4)
    }
}


struct TVInlineActionButtonStyle: ButtonStyle {
    #if os(tvOS)
    @Environment(\.isFocused) private var isFocused
    #endif

    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        configuration.label
            .font(.headline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .glassSurface(in: Capsule(), solid: isFocused)
            .overlay(Capsule().strokeBorder(GlassStyle.stroke, lineWidth: isFocused ? 0 : 1))
            .foregroundStyle(isFocused ? GlassStyle.ink : .white)
            .scaleEffect(isFocused ? 1.045 : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
        #else
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.thinMaterial, in: Capsule())
        #endif
    }
}


#if os(tvOS)
struct TVPreviewButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .clipShape(RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Studio.radius, style: .continuous)
                    .stroke(isFocused ? Color.white : Color.clear, lineWidth: 4)
            }
            .scaleEffect(isFocused ? TV.Focus.cardScale : 1)
            .shadow(color: .black.opacity(isFocused ? 0.45 : 0.22), radius: isFocused ? 22 : 10, y: 8)
            .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}


struct TVStepperButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold))
            .frame(width: 54, height: 42)
            .background(isFocused ? Color.white : Brand.panelLight, in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            .foregroundStyle(isFocused ? GlassStyle.ink : .white)
            .scaleEffect(isFocused ? 1.08 : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

/// Der System-Schalter zeigt je nach Sprache „On/Off", füllt den Fokus gelb-weiß und färbt den Text um.
/// Eigene Zeile: deutsches „An/Aus", gleiche Studio-Zeile wie überall.
struct GuevenToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 16) {
                configuration.label
                Spacer(minLength: 12)
                Text(configuration.isOn ? "An" : "Aus")
                    .font(.headline)
                    .padding(.horizontal, 18).padding(.vertical, 6)
                    .background(Color.white.opacity(configuration.isOn ? 0.22 : 0.10), in: Capsule())
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityValue(configuration.isOn ? "An" : "Aus")
    }
}

/// Gemeinsame Glas-Werte (tvOS 26-Optik): gleiche Fläche, Kontur und Fokusfarbe in der ganzen App.
enum GlassStyle {
    static let fill = Color.white.opacity(0.10)
    static let stroke = Color.white.opacity(0.16)
    static let ink = Color(red: 0.07, green: 0.07, blue: 0.09)
}

/// Runder Glas-Knopf (Pille). `prominent` = weiße Hauptaktion bzw. gewählter Tab; Fokus = weiß, leicht größer.
/// `onFocus`: Fokus (kurz verweilt) löst die Aktion ohne Klick aus (Tab-Leiste).
struct GlassPillButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    var prominent = false
    var selected = false
    var compact = false
    /// Liegt der Knopf schon auf einer Glasfläche (Tab-Leiste): kein zweites Glas darauf, nur eine leichte Aufhellung.
    var flat = false
    var onFocus: (() -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        let solid = prominent || isFocused
        configuration.label
            .font(.callout.weight(.semibold))
            .padding(.horizontal, compact ? 24 : 30)
            .padding(.vertical, compact ? 10 : 15)
            .foregroundStyle(solid ? GlassStyle.ink : .white)
            .modifier(PillSurface(solid: solid, flat: flat, selected: selected))
            .overlay(Capsule().strokeBorder(GlassStyle.stroke, lineWidth: solid ? 0 : 1))
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: isFocused ? 18 : 0, y: 8)
            .scaleEffect((isFocused ? TV.Focus.pillScale : 1) * (configuration.isPressed ? 0.97 : 1))
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: isFocused)
            .task(id: isFocused) {
                guard isFocused, let onFocus else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                if !Task.isCancelled { onFocus() }
            }
    }
}

private struct PillSurface: ViewModifier {
    let solid: Bool, flat: Bool, selected: Bool
    func body(content: Content) -> some View {
        if flat && !solid {
            content.background(Color.white.opacity(selected ? 0.16 : 0), in: Capsule())
        } else {
            content.glassSurface(in: Capsule(), solid: solid, lift: selected ? 0.16 : 0)
        }
    }
}

/// Runder Glas-Knopf nur mit Symbol (z. B. Favorit).
struct GlassIconButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.title3.weight(.semibold))
            .frame(width: 60, height: 60)
            .foregroundStyle(isFocused ? GlassStyle.ink : .white)
            .glassSurface(in: Circle(), solid: isFocused)
            .overlay(Circle().strokeBorder(GlassStyle.stroke, lineWidth: isFocused ? 0 : 1))
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: isFocused ? 18 : 0, y: 8)
            .scaleEffect((isFocused ? 1.1 : 1) * (configuration.isPressed ? 0.97 : 1))
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: isFocused)
    }
}

struct TVRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accentPalette) private var accent
    var selected = false
    /// Gruppenlisten: Fokus (kurz verweilt) öffnet die Gruppe, ohne OK.
    var onFocus: (() -> Void)? = nil

    /// Studio: feste Flächen; Fokus = gelbe Zeile mit dunkler Schrift, Auswahl = hellere Fläche mit gelber Leiste links.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isFocused ? AnyShapeStyle(Color.white) : AnyShapeStyle(selected ? Brand.panelLight : Brand.panel),
                        in: RoundedRectangle(cornerRadius: Studio.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Studio.radius, style: .continuous).strokeBorder(GlassStyle.stroke, lineWidth: isFocused ? 0 : 1))
            .overlay(alignment: .leading) {
                if selected && !isFocused {
                    RoundedRectangle(cornerRadius: 2).fill(accent.primary).frame(width: 5).padding(.vertical, 10)
                }
            }
            .foregroundStyle(isFocused ? Color(red: 0.07, green: 0.07, blue: 0.07) : .white)
            .scaleEffect(isFocused ? TV.Focus.rowScale : (configuration.isPressed ? 0.98 : 1.0))
            .animation(.easeOut(duration: 0.12), value: isFocused)
            .task(id: isFocused) {
                guard isFocused, let onFocus else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                if !Task.isCancelled { onFocus() }
            }
    }
}
#endif

#if !os(tvOS)
/// iOS-Gegenstück: gemeinsame Aufrufer (Suche, Guide, Einstellungen) nutzen denselben Stilnamen.
struct TVRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(selected ? Color.white.opacity(0.2) : Color.white.opacity(0.08), in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
#endif

/// Schrift eines Filter-Chips in einer Zeile mit TVRowButtonStyle: dunkel, sobald der Chip gewählt oder fokussiert ist
/// (Fokus-Feld ist weiß), sonst weiß. Die Farbe wird hier ausdrücklich gesetzt, statt sie vom Stil erben zu lassen.
struct FilterChipLabel: View {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accentPalette) private var accent
    let title: String
    let selected: Bool

    var body: some View {
        Text(title)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .foregroundStyle(selected || isFocused ? Color(red: 0.07, green: 0.07, blue: 0.07) : Color.white)
            .background(selected ? accent.primary : Color.clear, in: Capsule())
    }
}

struct CategoryChips: View {
    @Environment(\.accentPalette) private var accent
    let categories: [MediaCategory]
    @Binding var selectedID: String?
    @Binding var favoritesOnly: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "Alle", selected: selectedID == nil && !favoritesOnly) {
                    selectedID = nil
                    favoritesOnly = false
                }
                chip(title: "Favoriten", systemImage: "heart.fill", selected: favoritesOnly) {
                    favoritesOnly.toggle()
                    if favoritesOnly { selectedID = nil }
                }
                ForEach(categories) { category in
                    chip(title: category.name, systemImage: category.locked ? "lock" : nil, selected: selectedID == category.id) {
                        selectedID = category.id
                        favoritesOnly = false
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
    }

    private func chip(title: String, systemImage: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage ?? "tag")
                .labelStyle(.titleAndIcon)
                .font(PlatformLayout.isTV ? .headline.weight(.semibold) : .caption.weight(.semibold))
                .padding(.horizontal, PlatformLayout.isTV ? 18 : 11)
                .padding(.vertical, PlatformLayout.isTV ? 13 : 8)
                .frame(minHeight: PlatformLayout.isTV ? 58 : 44)
                .contentShape(Capsule())
                .background(selected ? AnyShapeStyle(accent.gradient) : AnyShapeStyle(Brand.panel), in: Capsule())
                .foregroundStyle(selected ? .black : .primary)
        }
        .buttonStyle(GuevenCardButtonStyle())
    }
}

struct CategoryLockModifier: ViewModifier {
    @EnvironmentObject private var store: AppStore
    @Binding var selectedCategoryID: String?
    @State private var lockedCategory: MediaCategory?

    func body(content: Content) -> some View {
        content
            .onChange(of: selectedCategoryID) { _, newValue in
                guard let id = newValue,
                      let category = store.categories.first(where: { $0.id == id }),
                      category.locked,
                      !store.unlockedCategoryIDs.contains(id) else { return }
                selectedCategoryID = nil
                lockedCategory = category
            }
            .appSheet(item: $lockedCategory) { category in
                CategoryUnlockView(category: category) {
                    store.unlockedCategoryIDs.insert(category.id)
                    selectedCategoryID = category.id
                }
            }
    }
}

extension View {
    func categoryLockGate(selectedCategoryID: Binding<String?>) -> some View {
        modifier(CategoryLockModifier(selectedCategoryID: selectedCategoryID))
    }
}

/// Besetzung eines Titels (TMDB), als fokussierbare Reihe wie bei Android (CastRow). Ohne TMDB-Schlüssel bleibt sie leer.
/// Titel-Logo von TMDB statt Textüberschrift; ohne Logo (oder ohne TMDB) bleibt der Titel als Text.
struct TitleLogo: View {
    @EnvironmentObject private var store: AppStore
    let name: String
    let searchTitle: String
    let year: String?
    let isSeries: Bool
    let textSize: CGFloat
    @State private var image: UIImage?

    nonisolated(unsafe) private static var cache: [String: String] = [:]

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 520, maxHeight: textSize * 2.2, alignment: .leading)
                    .accessibilityLabel(name)
            } else {
                Text(name).font(.guevenDisplay(textSize, relativeTo: .largeTitle)).lineLimit(1)
            }
        }
        .task(id: "\(searchTitle)|\(isSeries)") { await load() }
    }

    private func load() async {
        let key = "\(isSeries ? "s" : "m")|\(searchTitle)|\(year ?? "")"
        var url = Self.cache[key]
        if url == nil {
            guard store.settings.onlineExtras, store.settings.tmdbEnabled,
                  let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else { return }
            let service = TMDBService()
            let meta = isSeries
                ? try? await service.searchSeries(title: searchTitle, year: year, apiKey: apiKey)
                : try? await service.searchMovie(title: searchTitle, year: year, apiKey: apiKey)
            guard let id = meta?.tmdbID, let found = await service.logo(series: isSeries, tmdbID: id, apiKey: apiKey) else { return }
            Self.cache[key] = found
            url = found
        }
        image = await ImageCache.shared.image(for: url, maxPixelSize: 800)
    }
}

struct CastRow: View {
    @EnvironmentObject private var store: AppStore
    let title: String
    let year: String?
    let isSeries: Bool
    @State private var cast: [CastMember] = []

    nonisolated(unsafe) private static var cache: [String: [CastMember]] = [:]

    var body: some View {
        Group {
            if !cast.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Besetzung").font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 18) {
                            ForEach(cast) { member in
                                Button {} label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            Circle().fill(Brand.panelLight)
                                            if let photo = member.photoURL, !photo.isEmpty {
                                                PosterImage(urlString: photo, aspect: 1, corner: 0, maxPixelSize: 240)
                                            } else {
                                                Text(String(member.name.prefix(1))).font(.title2.weight(.bold)).foregroundStyle(Color.dimText)
                                            }
                                        }
                                        .frame(width: 84, height: 84)
                                        .clipShape(Circle())
                                        Text(member.name).font(.tvSmall.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                                        if let character = member.character {
                                            Text(character).font(.tvTiny).foregroundStyle(Color.dimText).lineLimit(1)
                                        }
                                    }
                                    .frame(width: 130)
                                    .padding(8)
                                }
                                .buttonStyle(GuevenCardButtonStyle())
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .scrollClipDisabled()
                    .tvFocusSection()
                }
            }
        }
        .task(id: "\(title)|\(isSeries)") { await load() }
    }

    private func load() async {
        let key = "\(isSeries ? "s" : "m")|\(title)|\(year ?? "")"
        if let hit = Self.cache[key] { cast = hit; return }
        guard store.settings.tmdbEnabled, let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else { return }
        let service = TMDBService()
        let meta = isSeries
            ? try? await service.searchSeries(title: title, year: year, apiKey: apiKey)
            : try? await service.searchMovie(title: title, year: year, apiKey: apiKey)
        guard let id = meta?.tmdbID else { return }
        let result = await service.cast(series: isSeries, tmdbID: id, apiKey: apiKey)
        Self.cache[key] = result
        cast = result
    }
}


/// Wie Android `SimilarRow`: von TMDB als ähnlich geführte Titel, die es auch in der eigenen Bibliothek gibt (höchstens 10).
struct SimilarRow: View {
    @EnvironmentObject private var store: AppStore
    let title: String
    let year: String?
    let isSeries: Bool
    let excludeID: String
    @State private var movies: [Movie] = []
    @State private var shows: [Series] = []

    nonisolated(unsafe) private static var titleCache: [String: [String]] = [:]

    var body: some View {
        Group {
            if !movies.isEmpty || !shows.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ähnliche Titel in deiner Playlist").font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 18) {
                            ForEach(movies) { movie in
                                NavigationLink { MovieDetailView(movie: movie).detailBack() } label: { MovieCard(movie: movie) }
                                    .buttonStyle(GuevenCardButtonStyle())
                                    .frame(width: PlatformLayout.posterWidth)
                            }
                            ForEach(shows) { show in
                                NavigationLink { SeriesDetailView(series: show).detailBack() } label: { SeriesCard(series: show) }
                                    .buttonStyle(GuevenCardButtonStyle())
                                    .frame(width: PlatformLayout.posterWidth)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .scrollClipDisabled()
                    .tvFocusSection()
                }
            }
        }
        .task(id: "\(title)|\(isSeries)|\(store.movies.count)|\(store.series.count)") { await load() }
    }

    private func load() async {
        let key = "\(isSeries ? "s" : "m")|\(title)|\(year ?? "")"
        var similar = Self.titleCache[key]
        if similar == nil {
            guard store.settings.tmdbEnabled, let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else { return }
            let service = TMDBService()
            let meta = isSeries
                ? try? await service.searchSeries(title: title, year: year, apiKey: apiKey)
                : try? await service.searchMovie(title: title, year: year, apiKey: apiKey)
            guard let id = meta?.tmdbID else { return }
            let found = await service.similarTitles(series: isSeries, tmdbID: id, apiKey: apiKey)
            Self.titleCache[key] = found
            similar = found
        }
        guard let similar, !similar.isEmpty else { return }
        let exclude = excludeID
        if isSeries {
            let library = store.series
            shows = await Task.detached(priority: .utility) { SimilarRow.match(similar, in: library, exclude: exclude, name: \.name, id: \.id, raw: \.rawName) }.value
            movies = []
        } else {
            let library = store.movies
            movies = await Task.detached(priority: .utility) { SimilarRow.match(similar, in: library, exclude: exclude, name: \.name, id: \.id, raw: \.rawName) }.value
            shows = []
        }
    }

    /// Je TMDB-Titel der beste Bibliothekstreffer (Wortanfang oder besser), ohne den geöffneten Titel, ohne Doppelte.
    nonisolated static func match<T: Sendable>(_ titles: [String], in library: [T], exclude: String,
                                               name: (T) -> String, id: (T) -> String, raw: (T) -> String) -> [T] {
        var seen: Set<String> = [exclude]
        var hits: [T] = []
        for title in titles {
            if hits.count >= 10 { break }
            guard title.count >= 3 else { continue }
            let tokens = SearchMatch.tokens(title)
            var best: (score: Int, item: T)?
            for item in library where !seen.contains(id(item)) {
                let score = [NameIndex.key(name(item)), NameIndex.key(raw(item))].compactMap { SearchMatch.score(tokens, in: $0) }.min()
                if let score, score <= 1, best == nil || score < best!.score { best = (score, item) }
            }
            if let best, seen.insert(id(best.item)).inserted { hits.append(best.item) }
        }
        return hits
    }
}


extension View {
    /// Rechtes Seitenpanel (Android: PanelFrame) statt Vollbild-Sheet; Menü/Zurück schließt es.
    func sidePanel<Panel: View>(isPresented: Binding<Bool>, width: CGFloat = 640, @ViewBuilder content: @escaping () -> Panel) -> some View {
        // Hintergrund bei offenem Panel nicht fokussierbar, sonst wandert der Fokus hinter das Panel.
        disabled(isPresented.wrappedValue).overlay(alignment: .trailing) {
            if isPresented.wrappedValue {
                content()
                    #if os(tvOS)
                    .focusSection()
                    #endif
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(Color.black.opacity(0.94))
                    .transition(.move(edge: .trailing))
                    #if os(tvOS)
                    .onExitCommand { isPresented.wrappedValue = false }
                    #endif
            }
        }
        .animation(.easeOut(duration: 0.2), value: isPresented.wrappedValue)
    }
}


extension View {
    /// tvOS zeigt den Navigationstitel abgedunkelt in der Bildmitte; die Seiten haben eigene Überschriften.
    @ViewBuilder func tvHideNavigationBar() -> some View {
        #if os(tvOS)
        self.toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }
}


/// Trailer-Knopf (ohne WebKit): erscheint nur mit TMDB-Schlüssel, Invidious-Server und gefundenem Trailer.
struct TrailerButton: View {
    @EnvironmentObject private var store: AppStore
    let title: String
    let year: String?
    let isSeries: Bool
    @State private var streamURL: URL?
    @State private var showPlayer = false

    nonisolated(unsafe) private static var cache: [String: URL] = [:]

    var body: some View {
        Group {
            if let streamURL {
                Button { showPlayer = true } label: { Label("Trailer", systemImage: "play.rectangle") }
                    #if os(tvOS)
                    .buttonStyle(GlassPillButtonStyle())
                    #else
                    .buttonStyle(.bordered)
                    #endif
                    .fullScreenCover(isPresented: $showPlayer) {
                        VideoPlayer(player: AVPlayer(url: streamURL))
                            .ignoresSafeArea()
                    }
            }
        }
        .task(id: "\(title)|\(isSeries)|\(store.settings.trailerInstanceURL)") { await load() }
    }

    private func load() async {
        streamURL = nil
        guard store.settings.tmdbEnabled, let instance = TrailerResolver.normalizedInstance(store.settings.trailerInstanceURL),
              let apiKey = KeychainStore.get("settings.tmdb.apiKey"), !apiKey.isEmpty else { return }
        let key = "\(isSeries ? "s" : "m")|\(title)|\(year ?? "")|\(instance.host ?? "")"
        if let hit = Self.cache[key] { streamURL = hit; return }
        let service = TMDBService()
        let meta = isSeries
            ? try? await service.searchSeries(title: title, year: year, apiKey: apiKey)
            : try? await service.searchMovie(title: title, year: year, apiKey: apiKey)
        guard let id = meta?.tmdbID,
              let videoKey = await service.trailerKey(series: isSeries, tmdbID: id, apiKey: apiKey),
              let url = await TrailerResolver.resolve(videoKey: videoKey, instance: instance) else { return }
        Self.cache[key] = url
        streamURL = url
    }
}


extension AppStore {
    /// Handlungsvorschlag für leere Listen: erst den Länderfilter zurücksetzen, sonst den Zugang aktualisieren.
    var emptyListAction: (title: String, run: () -> Void)? {
        if !settings.hiddenCountries.isEmpty {
            return ("Länderfilter zurücksetzen", { [self] in
                settings.hiddenCountries = []
                save([.settings])
            })
        }
        guard activeAccount != nil else { return nil }
        return ("Zugang aktualisieren", { [self] in Task { await refreshActiveAccount() } })
    }
}

// MARK: - Zurück auf oberster Ebene (tvOS)

private struct RootBackKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    /// Gesetzt, solange nicht „Start“ gewählt ist: Menü-Taste springt dann nach Start statt die App zu verlassen.
    var rootBack: (() -> Void)? {
        get { self[RootBackKey.self] }
        set { self[RootBackKey.self] = newValue }
    }
}

private struct RootBackModifier: ViewModifier {
    @Environment(\.rootBack) private var back
    @EnvironmentObject private var depth: NavDepth
    let key: String
    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .onExitCommand(perform: back)
            // Meldet, wann die Wurzel von einer (auch system-)gepushten Seite verdeckt ist.
            .background(CoverProbe(key: key, depth: depth))
        #else
        content
        #endif
    }
}

/// Zählt geöffnete Detailansichten: Solange eine offen ist, überlässt der Tab-Handler „Zurück“ dem System (eine Ebene zurück).
@MainActor
final class NavDepth: ObservableObject {
    @Published var count = 0
    /// Tab-Schlüssel, deren Wurzelansicht gerade von einer gepushten Seite verdeckt ist (z. B. Picker in Einstellungen).
    @Published var covered: Set<String> = []
}

#if os(tvOS)
private struct CoverProbe: UIViewControllerRepresentable {
    let key: String
    let depth: NavDepth
    final class Probe: UIViewController {
        var key = ""
        weak var depth: NavDepth?
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let k = key
            Task { @MainActor [weak depth] in depth?.covered.insert(k) }
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let k = key
            Task { @MainActor [weak depth] in depth?.covered.remove(k) }
        }
    }
    func makeUIViewController(context: Context) -> Probe {
        let p = Probe(); p.key = key; p.depth = depth; return p
    }
    func updateUIViewController(_ vc: Probe, context: Context) { vc.key = key; vc.depth = depth }
}
#endif

#if os(tvOS)
/// Entfernt die oberste gepushte Ansicht der sichtbaren Hierarchie – unabhängig davon, ob die Seite markiert ist.
enum SystemBack {
    @MainActor static func popTopmost() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let root = scenes.compactMap({ $0.keyWindow }).first?.rootViewController else { return false }
        var best: UINavigationController?
        func visit(_ vc: UIViewController) {
            if let nav = vc as? UINavigationController, nav.viewControllers.count > 1 { best = nav }
            if let presented = vc.presentedViewController { visit(presented) }
            if let tabs = vc as? UITabBarController {
                if let selected = tabs.selectedViewController { visit(selected) }
                return
            }
            vc.children.forEach(visit)
        }
        visit(root)
        guard let nav = best else { return false }
        nav.popViewController(animated: true)
        return true
    }
}
#endif

private struct DetailBackModifier: ViewModifier {
    @EnvironmentObject private var depth: NavDepth
    func body(content: Content) -> some View {
        content
            .onAppear { depth.count += 1 }
            .onDisappear { depth.count = max(0, depth.count - 1) }
    }
}

extension View {
    /// Auf jede per NavigationLink/navigationDestination geöffnete Ansicht setzen: Zurück = eine Ebene zurück.
    func detailBack() -> some View { modifier(DetailBackModifier()) }
    /// Auf die Wurzel jedes Tabs setzen (innerhalb des NavigationStack), nie auf Detailansichten.
    func rootBack(_ key: String) -> some View { modifier(RootBackModifier(key: key)) }
}

// MARK: - Lesbare Sheets (tvOS: Vollbild, deckender Hintergrund)

extension View {
    /// tvOS stellt `.sheet` als schmale, durchscheinende Glaskarte dar: Text wird unlesbar,
    /// Titel werden gekürzt ("Zugan…"). Auf tvOS deshalb Vollbild mit deckendem Hintergrund.
    func appSheet<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented) {
            content()
                .onAppear { AppLog.shared.log("Ansicht", "Fenster geöffnet: \(Content.self)") }
                .onDisappear { AppLog.shared.log("Ansicht", "Fenster geschlossen: \(Content.self)") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)   // sonst deckt der Hintergrund nur den Inhalt, und die Seite darunter scheint durch
                .background(BrandBackdrop())
                .toggleStyle(GuevenToggleStyle())
        }
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }

    func appSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(tvOS)
        fullScreenCover(item: item) { value in
            content(value)
                .onAppear { AppLog.shared.log("Ansicht", "Fenster geöffnet: \(Content.self)") }
                .onDisappear { AppLog.shared.log("Ansicht", "Fenster geschlossen: \(Content.self)") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BrandBackdrop())
                .toggleStyle(GuevenToggleStyle())
        }
        #else
        sheet(item: item, content: content)
        #endif
    }
}


/// Leere Liste: unterscheidet Laden, Ladefehler und „leer / nichts gefunden“ – nie eine Sackgasse.
struct ListEmptyView: View {
    @EnvironmentObject private var store: AppStore
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if store.isImporting {
            EmptyState(icon: "arrow.triangle.2.circlepath", title: "Wird geladen …", message: store.importMessage.isEmpty ? "Die Liste füllt sich, sobald der Import fertig ist." : store.importMessage)
        } else if let failure = store.loadFailure {
            EmptyState(icon: "exclamationmark.triangle", title: "Laden fehlgeschlagen", message: failure, actionTitle: "Erneut laden") {
                Task { await store.refreshActiveAccount() }
            }
        } else {
            EmptyState(icon: icon, title: title, message: message, actionTitle: actionTitle, action: action)
        }
    }
}


/// Lesbare Schriftgrößen für den Blick aus 3 m (tvOS: feste Punktgrößen) und der Zweittext-Ton auf den dunklen Aurora-Flächen.
extension Font {
    static var tvSmall: Font {
        #if os(tvOS)
        .system(size: 24)
        #else
        .caption
        #endif
    }
    static var tvTiny: Font {
        #if os(tvOS)
        .system(size: 22)
        #else
        .caption2
        #endif
    }
}

extension Color {
    static var dimText: Color {
        #if os(tvOS)
        Color.white.opacity(0.82)
        #else
        Color.secondary
        #endif
    }
}

/// Bewertungsring (Idee: MovieSwiftUI `PopularityBadge`, Apache-2.0; hier eigene Umsetzung): Farbe nach Wertung, Bogen füllt sich beim Erscheinen.
struct RatingRing: View {
    /// Wertung auf der Skala 0–10.
    let rating: Double
    @State private var shown = false

    private var score: Int { Int((min(max(rating, 0), 10) * 10).rounded()) }
    private var tint: Color {
        switch score {
        case ..<40: .red
        case ..<60: .orange
        case ..<75: .yellow
        default: .green
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 6).padding(3)
            Circle()
                .trim(from: 0, to: shown ? CGFloat(score) / 100 : 0)
                .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .padding(3)
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.8), value: shown)
            Text("\(score)%").font(.system(size: 28, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 12)
        }
        .frame(width: 92, height: 92)
        .fixedSize()
        .onAppear { shown = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bewertung \(score) Prozent")
    }
}

// MARK: - Liquid Glass (tvOS/iOS 26) mit Rückfall

extension View {
    /// Schwebende Bedienfläche über Video: Liquid Glass ab tvOS/iOS 26, davor das bisherige dunkle Panel.
    /// Nur für die Navigationsebene (Player-Leiste, Schnellwahl, Banner), nie für Inhalte wie Poster oder Listen.
    func liquidGlass(cornerRadius: CGFloat = Studio.radius) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius))
    }
}

private struct LiquidGlassModifier: ViewModifier {
    @Environment(\.visualQuality) private var quality
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if !quality.allowsRealtimeBlur {
            // Leistung: feste, leicht transparente Fläche statt Echtzeit-Blur (schont GPU neben dem Video).
            content
                .background(Cinema.Surface.overlay.opacity(0.94), in: shape)
                .specularEdge(in: shape, intensity: 0.7)
        } else {
            #if compiler(>=6.2)
            if #available(tvOS 26.0, iOS 26.0, *) {
                content
                    .background(Color.black.opacity(0.28), in: shape)  // Kontrast für weißen Text über hellem Bild
                    .glassEffect(.regular, in: shape)
                    .specularEdge(in: shape, intensity: 0.5)
            } else {
                content.background(Color.black.opacity(0.78), in: shape).specularEdge(in: shape, intensity: 0.5)
            }
            #else
            content.background(Color.black.opacity(0.78), in: shape).specularEdge(in: shape, intensity: 0.5)
            #endif
        }
    }
}

extension View {
    /// Schwebende Glasfläche (tvOS/iOS 26) für Bedienelemente. `solid` = volle weiße Fläche (Fokus, Hauptaktion) statt Glas.
    /// `dim` dunkelt die Fläche ab, damit weiße Schrift über hellen Postern lesbar bleibt; `lift` hellt sie leicht auf (gewählt).
    /// Davor: bisheriges Material mit Fläche.
    func glassSurface<S: Shape>(in shape: S, solid: Bool = false, dim: Double = 0.32, lift: Double = 0) -> some View {
        modifier(GlassSurfaceModifier(shape: shape, solid: solid, dim: dim, lift: lift))
    }
}

private struct GlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.visualQuality) private var quality
    let shape: S
    let solid: Bool
    let dim: Double
    let lift: Double

    @ViewBuilder
    func body(content: Content) -> some View {
        if solid {
            content.background(Color.white, in: shape)
        } else if !quality.allowsRealtimeBlur {
            content
                .background(Cinema.Surface.overlay.opacity(0.92), in: shape)
                .background(Color.white.opacity(lift), in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(tvOS 26.0, iOS 26.0, *) {
                content
                    .background(Color.black.opacity(dim), in: shape)
                    .background(Color.white.opacity(lift), in: shape)
                    .glassEffect(.regular, in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape).background(Color.white.opacity(lift > 0 ? 0.24 : 0.10), in: shape)
            }
            #else
            content.background(.ultraThinMaterial, in: shape).background(Color.white.opacity(lift > 0 ? 0.24 : 0.10), in: shape)
            #endif
        }
    }
}

/// A–Z-Hilfen für lange, alphabetisch sortierte Listen.
enum AZ {
    static func letter(of name: String) -> String {
        guard let first = name.folding(options: .diacriticInsensitive, locale: nil).uppercased().first(where: { !$0.isWhitespace && $0 != "\"" && $0 != "'" }),
              first.isLetter, first.isASCII else { return "#" }
        return String(first)
    }
    /// Vorkommende Anfangsbuchstaben in Reihenfolge der (bereits sortierten) Namen.
    static func letters(_ names: [String]) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for name in names {
            let l = letter(of: name)
            if seen.insert(l).inserted { out.append(l) }
        }
        return out
    }
}

#if os(tvOS)
/// Schmale Sprungleiste am rechten Rand (A–Z, #): OK springt zum ersten Eintrag mit diesem Buchstaben.
struct AZJumpBar: View {
    let letters: [String]
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(letters, id: \.self) { letter in
                    Button { onSelect(letter) } label: {
                        Text(letter).font(.system(size: 22, weight: .bold)).frame(width: 34, height: 28)
                    }
                    .buttonStyle(TVRowButtonStyle())
                }
            }
            .padding(.vertical, 8)
        }
        .frame(width: 64)
        .tvFocusSection()
    }
}
#endif


/// Platzhalter beim Laden: ruhige Fläche mit weichem Lichtband (nur Transform). Ohne Bewegung bei „Bewegung reduzieren“ und in „Leistung“.
struct SkeletonBlock: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality
    var cornerRadius: CGFloat = 14
    @State private var phase: CGFloat = -1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color.white.opacity(0.07))
            .overlay {
                if quality.allowsShimmer && !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(colors: [.clear, Color.white.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 0.6)
                            .offset(x: phase * proxy.size.width)
                    }
                    .clipShape(shape)
                }
            }
            .onAppear {
                guard quality.allowsShimmer, !reduceMotion else { return }
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { phase = 1.4 }
            }
            .accessibilityHidden(true)
    }
}

/// Karten-Platzhalter in der Form der späteren Poster-Karten (Filme, Serien).
struct SkeletonPosterGrid: View {
    var count = 12

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: PlatformLayout.posterWidth, maximum: PlatformLayout.posterWidth + 60), spacing: 36, alignment: .top)], spacing: 44) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBlock().aspectRatio(2.0 / 3.0, contentMode: .fit)
                    SkeletonBlock(cornerRadius: 6).frame(height: 22)
                    SkeletonBlock(cornerRadius: 6).frame(width: 90, height: 18)
                }
            }
        }
        .padding()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wird geladen")
    }
}

/// Zeilen-Platzhalter (Senderliste, Folgen).
struct SkeletonRows: View {
    var count = 8
    var rowHeight: CGFloat = 80

    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in SkeletonBlock().frame(height: rowHeight) }
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wird geladen")
    }
}


/// Beschreibung: eingeklappt 3 Zeilen, „Mehr lesen“ klappt sie auf (verdeckt den Bildschirm nicht mehr).
struct ExpandableText: View {
    let text: String
    var collapsedLines = 3
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.body)
                .foregroundStyle(Color.dimText)
                .lineLimit(expanded ? nil : collapsedLines)
            if text.count > 160 {
                Button { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } } label: {
                    Label(expanded ? "Weniger" : "Mehr lesen", systemImage: expanded ? "chevron.up" : "chevron.down")
                }
                #if os(tvOS)
                .buttonStyle(TVRowButtonStyle())
                .fixedSize()
                #else
                .buttonStyle(.bordered)
                #endif
            }
        }
    }
}


extension View {
    /// Hauptaktion der Detailseiten: tvOS weiße Glas-Pille, iOS wie bisher.
    func detailPrimaryButton(tint: Color) -> some View {
        #if os(tvOS)
        buttonStyle(GlassPillButtonStyle(prominent: true))
        #else
        buttonStyle(.borderedProminent).tint(tint).foregroundStyle(.black)
        #endif
    }

    /// Weitere Aktionen der Detailseiten: tvOS Glas-Pille, iOS bordered.
    func detailSecondaryButton() -> some View {
        #if os(tvOS)
        buttonStyle(GlassPillButtonStyle())
        #else
        buttonStyle(.bordered)
        #endif
    }
}


extension View {
    /// Einstellungs- und Eingabeformulare: auf tvOS Glas-Zeilen statt System-Plättchen.
    func glassForm() -> some View {
        #if os(tvOS)
        listRowBackground(
                RoundedRectangle(cornerRadius: Studio.radius, style: .continuous)
                    .fill(Brand.panel)
                    .overlay(RoundedRectangle(cornerRadius: Studio.radius, style: .continuous).strokeBorder(GlassStyle.stroke, lineWidth: 1))
            )
        #else
        self
        #endif
    }
}
