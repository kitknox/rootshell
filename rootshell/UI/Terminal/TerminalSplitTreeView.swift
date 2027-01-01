//
//  TerminalSplitTreeView.swift
//  rootshell
//
//  UIKit-backed renderer for terminal split trees
//

import SwiftUI
import UIKit
import Observation
import GhosttyKit
import GameController
import os
import RootshellEffects

struct TerminalSplitTreeView: UIViewRepresentable {
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.terminalTopSafeEdge) private var terminalTopSafeEdge
    @Environment(\.terminalKeyboardUnderlap) private var terminalKeyboardUnderlap
    @Environment(\.paneCardBackdrop) private var paneCardBackdrop
    @Environment(\.paneCardRimPalette) private var paneCardRimPalette
    @Environment(\.floatingPaneTheme) private var floatingPaneTheme
    @Environment(\.duoRailInsets) private var duoRailInsets
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let tree: SplitTree<SplitPaneView>
    let onResize: (SplitTree<SplitPaneView>.Node, Double) -> Void
    var onMove: ((SplitPaneView, SplitPaneView, PaneDropZone) -> Void)?
    var tabMove: PaneTabMove?
    var onZoom: ((SplitPaneView) -> Void)?
    var onFocusPane: ((SplitPaneView) -> Bool)?
    var allowsPaneRearrangement: Bool = true
    /// Whether this tab is the visible one. Only the active tab drives the tmux
    /// client size.
    var isActive: Bool = true
    let focusedPane: SplitPaneView?
    /// Whether this rendered tab is eligible for terminal background effects.
    /// Propagated to terminal leaves so their home-indicator inset follows the
    /// same policy as MainView's shared effect and ocean layout layers.
    var terminalEffectsEnabled: Bool = true
    /// True when the visible focused terminal presents OSC 9;4 progress on the
    /// integrated tab edge instead of as a duplicate straight pane-local bar.
    var routesFocusedProgressToIntegratedEdge: Bool = false
    /// Pane-local progress bars hug the edge facing the visible tab strip.
    var progressBarPosition: TabBarPosition = .top
    /// Set while Integrated tabs join the cards; the top rim opens under the tab.
    var integratedTabJoin: IntegratedTabJoin?
    /// An app-tab swipe is sliding this tab.
    var tracksSwipe = false
    /// Receives pane backgrounds while Text Above Effect is active.
    var paneUnderlay: PaneUnderlayModel?
    /// Receives this tab's top-row pane backgrounds for the Integrated tab.
    var integratedTabSurface: IntegratedTabSurface?
    /// Receives this tab's split gaps for the window-wide effect's clip.
    var paneCardGaps: PaneCardGaps?
    var tabID: UUID?

    func makeUIView(context: Context) -> SplitTreeHostingView {
        SplitTreeHostingView()
    }

    func updateUIView(_ uiView: SplitTreeHostingView, context: Context) {
        uiView.dividerColor = PaneCardStyle.isEnabled ? .clear : UIColor.separator
        uiView.highlightColor = uiView.tintColor ?? UIColor.systemBlue
        uiView.cardBackdropColor = paneCardBackdrop.map { UIColor($0) }
        uiView.cardRimPalette = paneCardRimPalette ?? .fallback
        uiView.floatingTheme = floatingPaneTheme
        uiView.floatingRailInsets = duoRailInsets
        uiView.cardRimIncreasedContrast = colorSchemeContrast == .increased
        uiView.integratedTabJoin = integratedTabJoin
        uiView.surfaceTabID = tabID
        uiView.integratedTabSurface = integratedTabSurface
        uiView.paneCardGaps = paneCardGaps
        uiView.tracksSwipe = tracksSwipe
            && (integratedTabJoin != nil || integratedTabSurface != nil || paneCardGaps != nil)
        uiView.onResize = onResize
        uiView.onMove = onMove
        uiView.tabMove = tabMove
        uiView.onZoom = onZoom
        uiView.onFocusPane = onFocusPane
        uiView.allowsPaneRearrangement = allowsPaneRearrangement
        let animateFocus = uiView.isActiveTab && isActive && !tracksSwipe
        uiView.isActiveTab = isActive
        uiView.terminalEffectsEnabled = terminalEffectsEnabled
        uiView.reservesTerminalBottomSafeArea = !duoLayout.extendsTerminalToVerticalEdges
        uiView.terminalTopSafeEdge = terminalTopSafeEdge
        uiView.terminalKeyboardUnderlap = terminalKeyboardUnderlap
        uiView.routesFocusedProgressToIntegratedEdge = routesFocusedProgressToIntegratedEdge
        uiView.progressBarPosition = progressBarPosition
        uiView.paneUnderlay = paneUnderlay
        uiView.update(tree: tree, focusedPane: focusedPane, animateFocus: animateFocus)
    }

    static func dismantleUIView(_ uiView: SplitTreeHostingView, coordinator: ()) {
        uiView.detachAllPanes()
        uiView.integratedTabJoin = nil
        uiView.tracksSwipe = false
        uiView.integratedTabSurface = nil
        uiView.paneCardGaps = nil
    }
}

private extension SplitTree where ViewType == SplitPaneView {
    /// Focusing a floating group can bring it forward without moving a pane.
    func hasSamePaneGeometry(as other: Self) -> Bool {
        root == other.root && zoomed == other.zoomed && minimized == other.minimized
            && floating.sorted { $0.id < $1.id } == other.floating.sorted { $0.id < $1.id }
    }
}

// MARK: - Hosting View

final class SplitTreeHostingView: UIView, IntegratedTabJoinObserver {
    var dividerColor: UIColor = .separator {
        didSet {
            // Assigned on every updateUIView; an unguarded relayout defeats update(tree:)'s guard.
            guard oldValue != dividerColor else { return }
            setNeedsLayout()
        }
    }

    var highlightColor: UIColor = .systemBlue {
        didSet {
            guard oldValue != highlightColor else { return }
            updateFocusAppearance()
        }
    }

    /// Rounded Panes backdrop (Catalyst), painted only around the pane cards so
    /// it never stacks beneath a translucent terminal.
    var cardBackdropColor: UIColor? {
        didSet {
            guard oldValue != cardBackdropColor else { return }
            setNeedsLayout()
        }
    }
    private var cardBackdropView: CardBackdropView?

    var paneUnderlay: PaneUnderlayModel? {
        didSet {
            guard oldValue !== paneUnderlay else { return }
            pushPaneUnderlay()
        }
    }

    var surfaceTabID: UUID? {
        didSet {
            if let surfaceTabID, surfaceTabID != oldValue {
                Self.hostsByTab.setObject(self, forKey: surfaceTabID as NSUUID)
            }
        }
    }
    /// Each tab's host, for pictures of a tab whose every pane is minimized.
    static let hostsByTab = NSMapTable<NSUUID, SplitTreeHostingView>.strongToWeakObjects()
    var integratedTabSurface: IntegratedTabSurface? {
        didSet {
            guard oldValue !== integratedTabSurface else { return }
            if let surfaceTabID { oldValue?.update(nil, for: surfaceTabID, from: self) }
            pushIntegratedTabSurface()
        }
    }

    var paneCardGaps: PaneCardGaps? {
        didSet {
            guard oldValue !== paneCardGaps else { return }
            if let surfaceTabID { oldValue?.update(nil, for: surfaceTabID, from: self) }
            pushPaneCardGaps()
        }
    }

    /// Rounded Panes rim colors, from the tab's terminal surface.
    var cardRimPalette: IntegratedTabEdgePalette = .fallback {
        didSet {
            guard oldValue != cardRimPalette else { return }
            updateCardDepth()
        }
    }
    var cardRimIncreasedContrast = false {
        didSet {
            guard oldValue != cardRimIncreasedContrast else { return }
            updateCardDepth()
        }
    }
    var integratedTabJoin: IntegratedTabJoin? {
        didSet {
            guard oldValue !== integratedTabJoin else { return }
            oldValue?.removeObserver(self)
            integratedTabJoin?.addObserver(self)
            updateCardDepth()
        }
    }
    private var cardRimView: CardRimView?
    /// Set while an app-tab swipe slides this tab. The joined tab stays put,
    /// so the rim's opening follows the card's on-screen position each frame.
    var tracksSwipe = false {
        didSet {
            guard oldValue != tracksSwipe else { return }
            swipeDisplayLink?.invalidate()
            swipeDisplayLink = nil
            if tracksSwipe {
                let link = CADisplayLink(target: self, selector: #selector(swipeFrame))
                link.add(to: .main, forMode: .common)
                swipeDisplayLink = link
            } else {
                updateCardDepth()
                pushIntegratedTabSurface()
                pushPaneCardGaps()
            }
        }
    }
    private var swipeDisplayLink: CADisplayLink?

    var minSplitSize: CGFloat = 100
    var onResize: ((SplitTree<SplitPaneView>.Node, Double) -> Void)?
    var onMove: ((SplitPaneView, SplitPaneView, PaneDropZone) -> Void)?
    var tabMove: PaneTabMove?
    /// Zooms a pane of the layout, or ends the zoom.
    var onZoom: ((SplitPaneView) -> Void)?
    /// Moves the focus, and the zoom if there is one, to a swipe's pane.
    /// False when the move can't be made now.
    var onFocusPane: ((SplitPaneView) -> Bool)?
    var allowsPaneRearrangement = true
    private(set) lazy var paneRearrangement = SplitPaneRearrangementController(host: self)
    private(set) lazy var paneSwipe = PaneSwipeController(host: self)
    /// A pane swipe is drawing the focus border, on its way between panes.
    var focusBorderIsSliding = false {
        didSet { if oldValue != focusBorderIsSliding { updateFocusAppearance() } }
    }
    private var paneZoomPicker: PaneZoomPickerView?
    private var paneZoomPickerPanes: [Ghostty.TerminalView] = []
    private var paneSwapSourceViewID: UUID?
    private var sceneDeactivationObserver: NSObjectProtocol?
    private var roundedPanesObserver: NSObjectProtocol?
    private(set) var roundsPanes = PaneCardStyle.isEnabled
    private var paneZoomPresentationGeneration = 0

    private var windowCanPresentPaneZoomPicker: Bool {
        guard let window, window.windowScene?.activationState == .foregroundActive else { return false }
        #if targetEnvironment(macCatalyst)
        return window.isKeyWindow
        #else
        // Match TerminalView.windowGenuineFocusSignal. iPad menu tracking
        // and multi-window focus do not reliably set UIWindow.isKeyWindow.
        return traitCollection.activeAppearance == .active
        #endif
    }

    var canChoosePaneToZoom: Bool {
        guard isActiveTab, let panes = tree?.terminalLeaves, panes.count > 1,
              focusedPane?.asTerminal != nil else { return false }
        return Self.paneZoomRequest(for: panes) != nil
    }

    var canChoosePaneToSwap: Bool {
        guard isActiveTab, let panes = tree?.terminalLeaves, panes.count > 1,
              focusedPane?.asTerminal != nil else { return false }
        return paneSwapRequest(for: panes) != nil
    }

    var isZoomed: Bool { tree?.zoomed != nil }

    /// Whether `pane`, in the layout, can fill the tab. Zoom belongs to a
    /// server where one owns the layout, and only its terminals can ask.
    func canZoom(_ pane: SplitPaneView) -> Bool {
        guard isActiveTab, onZoom != nil, let tree, tree.isSplit, tree.root?.contains(pane) == true else { return false }
        if let terminal = pane.asTerminal { return !terminal.isHerdrCorePane }
        return !tree.terminalLeaves.contains { $0.isMultiplexerPane || $0.isHerdrCorePane || $0.isRexPane }
    }

    /// A touch moved focus to `pane`: its handle shows for a moment.
    func revealPaneHandle(for pane: SplitPaneView) {
        paneRearrangement.revealTouchHandle(for: pane)
    }

    private func canChoosePane(for action: PaneZoomPickerView.Action) -> Bool {
        switch action {
        case .zoom: return canChoosePaneToZoom
        case .swap: return canChoosePaneToSwap
        }
    }

    /// Swapping is for tmux and Rex. Capture both server IDs and the original
    /// source view so a delayed selection cannot swap a newly focused pane.
    private func paneSwapRequest(for panes: [Ghostty.TerminalView]) -> ((UUID) -> Void)? {
        if let source = focusedPane?.asTerminal, panes.contains(where: { $0 === source }),
           let from = source.rexPaneBinding, let (controller, bindings) = Self.rexPaneBindings(for: panes) {
            return { [weak controller, weak source, weak self] viewID in
                guard let self, let source, self.focusedPane === source, let target = bindings[viewID] else { return }
                controller?.requestSwap(from, with: target)
            }
        }
        guard let source = focusedPane?.asTerminal, panes.contains(where: { $0 === source }),
              let binding = source.tmuxPaneBinding,
              let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
              controller.isActive, panes.allSatisfy({
                  $0.tmuxPaneBinding?.parentUUID == binding.parentUUID &&
                  $0.tmuxPaneBinding?.windowId == binding.windowId
              }) else { return nil }
        let ids = Dictionary(firstWins: panes.compactMap { pane in
            pane.tmuxPaneBinding.map { (pane.uuid, $0.paneId) }
        })
        return { [weak controller, weak source, weak self] viewID in
            guard let self, let source, self.focusedPane === source,
                  let targetID = ids[viewID], targetID != binding.paneId else { return }
            controller?.requestSwapPane(windowID: binding.windowId, sourcePaneID: binding.paneId,
                                        targetPaneID: targetID, expectedPaneIDs: Set(ids.values))
        }
    }

    /// Panes a pane swipe steps through, in keyboard order.
    var swipeablePanes: [SplitPaneView] {
        guard let tree else { return [] }
        // A server's zoom only moves between its own terminals.
        return tree.holdsServerZoom ? tree.shownServerTerminals : tree.shownLeaves
    }

    /// Where the focus border sits while `pane` has the focus, in this view.
    /// nil when it draws none.
    func focusBorderFrame(for pane: SplitPaneView) -> CGRect? {
        guard SettingsStore.shared.value(Settings.Window.splitFocusBorderStyle) != .none else { return nil }
        if let layer = tree?.floatingLayer(containing: pane) {
            return layer.fillsWindow ? nil : mirroredFloatingGroup(id: layer.id)?.contentFrame
        }
        let identifier = ObjectIdentifier(pane)
        guard borderEligibility[identifier] == true, let container = attachedContainers[identifier],
              container.superview === self, !container.isHidden, !pane.isDetachedForFullScreen else { return nil }
        return decoratedFrame(container)
    }

    /// Where `pane` sits in this view while it is on screen, border or not.
    func visibleFrame(of pane: SplitPaneView) -> CGRect? {
        guard !pane.isDetachedForFullScreen else { return nil }
        if let layer = tree?.floatingLayer(containing: pane) {
            guard !layer.fillsWindow else { return nil }
            let frame = mirroredFloatingPaneFrame(for: pane)
            return frame.isEmpty ? nil : frame
        }
        guard let container = attachedContainers[ObjectIdentifier(pane)],
              container.superview === self, !container.isHidden else { return nil }
        return decoratedFrame(container)
    }

    /// Capture server IDs separately from the view IDs used by the picker.
    /// herdr can rebind an existing terminal view when a pane moves.
    /// nil unless every pane belongs to one server window. The request says
    /// whether its controller took it.
    static func paneZoomRequest(for panes: [Ghostty.TerminalView]) -> ((UUID) -> Bool)? {
        if let binding = panes.first?.tmuxPaneBinding,
           let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
           controller.isActive,
           panes.allSatisfy({
               $0.tmuxPaneBinding?.parentUUID == binding.parentUUID &&
               $0.tmuxPaneBinding?.windowId == binding.windowId
           }) {
            let ids = Dictionary(firstWins: panes.compactMap { pane in
                pane.tmuxPaneBinding.map { (pane.uuid, $0.paneId) }
            })
            return { [weak controller] viewID in
                guard let controller, let paneID = ids[viewID] else { return false }
                return controller.requestZoomPane(windowID: binding.windowId, paneID: paneID,
                                                  expectedPaneIDs: Set(ids.values))
            }
        }
        if let binding = panes.first?.herdrPaneBinding,
           let controller = HerdrController.controller(forGateway: binding.gatewayUUID),
           controller.canZoomPane(tabID: binding.tabId),
           panes.allSatisfy({
               $0.herdrPaneBinding?.gatewayUUID == binding.gatewayUUID &&
               $0.herdrPaneBinding?.tabId == binding.tabId
           }) {
            let bindings = Dictionary(firstWins: panes.compactMap { pane in
                pane.herdrPaneBinding.map { (pane.uuid, $0) }
            })
            return { [weak controller] viewID in
                guard let controller, let selected = bindings[viewID] else { return false }
                return controller.requestZoomPane(binding: selected,
                                                  expectedPaneIDs: Set(bindings.values.map(\.paneId)))
            }
        }
        if let (controller, bindings) = rexPaneBindings(for: panes) {
            return { [weak controller] viewID in
                guard let controller, let selected = bindings[viewID] else { return false }
                return controller.requestZoom(selected, zoom: true)
            }
        }
        return nil
    }

    /// The blocks behind `panes` when they all belong to one Rex session
    /// whose connection is up.
    private static func rexPaneBindings(
        for panes: [Ghostty.TerminalView]
    ) -> (RexController, [UUID: Ghostty.TerminalView.RexPaneBinding])? {
        guard let binding = panes.first?.rexPaneBinding,
              let controller = RexController.controller(forGateway: binding.gatewayUUID), controller.isActive,
              panes.allSatisfy({
                  $0.rexPaneBinding?.gatewayUUID == binding.gatewayUUID &&
                  $0.rexPaneBinding?.sessionID == binding.sessionID
              }) else { return nil }
        return (controller, Dictionary(firstWins: panes.compactMap { pane in
            pane.rexPaneBinding.map { (pane.uuid, $0) }
        }))
    }

    func showPaneZoomPicker() {
        showPanePicker(action: .zoom)
    }

    func showPaneSwapPicker() {
        showPanePicker(action: .swap)
    }

    private func showPanePicker(action: PaneZoomPickerView.Action) {
        // The menu rail and UIKeyCommand can both deliver the same shortcut.
        // Repeated presentation is idempotent; the picker handles cancellation.
        guard paneZoomPicker == nil else { return }
        paneZoomPresentationGeneration &+= 1
        let generation = paneZoomPresentationGeneration
        let keyboard = GCKeyboard.coalesced?.keyboardInput
        let openingButtons = (4...231).compactMap { usage in
            keyboard?.button(forKeyCode: GCKeyCode(rawValue: usage))
        }.filter(\.isPressed)
        // Menu tracking owns the responder handoff until its action returns.
        // Resolve eligibility again after it has returned to the terminal scene.
        DispatchQueue.main.async { [weak self] in
            self?.presentPaneZoomPickerAfterKeyRelease(generation: generation,
                                                       keyboard: keyboard, buttons: openingButtons, action: action)
        }
    }

    private func presentPaneZoomPickerAfterKeyRelease(generation: Int, keyboard: GCKeyboardInput?,
                                                       buttons: [GCControllerButtonInput], action: PaneZoomPickerView.Action) {
        guard paneZoomPresentationGeneration == generation, isActiveTab, window != nil else { return }
        if let keyboard, GCKeyboard.coalesced?.keyboardInput === keyboard, buttons.contains(where: \.isPressed) {
            // Do not hand a still-held opening chord (including Option's text
            // delivery) to a view whose non-digit input intentionally cancels.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                self?.presentPaneZoomPickerAfterKeyRelease(generation: generation, keyboard: keyboard, buttons: buttons, action: action)
            }
            return
        }
        presentPanePicker(action: action)
    }

