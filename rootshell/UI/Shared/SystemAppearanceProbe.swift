import SwiftUI
import UIKit

/// Reports the window scene's interface style, which ignores the per-window
/// override the app applies and the themed sheet's forced color scheme.
struct SystemAppearanceProbe: UIViewRepresentable {
    @Binding var isDark: Bool

    static func currentSceneIsDark() -> Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .traitCollection.userInterfaceStyle == .dark
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        let binding = $isDark
        view.onChange = { dark in
            if binding.wrappedValue != dark { binding.wrappedValue = dark }
        }
    }

    final class ProbeView: UIView {
        var onChange: ((Bool) -> Void)?
        private weak var observedScene: UIWindowScene?
        private var registration: (any UITraitChangeRegistration)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let scene = window?.windowScene
            guard scene !== observedScene else { return }
            if let registration, let observedScene {
                observedScene.unregisterForTraitChanges(registration)
            }
            registration = nil
            observedScene = scene
            guard let scene else { return }
            registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.report(scene)
            }
            report(scene)
        }

        private func report(_ scene: UIWindowScene) {
            let style = scene.traitCollection.userInterfaceStyle
            guard style != .unspecified else { return }
            // Deferred: didMoveToWindow can run inside a SwiftUI update.
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(style == .dark)
            }
        }
    }
}
