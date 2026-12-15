import XCTest

/// Gemeinsame Layout-Messung für Audit und Crawler: liest den Accessibility-Baum und meldet
/// überlappende beschriftete Blätter-Elemente (ÜBERLAPPT) sowie Elemente im 60-pt-Seitenrand (RANDBAND).
enum LayoutAuditKit {
    struct Leaf { let type: String; let label: String; let frame: CGRect }

    static func collect(_ s: XCUIElementSnapshot, into out: inout [Leaf]) {
        let kids = s.children
        let interesting: [XCUIElement.ElementType] = [.staticText, .button, .image, .textField, .searchField, .switch, .cell]
        if kids.isEmpty, interesting.contains(s.elementType), s.frame.width > 1, s.frame.height > 1 {
            let label = s.label.isEmpty ? s.title : s.label
            out.append(Leaf(type: "\(s.elementType.rawValue)", label: label, frame: s.frame))
        }
        for k in kids { collect(k, into: &out) }
    }

    /// Liefert Elementzahl, Befunde und eine Bildschirmsignatur (sichtbare Beschriftungen) für die Abdeckung.
    @MainActor
    static func measure(_ app: XCUIApplication) -> (elements: Int, findings: [String], signature: String)? {
        guard let snap = try? app.snapshot() else { return nil }
        let screen = snap.frame
        var leaves: [Leaf] = []
        collect(snap, into: &leaves)
        var findings: [String] = []
        let margin: CGFloat = 60
        for l in leaves where !l.label.isEmpty {
            let visibleX = l.frame.maxX > screen.minX && l.frame.minX < screen.maxX
            let visibleY = l.frame.maxY > screen.minY && l.frame.minY < screen.maxY
            guard visibleX, visibleY else { continue }
            if l.frame.minX < screen.minX + margin - 1 || l.frame.maxX > screen.maxX - margin + 1 {
                findings.append("RANDBAND    \"\(l.label.prefix(40))\" \(l.frame.integral)")
            }
        }
        // Nur, was den Bildschirm berührt: nicht realisierte Listenzeilen unterhalb liegen im Baum übereinander, sind aber unsichtbar.
        let onScreen = leaves.filter { $0.frame.maxX > screen.minX && $0.frame.minX < screen.maxX && $0.frame.maxY > screen.minY && $0.frame.minY < screen.maxY }
        let texts = onScreen.filter { !$0.label.isEmpty && ($0.type == "\(XCUIElement.ElementType.staticText.rawValue)" || $0.type == "\(XCUIElement.ElementType.button.rawValue)") }
        for i in 0..<texts.count {
            for j in (i + 1)..<texts.count {
                let a = texts[i], b = texts[j]
                // Suchleiste liegt bewusst mit Material-Hintergrund über scrollendem Inhalt (verdeckt, kein sichtbarer Konflikt).
                if a.label.hasSuffix("suchen") || b.label.hasSuffix("suchen") { continue }
                // Dasselbe Element zweimal im Baum (gleicher Text, nahezu gleicher Rahmen): kein Layoutfehler.
                if a.label == b.label, abs(a.frame.minX - b.frame.minX) < 8, abs(a.frame.minY - b.frame.minY) < 8,
                   abs(a.frame.width - b.frame.width) < 8, abs(a.frame.height - b.frame.height) < 8 { continue }
                // Konto-Menü: XCUI meldet den Initialbuchstaben des Avatars (Menu-Label) mit falschem y (≈ 120 statt ≈ 244 pt).
                // Der Screenshot zeigt die Kopfzeile weit unter der Tab-Leiste; ein einzelner Buchstabe gegen einen Tab ist kein Layoutfehler.
                if (a.label.count == 1) != (b.label.count == 1) { continue }
                // Toast (Meldung) liegt bewusst kurz über dem Inhalt am unteren Rand.
                let toast = ["Meldung schließen", "Zum Beenden nochmals Zurück drücken"]
                if toast.contains(where: { a.label.hasPrefix($0) || b.label.hasPrefix($0) }) { continue }
                // Player: Seitenpanel (Ton & Untertitel) liegt bewusst als Material über der Steuerleiste.
                let panel = ["English", "English CC", "Ton & Untertitel"]
                if panel.contains(a.label) || panel.contains(b.label) { continue }
                let inter = a.frame.intersection(b.frame)
                if inter.isNull || inter.isEmpty { continue }
                let smaller = min(a.frame.width * a.frame.height, b.frame.width * b.frame.height)
                if smaller > 0, inter.width * inter.height / smaller > 0.12, inter.width > 6, inter.height > 6 {
                    findings.append("ÜBERLAPPT   \"\(a.label.prefix(30))\" \(a.frame.integral)  ×  \"\(b.label.prefix(30))\" \(b.frame.integral)")
                }
            }
        }
        let visible = leaves.filter { !$0.label.isEmpty && $0.frame.maxX > 0 && $0.frame.minX < screen.maxX && $0.frame.maxY > 0 && $0.frame.minY < screen.maxY }
        let signature = visible.map(\.label).prefix(12).joined(separator: "|")
        return (leaves.count, findings, signature)
    }
}