    private func presentPanePicker(action: PaneZoomPickerView.Action) {
        guard paneZoomPicker == nil, canChoosePane(for: action), windowCanPresentPaneZoomPicker,
              let panes = tree?.terminalLeaves
        else { return }
        let request: ((UUID) -> Void)?
        let source: Ghostty.TerminalView?
        switch action {
        case .zoom:
            request = Self.paneZoomRequest(for: panes).map { zoom in { _ = zoom($0) } }
            source = nil
        case .swap:
            request = paneSwapRequest(for: panes)
            source = focusedPane?.asTerminal
        }
        guard let request,
              let selection = PaneZoomSelection(paneIDs: panes.map(\.uuid), excludingPaneID: source?.uuid)
        else { return }
        let candidates = panes.filter { $0 !== source }
        cancelPaneDrag()
        let picker = PaneZoomPickerView(selection: selection,
                                          titles: candidates.map { $0.presentation.title },
                                          preview: tree?.zoomed != nil,
                                          shortcuts: KeybindManager.shared.activeBindings.compactMap { $0.sequence.first },
                                          action: action, sourceTitle: source?.presentation.title)
        // Keep every pane in the keyboard-ownership group, including the
        // unnumbered source; it must not reclaim focus while picking a target.
        paneZoomPickerPanes = panes
        paneSwapSourceViewID = source?.uuid
        paneZoomPicker = picker
        MenuShortcutState.shared.beginRecordingCapture()
        KeyboardTracker.shared.beginOverlayKeyboardPreservation(owner: self, window: window)
        for pane in panes { pane.captureKeyboardForPaneZoom(owner: self) }
        focusRestorationGeneration &+= 1
        picker.onFinish = { [weak self, weak picker] paneID in
            guard let self, self.paneZoomPicker === picker else { return }
            let restoreFocus = picker?.isFirstResponder == true
            self.dismissPaneZoomPicker(restoreFocus: restoreFocus)
            guard let paneID, self.canChoosePane(for: action) else { return }
            request(paneID)
        }
        addSubview(picker)
        layoutPaneZoomPicker()
        acquirePaneZoomPickerFocus(picker)
        UIAccessibility.post(notification: .screenChanged, argument: picker)
    }

