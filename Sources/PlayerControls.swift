import Foundation
import AVKit
import AVFoundation
import SwiftUI
import Combine
import Network

final class PlayerLayerController: UIViewController {
    var player: AVPlayer? {
        didSet { playerLayer.player = player }
    }
    var onPictureInPictureController: ((AVPictureInPictureController?) -> Void)?
    #if os(iOS)
    private var pipController: AVPictureInPictureController?
    #endif
    var gravity: AVLayerVideoGravity = .resizeAspect {
        didSet { playerLayer.videoGravity = gravity }
    }
    private let playerLayer = AVPlayerLayer()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        playerLayer.videoGravity = gravity
        view.layer.addSublayer(playerLayer)
        #if os(iOS)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        }
        onPictureInPictureController?(pipController)
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer.frame = view.bounds
    }
}

struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer?
    var gravity: AVLayerVideoGravity = .resizeAspect
    var pipState: PictureInPictureState?

    func makeUIViewController(context: Context) -> PlayerLayerController {
        let controller = PlayerLayerController()
        controller.gravity = gravity
        controller.player = player
        controller.onPictureInPictureController = { pip in
            Task { @MainActor in
                #if os(iOS)
                self.pipState?.controller = pip
                #endif
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: PlayerLayerController, context: Context) {
        controller.player = player
        controller.gravity = gravity
    }
}


struct SystemPlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer?

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.player = player
    }
}

enum PlayerControlFocus: Hashable {
    case close, back15, playPause, forward15, nextEpisode, channelList, previous, record, audio, more, surface
}


#if os(tvOS)
final class TVTransportControl: UIButton {
    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({
            self.backgroundColor = self.isFocused ? UIColor.white.withAlphaComponent(0.95) : UIColor.white.withAlphaComponent(0.14)
            self.tintColor = self.isFocused ? .black : .white
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
        }, completion: nil)
    }
}

struct TVTransportButton: UIViewRepresentable {
    final class Coordinator: NSObject {
        var action: () -> Void = {}
        @objc func performAction() { action() }
    }

    let systemImage: String
    let label: String
    let size: CGFloat
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TVTransportControl {
        let button = TVTransportControl(type: .custom)
        button.addTarget(context.coordinator, action: #selector(Coordinator.performAction), for: .primaryActionTriggered)
        button.layer.cornerRadius = size / 2
        button.clipsToBounds = true
        button.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        button.tintColor = .white
        button.accessibilityLabel = label
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        update(button)
        return button
    }

    func updateUIView(_ uiView: TVTransportControl, context: Context) {
        context.coordinator.action = action
        uiView.accessibilityLabel = label
        update(uiView)
    }

    private func update(_ button: TVTransportControl) {
        let configuration = UIImage.SymbolConfiguration(pointSize: size * 0.43, weight: .bold)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: configuration), for: .normal)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: configuration), for: .focused)
    }
}
#endif

struct PlayerTransportButton: View {
    let systemImage: String
    let label: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        #if os(tvOS)
        TVTransportButton(systemImage: systemImage, label: label, size: size, action: action)
            .frame(width: size, height: size)
            .accessibilityLabel(label)
        #else
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.58, weight: .bold))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        #endif
    }
}

/// Textaktion in der unteren Leiste: ohne Rahmen, Fokus = helle Kapsel.
struct PlayerActionButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(.white.opacity(focused ? 0.28 : 0)))
            .scaleEffect(focused ? 1.08 : (configuration.isPressed ? 0.95 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Eigener Stil: kein tvOS-Standardkasten, Fokus = hell und größer.
struct PlayerToolButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(focused ? 1.18 : (configuration.isPressed ? 0.94 : 1))
            .shadow(color: .white.opacity(focused ? 0.45 : 0), radius: 14)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
