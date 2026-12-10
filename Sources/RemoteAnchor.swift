/// Taste der Fernbedienung; plattformunabhängig, damit PlayerView auch im iOS-Ziel kompiliert.
enum RemoteKey { case select, left, right, up, down }

#if os(tvOS)
import SwiftUI
import UIKit

/// Fokussierbare UIKit-Fläche für den Vollbild-Livestream: empfängt OK und Pfeile direkt als UIPress,
/// unabhängig vom SwiftUI-Fokuszustand. Solange `active` gilt, holt ein Wächter den Fokus zurück, falls er verloren ging.
struct RemoteAnchor: UIViewRepresentable {
    var active: Bool
    var onKey: (RemoteKey) -> Void

    func makeUIView(context: Context) -> RemoteAnchorView {
        let view = RemoteAnchorView()
        view.onKey = onKey
        view.active = active
        return view
    }

    func updateUIView(_ view: RemoteAnchorView, context: Context) {
        view.onKey = onKey
        view.active = active
    }
}

final class RemoteAnchorView: UIView {
    var onKey: ((RemoteKey) -> Void)?
    var active = false {
        didSet {
            guard active != oldValue else { return }
            if active { requestFocus(); startWatchdog() } else { stopWatchdog() }
        }
    }
    private var watchdog: Timer?

    override var canBecomeFocused: Bool { active }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopWatchdog() } else if active { requestFocus(); startWatchdog() }
    }

    private func requestFocus() {
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
        }
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard self.active, self.window != nil else { return }
            if !self.isFocused { UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self) }
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            switch press.type {
            case .select: onKey?(.select)
            case .leftArrow: onKey?(.left)
            case .rightArrow: onKey?(.right)
            case .upArrow: onKey?(.up)
            case .downArrow: onKey?(.down)
            default: unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let handled: Set<UIPress.PressType> = [.select, .leftArrow, .rightArrow, .upArrow, .downArrow]
        let rest = presses.filter { !handled.contains($0.type) }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
}
#endif