    private func acquirePaneZoomPickerFocus(_ picker: PaneZoomPickerView, attempt: Int = 0) {
        guard paneZoomPicker === picker else { return }
        guard canChoosePane(for: picker.action), windowCanPresentPaneZoomPicker else {
            dismissPaneZoomPicker(restoreFocus: false)
            return
        }
        if picker.isFirstResponder || picker.becomeFirstResponder() { return }
        guard attempt < 4 else { dismissPaneZoomPicker(); return }
        // UIKit can refuse focus while the menu's input session is closing.
        // The pane gates stay raised until this handoff succeeds or cancels.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak picker] in
            guard let self, let picker else { return }
            self.acquirePaneZoomPickerFocus(picker, attempt: attempt + 1)
        }
    }

    private func dismissPaneZoomPicker(restoreFocus: Bool = true) {
        paneZoomPresentationGeneration &+= 1
        guard let picker = paneZoomPicker else { return }
        paneZoomPicker = nil
        let panes = paneZoomPickerPanes
        paneZoomPickerPanes = []
        paneSwapSourceViewID = nil
        picker.onFinish = nil
        picker.removeFromSuperview()
        DispatchQueue.main.async { MenuShortcutState.shared.endRecordingCapture() }
        for pane in panes {
            pane.releaseKeyboardForPaneZoom(owner: self,
                restoreFocus: restoreFocus && isActiveTab && windowCanPresentPaneZoomPicker)
        }
        KeyboardTracker.shared.endOverlayKeyboardPreservation(owner: self)
    }

    private func layoutPaneZoomPicker() {
        guard let picker = paneZoomPicker, let root = nestedServerRoot ?? tree?.root else { return }
        picker.frame = bounds
        let layoutBounds = tmuxDeadMargin() ?? herdrSnapRect() ?? serverBounds
        let frames = paneZoomPickerPanes.compactMap {
            // The zoomed herdr pane's live grid fills the whole tab. Applying
            // it to the preview would cover the hidden panes' number targets.
            slotFrame(for: $0, node: root, in: layoutBounds, layoutBounds: layoutBounds,
                      usePaneGrid: tree?.zoomed == nil,
                      projection: tree?.zoomed == nil ? herdrViewingLayout(for: root) : nil)
        }
        guard frames.count == paneZoomPickerPanes.count else {
            dismissPaneZoomPicker()
            return
        }
        let sourceIndex = paneZoomPickerPanes.firstIndex { $0.uuid == paneSwapSourceViewID }
        let targetFrames = frames.enumerated().compactMap { index, frame in
            index == sourceIndex ? nil : frame
        }
        picker.arrange(in: targetFrames, sourceFrame: sourceIndex.map { frames[$0] })
        bringSubviewToFront(picker)
    }

    @discardableResult
    func cancelPaneDrag() -> Bool { paneRearrangement.cancelDrag() }

    override var keyCommands: [UIKeyCommand]? {
        guard paneRearrangement.isDragging else { return super.keyCommands }
        let cancel = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelPaneDragCommand))
        cancel.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [cancel]
    }

    @objc private func cancelPaneDragCommand(_ command: UIKeyCommand) { cancelPaneDrag() }

    /// Whether this hosting view is rendering the currently-visible tab. Only the
    /// active tab drives the tmux client size (background tabs share the same
    /// gateway and bounds, so letting them push too would be redundant churn).
    var isActiveTab: Bool = false {
        didSet {
            guard isActiveTab != oldValue else { return }
            if !isActiveTab {
                dismissPaneZoomPicker(restoreFocus: false)
                paneSwipe.finish()
                focusEffectStage?.stop()
            }
            refreshProgressBarRouting()
            if isActiveTab {
                pushTmuxClientSizeIfNeeded()
            }
        }
    }
    var terminalEffectsEnabled: Bool = true {
        didSet {
            guard terminalEffectsEnabled != oldValue else { return }
            updateTerminalEffectsEligibility()
        }
    }
    var reservesTerminalBottomSafeArea = true {
        didSet {
            guard reservesTerminalBottomSafeArea != oldValue else { return }
            updateTerminalEffectsEligibility()
        }
    }
    var terminalTopSafeEdge: CGFloat = 0 {
        didSet {
            guard terminalTopSafeEdge != oldValue else { return }
            updateTerminalEffectsEligibility()
        }
    }
    /// How far panes on the bottom row draw below this view, under a glass
    /// toolbar and the keyboard. Their grids stay above it.
    var terminalKeyboardUnderlap: CGFloat = 0 {
        didSet {
            guard terminalKeyboardUnderlap != oldValue else { return }
            setNeedsLayout()
        }
    }
    /// A herdr pane overflowed its slot once, so panes are clipped to this view
    /// from then on, except below its bottom edge while panes draw under the
    /// toolbar and keyboard.
    private var clipsPaneOverflow = false {
        didSet { if clipsPaneOverflow != oldValue { applyOverflowClip() } }
    }
    private lazy var overflowMask: CALayer = {
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        return mask
    }()
    var routesFocusedProgressToIntegratedEdge: Bool = false {
        didSet {
            guard routesFocusedProgressToIntegratedEdge != oldValue else { return }
            refreshProgressBarRouting()
        }
    }
    var progressBarPosition: TabBarPosition = .top {
        didSet {
            guard progressBarPosition != oldValue else { return }
            refreshProgressBarRouting()
        }
    }
    /// Visible divider thickness in points. Static so the tmux reconcile
    /// (TmuxController) can use the same value when deriving split ratios.
    /// Rounded panes widen it to the card gap.
    static var dividerVisibleThickness: CGFloat { PaneCardStyle.isEnabled ? PaneCardStyle.gap : 2 }
    private let dividerTouchThickness: CGFloat = 24
    private(set) var tree: SplitTree<SplitPaneView>?
    /// When a client browser splits the viewport, only the remaining area
    /// participates in server sizing, grid snapping and dead margins.
    private var nestedServerRoot: SplitTree<SplitPaneView>.Node?
    private var serverFrame: CGRect?
    var serverBounds: CGRect { serverFrame ?? bounds }
    private var layoutRoot: SplitTree<SplitPaneView>.Node? {
        tree?.zoomed ?? nestedServerRoot ?? tree?.root
    }
    private(set) var focusedPane: SplitPaneView?
    private let cursorTransition = PaneCursorTransition()
    var focusEffectStage: PaneFocusStage?
    var focusEffectBounds = CGRect.zero
    /// The panes the last focus effect played between, where they are now.
    var focusEffectPanes: (() -> (PaneFocusPane, PaneFocusPane)?)?
    /// Floating panes: one chrome view per group, their panes' containers,
    /// and where a group the user is dragging sits until the server agrees.
    var floatingHost: FloatingPaneHostView?
    var floatingLayerViews: [String: FloatingPaneLayerView] = [:]
    var floatingContainers: [ObjectIdentifier: UIView] = [:]
    var floatingTaskbar: FloatingTaskbarView?
    /// Duo Wide View widens the layout under the rail; floating cards and
    /// capsules stay inside these physical insets.
    var floatingRailInsets: UIEdgeInsets = .zero {
        didSet { if oldValue != floatingRailInsets { setNeedsLayout() } }
    }
    /// The tab bar's look, which the cards' headers wear.
    var floatingTheme = FloatingPaneTheme.fallback {
        didSet { if oldValue != floatingTheme { refreshFloatingCards() } }
    }
    /// The server added, removed or minimized a group since the last layout.
    var floatingTransitionPending = false
    private var hasCompletedHerdrLayout = false
    private let herdrMetricsRefresh = HerdrLayoutRefresh()
    private var needsFocusRestoration = false
    private var focusRestorationGeneration: UInt64 = 0

    private var dividerViews: [SplitDividerHandleView] = []
    private var dividerReuseIndex: Int = 0
    /// Capture the starting coordinates even if a layout pass reconfigures a
    /// handle during the gesture. Projected drags never rewrite the split tree.
    private var dividerDrags: [ObjectIdentifier: HerdrGeometry.DividerDrag] = [:]

    private var borderEligibility: [ObjectIdentifier: Bool] = [:]

    // Map of pane → its attached container: a TerminalScrollView wrapper for
    // terminals, the pane view itself for non-terminal panes.
    private var attachedContainers: [ObjectIdentifier: UIView] = [:]

    // Observer for layout invalidation notifications
    private var layoutInvalidationObserver: NSObjectProtocol?
    private var overlayPreservationEndedObserver: NSObjectProtocol?
    private var keyboardSettleObserver: NSObjectProtocol?
    private var paneBackgroundObserver: NSObjectProtocol?

    /// Re-pushes the tmux window size once a keyboard show/hide animation
    /// settles. `pushTmuxClientSizeIfNeeded` is gated off during the
    /// animation (interpolated bounds are not real sizes), so this task is
    /// what sends the steady-state size — mirroring TerminalView's
    /// keyboardAnimationTask for the single-pane path.
    private var keyboardAnimationTask: Task<Void, Never>?

    /// Refresh card fills and the pane underlay when Tint by Host or a host's
    /// fingerprint changes.
    private var hostTintTasks: [Task<Void, Never>] = []

    /// Frosted-glass cover for the dead margin when a smaller foreign tmux client
    /// has shrunk this window below the size we requested. nil until first needed;
    /// non-interactive; masked to `bounds − contentRect`. See `updateDeadMarginOverlay`.
    private var deadMarginOverlay: UIVisualEffectView?
    /// The content rect the overlay mask currently reflects, so steady-state
    /// layout passes skip redundant mask rebuilds.
    private var deadMarginContentRect: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear

        sceneDeactivationObserver = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let scene = notification.object as? UIScene,
                      scene === self.window?.windowScene else { return }
                self.cursorTransition.cancel()
                self.dismissPaneZoomPicker(restoreFocus: false)
            }
        }

        roundedPanesObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.roundsPanes != PaneCardStyle.isEnabled else { return }
                self.roundsPanes.toggle()
                self.dividerColor = self.roundsPanes ? .clear : .separator
                self.updateFocusAppearance()
                self.forceLayoutUpdate()
            }
        }

        armCardThemeObservation()
        let settingChanges = SettingsStore.shared.changes()
        let fingerprintChanges = HostFingerprintRegistry.shared.changes()
        let cornerChanges = SettingsStore.shared.changes()
        let effectChanges = SettingsStore.shared.changes()
        hostTintTasks = [
            Task { @MainActor in
                PaneFocusStage.warm(SettingsStore.shared.value(Settings.Shaders.paneFocusEffect))
                for await change in effectChanges where change.contains(Settings.Shaders.paneFocusEffect.name) {
                    PaneFocusStage.warm(SettingsStore.shared.value(Settings.Shaders.paneFocusEffect))
                }
            },
            Task { @MainActor [weak self] in
                for await change in settingChanges where change.contains(Settings.Theme.hostTint.name)
                    || change.contains(Settings.Window.dimInactivePanes.name) {
                    self?.updateFocusAppearance()
                }
            },
            Task { @MainActor [weak self] in
                for await _ in fingerprintChanges where SettingsStore.shared.get(Settings.Theme.hostTint) {
                    self?.updateFocusAppearance()
                }
            },
            // Minimized floating panes line up in the chosen corner.
            Task { @MainActor [weak self] in
                for await change in cornerChanges where change.contains(Settings.Multiplexer.rexMinimizedCorner.name) {
                    self?.setNeedsLayout()
                }
            },
        ]

        // A program's OSC 11 recolors the fills that stand in for its background.
        paneBackgroundObserver = NotificationCenter.default.addObserver(
            forName: .terminalPaneBackgroundDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let terminal = notification.object as? Ghostty.TerminalView,
                      self.tree?.contains(where: { $0 === terminal }) == true else { return }
                self.updateFocusAppearance()
            }
        }

        // Listen for layout invalidation notifications (tab bar toggle, titlebar tabs, AI sidebar)
        layoutInvalidationObserver = NotificationCenter.default.addObserver(
            forName: .terminalLayoutInvalidation,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.forceLayoutUpdate()
        }

        keyboardAnimationTask = Task { @MainActor [weak self] in
            for await animating in KeyboardTracker.shared.keyboardAnimationDidChangeStream() {
                guard let self else { break }
                if !animating {
                    self.pushTmuxClientSizeIfNeeded()
                    self.pushHerdrTabSizeIfNeeded()
                }
            }
        }

        keyboardSettleObserver = NotificationCenter.default.addObserver(
            forName: .keyboardLayoutDidSettle,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layoutIfNeeded()
                self.pushTmuxClientSizeIfNeeded()
                self.pushHerdrTabSizeIfNeeded()
            }
        }

        overlayPreservationEndedObserver = NotificationCenter.default.addObserver(
            forName: .overlayKeyboardPreservationEnded,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.pushTmuxClientSizeIfNeeded()
                    self?.pushHerdrTabSizeIfNeeded()
                }
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = sceneDeactivationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = roundedPanesObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = layoutInvalidationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = overlayPreservationEndedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = keyboardSettleObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = paneBackgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        keyboardAnimationTask?.cancel()
        hostTintTasks.forEach { $0.cancel() }
    }

    func update(tree: SplitTree<SplitPaneView>, focusedPane: SplitPaneView?, animateFocus: Bool) {
        paneRearrangement.update(tree: tree, enabled: isActiveTab && allowsPaneRearrangement && onMove != nil)
        // SwiftUI calls this on every MainView body evaluation. Only a real
        // tree or focus change may relayout every attached pane.
        let treeChanged = self.tree?.root != tree.root || self.tree?.zoomed != tree.zoomed
            || self.tree?.floating != tree.floating || self.tree?.minimized != tree.minimized
        if let old = self.tree,
           old.floating.map(\.id) != tree.floating.map(\.id) || old.minimized.map(\.id) != tree.minimized.map(\.id) {
            floatingTransitionPending = true
        }
        let focusChanged = self.focusedPane !== focusedPane
        if !animateFocus || treeChanged || focusChanged { cursorTransition.cancel() }
        let panesMoved = treeChanged && self.tree?.hasSamePaneGeometry(as: tree) != true
        if animateFocus, focusChanged, let old = self.focusedPane?.asTerminal, let new = focusedPane?.asTerminal, !panesMoved {
            animateCursor(from: old, to: new)
        }
        if panesMoved || !animateFocus { focusEffectStage?.stop() }
        var focusEffectPlays = false
        if animateFocus, focusChanged, let old = self.focusedPane, let new = focusedPane,
           !panesMoved, !paneRearrangement.isDragging, dividerDrags.isEmpty, !isDraggingFloatingCard, paneZoomPicker == nil {
            focusEffectPlays = playFocusEffect(from: old, to: new)
        }
        if treeChanged || focusChanged { dismissPaneZoomPicker(restoreFocus: false) }
        if treeChanged {
            hasCompletedHerdrLayout = false
            let panes = tree.root?.leaves() ?? []
            let mixed = panes.contains { $0 is any ConnectionPane } && panes.contains {
                guard let terminal = $0.asTerminal else { return false }
                return terminal.isMultiplexerPane || terminal.isHerdrCorePane || terminal.isRexPane
            }
            nestedServerRoot = mixed ? tree.root?.serverSubtree : nil
            serverFrame = nil
        }
        if let slidingPane, slidingPane.terminalView !== focusedPane, slidingPane.keyboardHandoff == nil {
            keyboardSlideChanged(in: slidingPane, depth: 0)
        }
        if focusChanged, let previous = self.focusedPane,
           let wrapper = attachedContainers[ObjectIdentifier(previous)] as? Ghostty.TerminalScrollView,
           wrapper.keyboardParked || wrapper.fullScreenKeyboardHidden, wrapper.keyboardHandoff == nil {
            wrapper.stopKeyboardParking(focusMoved: true)
        }
        self.tree = tree
        self.focusedPane = focusedPane
        guard treeChanged || focusChanged else { return }
        needsFocusRestoration = true
        focusRestorationGeneration &+= 1
        updateTerminalEffectsEligibility()
        recomputeBorderEligibility()
        paneSwipe.hostDidUpdate()
        refreshProgressBarRouting()
        setNeedsLayout()
        easesPaneDimming = focusEffectPlays
        updateFocusAppearance()
        easesPaneDimming = false
    }

    /// Ghostty's movement history is per surface. Only the host can take a
    /// single snapshot spanning the two surfaces, including the split gap.
    private func animateCursor(from old: Ghostty.TerminalView, to new: Ghostty.TerminalView) {
        let manager = CursorManager.shared
        let effect = manager.cursorEffect
        guard effect != .none, ShaderManager.shared.animationMode != .disabled,
              !UIAccessibility.isReduceMotionEnabled, new.windowGenuineFocusSignal(),
              !paneRearrangement.isDragging, dividerDrags.isEmpty, paneZoomPicker == nil,
              let source = cursorCell(of: old), let destination = cursorCell(of: new),
              source != destination else { return }

        let name = ThemeOverrideManager.shared.resolveTheme(tabId: new.containingTabID, windowId: new.windowId).themeName
        let theme = ThemeManager.shared.themeInfo(for: name)?.colors ?? .default
        let look = CursorStageLook(theme: theme, cursor: manager)
        let scale = max(1, traitCollection.displayScale)
        let previous = look.cursorShape(in: source, displayScale: scale).rect
        let current = look.cursorShape(in: destination, displayScale: scale)
        // The text it lands on isn't known here; most prompts use the default color.
        let cursorColor = look.cursorColors(on: look.foreground).cursor
        let size = bounds.size
        let cap = PowerManager.shared.coreFrameRange.max
        let interval = cap == 0 ? nil : 1.0 / Double(cap)
        let start = CACurrentMediaTime()
        let phase = start.truncatingRemainder(dividingBy: 60)
        let configuration = UIHostingConfiguration {
            TimelineView(.animation(minimumInterval: interval)) { _ in
                let elapsed = CACurrentMediaTime() - start
                Rectangle().fill(CursorStageShader.trail(
                    effect: effect, size: size, cellHeight: destination.height, scale: scale,
                    time: phase + elapsed, change: phase, current: current.rect, previous: previous,
                    radius: current.radius, cursorColor: cursorColor, look: look, overlay: true))
            }
            .ignoresSafeArea()
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
        cursorTransition.show(configuration.makeContentView(), in: self, duration: effect.trailDuration)
    }

    private func cursorCell(of pane: Ghostty.TerminalView) -> CGRect? {
        guard pane.isTabVisible, pane.markedTextString == nil, let surface = pane.surface,
              let metrics = pane.surfaceSize else { return nil }
        let inScrollback = pane.scrollbar.map { $0.offset + $0.len < $0.total } ?? false
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        return PaneCursorTransition.cell(
            in: pane, host: self, imePoint: CGPoint(x: x, y: y), height: height,
            widthPixels: CGFloat(metrics.cell_width_px), scale: pane.contentScaleFactor,
            scrollOffsetPixels: pane.smoothScrollOffset, inScrollback: inScrollback)
    }

    // Pane slots stay fixed throughout the slide. Glass underlap alone
    // must never move the decoration or resize the terminal.
    private weak var slidingPane: Ghostty.TerminalScrollView?
    private var visibleUnderlap: CGFloat = 0
    private var extendedBorder: UIView?

    /// This view and what it shows of the space a swiped-away keyboard left.
    var decoratedBounds: CGRect {
        var rect = bounds
        rect.size.height += visibleUnderlap
        return rect
    }

    private func decoratedFrame(_ container: UIView) -> CGRect {
        var rect = container.frame
        if let wrapper = container as? Ghostty.TerminalScrollView, wrapper.bottomUnderlap > 0 {
            rect.size.height += min(visibleUnderlap, wrapper.bottomUnderlap)
        }
        return rect
    }

    func keyboardSlideChanged(in wrapper: Ghostty.TerminalScrollView, depth: CGFloat) {
        let ownerChanged = slidingPane !== wrapper
        if depth > 0 {
            guard wrapper.superview === self, wrapper.terminalView === focusedPane else { return }
            slidingPane = wrapper
        } else {
            guard slidingPane === wrapper else { return }
            slidingPane = nil
        }
        // A row-snapped owner can travel farther than the shared keyboard
        // band. Its last fraction of a row changes only its own indicator.
        wrapper.updateScrollIndicator(visibleUnderlap: depth)
        let next = min(depth, terminalKeyboardUnderlap)
        guard visibleUnderlap != next || ownerChanged else { return }
        visibleUnderlap = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for case let peer as Ghostty.TerminalScrollView in attachedContainers.values
            where peer !== wrapper && peer.superview === self && !peer.isHidden {
            peer.updateScrollIndicator(visibleUnderlap: next)
            peer.followSiblingKeyboard(next)
        }
        updateExtendedBorder()
        updateDividerExtensions()
        updateCardDepth()
        updateCardBackdrop()
        pushPaneUnderlay()
        pushPaneCardGaps()
    }

    func resizeKeyboardPeers(of owner: Ghostty.TerminalScrollView, expanded: Bool) {
        guard slidingPane === owner else { return }
        for case let peer as Ghostty.TerminalScrollView in attachedContainers.values
            where peer !== owner && peer.superview === self && !peer.isHidden {
            peer.setKeyboardGridExpanded(expanded)
        }
    }

    private func updateDividerExtensions() {
        for divider in dividerViews where !divider.isHidden {
            divider.extendLine(by: divider.parentBounds.maxY >= bounds.maxY - 1 ? visibleUnderlap : 0)
        }
    }

    private func restoreExtendedBorder() {
        guard let border = extendedBorder else { return }
        if let pane = border.superview as? Ghostty.TerminalScrollView {
            pane.layer.borderWidth = border.layer.borderWidth
            pane.layer.borderColor = border.layer.borderColor
        }
        border.removeFromSuperview()
        extendedBorder = nil
    }

    private func updateExtendedBorder() {
        guard visibleUnderlap > 0, let pane = slidingPane, pane.superview === self,
              pane.terminalView === focusedPane, pane.bottomUnderlap > 0 else {
            restoreExtendedBorder()
            return
        }
        if extendedBorder?.superview !== pane {
            restoreExtendedBorder()
            let border = UIView()
            border.isUserInteractionEnabled = false
            border.layer.borderColor = pane.layer.borderColor
            border.layer.borderWidth = pane.layer.borderWidth
            pane.layer.borderWidth = 0
            pane.addSubview(border)
            extendedBorder = border
        }
        extendedBorder?.frame = CGRect(origin: .zero, size: decoratedFrame(pane).size)
        extendedBorder?.applyPaneCorners(rounded: roundsPanes)
    }

    /// Only panes on the bottom row sit over the toolbar and keyboard. Each draws
    /// on to the same edge: a herdr pane snapped to whole rows can end short of
    /// this view's bottom, or past it while another client's grid is taller.
    private func applyKeyboardUnderlap() {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        applyOverflowClip()
        guard let tree else { return }
        let edge = bounds.maxY + terminalKeyboardUnderlap
        for terminal in tree.terminalLeaves {
            guard let wrapper = terminal.enclosingTerminalScrollView else { continue }
            let scale = max(terminal.contentScaleFactor, 1)
            let rowSlack = terminal.cellSize.height / scale + 1
            let onBottomRow = wrapper.superview === self && wrapper.frame.maxY >= bounds.maxY - rowSlack
            wrapper.bottomUnderlap = onBottomRow && terminalKeyboardUnderlap > 0
                ? max(0, edge - wrapper.frame.maxY) : 0
            if wrapper !== slidingPane {
                wrapper.updateScrollIndicator(visibleUnderlap: visibleUnderlap)
            }
            // Side columns share the host's edge, not a pane's row-snapped gap.
            if let slide = terminal.keyboardAccessoryController?.keyboardSlide,
               slide.reservedHeight != terminalKeyboardUnderlap {
                slide.reservedHeight = terminalKeyboardUnderlap
            }
        }
        for terminal in tree.terminalLeaves {
            guard let wrapper = terminal.enclosingTerminalScrollView, let handoff = wrapper.keyboardHandoff,
                  handoff.underlap != wrapper.bottomUnderlap else { continue }
            wrapper.finishKeyboardHandoff()
        }
        // Focus can move before SwiftUI delivers the new focusedPane, and
        // a newly adopted wrapper may already have a displaced keyboard.
        if let terminal = focusedPane?.asTerminal,
           let wrapper = terminal.enclosingTerminalScrollView, wrapper.superview === self {
            let depth = terminal.keyboardAccessoryController?.visibleUnderlap ?? 0
            keyboardSlideChanged(in: wrapper, depth: min(depth, wrapper.bottomUnderlap))
        }
        #endif
    }

    /// Clips overflowing panes to this view, but lets bottom panes draw on under
    /// the toolbar and keyboard.
    private func applyOverflowClip() {
        guard clipsPaneOverflow else { return }
        let underlap = terminalKeyboardUnderlap
        guard underlap > 0 else {
            layer.mask = nil
            clipsToBounds = true
            return
        }
        clipsToBounds = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overflowMask.frame = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height + underlap)
        CATransaction.commit()
        if layer.mask !== overflowMask { layer.mask = overflowMask }
    }

    private func updateTerminalEffectsEligibility() {
        guard let tree else { return }
        for terminal in tree.terminalLeaves {
            terminal.terminalEffectsEnabled = terminalEffectsEnabled
            terminal.reservesBottomSafeArea = reservesTerminalBottomSafeArea
            terminal.topSafeEdge = terminalTopSafeEdge
        }
    }

    /// Teardown hook for `TerminalSplitTreeView.dismantleUIView`. The
    /// representable's `.id()` flips on every structural change, so SwiftUI
    /// routinely replaces this host — drop the bookkeeping here or the dying host
    /// keeps yanking panes back out of its replacement on later layout passes.
    /// Only detaches panes still parented here: SwiftUI does not guarantee that
    /// dismantle runs before the new host adopts them, and a pane checked out for
    /// full screen lives under the takeover container.
    func detachAllPanes() {
        if let slidingPane { keyboardSlideChanged(in: slidingPane, depth: 0) }
        cursorTransition.cancel()
        focusEffectStage?.stop()
        dismissPaneZoomPicker(restoreFocus: false)
        hasCompletedHerdrLayout = false
        herdrMetricsRefresh.cancel()
        needsFocusRestoration = false
        focusRestorationGeneration &+= 1
        paneRearrangement.detach()
        paneSwipe.finish()
        for (_, container) in attachedContainers where container.superview === self {
            (container as? Ghostty.TerminalScrollView)?
                .setProgressBarPresentationSuppressed(false)
        }
        for (_, container) in attachedContainers where container.superview === self {
            container.removeFromSuperview()
        }
        attachedContainers.removeAll()
        borderEligibility.removeAll()
        detachFloatingLayers()
        tree = nil
        focusedPane = nil
    }

    /// Force all terminal views to recalculate their size.
    /// Called when UI layout changes (tab bar toggle, titlebar tabs, AI sidebar) that may not
    /// trigger normal UIKit layout invalidation through the SwiftUI bridge.
    private func forceLayoutUpdate() {
        // Force layout recalculation on self
        setNeedsLayout()
        layoutIfNeeded()

        // Invalidate cached sizes and force layout on all attached panes
        for (_, container) in attachedContainers {
            (container as? Ghostty.TerminalScrollView)?.terminalView.invalidateCachedSize()
            container.setNeedsLayout()
            container.layoutIfNeeded()
        }
    }

    /// Lay out the local branches outside the server subtree, leaving
    /// the latter one rectangular viewport even while it is zoomed.
    private func layoutLocalSplits(in tree: SplitTree<SplitPaneView>, used: inout Set<ObjectIdentifier>) -> CGRect? {
        guard let server = nestedServerRoot, let root = tree.root,
              let path = root.path(to: server), !(tree.zoomed?.leftmostLeaf() is any ConnectionPane) else { return nil }
        var viewport = bounds
        var node = root
        for side in path.path {
            guard case .split(let split) = node else { return nil }
            let (left, right, divider) = frames(for: viewport, ratio: CGFloat(split.ratio), direction: split.direction)
            let localBounds = side == .left ? right : left
            layout(node: side == .left ? split.right : split.left, in: localBounds, layoutBounds: localBounds,
                   isRoot: false, projection: nil, usedTerminals: &used)
            addDivider(for: node, direction: split.direction, visibleFrame: divider, parentBounds: viewport, displayRatio: nil)
            node = side == .left ? split.left : split.right
            viewport = side == .left ? left : right
        }
        return viewport
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Dividers and floating cards promote themselves during layout.
        defer {
            followFocusEffect()
            focusEffectStage?.layout()
            playSwipeArrival()
            cursorTransition.layout(in: self)
        }
        hasCompletedHerdrLayout = false
        dividerReuseIndex = 0

        guard let tree else {
            cleanupTerminalViews(keeping: [])
            hideUnusedDividers(from: dividerReuseIndex)
            updateDeadMarginOverlay(contentRect: nil)
            layoutFloatingLayers()
            return
        }

        var usedTerminals = Set<ObjectIdentifier>()
        serverFrame = layoutLocalSplits(in: tree, used: &usedTerminals)
        guard let rootNode = layoutRoot else {
            cleanupTerminalViews(keeping: [])
            hideUnusedDividers(from: dividerReuseIndex)
            updateDeadMarginOverlay(contentRect: nil)
            layoutFloatingLayers()
            restoreFocusAfterLayoutIfNeeded()
            // A tmux window whose every pane floats still has a size.
            pushTmuxClientSizeIfNeeded()
            return
        }

        // When a smaller foreign tmux client has shrunk the window below the size
        // we requested, `contentRect` is the real (top-left) content extent and
        // the rest is dead margin. Constrain a MULTI-pane (non-zoomed) layout to
        // it so dividers/panes stay aligned and the dead region collapses to one
        // clean L-shape; a single rendered pane (sole or zoomed) keeps full
        // `bounds` (its content auto-renders top-left, and shrinking its frame
        // would change the size its `updatePTYSize` pushes and break reclaim).
        let contentRect = tmuxDeadMargin()
        let renderingSplit: Bool = {
            if case .split = rootNode { return tree.zoomed == nil }
            return false
        }()
        // Keep herdr's divider positions on the negotiated grid. Outer pane
        // drawables extend through the remainder to our full bounds below.
        let projection = herdrViewingLayout(for: rootNode)
        let layoutRect = projection.map { CGRect(origin: serverBounds.origin, size: $0.size) }
            ?? (renderingSplit ? (contentRect ?? herdrSnapRect()) : nil) ?? serverBounds

        layout(node: rootNode, in: layoutRect, layoutBounds: layoutRect,
               isRoot: rootNode == tree.root, projection: projection, usedTerminals: &usedTerminals)
        cleanupTerminalViews(keeping: usedTerminals)
        hideUnusedDividers(from: dividerReuseIndex)
        layoutFloatingLayers()
        applyKeyboardUnderlap()
        if visibleUnderlap > 0 {
            if let slidingPane, slidingPane.bottomUnderlap == 0 || slidingPane.superview !== self {
                keyboardSlideChanged(in: slidingPane, depth: 0)
            }
            updateExtendedBorder()
            updateDividerExtensions()
        }
        updateCardBackdrop()
        updateCardDepth()
        pushPaneUnderlay()
        pushIntegratedTabSurface()
        pushPaneCardGaps()
        hasCompletedHerdrLayout = true
        // Push from full `bounds` (inside this call), unaffected by `layoutRect`,
        // so tmux reclaims our full size when the foreign client detaches.
        pushTmuxClientSizeIfNeeded()
        pushHerdrTabSizeIfNeeded()
        // Frost the dead margin (single- AND multi-pane) over `bounds − contentRect`.
        updateDeadMarginOverlay(contentRect: contentRect ?? herdrForeignMargin())
        // Overlay chrome follows actual pane frames, including tmux's dead margin.
        paneRearrangement.update(tree: tree, enabled: isActiveTab && allowsPaneRearrangement && onMove != nil)
        paneRearrangement.layout()
        paneSwipe.layout()
        layoutPaneZoomPicker()
        restoreFocusAfterLayoutIfNeeded()
    }

    /// A structural edit replaces this hosting view. Focus acquired by the
    /// drop handler (or didMoveToWindow during attachment) can be resigned as
    /// UIKit finishes removing the old hierarchy. Reassert it after layout,
    /// from the surviving host, without sending another tmux select command.
    private func restoreFocusAfterLayoutIfNeeded() {
        guard needsFocusRestoration, paneZoomPicker == nil else { return }
        needsFocusRestoration = false
        guard isActiveTab, let pane = focusedPane, pane.isLogicallyFocused else { return }
        let generation = focusRestorationGeneration
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane,
                  self.focusRestorationGeneration == generation,
                  self.paneZoomPicker == nil,
                  self.isActiveTab, self.window?.isKeyWindow == true,
                  self.focusedPane === pane, pane.isLogicallyFocused,
                  !pane.isDetachedForFullScreen,
                  pane.enclosingSplitHost === self,
                  !pane.isFirstResponder else { return }
            _ = pane.focusDidChange(true)
        }
    }

    /// Drive a MULTI-pane tmux window's size from this container's actual bounds.
    /// No single surface spans a split window, so only the layout container knows
    /// the window's size; we measure it ONCE here (not by summing panes, which
    /// rounds per-pane and oscillates) from the container's CURRENT bounds and
    /// push it as a PER-WINDOW size (`refresh-client -C @win:WxH`, via the
    /// controller), which overrides the client-global size so each window keeps
    /// its own geometry.
    ///
    /// Single-pane windows are NOT pushed here: the pane IS the window, and its
    /// own `updatePTYSize` pushes the window size from the pane's post-resize
    /// grid. Reading `pane.surfaceSize` here instead would race the child layout
    /// — on a bounds-only change (rotation, sidebar/tab-bar) the just-assigned
    /// frame has not been laid out yet, so the grid is stale.
    ///
    /// Guarded to the active tab; the controller dedups so this can fire on every
    /// layout pass without a command storm.
    private func pushTmuxClientSizeIfNeeded() {
        // Bounds while a keyboard show/hide settles are not real sizes:
        // pushing them sends several stale refresh-client -C sizes per bounce,
        // each of which SIGWINCH-storms the window's apps mid-output. Mirrors
        // TerminalView.sizeDidChange's gate; the settle observer re-pushes
        // the final size. Gated here (not at the layoutSubviews call site) so
        // every caller is covered while the dead-margin overlay keeps updating.
        guard !KeyboardTracker.shared.isHoldingResizesForKeyboard else { return }
        // Same rationale as TerminalSurfaceController's overlay gate: the
        // container safe-area shuffle during an overlay round trip wobbles
        // bounds by the home-indicator inset. Window-scoped so another
        // window's overlay never stalls this one. The latch-release observer
        // re-pushes the settled size (deduped by the controller).
        guard !KeyboardTracker.shared.isPreservingKeyboardForOverlay(in: window) else { return }
        guard isActiveTab, let tree else { return }
        // A sole tiled pane sizes its window itself, panes floating over it or not.
        guard (nestedServerRoot ?? tree.root)?.leaves().count != 1,
              let pane = tree.terminalLeaves.first(where: { $0.isTmuxPane }),
              !pane.suppressPTYSizeUpdates,
              let binding = pane.tmuxPaneBinding,
              let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
              let cells = tmuxWindowCells()
        else { return }
        // Pin THIS window's size with its own per-window entry, regardless of any
        // other window's font or size.
        controller.pushWindowSize(windowId: binding.windowId, cols: cells.cols, rows: cells.rows)
        // Keep the GLOBAL client size accurate as a FALLBACK for windows with no
        // per-window entry yet (newly created, or just-reattached before re-visit),
        // so they don't revert to a stale (narrow) size. Only a BASE-font window
        // may set it — its grid IS the base viewport; a font-zoomed window's grid
        // would mis-size base windows that fall back to it.
        if controller.overrideFontSize(forWindowId: binding.windowId) == nil {
            controller.pushGlobalClientSize(cols: cells.cols, rows: cells.rows)
        }
    }

    /// The whole-window tmux client size in cells, measured from THIS container's
    /// live bounds and the panes' invariant cell pixel size. This is the single
    /// source of truth for tmux window sizing — both `pushTmuxClientSizeIfNeeded`
    /// and the divider commit use it. Reading the container bounds (not the
    /// divider's stored geometry or the panes' grids, which lag a window resize)
    /// is what makes it reliable. Returns nil when there is no tmux pane or the
    /// geometry isn't ready.
    /// The cell budget of a multiplexer-driven tab (tmux window or herdr
    /// tab) from this container's bounds; the controller sends it as the
    /// tab's geometry so the server's layout fits the native split exactly.
    func multiplexerWindowCells() -> (cols: UInt16, rows: UInt16)? {
        tmuxWindowCells()
    }

    /// Keep the tab's cell budget and pixel metrics tied to the same pane.
    /// Font shortcuts can resize another pane independently; its callbacks
    /// must still negotiate and check this canonical tab geometry.
    func herdrWindowGeometry() -> HerdrTabGeometryState.Size? {
        guard let tree, let pane = multiplexerMetricPane(in: tree), pane.isHerdrPane,
              hasLaidOutHerdrPane(pane), !pane.suppressPTYSizeUpdates,
              let size = pane.surfaceSize, size.cell_width_px > 0, size.cell_height_px > 0,
              let cells = tmuxWindowCells() else { return nil }
        var geometry = HerdrTabGeometryState.Size(cols: Int(cells.cols), rows: Int(cells.rows),
                     cellWidth: Int(size.cell_width_px), cellHeight: Int(size.cell_height_px))
        if pane.supportsHerdrPaneGeometry, let root = layoutRoot {
            for terminal in tree.terminalLeaves where hasLaidOutHerdrPane(terminal) {
                guard let binding = terminal.herdrPaneBinding,
                      let metrics = terminal.surfaceSize,
                      let slot = slotFrame(for: terminal, node: root, in: serverBounds, layoutBounds: serverBounds, usePaneGrid: false)
                else { continue }
                let scale = terminal.contentScaleFactor > 0 ? terminal.contentScaleFactor : terminal.traitCollection.displayScale
                geometry.panes[binding.paneId] = HerdrGeometry.paneGrid(
                    slot: slot.size, chrome: terminal.herdrLayoutChrome,
                    cellPixels: CGSize(width: CGFloat(metrics.cell_width_px), height: CGFloat(metrics.cell_height_px)),
                    scale: scale)
            }
        }
        return geometry
    }

    /// Surface creation can call back from insertSubview before the wrapper
    /// receives its real frame. Only a completed layout may size a herdr tab.
    func hasLaidOutHerdrPane(_ pane: Ghostty.TerminalView) -> Bool {
        hasCompletedHerdrLayout && window != nil && pane.window === window
            && !pane.isDetachedForFullScreen
            && attachedContainers[ObjectIdentifier(pane)]?.superview === self
    }

    /// The first frame is calculated before insertion creates the surface.
    /// Revisit it with real cell metrics even if a foreign owner keeps the
    /// server geometry unchanged. Defer so every leaf finishes insertion,
    /// and coalesce the insertion and cell-size callbacks into one refresh.
    func herdrSurfaceMetricsDidChange() {
        herdrMetricsRefresh.request { [weak self] in
            guard let self else { return }
            guard self.window != nil, let tree = self.tree,
                  let pane = tree.terminalLeaves.first(where: {
                      $0.isHerdrPane && !$0.usesHerdrFallbackScrolling
                          && !$0.isDetachedForFullScreen && $0.enclosingSplitHost === self
                  }) else { return }
            pane.refreshHerdrLayoutForSurfaceMetrics()
            self.setNeedsLayout()
        }
    }

    /// herdr tabs size from this container, not from their panes: the panes
    /// are clamped to the server's last layout, so only the container can
    /// see the window grow. Background tabs prepare here too, with their
    /// renderers still occluded. The controller dedupes repeated sizes.
    private func pushHerdrTabSizeIfNeeded() {
        guard !KeyboardTracker.shared.isHoldingResizesForKeyboard else { return }
        guard !KeyboardTracker.shared.isPreservingKeyboardForOverlay(in: window) else { return }
        guard let tree,
              let pane = tree.terminalLeaves.first(where: { $0.isHerdrPane && hasLaidOutHerdrPane($0) }) else { return }
        pane.noteHerdrHostLayout()
    }

    private func tmuxWindowCells() -> (cols: UInt16, rows: UInt16)? {
        let bounds = serverBounds
        guard let tree,
              // A window whose every pane floats is budgeted as one bare pane.
              let rootNode = layoutRoot ?? tree.floating.first?.node,
              let pane = multiplexerMetricPane(in: tree),
              let size = pane.surfaceSize,
              size.cell_width_px > 0, size.cell_height_px > 0,
              bounds.width > 0, bounds.height > 0
        else { return nil }
        // Use the PANE's scale, not this container's contentScaleFactor: a
        // non-drawing container view reports scale 1, but `cell_width_px` was
        // measured at the pane's render scale (2 on Retina). Mixing them computes
        // half the real window size — tmux then lays the window out at half width
        // and the content renders tiny. The pane scale matches cell_*_px.
        let scale = pane.contentScaleFactor > 0 ? pane.contentScaleFactor : pane.traitCollection.displayScale
        guard scale > 0 else { return nil }
        let cellW = CGFloat(size.cell_width_px) / scale
        let cellH = CGFloat(size.cell_height_px) / scale
        // Budget for the layout chrome: every pane renders its grid inset by the
        // window padding on each edge, and every native divider replaces a 1-cell
        // tmux separator. Sizing from raw bounds assumes one borderless pane, so
        // a split's panes collectively needed more space than the container has
        // and the pane above a divider clipped the bottom of its last row.
        // ROOTSHELL-TMUX (id=tmux-split-chrome-budget)
        // herdr lays a claimed tab out chromeless, so a native divider
        // replaces nothing there and earns no cell credit.
        let chrome = tmuxChrome(node: rootNode, cellW: cellW, cellH: cellH, separatorCredit: pane.isTmuxPane)
        if pane.isHerdrPane {
            let cols = HerdrGeometry.cellBudget(extent: bounds.width, chrome: chrome.h, cell: cellW)
            let rows = HerdrGeometry.cellBudget(extent: bounds.height, chrome: chrome.v, cell: cellH)
            return (cols: UInt16(clamping: cols), rows: UInt16(clamping: rows))
        }
        let cols = max(1, Int(((bounds.width - chrome.h) / cellW).rounded(.down)))
        let rows = max(1, Int(((bounds.height - chrome.v) / cellH).rounded(.down)))
        return (cols: UInt16(min(cols, Int(UInt16.max))), rows: UInt16(min(rows, Int(UInt16.max))))
    }

    private func multiplexerMetricPane(in tree: SplitTree<SplitPaneView>) -> Ghostty.TerminalView? {
        // On first attach to a zoomed herdr tab, its other panes have never
        // been hosted and have no surface metrics. Use the pane being shown.
        if case .leaf(let view)? = tree.zoomed, let pane = view.asTerminal, pane.isHerdrPane {
            return pane
        }
        return tree.terminalLeaves.first(where: { $0.isMultiplexerPane })
    }

    /// Project a foreign independent-grid layout using each local surface's
    /// font. Keep the stored split tree unchanged: it also measures the size
    /// we would request when taking ownership.
    private func herdrViewingLayout(for node: SplitTree<SplitPaneView>.Node) -> HerdrGeometry.ViewingLayout? {
        guard let pane = node.leftmostLeaf().asTerminal,
              pane.supportsHerdrPaneGeometry, pane.herdrForeignAreaCells != nil else { return nil }
        func project(_ node: SplitTree<SplitPaneView>.Node) -> HerdrGeometry.ViewingLayout? {
            switch node {
            case .leaf(let view):
                guard let terminal = view.asTerminal, let grid = terminal.herdrTargetGrid,
                      let metrics = terminal.surfaceSize,
                      metrics.cell_width_px > 0, metrics.cell_height_px > 0 else { return nil }
                let scale = terminal.contentScaleFactor > 0 ? terminal.contentScaleFactor : terminal.traitCollection.displayScale
                guard scale > 0 else { return nil }
                let chrome = terminal.herdrLayoutChrome
                // Slots use integral point bounds below. Round before packing,
                // so a fractional cell cannot expand across its neighbour.
                return .pane(CGSize(
                    width: ceil(HerdrGeometry.requiredExtent(cells: grid.cols, cellPixels: metrics.cell_width_px,
                        chrome: chrome.width, scale: scale)),
                    height: ceil(HerdrGeometry.requiredExtent(cells: grid.rows, cellPixels: metrics.cell_height_px,
                        chrome: chrome.height, scale: scale))))
            case .split(let split):
                guard let first = project(split.left), let second = project(split.right) else { return nil }
                return .joining(first, second, horizontal: split.direction == .horizontal,
                                divider: Self.dividerVisibleThickness)
            }
        }
        return project(node)
    }

    /// Whole-cell bounds for herdr's split ratios and dividers. This is not
    /// the drawable boundary: outer panes retain the viewport's remainder.
    private func herdrSnapRect() -> CGRect? {
        let bounds = serverBounds
        if let root = layoutRoot, let projection = herdrViewingLayout(for: root) {
            return CGRect(origin: bounds.origin, size: projection.size)
        }
        guard let tree,
              let rootNode = layoutRoot,
              let pane = multiplexerMetricPane(in: tree), pane.isHerdrPane,
              let size = pane.surfaceSize,
              size.cell_width_px > 0, size.cell_height_px > 0
        else { return nil }
        // Independent grids are measured from full native slots. Retain the
        // server's cell-space projection only while another client owns it.
        if pane.supportsHerdrPaneGeometry, pane.herdrForeignAreaCells == nil { return nil }
        // Raw v2 panes retain the committed layout during local resizing,
        // including when this client owns geometry. Ratios must not squeeze
        // the old grid into the new viewport before tab.layout arrives.
        guard let budget = tmuxWindowCells() else { return nil }
        let committed = pane.herdrCommittedAreaCells ?? pane.herdrForeignAreaCells
        let cells = committed.map { (cols: UInt16(clamping: $0.cols), rows: UInt16(clamping: $0.rows)) } ?? budget
        // Each axis overflows on its own: a 120x24 tab in an 80x40 host is
        // wider than the viewport but shorter.
        let wideOverflow = cells.cols > budget.cols
        let tallOverflow = cells.rows > budget.rows
        let scale = pane.contentScaleFactor > 0 ? pane.contentScaleFactor : pane.traitCollection.displayScale
        guard scale > 0 else { return nil }
        let cellW = CGFloat(size.cell_width_px) / scale
        let cellH = CGFloat(size.cell_height_px) / scale
        let chrome = tmuxChrome(node: rootNode, cellW: cellW, cellH: cellH, separatorCredit: false)
        let neededW = CGFloat(cells.cols) * cellW + chrome.h
        let neededH = CGFloat(cells.rows) * cellH + chrome.v
        let contentW = wideOverflow ? neededW : min(bounds.width, neededW)
        let contentH = tallOverflow ? neededH : min(bounds.height, neededH)
        guard contentW > 1, contentH > 1,
              wideOverflow || tallOverflow || bounds.width - contentW > 0.5 || bounds.height - contentH > 0.5
        else { return nil }
        return CGRect(x: bounds.minX, y: bounds.minY, width: contentW, height: contentH)
    }

    /// Frost the margin outside a tab another herdr client sized at least a
    /// cell smaller than this container, as the tmux dead margin does.
    private func herdrForeignMargin() -> CGRect? {
        let bounds = serverBounds
        if let root = layoutRoot, let projection = herdrViewingLayout(for: root) {
            return CGRect(origin: bounds.origin, size: projection.size).intersection(bounds)
        }
        guard let tree, let pane = multiplexerMetricPane(in: tree), pane.isHerdrPane,
              let foreign = pane.herdrForeignAreaCells, let budget = tmuxWindowCells(),
              foreign.cols < Int(budget.cols) || foreign.rows < Int(budget.rows),
              let rect = herdrSnapRect() else { return nil }
        // An axis that overflows has no margin to frost; clip it to bounds.
        return rect.intersection(bounds)
    }

    /// The non-grid space (points) a rendered tmux split tree needs beyond
    /// `cells × cellSize` along each axis: per-pane window-padding insets plus
    /// native dividers, credited for the 1-cell tmux separator each divider
    /// replaces. The window's required extent along an axis is
    /// `windowCells × cell + chrome`, so the cell budget for a given extent is
    /// `(extent − chrome) / cell`. Can be negative on an axis where the divider
    /// credit exceeds the padding (a 2pt divider replaces a full cell row).
    /// ROOTSHELL-TMUX (id=tmux-split-chrome-budget)
    private func tmuxChrome(
        node: SplitTree<SplitPaneView>.Node,
        cellW: CGFloat,
        cellH: CGFloat,
        separatorCredit: Bool = true
    ) -> (h: CGFloat, v: CGFloat) {
        let padX = CGFloat(PaddingManager.shared.effectivePaddingX)
        let padY = CGFloat(PaddingManager.shared.effectivePaddingY)
        let creditW = separatorCredit ? cellW : 0
        let creditH = separatorCredit ? cellH : 0
        func walk(_ node: SplitTree<SplitPaneView>.Node) -> (h: CGFloat, v: CGFloat) {
            switch node {
            case .leaf(let view):
                // Use Ghostty's actual padding conversion without reserving
                // the fractional cell remainder of a previous frame.
                if let terminal = view.asTerminal, terminal.isHerdrPane {
                    let chrome = terminal.herdrLayoutChrome
                    return (h: chrome.width, v: chrome.height)
                }
                return (h: padX * 2, v: padY * 2 + (view.asTerminal?.topInsetPoints ?? 0))
            case .split(let split):
                let left = walk(split.left)
                let right = walk(split.right)
                switch split.direction {
                case .horizontal:
                    return (h: left.h + right.h + Self.dividerVisibleThickness - creditW,
                            v: max(left.v, right.v))
                case .vertical:
                    return (h: max(left.h, right.h),
                            v: left.v + right.v + Self.dividerVisibleThickness - creditH)
                }
            }
        }
        return walk(node)
    }

    /// The first tmux pane in this container, its window id, and its live
    /// controller, if any. Both the dead-margin geometry and the divider math
    /// resolve through here, matching the lookup `pushTmuxClientSizeIfNeeded` uses.
    private func tmuxPaneAndController() -> (pane: Ghostty.TerminalView, windowId: Int, controller: TmuxController)? {
        guard let tree,
              let pane = tree.terminalLeaves.first(where: { $0.isTmuxPane }),
              let binding = pane.tmuxPaneBinding,
              let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface)
        else { return nil }
        return (pane, binding.windowId, controller)
    }

    /// The top-left tmux content rect (in this view's points) when a smaller
    /// foreign client has shrunk the window below the size we requested — i.e.
    /// there is a dead margin to frost. nil when content fills the container.
    /// Used both to constrain a multi-pane layout and to mask the glass overlay.
    private func tmuxDeadMargin() -> CGRect? {
        let bounds = serverBounds
        guard let (pane, windowId, controller) = tmuxPaneAndController(),
              controller.isWindowForeignConstrained(windowId: windowId),
              let reported = controller.reportedWindowCells(windowId: windowId),
              let rootNode = layoutRoot,
              let size = pane.surfaceSize,
              size.cell_width_px > 0, size.cell_height_px > 0,
              bounds.width > 1, bounds.height > 1
        else { return nil }

        // Use the PANE's render scale (the container reports 1), matching the
        // scale `cell_*_px` was measured at.
        let scale = pane.contentScaleFactor > 0 ? pane.contentScaleFactor : pane.traitCollection.displayScale
        guard scale > 0 else { return nil }
        let cellW = CGFloat(size.cell_width_px) / scale
        let cellH = CGFloat(size.cell_height_px) / scale
        // The grid is pinned top-left with a padding inset on each edge (balance
        // disabled). The rendered extent of `reported` cells is cells + chrome
        // (per-pane padding insets + native dividers), the inverse of the budget
        // `tmuxWindowCells` uses. ROOTSHELL-TMUX (id=tmux-split-chrome-budget)
        let chrome = tmuxChrome(node: rootNode, cellW: cellW, cellH: cellH)
        let contentW = min(bounds.width, CGFloat(reported.cols) * cellW + chrome.h)
        let contentH = min(bounds.height, CGFloat(reported.rows) * cellH + chrome.v)
        // Only annotate when a real pixel margin remains after rounding.
        guard contentW > 1, contentH > 1,
              bounds.width - contentW > 1 || bounds.height - contentH > 1
        else { return nil }
        return CGRect(x: bounds.minX, y: bounds.minY, width: contentW, height: contentH)
    }

    /// Window cell count for divider-resize math. While a foreign client
    /// constrains the window, a drag acts on the REPORTED (smaller) window, not
    /// our full-bounds capacity — otherwise it targets a larger window and tmux
    /// clamps the result. Falls back to the bounds capacity normally.
    private func effectiveTmuxWindowCells() -> (cols: UInt16, rows: UInt16)? {
        if let (_, windowId, controller) = tmuxPaneAndController(),
           controller.isWindowForeignConstrained(windowId: windowId),
           let reported = controller.reportedWindowCells(windowId: windowId) {
            return reported
        }
        return tmuxWindowCells()
    }

    /// Show / update / hide the frosted-glass cover over the dead margin
    /// (`bounds − contentRect`). Called at the end of every layout pass.
    /// Idempotent: rebuilds the even-odd mask only when the geometry changes,
    /// fades in on first appearance, and fades out + removes when the constraint
    /// lifts (tmux reclaimed our full size, `contentRect == nil`).
    private func updateDeadMarginOverlay(contentRect: CGRect?) {
        let bounds = serverBounds
        guard let contentRect else {
            if let overlay = deadMarginOverlay {
                deadMarginOverlay = nil
                deadMarginContentRect = nil
                UIView.animate(withDuration: 0.3, animations: {
                    overlay.alpha = 0
                }, completion: { _ in
                    overlay.removeFromSuperview()
                })
            }
            return
        }

        let overlay: UIVisualEffectView
        let isNew: Bool
        if let existing = deadMarginOverlay {
            overlay = existing
            isNew = false
        } else {
            overlay = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            overlay.isUserInteractionEnabled = false
            overlay.alpha = 0
            addSubview(overlay)
            deadMarginOverlay = overlay
            isNew = true
        }

        // Keep the glass above the panes; dividers call `bringSubviewToFront`
        // during the layout pass, so re-front it each time. It is non-interactive
        // and masked to the margin only, so dividers/panes inside `contentRect`
        // still show through and remain touchable.
        bringSubviewToFront(overlay)

        if isNew || overlay.frame != bounds || deadMarginContentRect != contentRect {
            deadMarginContentRect = contentRect
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlay.frame = bounds
            // Even-odd fill: the margin (inside `bounds`, outside `contentRect`)
            // is enclosed by 1 subpath → shown; `contentRect` by 2 → cut out.
            let outer = CGRect(origin: .zero, size: bounds.size)
            let inner = contentRect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            let path = UIBezierPath(rect: outer)
            path.append(UIBezierPath(rect: inner))
            path.usesEvenOddFillRule = true
            let mask = (overlay.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.fillRule = .evenOdd
            mask.frame = outer
            mask.path = path.cgPath
            overlay.layer.mask = mask
            CATransaction.commit()
        }

        if isNew {
            UIView.animate(withDuration: 0.15) { overlay.alpha = 1 }
        }
    }

    /// Commit the movement within this divider's own region. A nested ratio
    /// must not be multiplied by the whole window's cell count. The controller
    /// resolves the corresponding server boundary before sending one resize.
    fileprivate func commitDividerToTmux(
        node: SplitTree<SplitPaneView>.Node,
        ratio: Double,
        startRatio: Double? = nil,
        parentBounds: CGRect? = nil
    ) {
        guard case .split(let split) = node else { return }
        // A local pane divider has no corresponding server boundary.
        guard !(split.left.rightmostLeaf() is any ConnectionPane || split.right.leftmostLeaf() is any ConnectionPane) else { return }
        // A Rex window: the native tree mirrors the server's, so this split's
        // ratio is the server split's ratio.
        if let before = split.left.rightmostLeaf().asTerminal, before.isRexPane {
            if let after = split.right.leftmostLeaf().asTerminal {
                RexController.controller(for: before)?.requestResize(
                    before: before, after: after, horizontal: split.direction == .horizontal, ratio: ratio)
            }
            return
        }
        // herdr control mode: the server owns the layout; send the whole
        // drag as cells moved and let its `tab.layout` record reflow the
        // panes. herdr addresses a divider through a pane bordering it, so
        // pick the pane on the side that grows: its far edge IS this divider.
        // The native ratio is relative to this split's own region, which
        // need not be the server split's, so it is converted to cells here
        // and to the server split's fraction by the controller.
        if let probe = split.left.leftmostLeaf().asTerminal, probe.isHerdrPane {
            let delta = ratio - (startRatio ?? split.ratio)
            guard abs(delta) > 0.001, let size = probe.surfaceSize,
                  size.cell_width_px > 0, size.cell_height_px > 0 else { return }
            let horizontal = split.direction == .horizontal
            let scale = probe.contentScaleFactor > 0 ? probe.contentScaleFactor : probe.traitCollection.displayScale
            guard scale > 0 else { return }
            let region = parentBounds ?? bounds
            let extent = (horizontal ? region.width : region.height) - Self.dividerVisibleThickness
            let cell = CGFloat(horizontal ? size.cell_width_px : size.cell_height_px) / scale
            let cells = Int((CGFloat(abs(delta)) * extent / cell).rounded())
            guard cells > 0 else { return }
            if delta > 0 {
                split.left.rightmostLeaf().asTerminal?
                    .requestHerdrResizeEdge(direction: horizontal ? "right" : "down", cells: cells)
            } else {
                split.right.leftmostLeaf().asTerminal?
                    .requestHerdrResizeEdge(direction: horizontal ? "left" : "up", cells: cells)
            }
            return
        }
        guard let probe = split.left.leftmostLeaf().asTerminal,
              let binding = probe.tmuxPaneBinding,
              let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
              let size = probe.surfaceSize, let parentBounds, let startRatio else { return }
        let horizontal = split.direction == .horizontal
        let scale = probe.contentScaleFactor > 0 ? probe.contentScaleFactor : probe.traitCollection.displayScale
        guard scale > 0,
              let delta = TmuxDividerResize.cellDelta(
                startRatio: startRatio, endRatio: ratio,
                extent: Double(horizontal ? parentBounds.width : parentBounds.height),
                divider: Double(Self.dividerVisibleThickness),
                cell: Double(horizontal ? size.cell_width_px : size.cell_height_px) / Double(scale)
              ) else { return }
        func paneIDs(_ node: SplitTree<SplitPaneView>.Node) -> [Int]? {
            let leaves = node.leaves()
            let ids = leaves.compactMap { pane -> Int? in
                guard let candidate = pane.asTerminal?.tmuxPaneBinding,
                      candidate.parentUUID == binding.parentUUID,
                      candidate.windowId == binding.windowId else { return nil }
                return candidate.paneId
            }
            return ids.count == leaves.count ? ids : nil
        }
        guard let left = paneIDs(split.left), let right = paneIDs(split.right) else { return }
        controller.requestResizeDivider(windowID: binding.windowId, horizontal: horizontal,
                                        leftPaneIDs: left, rightPaneIDs: right, delta: delta)
    }

    private func layout(
        node: SplitTree<SplitPaneView>.Node,
        in bounds: CGRect,
        layoutBounds: CGRect,
        isRoot: Bool,
        projection: HerdrGeometry.ViewingLayout?,
        usedTerminals: inout Set<ObjectIdentifier>
    ) {
        switch node {
        case .leaf(let pane):
            let identifier = ObjectIdentifier(pane)
            usedTerminals.insert(identifier)
            borderEligibility[identifier] = !isRoot

            // Pane checked out for a full-screen takeover: keep its container
            // bookkeeping (so exit re-attaches via normal layout) but don't
            // touch its frame or attachment.
            guard !pane.isDetachedForFullScreen else { return }

            attach(pane, frame: herdrPaneFrame(bounds.integral, layoutBounds: layoutBounds, for: pane))
            applyFocusAppearance(to: pane, showBorder: !isRoot)

        case .split(let split):
            let ratio = CGFloat(split.ratio).clamped(to: 0...1)
            let (leftBounds, rightBounds, dividerFrame) = projection?.frames(at: bounds.origin, divider: Self.dividerVisibleThickness) ?? frames(
                for: bounds,
                ratio: ratio,
                direction: split.direction
            )

            let children: (HerdrGeometry.ViewingLayout?, HerdrGeometry.ViewingLayout?)
            if let projection, case let .split(_, _, first, second) = projection { children = (first, second) }
            else { children = (nil, nil) }
            layout(node: split.left, in: leftBounds, layoutBounds: layoutBounds,
                   isRoot: false, projection: children.0, usedTerminals: &usedTerminals)
            layout(node: split.right, in: rightBounds, layoutBounds: layoutBounds,
                   isRoot: false, projection: children.1, usedTerminals: &usedTerminals)
            var dividerBounds = bounds
            if split.left.leftmostLeaf().asTerminal?.isHerdrPane == true {
                let expanded = HerdrGeometry.extendingTrailingEdges(bounds, layout: layoutBounds, viewport: serverBounds)
                // Extend the divider's length with its adjacent drawables, but
                // keep its resize axis tied to the negotiated split geometry.
                switch split.direction {
                case .horizontal: dividerBounds.size.height = expanded.height
                case .vertical: dividerBounds.size.width = expanded.width
                }
            }
            let displayRatio: Double? = projection.map { _ in
                switch split.direction {
                case .horizontal: return Double((dividerFrame.midX - dividerBounds.minX) / dividerBounds.width)
                case .vertical: return Double((dividerFrame.midY - dividerBounds.minY) / dividerBounds.height)
                }
            }
            addDivider(for: node, direction: split.direction, visibleFrame: dividerFrame,
                       parentBounds: dividerBounds, displayRatio: displayRatio)
        }
    }

    /// A Rex block that another client sizes is drawn at that client's grid:
    /// the pane keeps its slot's origin and gives up the cells past the
    /// grid. A grid larger than the slot is shown with smaller text, which
    /// the pane sees to; until its cells have shrunk it keeps its slot.
    func rexPaneFrame(_ slot: CGRect, for terminal: Ghostty.TerminalView) -> CGRect {
        guard let grid = terminal.herdrTargetGrid else {
            terminal.fitRexFont(grid: nil, required: .zero, slot: slot.size)
            return slot
        }
        guard let size = terminal.surfaceSize, size.cell_width_px > 0, size.cell_height_px > 0 else { return slot }
        let scale = terminal.contentScaleFactor > 0 ? terminal.contentScaleFactor : terminal.traitCollection.displayScale
        guard scale > 0 else { return slot }
        let chrome = terminal.herdrLayoutChrome
        // A snapshot can pin a new pane before its first real layout.
        // Report the full slot even if the clamped frame never changes.
        let own = terminal.rexPinnedMetrics.resize(
            slot: slot.size, chrome: chrome,
            cellPixels: CGSize(width: CGFloat(size.cell_width_px), height: CGFloat(size.cell_height_px)),
            scale: scale, fittingFont: terminal.rexFitFontSize != nil || terminal.rexFitInFlight != nil)
        if let own, let session = terminal.session as? RexPaneSession, !terminal.suppressPTYSizeUpdates {
            session.controller?.reportOwnGrid(for: session, size: own)
        }
        var frame = slot
        let width = HerdrGeometry.requiredExtent(
            cells: grid.cols, cellPixels: size.cell_width_px, chrome: chrome.width, scale: scale)
        let height = HerdrGeometry.requiredExtent(
            cells: grid.rows, cellPixels: size.cell_height_px, chrome: chrome.height, scale: scale)
        terminal.fitRexFont(grid: grid, required: CGSize(width: width, height: height), slot: slot.size)
        if width > 0, width < slot.width { frame.size.width = width }
        if height > 0, height < slot.height { frame.size.height = height }
        return frame
    }

    /// Preserve partial cells inside Ghostty's drawable without growing the
    /// server's grid. Use only the framebuffer resize: changing an inset as
    /// well would queue a separate resize at the old framebuffer dimensions
    /// and could transiently shrink the parser even when the final grid agrees.
    private func herdrPaneFrame(_ slot: CGRect, layoutBounds: CGRect, for pane: SplitPaneView) -> CGRect {
        let bounds = serverBounds
        if let terminal = pane.asTerminal, terminal.isRexPane { return rexPaneFrame(slot, for: terminal) }
        guard let terminal = pane.asTerminal, terminal.isHerdrPane else { return slot }
        let frame = HerdrGeometry.extendingTrailingEdges(slot, layout: layoutBounds, viewport: bounds)
        guard let grid = terminal.herdrTargetGrid,
              let size = terminal.surfaceSize, size.cell_width_px > 0, size.cell_height_px > 0
        else { return frame }
        let scale = terminal.contentScaleFactor > 0 ? terminal.contentScaleFactor : terminal.traitCollection.displayScale
        guard scale > 0 else { return frame }
        let chrome = terminal.herdrLayoutChrome
        let preserveGrid = terminal.herdrCommittedAreaCells != nil
        var clamped = frame
        clamped.size.width = HerdrGeometry.clampedExtent(
            frame.width, cells: grid.cols, cellPixels: size.cell_width_px, chrome: chrome.width, scale: scale,
            preserveGrid: preserveGrid)
        clamped.size.height = HerdrGeometry.clampedExtent(
            frame.height, cells: grid.rows, cellPixels: size.cell_height_px, chrome: chrome.height, scale: scale,
            preserveGrid: preserveGrid)
        if preserveGrid, clamped.maxX > bounds.maxX || clamped.maxY > bounds.maxY {
            clipsPaneOverflow = true
        }
        if terminal.herdrForeignAreaCells != nil {
            // Another client's grid may exceed this slot on either axis: that
            // axis grows to the exact grid, overflowing and clipped, while the
            // other keeps the clamp above (a 120x24 tab in an 80x40 host).
            let neededW = HerdrGeometry.requiredExtent(
                cells: grid.cols, cellPixels: size.cell_width_px, chrome: chrome.width, scale: scale)
            let neededH = HerdrGeometry.requiredExtent(
                cells: grid.rows, cellPixels: size.cell_height_px, chrome: chrome.height, scale: scale)
            if neededW > frame.width + 1 { clipsPaneOverflow = true; clamped.size.width = neededW }
            if neededH > frame.height + 1 { clipsPaneOverflow = true; clamped.size.height = neededH }
        }
        return clamped
    }

    /// Read-only frame the given pane occupies (or would occupy) in the
    /// current layout, in this view's coordinates. Used by the full-screen
    /// exit animation to target the pane's slot without forcing a re-attach
    /// mid-flight. nil when the pane isn't in the rendered tree (e.g.
    /// another pane is zoomed).
    func slotFrame(for pane: SplitPaneView) -> CGRect? {
        guard let tree, let rootNode = layoutRoot else { return nil }
        if pane is any ConnectionPane, serverFrame != nil, let root = tree.root {
            return slotFrame(for: pane, node: root, in: bounds, layoutBounds: bounds)
        }
        let contentRect = tmuxDeadMargin()
        let renderingSplit: Bool = {
            if case .split = rootNode { return tree.zoomed == nil }
            return false
        }()
        // Match the drawable expansion used by layout(node:in:...).
        let projection = herdrViewingLayout(for: rootNode)
        let layoutRect = projection.map { CGRect(origin: serverBounds.origin, size: $0.size) }
            ?? (renderingSplit ? (contentRect ?? herdrSnapRect()) : nil) ?? serverBounds
        return slotFrame(for: pane, node: rootNode, in: layoutRect, layoutBounds: layoutRect, projection: projection)
    }

    private func slotFrame(for pane: SplitPaneView, node: SplitTree<SplitPaneView>.Node,
                           in bounds: CGRect, layoutBounds: CGRect, usePaneGrid: Bool = true,
                           projection: HerdrGeometry.ViewingLayout? = nil) -> CGRect? {
        switch node {
        case .leaf(let leaf):
            guard leaf === pane else { return nil }
            return usePaneGrid ? herdrPaneFrame(bounds.integral, layoutBounds: layoutBounds, for: leaf) : bounds.integral
        case .split(let split):
            let ratio = CGFloat(split.ratio).clamped(to: 0...1)
            let (leftBounds, rightBounds, _) = projection?.frames(at: bounds.origin, divider: Self.dividerVisibleThickness)
                ?? frames(for: bounds, ratio: ratio, direction: split.direction)
            let children: (HerdrGeometry.ViewingLayout?, HerdrGeometry.ViewingLayout?)
            if let projection, case let .split(_, _, first, second) = projection { children = (first, second) }
            else { children = (nil, nil) }
            return slotFrame(for: pane, node: split.left, in: leftBounds, layoutBounds: layoutBounds,
                             usePaneGrid: usePaneGrid, projection: children.0)
                ?? slotFrame(for: pane, node: split.right, in: rightBounds, layoutBounds: layoutBounds,
                             usePaneGrid: usePaneGrid, projection: children.1)
        }
    }

    private func attach(_ pane: SplitPaneView, frame: CGRect) {
        let identifier = ObjectIdentifier(pane)

        // Get or create the attached container: terminals get a scroll view
        // wrapper; other panes attach directly.
        let container: UIView
        if let existing = attachedContainers[identifier] {
            container = existing
        } else if let terminalView = pane.asTerminal {
            // Reuse the terminal's live wrapper when it already has one — another
            // hosting view's, or this pane's from before an `.id()` rebuild. A
            // second wrapper reparents the terminal and activates Auto Layout
            // constraints against a different documentView, leaving the first one
            // holding cross-hierarchy constraints.
            if let existingWrapper = terminalView.enclosingTerminalScrollView {
                container = existingWrapper
            } else {
                Ghostty.logger.info("SplitTreeHostingView: Creating TerminalScrollView wrapper for terminal \(terminalView.uuid)")
                container = Ghostty.TerminalScrollView(terminalView: terminalView)
            }
            attachedContainers[identifier] = container
        } else {
            container = pane
            attachedContainers[identifier] = container
        }

        // Attach the container (for terminals, it contains the terminal view)
        let newlyAttached = container.superview !== self
        if newlyAttached {
            if let previous = container.superview as? SplitTreeHostingView,
               let wrapper = container as? Ghostty.TerminalScrollView {
                previous.keyboardSlideChanged(in: wrapper, depth: 0)
                wrapper.followSiblingKeyboard(0)
            }
            container.removeFromSuperview()

            // A non-terminal pane may carry a live child view controller. Give
            // it the destination parent before inserting its view hierarchy:
            // UIKit validates containment inside insertSubview, so repairing
            // the parent later from didMoveToWindow is already too late.
            guard pane.prepareForAttachment(to: nearestViewController()) else {
                setNeedsLayout()
                return
            }
            insertSubview(container, at: 0)
            if pane === focusedPane { needsFocusRestoration = true }
        }

        container.frame = frame
        container.setNeedsLayout()
        updateProgressBarRouting(for: identifier, container: container)

        if newlyAttached, let terminal = pane.asTerminal,
           terminal.isHerdrPane, !terminal.usesHerdrFallbackScrolling {
            herdrSurfaceMetricsDidChange()
        }

        // Mark a tmux pane as container-laid-out now that it has its real frame.
        // sizeDidChange ignores a tmux pane's size until this is set, so the
        // 800x600 placeholder sizeDidChange that fired during insertSubview
        // (didMoveToWindow, above, before this real frame) is dropped instead of
        // sending a tiny resize-pane that reflows scrollback narrow. The pane's
        // own deferred layout (from setNeedsLayout) then fires sizeDidChange at
        // the real frame with this flag set. ROOTSHELL-TMUX
        // (id=tmux-pane-defer-size-until-laid-out)
        if let terminalView = pane.asTerminal, terminalView.isTmuxPane {
            terminalView.tmuxPaneContainerLaidOut = true
        }
    }

    func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController
            }
            responder = current.next
        }
        return window?.rootViewController
    }

    private func refreshProgressBarRouting() {
        for (identifier, container) in attachedContainers {
            updateProgressBarRouting(for: identifier, container: container)
        }
    }

    private func updateProgressBarRouting(for identifier: ObjectIdentifier, container: UIView) {
        guard let scrollView = container as? Ghostty.TerminalScrollView else { return }
        let focusedID = focusedPane.map(ObjectIdentifier.init)
        let suppressesLocalBar = routesFocusedProgressToIntegratedEdge
            && isActiveTab
            && focusedID == identifier
        scrollView.progressBarPosition = progressBarPosition
        scrollView.setProgressBarPresentationSuppressed(suppressesLocalBar)
    }

    func frames(
        for bounds: CGRect,
        ratio: CGFloat,
        direction: SplitTree<SplitPaneView>.Direction
    ) -> (CGRect, CGRect, CGRect) {
        switch direction {
        case .horizontal:
            let availableWidth = max(bounds.width - Self.dividerVisibleThickness, 0)
            let leftWidth = (availableWidth * ratio).rounded(.towardZero)
            let rightWidth = availableWidth - leftWidth

            let left = CGRect(
                x: bounds.minX,
                y: bounds.minY,
                width: leftWidth,
                height: bounds.height
            )

            let divider = CGRect(
                x: left.maxX,
                y: bounds.minY,
                width: Self.dividerVisibleThickness,
                height: bounds.height
            )

            let right = CGRect(
                x: divider.maxX,
                y: bounds.minY,
                width: rightWidth,
                height: bounds.height
            )

            return (left.integral, right.integral, divider.integral)

        case .vertical:
            let availableHeight = max(bounds.height - Self.dividerVisibleThickness, 0)
            let topHeight = (availableHeight * ratio).rounded(.towardZero)
            let bottomHeight = availableHeight - topHeight

            let top = CGRect(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: topHeight
            )

            let divider = CGRect(
                x: bounds.minX,
                y: top.maxY,
                width: bounds.width,
                height: Self.dividerVisibleThickness
            )

            let bottom = CGRect(
                x: bounds.minX,
                y: divider.maxY,
                width: bounds.width,
                height: bottomHeight
            )

            return (top.integral, bottom.integral, divider.integral)
        }
    }

    private func addDivider(
        for node: SplitTree<SplitPaneView>.Node,
        direction: SplitTree<SplitPaneView>.Direction,
        visibleFrame: CGRect,
        parentBounds: CGRect,
        displayRatio: Double? = nil
    ) {
        let dividerView = dequeueDivider()
        dividerView.configure(
            with: node,
            direction: direction,
            visibleFrame: visibleFrame,
            parentBounds: parentBounds,
            visibleThickness: Self.dividerVisibleThickness,
            touchThickness: dividerTouchThickness,
            minSplitSize: minSplitSize,
            color: dividerColor
        )
        if let drag = dividerDrags[ObjectIdentifier(dividerView)], drag.isProjected {
            dividerView.previewProjectedDrag(offset: drag.previewOffset(horizontal: direction == .horizontal))
        }

        dividerView.onResize = { [weak self, weak dividerView] node, ratio in
            guard let self, let dividerView, case .split(let split) = node else { return }
            let id = ObjectIdentifier(dividerView)
            var drag = self.dividerDrags[id] ?? HerdrGeometry.DividerDrag(
                layoutRatio: split.ratio, displayRatio: displayRatio, parentBounds: dividerView.parentBounds)
            drag.update(ratio: ratio)
            self.dividerDrags[id] = drag
            if let layoutRatio = drag.localLayoutRatio {
                self.onResize?(node, layoutRatio)
            } else {
                // Show the intended movement without changing ownership
                // measurements or resizing terminals ahead of the server.
                dividerView.previewProjectedDrag(offset: drag.previewOffset(horizontal: split.direction == .horizontal))
            }
        }
        dividerView.onResizeEnd = { [weak self, weak dividerView] node, ratio in
            guard let self else { return }
            let drag = dividerView.flatMap { self.dividerDrags.removeValue(forKey: ObjectIdentifier($0)) }
            dividerView?.previewProjectedDrag(offset: 0)
            self.commitDividerToTmux(
                node: node,
                ratio: ratio,
                startRatio: drag?.startRatio,
                parentBounds: drag?.parentBounds ?? dividerView?.parentBounds
            )
        }
        dividerView.onTouchTap = { [weak self] in
            self?.paneRearrangement.revealTouchHandles()
        }

        bringSubviewToFront(dividerView)
    }

    private func dequeueDivider() -> SplitDividerHandleView {
        if dividerReuseIndex < dividerViews.count {
            let view = dividerViews[dividerReuseIndex]
            dividerReuseIndex += 1
            view.isHidden = false
            return view
        }

        let handle = SplitDividerHandleView()
        dividerViews.append(handle)
        dividerReuseIndex += 1
        addSubview(handle)
        return handle
    }

    private func hideUnusedDividers(from index: Int) {
        guard index < dividerViews.count else { return }
        for idx in index..<dividerViews.count {
            dividerViews[idx].isHidden = true
        }
    }

    private func cleanupTerminalViews(keeping identifiers: Set<ObjectIdentifier>) {
        // Clean up attached containers for panes that are no longer in use
        var containersToRemove: [ObjectIdentifier] = []
        for (identifier, container) in attachedContainers {
            if !identifiers.contains(identifier) {
                // Pane left the tree while checked out for full screen (close
                // or transfer mid-takeover): the full-screen controller owns
                // its teardown; drop the bookkeeping without yanking the pane
                // out of the takeover container.
                if let pane = container as? SplitPaneView, pane.isDetachedForFullScreen {
                    borderEligibility.removeValue(forKey: identifier)
                    containersToRemove.append(identifier)
                    continue
                }
                Ghostty.logger.debug("SplitTreeHostingView: Removing container for unused pane")
                // A pane that went to float lives in its group's chrome now.
                if container.superview === self {
                    (container as? Ghostty.TerminalScrollView)?
                        .setProgressBarPresentationSuppressed(false)
                    container.removeFromSuperview()
                }
                borderEligibility.removeValue(forKey: identifier)
                containersToRemove.append(identifier)
            }
        }

        // Remove from dictionary
        for identifier in containersToRemove {
            attachedContainers.removeValue(forKey: identifier)
        }
    }

    private func recomputeBorderEligibility() {
        guard let tree else {
            borderEligibility.removeAll()
            return
        }
        let rootNode = tree.zoomed ?? tree.root
        guard let rootNode else {
            borderEligibility.removeAll()
            return
        }

        var newEligibility: [ObjectIdentifier: Bool] = [:]
        func walk(_ node: SplitTree<SplitPaneView>.Node, isRoot: Bool) {
            switch node {
            case .leaf(let view):
                newEligibility[ObjectIdentifier(view)] = !isRoot
            case .split(let split):
                walk(split.left, isRoot: false)
                walk(split.right, isRoot: false)
            }
        }
        walk(rootNode, isRoot: rootNode == tree.root)
        borderEligibility = newEligibility
    }

    static let inactiveTerminalOpacity = 0.7
    /// Set while a focus effect starts, so the dimming moves with it.
    private var easesPaneDimming = false

    private func applyFocusAppearance(to pane: SplitPaneView, showBorder: Bool) {
        let identifier = ObjectIdentifier(pane)
        let isFocused = pane === focusedPane

        // Apply border to the attached container instead of the pane directly
        guard let container = attachedContainers[identifier] else { return }

        // Fade the terminal inside its wrapper so the card and focus chrome
        // stay opaque. A zoomed leaf can still be eligible for a border.
        if let terminal = pane.asTerminal, container.superview === self {
            terminal.easesDimming = easesPaneDimming
            terminal.isDimmedInSplit = showBorder && tree?.zoomed == nil && focusedPane != nil && !isFocused
                && !pane.isDetachedForFullScreen && SettingsStore.shared.value(Settings.Window.dimInactivePanes)
            terminal.easesDimming = false
        }

        // Checked out for full screen: never paint a focus border around the
        // window-level takeover (for non-terminal panes the container IS the
        // pane); exit re-applies through normal layout.
        if pane.isDetachedForFullScreen {
            container.layer.borderWidth = 0
            container.layer.borderColor = UIColor.clear.cgColor
            applyCardShape(to: container, rounded: false)
            return
        }
        applyCardShape(to: container, rounded: roundsPanes)

        let style = SettingsStore.shared.value(Settings.Window.splitFocusBorderStyle)

        let border: UIView
        if let extendedBorder, extendedBorder.superview === container {
            border = extendedBorder
        } else {
            border = container
        }
        if showBorder && isFocused && style != .none && !focusBorderIsSliding {
            border.layer.borderWidth = style.borderWidth
            border.layer.borderColor = resolvedBorderColor().withAlphaComponent(style.opacity).cgColor
        } else {
            border.layer.borderWidth = 0
            border.layer.borderColor = UIColor.clear.cgColor
        }
    }

    private func applyCardShape(to container: UIView, rounded: Bool) {
        container.applyPaneCorners(rounded: rounded)
        #if targetEnvironment(macCatalyst)
        // TerminalScrollView always clips on Catalyst.
        container.clipsToBounds = rounded || container is Ghostty.TerminalScrollView
        #else
        if let scrollView = container as? Ghostty.TerminalScrollView {
            scrollView.clipsToCard = rounded
        } else {
            container.clipsToBounds = rounded
        }
        // A rubber-band pull moves the surface inside the pane; fill the
        // uncovered strip with the terminal background, square panes included,
        // so the backdrop never shows through. A translucent terminal fills just
        // that strip, at its own opacity, so the fill never stacks beneath it.
        // With Text Above Effect the pane underlay paints both instead.
        if let scrollView = container as? Ghostty.TerminalScrollView {
            let opacity = TransparencyManager.shared.terminalSurfaceOpacity
            let surface = cardSurfaceColor(for: scrollView.terminalView)
            scrollView.backgroundColor = opacity >= 1 ? surface : .clear
            scrollView.overscrollFillColor = opacity > 0 && opacity < 1 ? surface.withAlphaComponent(opacity) : nil
        }
        #endif
    }

    /// Card fills follow the pane's theme, including tab and window overrides.
    private func armCardThemeObservation() {
        withObservationTracking {
            _ = ThemeManager.shared.currentTheme
            _ = ThemeOverrideManager.shared.windowOverrides
            _ = ThemeOverrideManager.shared.tabOverrides
            _ = TransparencyManager.shared.effectiveBackgroundOpacity
            _ = TransparencyManager.shared.terminalSurfaceOpacity
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Square panes still need the overscroll fill refreshed.
                self.updateFocusAppearance()
                self.updateCardBackdrop()
                self.pushPaneUnderlay()
                self.pushIntegratedTabSurface()
                self.armCardThemeObservation()
            }
        }
    }

    private func cardSurfaceColor(for terminal: Ghostty.TerminalView) -> UIColor {
        terminal.paneBackgroundColor ?? .clear
    }

    private func updateCardBackdrop() {
        // The pane underlay draws the gaps beneath the effect instead.
        guard roundsPanes, let color = cardBackdropColor, !drawsPaneUnderlay else {
            cardBackdropView?.isHidden = true
            return
        }
        let backdrop: CardBackdropView
        if let existing = cardBackdropView {
            backdrop = existing
        } else {
            backdrop = CardBackdropView()
            cardBackdropView = backdrop
            addSubview(backdrop)
        }
        backdrop.isHidden = false
        backdrop.frame = decoratedBounds
        sendSubviewToBack(backdrop)
        backdrop.shapeLayer.path = cardGapPath()
        backdrop.shapeLayer.fillColor = color.cgColor
    }

    /// The hosting bounds minus the pane cards, for an even-odd fill.
    private func cardGapPath() -> CGPath {
        let path = UIBezierPath(rect: CGRect(origin: .zero, size: decoratedBounds.size))
        for container in attachedContainers.values where container.superview === self {
            path.append(UIBezierPath(roundedRect: decoratedFrame(container), cornerRadius: PaneCardStyle.cornerRadius))
        }
        return path.cgPath
    }

    private var drawsPaneUnderlay: Bool {
        paneUnderlay != nil && EffectManager.shared.isTextAboveEffectActive
    }

    /// Terminal pane backgrounds, which ghostty no longer draws.
    private func pushPaneUnderlay() {
        guard let paneUnderlay, drawsPaneUnderlay, let tree else { return }
        let opacity = CGFloat(TransparencyManager.shared.effectiveBackgroundOpacity)
        var panes: [PaneUnderlayModel.Pane] = []
        for pane in tree where !pane.isDetachedForFullScreen {
            guard let container = attachedContainers[ObjectIdentifier(pane)] as? Ghostty.TerminalScrollView,
                  container.superview === self, !container.isHidden else { continue }
            panes.append(.init(
                // Not the layer's radius, which doesn't report a corner configuration.
                frame: decoratedFrame(container), cornerRadius: roundsPanes ? PaneCardStyle.cornerRadius : 0,
                color: cardSurfaceColor(for: container.terminalView).withAlphaComponent(opacity)))
        }
        let gaps = roundsPanes ? cardBackdropColor.map { PaneUnderlayModel.Gaps(path: cardGapPath(), color: $0) } : nil
        paneUnderlay.update(panes: panes, gaps: gaps)
    }

    /// Top- and bottom-row pane backgrounds and where this tab sits on screen,
    /// for the selected Integrated tab to paint what lies beside it.
    private func pushIntegratedTabSurface() {
        guard let integratedTabSurface, let surfaceTabID else { return }
        guard let window, let tree else {
            integratedTabSurface.update(nil, for: surfaceTabID, from: self)
            return
        }
        var panes: [(frame: CGRect, color: UIColor)] = []
        for pane in tree where !pane.isDetachedForFullScreen {
            guard let container = attachedContainers[ObjectIdentifier(pane)] as? Ghostty.TerminalScrollView,
                  container.superview === self, !container.isHidden else { continue }
            panes.append((container.frame, cardSurfaceColor(for: container.terminalView)))
        }
        func segments(where isEdgeRow: ((frame: CGRect, color: UIColor)) -> Bool) -> [IntegratedTabSurface.Segment] {
            panes.filter(isEdgeRow)
                .sorted { $0.frame.minX < $1.frame.minX }
                .map { IntegratedTabSurface.Segment(minX: $0.frame.minX, maxX: $0.frame.maxX, color: $0.color) }
        }
        let top = panes.map(\.frame.minY).min() ?? 0
        let bottom = panes.map(\.frame.maxY).max() ?? 0
        let topSegments = segments { $0.frame.minY <= top + 1 }
        let bottomSegments = segments { $0.frame.maxY >= bottom - 1 }
        // A swipe animates this view, so read where it is on screen.
        let originX = tracksSwipe
            ? (layer.presentation() ?? layer).convert(CGPoint.zero, to: window.layer.presentation() ?? window.layer).x
            : convert(CGPoint.zero, to: nil).x
        integratedTabSurface.update(
            topSegments.isEmpty ? nil : .init(originX: originX, segments: topSegments, bottomSegments: bottomSegments),
            for: surfaceTabID, from: self)
    }

    /// The gaps between this tab's cards and where it sits on screen, so the
    /// window-wide effect leaves them to whatever lies behind the cards.
    private func pushPaneCardGaps() {
        guard let paneCardGaps, let surfaceTabID else { return }
        let cards = roundsPanes ? cardDepthCards().map { decoratedFrame($0.container) } : []
        guard cards.count > 1, let window else {
            paneCardGaps.update(nil, for: surfaceTabID, from: self)
            return
        }
        let panes = CGMutablePath()
        for card in cards {
            panes.addPath(UIBezierPath(roundedRect: card, cornerRadius: PaneCardStyle.cornerRadius).cgPath)
        }
        // A swipe animates this view, so read where it is on screen.
        let origin = tracksSwipe
            ? (layer.presentation() ?? layer).convert(CGPoint.zero, to: window.layer.presentation() ?? window.layer)
            : convert(CGPoint.zero, to: nil)
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y)
        let gaps = CGPath(rect: decoratedBounds, transform: nil).subtracting(panes)
        paneCardGaps.update(gaps.copy(using: &transform), for: surfaceTabID, from: self)
    }

    func resolvedBorderColor() -> UIColor { Self.focusBorderColor(accent: highlightColor) }

    static func focusBorderColor(accent: UIColor) -> UIColor {
        let store = SettingsStore.shared
        switch store.value(Settings.Window.splitFocusBorderColor) {
        case .accent:
            return accent
        case .gray:
            return .systemGray
        case .custom:
            // Unset hex falls back to the accent color, matching pre-store behavior.
            if store.isUserSet(Settings.Window.splitFocusBorderCustomColor.name),
               let color = UIColor(hex: store.value(Settings.Window.splitFocusBorderCustomColor)) {
                return color
            }
            return accent
        }
    }

    private func updateFocusAppearance() {
        guard let tree else { return }
        for view in tree {
            let identifier = ObjectIdentifier(view)
            let showBorder = borderEligibility[identifier] ?? false
            applyFocusAppearance(to: view, showBorder: showBorder)
        }
        // Rims step aside for the focus border.
        updateCardDepth()
        refreshFloatingCards()
        // Corner radii and host tints were just applied.
        pushPaneUnderlay()
        pushIntegratedTabSurface()
    }

    // MARK: - Card Depth

    func integratedTabJoinDidChange() {
        updateCardDepth()
    }

    @objc private func swipeFrame() {
        updateCardDepth()
        pushIntegratedTabSurface()
        pushPaneCardGaps()
    }

    /// Attached cards and whether each draws a rim (a focus border already
    /// outlines its card).
    private func cardDepthCards() -> [(container: UIView, showsRim: Bool)] {
        guard let tree else { return [] }
        let borderStyle = SettingsStore.shared.value(Settings.Window.splitFocusBorderStyle)
        var cards: [(container: UIView, showsRim: Bool)] = []
        for pane in tree where !pane.isDetachedForFullScreen {
            let identifier = ObjectIdentifier(pane)
            guard let container = attachedContainers[identifier],
                  container.superview === self, !container.isHidden else { continue }
            let bordered = pane === focusedPane && borderStyle != .none && !focusBorderIsSliding
                && (borderEligibility[identifier] ?? false)
            cards.append((container, !bordered))
        }
        return cards
    }

    private func updateCardDepth() {
        let cards = roundsPanes ? cardDepthCards() : []
        guard !cards.isEmpty else {
            cardRimView?.isHidden = true
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let rim: CardRimView
        if let existing = cardRimView {
            rim = existing
        } else {
            rim = CardRimView()
            cardRimView = rim
        }
        rim.isHidden = false
        rim.frame = decoratedBounds
        let containers = Set(attachedContainers.values.map { ObjectIdentifier($0) })
        if let topCard = subviews.last(where: { containers.contains(ObjectIdentifier($0)) }) {
            insertSubview(rim, aboveSubview: topCard)
        } else if rim.superview !== self {
            addSubview(rim)
        }

        let opening: ClosedRange<CGFloat>? = integratedTabJoin?.rect.flatMap { tabRect in
            guard let window else { return nil }
            // A swipe animates the card, so map through what is on screen.
            let rect = tracksSwipe
                ? (layer.presentation() ?? layer).convert(tabRect, from: window.layer.presentation() ?? window.layer)
                : convert(tabRect, from: nil)
            return rect.minX...rect.maxX
        }
        let keyline = UIColor(cardRimPalette.keyline(increasedContrast: cardRimIncreasedContrast))
            .resolvedColor(with: traitCollection)
        let position = integratedTabJoin?.position ?? .top
        rim.update(
            cards: cards.filter(\.showsRim).map { decoratedFrame($0.container) },
            color: keyline,
            lineWidth: 1 / max(1, traitCollection.displayScale),
            opening: opening,
            openingEdgeY: position == .bottom ? bounds.maxY : bounds.minY,
            openingPosition: position)
    }

    // MARK: - Mirror Chrome

    struct MirroredDockedChrome {
        let containerFrame: CGRect
        let borderWidth: CGFloat
        let borderColor: CGColor?
        let cornerRadius: CGFloat
        let showsCardRim: Bool
    }

    struct MirroredFloatingGroup {
        let id: String
        let contentFrame: CGRect
        let fillColor: CGColor
        let borderWidth: CGFloat
        let borderColor: CGColor?
        let cornerRadius: CGFloat
        let fillsWindow: Bool
    }

    struct MirroredDivider {
        let frame: CGRect
        let color: CGColor
    }

    /// Visual chrome and stationary container frame for a docked pane.
    func mirroredDockedChrome(for pane: SplitPaneView) -> MirroredDockedChrome {
        let identifier = ObjectIdentifier(pane)
        guard let container = attachedContainers[identifier], !pane.isDetachedForFullScreen else {
            return MirroredDockedChrome(
                containerFrame: pane.convert(pane.bounds, to: self),
                borderWidth: 0, borderColor: nil, cornerRadius: 0, showsCardRim: false)
        }
        let width = container.layer.borderWidth
        let color = width > 0 ? container.layer.borderColor : nil
        let radius: CGFloat = roundsPanes ? PaneCardStyle.cornerRadius : 0
        return MirroredDockedChrome(
            containerFrame: container.convert(container.bounds, to: self),
            borderWidth: width,
            borderColor: color,
            cornerRadius: radius,
            showsCardRim: roundsPanes && width == 0)
    }

    /// Stationary container frame for a floating pane inside its card, in host coordinates.
    func mirroredFloatingPaneFrame(for pane: SplitPaneView) -> CGRect {
        let container = floatingContainers[ObjectIdentifier(pane)] ?? pane
        return container.convert(container.bounds, to: self)
    }

    /// Visual chrome for a floating group card, drawn once around the group's content area.
    func mirroredFloatingGroup(id: String) -> MirroredFloatingGroup? {
        guard let card = floatingLayerViews[id] else { return nil }
        let contentFrame = card.contentView.convert(card.contentView.bounds, to: self)
        let fillColor = (card.surface ?? card.look.stripColor).resolvedColor(with: traitCollection).cgColor
        if card.fillsWindow {
            return MirroredFloatingGroup(
                id: id, contentFrame: contentFrame, fillColor: fillColor,
                borderWidth: 0, borderColor: nil, cornerRadius: 0, fillsWindow: true)
        }
        let radius: CGFloat = card.rounded ? PaneCardStyle.cornerRadius : 0
        if let focusBorder = card.focusBorder {
            let color = focusBorder.color.resolvedColor(with: traitCollection).cgColor
            return MirroredFloatingGroup(
                id: id, contentFrame: contentFrame, fillColor: fillColor,
                borderWidth: focusBorder.width, borderColor: color,
                cornerRadius: radius, fillsWindow: false)
        }
        let rimColor = card.look.keyline.resolvedColor(with: traitCollection).cgColor
        return MirroredFloatingGroup(
            id: id, contentFrame: contentFrame, fillColor: fillColor,
            borderWidth: 0, borderColor: rimColor, cornerRadius: radius, fillsWindow: false)
    }

    /// Active split dividers in host coordinates when dividers are visible.
    func mirroredDividers() -> [MirroredDivider] {
        guard !roundsPanes else { return [] }
        let resolved = dividerColor.resolvedColor(with: traitCollection)
        guard resolved.cgColor.alpha > 0 else { return [] }
        let cgColor = resolved.cgColor
        var result: [MirroredDivider] = []
        for divider in dividerViews where !divider.isHidden {
            let rect = divider.visibleLineRect(in: self)
            if !rect.isEmpty {
                result.append(MirroredDivider(frame: rect, color: cgColor))
            }
        }
        return result
    }

    /// Hairline rim color for rounded pane cards, resolved against this host's traits.
    var mirroredCardRimColor: UIColor {
        UIColor(cardRimPalette.keyline(increasedContrast: cardRimIncreasedContrast))
            .resolvedColor(with: traitCollection)
    }

    /// Backdrop color visible in the gaps around rounded pane cards.
    var mirroredCardBackdropColor: UIColor? {
        guard roundsPanes else { return nil }
        return (cardBackdropColor ?? floatingTheme.stripColor).resolvedColor(with: traitCollection)
    }
}

