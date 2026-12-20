import SwiftUI
import UIKit

/// One assistant surface per editor scene, above the app's sheets and full-screen studios.
final class AssistantOverlayWindow: UIWindow {
    var touchRegions: [CGRect] = []
    weak var editorWindow: UIWindow?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if rootViewController?.presentedViewController != nil || touchRegions.contains(where: { $0.contains(point) }) {
            return super.hitTest(point, with: event)
        }
        return nil
    }

    func setChatOpen(_ open: Bool) {
        if open {
            if !isKeyWindow { makeKey() }
        } else if isKeyWindow {
            editorWindow?.makeKey()
        }
    }
}

struct AssistantOverlayInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {}

    static func dismantleUIView(_ uiView: Anchor, coordinator: ()) {
        uiView.uninstall()
    }

    final class Anchor: UIView {
        private var overlay: AssistantOverlayWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, let scene = window.windowScene else {
                uninstall()
                return
            }
            if let overlay, overlay.windowScene === scene {
                overlay.editorWindow = window
                return
            }
            uninstall()
            let overlay = AssistantOverlayWindow(windowScene: scene)
            overlay.editorWindow = window
            overlay.windowLevel = .normal + 1
            overlay.backgroundColor = .clear
            let host = UIHostingController(rootView: AssistantOverlay(
                onTouchRegions: { [weak overlay] in overlay?.touchRegions = $0 },
                onChatOpen: { [weak overlay] in overlay?.setChatOpen($0) }
            ))
            host.view.backgroundColor = .clear
            overlay.rootViewController = host
            overlay.isHidden = false
            self.overlay = overlay
        }

        func uninstall() {
            overlay?.setChatOpen(false)
            overlay?.isHidden = true
            overlay?.rootViewController = nil
            overlay = nil
        }
    }
}
