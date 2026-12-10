import MetalKit
import SwiftUI
import UIKit

nonisolated enum TabCloseEffect: String, CaseIterable, SettingValue {
    case off
    case blackHole = "black-hole"
    case glass = "shattered-glass"
    case slime = "dripping-slime"
    case crt = "crt-power-off"

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .blackHole: String(localized: "Black Hole")
        case .glass: String(localized: "Shattered Glass")
        case .slime: String(localized: "Dripping Slime")
        case .crt: String(localized: "CRT Power-Off")
        }
    }
}

extension TabModel {
    /// Called at the committed close, while the renderer still owns its last frame.
    func playCloseEffect() {
        guard isDisplayedInWindow, isSelectedInWindow else { return }
        tabsModel?.tabCloseEffectStage?.play(tab: self)
    }
}

struct TabCloseEffectOverlay: View {
    let tabsModel: TabsModel
    let isExposed: Bool
    @Setting(Settings.Shaders.tabCloseEffect) private var effect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if effect != .off, !reduceMotion, !isExposed, scenePhase == .active {
            Stage(tabsModel: tabsModel, effect: effect)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private struct Stage: UIViewRepresentable {
        let tabsModel: TabsModel
        let effect: TabCloseEffect

        func makeUIView(context: Context) -> TabCloseEffectStage {
            TabCloseEffectStage()
        }

        func updateUIView(_ view: TabCloseEffectStage, context: Context) {
            tabsModel.tabCloseEffectStage = view
            view.effect = effect
        }

        static func dismantleUIView(_ view: TabCloseEffectStage, coordinator: ()) {
            view.stop()
        }
    }
}

final class TabCloseEffectStage: UIView {
    var effect = TabCloseEffect.off {
        didSet {
            guard effect != oldValue, effect != .off else { return }
            // Prepare the selected programs before the first close. Frame
            // captures and render targets are still strictly per animation.
            let selected = effect
            Task { @MainActor [weak self] in
                guard self?.effect == selected else { return }
                TabCloseGPU.shared?.warm(selected)
            }
        }
    }
    private var player: TabCloseMetalView?
    private var closingID: UUID?

    func stop() {
        player?.stop()
        player?.removeFromSuperview()
        player = nil
        closingID = nil
    }

    func play(tab: TabModel) {
        guard closingID != tab.id, effect != .off, !UIAccessibility.isReduceMotionEnabled,
              !Ghostty.isSecureDrawProhibitedAtomic,
              let window, window.windowScene?.activationState == .foregroundActive,
              let host = (tab.focusedPane ?? tab.splitTree.first)?.enclosingSplitHost,
              host.window === window else { return }

        let frame = host.convert(host.bounds, to: self).intersection(bounds)
        guard frame.width >= 1, frame.height >= 1 else { return }
        stop()
        guard let source = snapshot(host: host, frame: frame, fill: tab.focusedTerminal?.paneBackgroundColor),
              let next = TabCloseMetalView(effect: effect, source: source) else { return }
        if effect == .blackHole || effect == .slime {
            // The hole lenses whatever is revealed behind it; thin slime refracts it.
            let outgoing = tab.id
            next.successorFrame = { [weak self, weak model = tab.tabsModel] in
                guard let self, !Ghostty.isSecureDrawProhibitedAtomic,
                      let tab = model?.selectedTab, tab.id != outgoing, tab.isDisplayedInWindow,
                      let host = (tab.focusedPane ?? tab.splitTree.first)?.enclosingSplitHost,
                      host.window === self.window else { return nil }
                return self.snapshot(host: host, frame: frame, fill: tab.focusedTerminal?.paneBackgroundColor)
            }
        }
        closingID = tab.id
        player = next
        next.frame = frame
        next.onFinish = { [weak self] in self?.stop() }
        addSubview(next)
    }

    private func snapshot(host: UIView, frame: CGRect, fill: UIColor?) -> CGImage? {
        // Draw only the split host so keyboard, chrome, and prior animations
        // cannot become part of the captured material.
        let crop = convert(frame, to: host)
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(traitCollection.displayScale, 2560 / max(frame.width, frame.height))
        format.preferredRange = .standard
        format.opaque = true
        var captured = false
        let image = UIGraphicsImageRenderer(size: crop.size, format: format).image { context in
            (fill ?? host.backgroundColor ?? .black).setFill()
            context.fill(CGRect(origin: .zero, size: crop.size))
            context.cgContext.translateBy(x: -crop.minX, y: -crop.minY)
            captured = host.drawHierarchy(in: host.bounds, afterScreenUpdates: false)
        }
        return captured ? image.cgImage : nil
    }
}