/// Even-odd fill of the hosting bounds minus the pane cards.
private final class CardBackdropView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    var shapeLayer: CAShapeLayer { layer as! CAShapeLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        shapeLayer.fillRule = .evenOdd
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Top-lit hairline rims over the pane cards. A joined Integrated tab opens
/// the straight edge beside it; its own outline carries the rim on.
final class CardRimView: UIView {
    private final class Rim {
        let host = CALayer()
        let gradient = CAGradientLayer()
        let stroke = CAShapeLayer()
        /// Even-odd: the card minus the tab's opening.
        let opening = CAShapeLayer()

        init() {
            stroke.fillColor = nil
            stroke.strokeColor = UIColor.black.cgColor
            gradient.mask = stroke
            host.addSublayer(gradient)
            opening.fillRule = .evenOdd
            host.mask = opening
        }
    }

    private var rims: [Rim] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `openingEdgeY` is the cards' top edge for a top bar, their bottom edge
    /// for a bottom bar.
    func update(cards: [CGRect], color: UIColor, lineWidth: CGFloat,
                opening: ClosedRange<CGFloat>?, openingEdgeY: CGFloat,
                openingPosition: TabBarPosition = .top, cornerRadius: CGFloat = PaneCardStyle.cornerRadius) {
        while rims.count < cards.count {
            let rim = Rim()
            layer.addSublayer(rim.host)
            rims.append(rim)
        }
        let topColor = color.cgColor
        let bottomColor = color.withAlphaComponent(color.cgColor.alpha * PaneCardStyle.rimBottomFraction).cgColor
        let radius = cornerRadius
        for (index, rim) in rims.enumerated() {
            guard index < cards.count else {
                rim.host.isHidden = true
                continue
            }
            let card = cards[index]
            let bounds = CGRect(origin: .zero, size: card.size)
            rim.host.isHidden = false
            rim.host.frame = card
            rim.gradient.frame = bounds
            rim.gradient.colors = [topColor, bottomColor]
            rim.stroke.frame = bounds
            rim.stroke.lineWidth = lineWidth
            let inset = lineWidth / 2
            rim.stroke.path = UIBezierPath(
                roundedRect: bounds.insetBy(dx: inset, dy: inset),
                cornerRadius: max(0, radius - inset)).cgPath

            // Only the straight edge of an edge-row card opens. Off-card,
            // the opening collapses toward the tab.
            let atBottom = openingPosition == .bottom
            var openingX = radius, openingWidth: CGFloat = 0
            if let opening, abs((atBottom ? card.maxY : card.minY) - openingEdgeY) < 0.5 {
                let lower = max(opening.lowerBound - card.minX, radius)
                let upper = min(opening.upperBound - card.minX, card.width - radius)
                if upper > lower {
                    openingX = lower
                    openingWidth = upper - lower
                } else if opening.lowerBound - card.minX >= card.width - radius {
                    openingX = card.width - radius
                }
            }
            let path = UIBezierPath(rect: bounds)
            let openingY = atBottom ? bounds.maxY - lineWidth * 2 : 0
            path.append(UIBezierPath(rect: CGRect(x: openingX, y: openingY, width: openingWidth, height: lineWidth * 2)))
            rim.opening.frame = bounds
            rim.opening.path = path.cgPath
        }
    }
}

// MARK: - Divider Handle

private final class SplitDividerHandleView: UIView, UIGestureRecognizerDelegate {
    var onTouchTap: (() -> Void)?
    var onResize: ((SplitTree<SplitPaneView>.Node, Double) -> Void)?
    /// Fired once when the drag finishes (commit point), so a tmux split can push
    /// the final boundary to tmux.
    var onResizeEnd: ((SplitTree<SplitPaneView>.Node, Double) -> Void)?

