import SwiftUI

/// „LIVE“-Marke mit sanft atmendem Punkt (nur Scale/Opacity). Ruhig bei „Bewegung reduzieren“ und in „Leistung“.
struct LiveBadge: View {
    var font: Font = .caption.weight(.bold)
    var dotSize: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality
    @State private var breathing = false

    var body: some View {
        HStack(spacing: dotSize * 0.55) {
            Circle()
                .fill(Color(red: 1, green: 0.23, blue: 0.31))
                .frame(width: dotSize, height: dotSize)
                .scaleEffect(breathing ? 1.0 : 0.78)
                .opacity(breathing ? 1.0 : 0.65)
            Text("LIVE").font(font)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live")
        .onAppear {
            guard !reduceMotion, quality.allowsShimmer else { breathing = true; return }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathing = true }
        }
    }
}

private struct StaggerReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.visualQuality) private var quality
    let index: Int
    @State private var shown: Bool

    init(index: Int) {
        self.index = index
        // Nur die ersten 6 Elemente werden gestaffelt; spätere erscheinen sofort (kein Einblenden beim Durchscrollen).
        _shown = State(initialValue: index >= 6)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                guard !shown else { return }
                guard !reduceMotion, quality != .performance,
                      let spring = Motion.resolve(.smooth, quality: quality, reduceMotion: reduceMotion) else { shown = true; return }
                withAnimation(spring.delay(Motion.staggerDelay(index: index))) { shown = true }
            }
    }
}

extension View {
    /// Gestaffeltes Erscheinen (35 ms je Element, höchstens die ersten 6).
    func staggeredReveal(index: Int) -> some View { modifier(StaggerReveal(index: index)) }
}

extension View {
    /// Quelle eines Zoom-Übergangs (Karte → Detailseite), ab tvOS/iOS 18; davor normaler Wechsel.
    @ViewBuilder func zoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        if #available(tvOS 18.0, iOS 18.0, *) { matchedTransitionSource(id: id, in: namespace) } else { self }
    }

    /// Ziel des Zoom-Übergangs: die Detailseite wächst aus der angetippten Karte.
    @ViewBuilder func zoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        if #available(tvOS 18.0, iOS 18.0, *) { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }
}
