import RootshellEffects
import UIKit

extension PaneFocusEffect: SettingValue {}
extension PaneFocusMoment: SettingValue {}
extension PaneFocusStrength: SettingValue {}

extension PowerManager {
    /// Frame rate for effects that play once and end.
    var momentaryEffectFrameRate: Float { Float(coreFrameRange.max == 0 ? 120 : coreFrameRange.max) }
}

extension SplitTreeHostingView {
    /// Plays the chosen effect for a focus change between two panes on screen.
    /// True when it plays.
    func playFocusEffect(from old: SplitPaneView, to new: SplitPaneView) -> Bool {
        let touch = new.takeFocusTouch()
        let panes = { [weak self, weak old, weak new] () -> (PaneFocusPane, PaneFocusPane)? in
            guard let self, let old, let new, let from = self.focusEffectPane(old), let to = self.focusEffectPane(new) else { return nil }
            return (from, to)
        }
        return playFocusEffect(between: panes, touch: touch.map { new.convert($0, to: self) },
                               moment: SettingsStore.shared.value(Settings.Shaders.paneFocusMoment))
    }

    /// A swipe between zoomed panes replaces this view and takes the old pane
    /// off screen, so only the arriving one animates, once it has a frame.
    func playSwipeArrival() {
        guard isActiveTab, let pane = focusedPane, visibleFrame(of: pane) != nil,
              let direction = pane.takeSwipeArrival() else { return }
        guard SettingsStore.shared.value(Settings.Shaders.paneFocusMoment) != .losing else { return }
        let panes = { [weak self, weak pane] () -> (PaneFocusPane, PaneFocusPane)? in
            guard let self, let pane, let to = self.focusEffectPane(pane) else { return nil }
            let away = CGAffineTransform(translationX: -direction * (to.frame.width + PaneCardStyle.gap), y: 0)
            return (PaneFocusPane(frame: to.frame.applying(away), cornerRadius: to.cornerRadius,
                                  background: to.background, picture: nil), to)
        }
        let play = { [weak self, weak pane] in
            guard let self, self.isActiveTab, self.focusedPane === pane else { return }
            _ = self.playFocusEffect(between: panes, touch: nil, moment: .gaining)
        }
        // Never inside this layout pass.
        DispatchQueue.main.async {
            if let terminal = pane.asTerminal { terminal.notifyOnFirstFrame(play) } else { play() }
        }
    }

    /// The keyboard or its toolbar can come up with the focus and resize the panes.
    func followFocusEffect() {
        guard bounds != focusEffectBounds, let stage = focusEffectStage else { return }
        focusEffectBounds = bounds
        guard let (from, to) = focusEffectPanes?() else { return stage.dismissLight() }
        stage.follow(from: from.frame, to: to.frame, in: self)
    }

    private func playFocusEffect(between panes: @escaping () -> (PaneFocusPane, PaneFocusPane)?, touch: CGPoint?,
                                 moment: PaneFocusMoment) -> Bool {
        let store = SettingsStore.shared
        let effect = store.value(Settings.Shaders.paneFocusEffect)
        guard effect != .off, !UIAccessibility.isReduceMotionEnabled, holdsGenuineFocus,
              let (from, to) = panes() else { return false }
        focusEffectBounds = bounds
        focusEffectPanes = panes
        let stage = focusEffectStage ?? {
            let stage = PaneFocusStage(drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic })
            stage.place = { [weak self] in self?.placeFocusEffect($0, isRaised: $1) }
            focusEffectStage = stage
            return stage
        }()
        return stage.play(
            effect, moment: moment,
            strength: store.value(Settings.Shaders.paneFocusStrength),
            change: PaneFocusChange(from: from, to: to, touch: touch, tint: resolvedBorderColor()),
            in: self, maximumFrameRate: PowerManager.shared.momentaryEffectFrameRate)
    }

    private var holdsGenuineFocus: Bool {
        guard let window, window.windowScene?.activationState == .foregroundActive else { return false }
        #if targetEnvironment(macCatalyst)
        return window.isKeyWindow
        #else
        return traitCollection.activeAppearance == .active
        #endif
    }

    private func focusEffectPane(_ pane: SplitPaneView) -> PaneFocusPane? {
        guard let frame = visibleFrame(of: pane) else { return nil }
        let terminal = pane.asTerminal
        // A blank pane has no frame worth bending, and a gateway card covers a
        // shell that must not show through it.
        let picture = terminal.flatMap { $0.hasRenderedFirstFrame && !$0.coversGatewayShell ? $0.rendererLayer : nil }
        // A card with one pane in it lights up as a whole, title bar included.
        let layer = tree?.floatingLayer(containing: pane)
        let card = layer.flatMap { $0.node.leaves().count == 1 ? floatingLayerViews[$0.id] : nil }
        return PaneFocusPane(
            frame: card.map { $0.convert($0.bounds, to: self) } ?? frame,
            cornerRadius: roundsPanes ? PaneCardStyle.cornerRadius : 0,
            background: terminal?.paneBackgroundColor ?? .systemBackground, picture: picture,
            pictureFrame: frame, isRaised: layer != nil)
    }

    /// Tiled panes light up above their dividers but under the floating cards.
    private func placeFocusEffect(_ view: UIView, isRaised: Bool) {
        guard !isRaised, let floatingHost, floatingHost.superview === self else {
            return view.superview === self ? bringSubviewToFront(view) : addSubview(view)
        }
        // Reordering during layout asks for another one, so only when it is needed.
        if let index = subviews.firstIndex(of: view), index + 1 == subviews.firstIndex(of: floatingHost) { return }
        insertSubview(view, belowSubview: floatingHost)
    }
}