    private var node: SplitTree<SplitPaneView>.Node?
    private var direction: SplitTree<SplitPaneView>.Direction = .horizontal
    /// The split's region; the drag ratio is relative to it less the divider.
    private(set) var parentBounds: CGRect = .zero
    private var minSplitSize: CGFloat = 100
    private var visibleThickness: CGFloat = 2
    private var dragBounds: CGRect?

    private let visibleLine = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        visibleLine.isUserInteractionEnabled = false
        addSubview(visibleLine)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        addGestureRecognizer(doubleTap)

        pan.require(toFail: doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTouchTap(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.require(toFail: doubleTap)
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        with node: SplitTree<SplitPaneView>.Node,
        direction: SplitTree<SplitPaneView>.Direction,
        visibleFrame: CGRect,
        parentBounds: CGRect,
        visibleThickness: CGFloat,
        touchThickness: CGFloat,
        minSplitSize: CGFloat,
        color: UIColor
    ) {
        self.node = node
        self.direction = direction
        self.parentBounds = parentBounds
        self.minSplitSize = minSplitSize
        self.visibleThickness = visibleThickness

        let handleFrame: CGRect
        switch direction {
        case .horizontal:
            let width = max(touchThickness, visibleThickness)
            let originX = visibleFrame.midX - width / 2
            handleFrame = CGRect(
                x: originX,
                y: parentBounds.minY,
                width: width,
                height: parentBounds.height
            )

        case .vertical:
            let height = max(touchThickness, visibleThickness)
            let originY = visibleFrame.midY - height / 2
            handleFrame = CGRect(
                x: parentBounds.minX,
                y: originY,
                width: parentBounds.width,
                height: height
            )
        }

        frame = handleFrame.integral
        updateVisibleLine(color: color)
        isHidden = false
    }

    func extendLine(by distance: CGFloat) {
        guard direction == .horizontal else { return }
        visibleLine.frame.size.height = bounds.height + distance
    }

    private func updateVisibleLine(color: UIColor) {
        visibleLine.transform = .identity
        visibleLine.backgroundColor = color
        switch direction {
        case .horizontal:
            visibleLine.frame = CGRect(
                x: (bounds.width - visibleThickness) / 2,
                y: 0,
                width: visibleThickness,
                height: bounds.height
            )

        case .vertical:
            visibleLine.frame = CGRect(
                x: 0,
                y: (bounds.height - visibleThickness) / 2,
                width: bounds.width,
                height: visibleThickness
            )
        }
    }

    /// Only the marker moves while a foreign grid remains committed. The pan
    /// recognizer stays on its original handle until the gesture finishes.
    func previewProjectedDrag(offset: CGFloat) {
        visibleLine.transform = direction == .horizontal
            ? CGAffineTransform(translationX: offset, y: 0)
            : CGAffineTransform(translationX: 0, y: offset)
    }

    func visibleLineRect(in view: UIView) -> CGRect {
        visibleLine.convert(visibleLine.bounds, to: view)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let node else { return }
        guard let superview = superview else { return }

        let location = recognizer.location(in: superview)
        if dragBounds == nil { dragBounds = parentBounds }
        let ratio = ratio(for: location)
        onResize?(node, ratio)

        switch recognizer.state {
        case .ended, .cancelled, .failed:
            onResizeEnd?(node, ratio)
            dragBounds = nil
        default:
            break
        }
    }

    /// Only the double-tap asks. Off, it takes no touches, so taps and drags don't wait for it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        SettingsStore.shared.value(Settings.Gestures.equalizeFromDivider)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard let node else { return }
        NotificationCenter.default.post(name: .equalizeSplits, object: node.leftmostLeaf())
    }

