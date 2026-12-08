import SwiftUI
import os

/// Gemeinsame tvOS-Werte, damit Fokus-Stile nicht pro Datei auseinanderlaufen.
enum TV {
    enum Focus {
        /// Große Karten/Vorschau (Fokus sichtbar ohne Layout-Sprung: nur Transform, keine Größenänderung).
        static let cardScale: CGFloat = 1.04
        /// Listenzeilen.
        static let rowScale: CGFloat = 1.02
        /// Kapseln/Pillen (Tab-Leiste, Chips, Glas-Schaltflächen).
        static let pillScale: CGFloat = 1.07
    }

    enum Layout {
        /// Breite der Kategorie-Seitenleiste in Filme, Serien und Einstellungen (Live hat eine eigene, breitere Spalte).
        static let sidebarWidth: CGFloat = 448
    }
}

#if os(tvOS)
private struct SafeAreaLogger: ViewModifier {
    func body(content: Content) -> some View {
        content.background(GeometryReader { proxy in
            Color.clear.onAppear {
                let i = proxy.safeAreaInsets
                Logger(subsystem: "GuevenPlayer", category: "layout")
                    .info("safeAreaInsets top=\(i.top) leading=\(i.leading) bottom=\(i.bottom) trailing=\(i.trailing)")
            }
        })
    }
}

extension View {
    /// Einmaliges Protokoll der echten Safe-Area-Werte (Messung statt Annahme).
    func logSafeAreaOnce() -> some View { modifier(SafeAreaLogger()) }
}
#endif