    @objc private func handleTouchTap(_ recognizer: UITapGestureRecognizer) {
        if recognizer.state == .ended { onTouchTap?() }
    }

    private func ratio(for point: CGPoint) -> Double {
        let parentBounds = dragBounds ?? self.parentBounds
        switch direction {
        case .horizontal:
            return ratio(
                value: point.x - parentBounds.minX,
                total: parentBounds.width
            )
        case .vertical:
            return ratio(
                value: point.y - parentBounds.minY,
                total: parentBounds.height
            )
        }
    }

    private func ratio(value: CGFloat, total: CGFloat) -> Double {
        guard total > 0 else { return 0.5 }
        var fraction = value / total
        let minFraction = min(minSplitSize / total, 0.5)
        fraction = min(max(fraction, minFraction), 1 - minFraction)
        return Double(fraction)
    }
}

// MARK: - Helpers

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let createSplit = Notification.Name("com.rootshell.createSplit")
    static let navigateSplit = Notification.Name("com.rootshell.navigateSplit")
    static let sshHealthMonitoringToggled = Notification.Name("com.rootshell.sshHealthMonitoringToggled")
    static let sshHealthProbeIntervalChanged = Notification.Name("com.rootshell.sshHealthProbeIntervalChanged")
    static let closeSplit = Notification.Name("com.rootshell.closeSplit")
    static let toggleSplitZoom = Notification.Name("com.rootshell.toggleSplitZoom")
    static let equalizeSplits = Notification.Name("com.rootshell.equalizeSplits")
    static let choosePaneToZoom = Notification.Name("com.rootshell.choosePaneToZoom")
    static let togglePaneZoom = Notification.Name("com.rootshell.togglePaneZoom")
    static let choosePaneToSwap = Notification.Name("com.rootshell.choosePaneToSwap")
    static let focusSplit = Notification.Name("com.rootshell.focusSplit")
    static let resizeSplit = Notification.Name("com.rootshell.resizeSplit")
    static let newTab = Notification.Name("com.rootshell.newTab")
    static let newWindow = Notification.Name("com.rootshell.newWindow")
    static let previousTab = Notification.Name("com.rootshell.previousTab")
    static let nextTab = Notification.Name("com.rootshell.nextTab")
    static let appTabSwipeBegan = Notification.Name("com.rootshell.appTabSwipeBegan")
    static let appTabSwipeChanged = Notification.Name("com.rootshell.appTabSwipeChanged")
    static let appTabSwipeEnded = Notification.Name("com.rootshell.appTabSwipeEnded")
    static let selectTab = Notification.Name("com.rootshell.selectTab")
    static let increaseFontSize = Notification.Name("com.rootshell.increaseFontSize")
    static let decreaseFontSize = Notification.Name("com.rootshell.decreaseFontSize")
    static let resetFontSize = Notification.Name("com.rootshell.resetFontSize")
    static let startSearch = Notification.Name("com.rootshell.startSearch")
    static let openSettings = Notification.Name("com.rootshell.openSettings")
    static let duplicateTabWithSSH = Notification.Name("com.rootshell.duplicateTabWithSSH")
    static let createLocalShell = Notification.Name("com.rootshell.createLocalShell")
    static let browseHosts = Notification.Name("com.rootshell.browseHosts")
    static let browseProfiles = Notification.Name("com.rootshell.browseProfiles")
    static let openConnectionProfile = Notification.Name("com.rootshell.openConnectionProfile")
    static let ghosttyDidUpdateScrollbar = Notification.Name("com.rootshell.didUpdateScrollbar")
    static let ghosttySelectionScrollIndicatorActivity = Notification.Name("com.rootshell.selectionScrollIndicatorActivity")
    static let ghosttyDidReceiveInput = Notification.Name("com.rootshell.didReceiveInput")
    static let ghosttySessionDidChange = Notification.Name("com.rootshell.sessionDidChange")
    static let ghosttyEmbeddedMoshSessionDidChange = Notification.Name("com.rootshell.embeddedMoshSessionDidChange")
    static let ghosttyEmbeddedTrzszSessionDidChange = Notification.Name("com.rootshell.embeddedTrzszSessionDidChange")
    nonisolated static let ghosttyAttachmentUploadStateChanged = Notification.Name("com.rootshell.attachmentUploadStateChanged")
    static let bellTriggered = Notification.Name("com.rootshell.bellTriggered")
    static let toggleAIAgent = Notification.Name("com.rootshell.toggleAIAgent")
    static let toggleVoiceAgent = Notification.Name("com.rootshell.toggleVoiceAgent")
    static let toggleDictation = Notification.Name("com.rootshell.toggleDictation")
    static let toggleTabBar = Notification.Name("com.rootshell.toggleTabBar")
    static let toggleGroupMode = Notification.Name("com.rootshell.toggleGroupMode")
    static let toggleTransparency = Notification.Name("com.rootshell.toggleTransparency")
    static let toggleTitleBar = Notification.Name("com.rootshell.toggleTitleBar")
    static let toggleAutoRedact = Notification.Name("com.rootshell.toggleAutoRedact")
    static let toggleQuickSettings = Notification.Name("com.rootshell.toggleQuickSettings")
    static let openInFolder = Notification.Name("com.rootshell.openInFolder")
    static let toggleFileManager = Notification.Name("com.rootshell.toggleFileManager")
    /// Posted by a terminal with a detected path under `revealInFileManagerPathKey`.
    static let revealInFileManager = Notification.Name("com.rootshell.revealInFileManager")
    static let revealInFileManagerPathKey = "path"
    static let toggleIPLookup = Notification.Name("com.rootshell.toggleIPLookup")
    static let toggleHTTPCapture = Notification.Name("com.rootshell.toggleHTTPCapture")
    static let toggleAgentInbox = Notification.Name("com.rootshell.toggleAgentInbox")
    static let toggleGitDiff = Notification.Name("com.rootshell.toggleGitDiff")
    static let toggleImageGallery = Notification.Name("com.rootshell.toggleImageGallery")
    static let reopenClosedTab = Notification.Name("com.rootshell.reopenClosedTab")
    static let toggleThemePicker = Notification.Name("com.rootshell.toggleThemePicker")
    static let toggleClipboardManager = Notification.Name("com.rootshell.toggleClipboardManager")
    static let toggleBackgroundEffect = Notification.Name("com.rootshell.toggleBackgroundEffect")
    static let toggleBrightnessBoostHUD = Notification.Name("com.rootshell.toggleBrightnessBoostHUD")
    static let terminalLayoutInvalidation = Notification.Name("com.rootshell.terminalLayoutInvalidation")
    static let terminalBottomInsetInvalidated = Notification.Name("com.rootshell.terminalBottomInsetInvalidated")
    static let touchModeChanged = Notification.Name("com.rootshell.touchModeChanged")
    static let keyboardToolbarHardwareSettingChanged = Notification.Name("com.rootshell.keyboardToolbarHardwareSettingChanged")
    static let showTabSwitcher = Notification.Name("com.rootshell.showTabSwitcher")
    static let toggleTabExpose = Notification.Name("com.rootshell.toggleTabExpose")
    static let previousGroup = Notification.Name("com.rootshell.previousGroup")
    static let nextGroup = Notification.Name("com.rootshell.nextGroup")
    static let tabSwitcherVisibilityChanged = Notification.Name("com.rootshell.tabSwitcherVisibilityChanged")
    static let toggleFullScreen = Notification.Name("com.rootshell.toggleFullScreen")
    static let showTmuxSessions = Notification.Name("com.rootshell.showTmuxSessions")
    static let discoverSessions = Notification.Name("com.rootshell.discoverSessions")
    static let detachSession = Notification.Name("com.rootshell.detachSession")
    static let detachOtherClients = Notification.Name("com.rootshell.detachOtherClients")
    static let muxSessionDidDetach = Notification.Name("com.rootshell.muxSessionDidDetach")
    static let muxAutoStartDidFallback = Notification.Name("com.rootshell.muxAutoStartDidFallback")
    static let showToolbarSettings = Notification.Name("com.rootshell.showToolbarSettings")
    static let forceASCIIKeyboardChanged = Notification.Name("com.rootshell.forceASCIIKeyboardChanged")
}

/// `ghosttyDidUpdateScrollbar` userInfo keys.
nonisolated enum ScrollbarUpdateKey {
    /// True when the update follows a user or action scroll.
    static let revealsIndicator = "revealsIndicator"
}
