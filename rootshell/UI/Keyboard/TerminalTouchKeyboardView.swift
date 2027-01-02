#if !os(visionOS) && !targetEnvironment(macCatalyst)
import RootshellEffects
import UIKit
import Combine
import SwiftUI

private struct TerminalTouchKeyboardEffectBackground: View {
    @ObservedObject var appearance: TerminalKeyboardEffectSurface.Appearance
    @ObservedObject var effect: AnyTerminalEffect
    var effectManager = EffectManager.shared

    var body: some View {
        ZStack {
            Color(uiColor: appearance.backgroundColor)
            effect.createEffectView()
                .id(effect.id)
                .blendMode(effectManager.isLightTheme ? .multiply : .plusLighter)
        }
        .environment(\.terminalEffectRetainsState, true)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// An in-app keyboard. The terminal remains first responder throughout typing.
@MainActor
protocol TerminalTouchKeyboardHost: AnyObject {
    var touchKeyboardThemeColors: ThemeManager.ThemeInfo.ThemeColors? { get }
    func touchKeyboardAppearanceDidChange()
    var touchKeyboardCanSend: Bool { get }
    var touchKeyboardSuggestionContext: TerminalTouchKeyboardModel.SuggestionContext? { get }
    var touchKeyboardPredictionContext: TerminalTouchKeyboardModel.PredictionSnapshot? { get }
    /// Modifiers held outside the keyboard, on a toolbar above it, that join its next key.
    var touchKeyboardHeldModifiers: KeyModifiers { get }
    /// Ends the ones latched for a single key, for a key that already has them in it.
    func touchKeyboardConsumeHeldModifiers()
    /// Whether the host takes Latin letters only: an address or ASCII field,
    /// or a terminal with Force ASCII Keyboard on.
    var touchKeyboardTakesLatinOnly: Bool { get }
    func touchKeyboardInsert(_ text: String)
    /// Offers a key about to be inserted as text to the host's shortcuts, with
    /// the keyboard's own modifiers. True when the host consumed it.
    func touchKeyboardConsumeShortcut(_ key: String, modifiers: KeyModifiers) -> Bool
    /// `shifted` is the layout's Shift output for a letter key; nil keeps US casing.
    /// The host adds the modifiers it holds.
    func touchKeyboardSend(_ key: String, modifiers: KeyModifiers, shifted: Character?)
    /// The same with `modifiers` and no others.
    func touchKeyboardSendExactly(_ key: String, modifiers: KeyModifiers, shifted: Character?)
    func touchKeyboardAccept(_ text: String, context: TerminalTouchKeyboardModel.SuggestionContext)
    /// The abbreviation just typed, when it is one of these.
    func touchKeyboardAbbreviation(among abbreviations: Set<String>) -> TerminalTouchKeyboardModel.SuggestionContext?
    /// Deletes that abbreviation. False when what was typed has changed since.
    func touchKeyboardErase(_ context: TerminalTouchKeyboardModel.SuggestionContext) -> Bool
    func touchKeyboardInvalidateSuggestions()
    #if canImport(FluidAudio) && !CHINA_BUILD
    /// Where the Dictation page delivers. A text field's lasts only while it has focus.
    var touchKeyboardDictationTarget: DictationTarget? { get }
    #endif
}

extension TerminalTouchKeyboardHost {
    #if canImport(FluidAudio) && !CHINA_BUILD
    var touchKeyboardDictationTarget: DictationTarget? { self as? DictationTarget }
    #endif
    var touchKeyboardThemeColors: ThemeManager.ThemeInfo.ThemeColors? { nil }
    func touchKeyboardAppearanceDidChange() {}
    var touchKeyboardPredictionContext: TerminalTouchKeyboardModel.PredictionSnapshot? { nil }
    var touchKeyboardHeldModifiers: KeyModifiers { [] }
    func touchKeyboardAbbreviation(among abbreviations: Set<String>) -> TerminalTouchKeyboardModel.SuggestionContext? { nil }
    func touchKeyboardErase(_ context: TerminalTouchKeyboardModel.SuggestionContext) -> Bool { false }
    func touchKeyboardConsumeHeldModifiers() {}
    func touchKeyboardSendExactly(_ key: String, modifiers: KeyModifiers, shifted: Character?) {
        touchKeyboardSend(key, modifiers: modifiers, shifted: shifted)
    }
    var touchKeyboardTakesLatinOnly: Bool { false }
    func touchKeyboardConsumeShortcut(_ key: String, modifiers: KeyModifiers) -> Bool { false }
    func touchKeyboardSend(_ key: String, modifiers: KeyModifiers) {
        touchKeyboardSend(key, modifiers: modifiers, shifted: nil)
    }
}

/// UIKit cancels the ordinary button tap when this recognizer starts repeating.
/// The switch key's placement, style, and layout menu. Outside the keyboard
/// window UIKit no longer cancels the touch when the menu opens, so lifting
/// would also tap the key.
private final class TerminalTouchMenuKeyButton: UIButton {
    private(set) var showedMenu = false
    /// Starts a flick off this key, when it has one to make.
    var makeFlick: ((CGPoint, TimeInterval) -> TerminalTouchKeyboardModel.Flick?)?
    var onFlickChanged: ((_ active: Bool) -> Void)?
    /// An active flick is over, made or not.
    var onFlickEnded: (() -> Void)?
    var onFlick: (() -> Void)?
    private var flick: TerminalTouchKeyboardModel.Flick?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        showedMenu = false
        flick = touches.first.flatMap { makeFlick?($0.location(in: window), $0.timestamp) }
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        trackFlick(touches, with: event)
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        trackFlick(touches, with: event)
        guard flick?.active == true, !showedMenu else {
            endFlick()
            return super.touchesEnded(touches, with: event)
        }
        // A button takes a lift well above it for a tap; this one was a flick.
        super.touchesCancelled(touches, with: event)
        endFlick()
        onFlick?()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endFlick()
        super.touchesCancelled(touches, with: event)
    }
    /// Also the keyboard's own way to drop the touch, as when it moves to another
    /// terminal: the lift that still comes must not flick there.
    override func cancelTracking(with event: UIEvent?) {
        endFlick()
        super.cancelTracking(with: event)
    }

    private func endFlick() {
        let wasActive = flick?.active == true
        flick = nil
        if wasActive { onFlickEnded?() }
    }

    private func trackFlick(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard flick != nil, !showedMenu, let touch = touches.first else { return }
        let wasActive = flick?.active
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            _ = flick?.move(to: sample.location(in: window), at: sample.timestamp)
        }
        if let active = flick?.active, active != wasActive { onFlickChanged?(active) }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        showedMenu = true
    }
}

class TerminalTouchRepeatingButton: UIButton, UIGestureRecognizerDelegate {
    override var isHighlighted: Bool {
        didSet { updateContactAppearance() }
    }
    private var repeatingContact = false
    var contactPressed: Bool { isHighlighted || repeatingContact }
    func updateContactAppearance() {}

    var repeatAction: (() -> Void)?
    private var repeatTask: Task<Void, Never>?
    private var repeatTiming = KeyRepeatTiming(delay: 0.35, interval: 0.055)
    var interactionMode: KeyboardToolbarInteractionMode = .accessory
    /// A modifier's touch may leave its key sideways, to sweep onto its neighbors.
    var allowsHorizontalTravel = false
    private var touchMode: KeyboardToolbarInteractionMode = .accessory
    private var trackedTouch: UITouch?
    private var repeatGesture: UILongPressGestureRecognizer?
    private var holdGesture: UILongPressGestureRecognizer?
    private var holdAction: (() -> Void)?
    private var touchOrigin = CGPoint.zero

    private var validTouch: Bool {
        guard let touch = trackedTouch, let window,
              window.windowScene?.activationState == .foregroundActive else { return false }
        guard touchMode == .spacedBottom else { return true }
        let point = touch.location(in: window)
        if allowsHorizontalTravel { return abs(point.y - touchOrigin.y) <= 10 }
        return bounds.contains(touch.location(in: self))
            && hypot(point.x - touchOrigin.x, point.y - touchOrigin.y) <= 10
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchMode = interactionMode
        trackedTouch = touches.first
        touchOrigin = trackedTouch?.location(in: window) ?? .zero
        guard validTouch else { cancelInteraction(); return }
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard validTouch else { cancelInteraction(); return }
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard validTouch else { cancelInteraction(); return }
        super.touchesEnded(touches, with: event)
        trackedTouch = nil
        cancelRepeat()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        // The repeating recognizer cancels UIButton's tap when it takes over.
        // Keep its contact until that recognizer ends or fails validation.
        let repeats = repeatGesture?.state == .began || repeatGesture?.state == .changed
        if repeats { repeatingContact = true }
        super.touchesCancelled(touches, with: event)
        if repeats { return }
        // The hold recognizer cancels the tap the same way, just before it acts.
        if holdGesture?.state == .began { return }
        cancelInteraction()
    }
    /// Runs whenever the contact is dropped, which need not send `.touchCancel`.
    var onInteractionCancelled: (() -> Void)?
    func cancelInteraction() {
        trackedTouch = nil
        cancelRepeat()
        cancelTracking(with: nil)
        isHighlighted = false
        onInteractionCancelled?()
    }
    func enableRepeat(_ action: @escaping () -> Void) {
        repeatAction = action
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = repeatTiming.delay
        hold.delegate = self
        repeatGesture = hold
        addGestureRecognizer(hold)
    }
    /// Reads the repeat settings before the recognizer starts timing the touch.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === repeatGesture, let repeatGesture else { return true }
        repeatTiming = .touchKeyboardKey
        repeatGesture.minimumPressDuration = repeatTiming.delay
        return repeatTiming.isEnabled
    }
    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began, validTouch {
            repeatingContact = true
            updateContactAppearance()
            repeatAction?()
            let interval = repeatTiming.interval
            repeatTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled, let self, self.validTouch else { return }
                    self.repeatAction?()
                }
            }
        } else if gesture.state != .changed || !validTouch || !bounds.contains(gesture.location(in: self)) {
            cancelInteraction()
        }
    }
    /// One action once the finger has rested `delay`, in place of the tap.
    func enableHold(after delay: TimeInterval, _ action: @escaping () -> Void) {
        holdAction = action
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleSingleHold(_:)))
        hold.minimumPressDuration = delay
        holdGesture = hold
        addGestureRecognizer(hold)
    }
    @objc private func handleSingleHold(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let valid = validTouch
        cancelInteraction()
        if valid { holdAction?() }
    }
    func cancelRepeat() {
        repeatTask?.cancel(); repeatTask = nil
        repeatingContact = false
        updateContactAppearance()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { cancelInteraction() } }
}

private extension UIScrollView {
    var overflows: Bool { contentSize.width > bounds.width + 1 || contentSize.height > bounds.height + 1 }
}

/// A drawer, or the toolbar row's scrolling middle. There keys take a touch at once, so a held
/// modifier chords with the next key, and a drag takes the touch back to
/// scroll: from any key but the joystick, and from a modifier unless it is
/// held or the drag is a sweep onto its neighbor.
private final class TerminalToolbarScrollRow: UIScrollView {
    /// Whether a drag that began on this modifier may scroll the row.
    var scrollMayBegin: ((TerminalTouchDrawerButton, _ movingRight: Bool) -> Bool)?
    /// Whether this modifier's touch is a hold or a sweep by now.
    var holdsTouch: ((TerminalTouchDrawerButton) -> Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delaysContentTouches = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func button(containing view: UIView?) -> TerminalTouchDrawerButton? {
        var current = view
        while let candidate = current, candidate !== self {
            if let button = candidate as? TerminalTouchDrawerButton { return button }
            current = candidate.superview
        }
        return nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            // The key the drag began on, not the one it has reached.
            let moved = panGestureRecognizer.translation(in: self)
            let location = gestureRecognizer.location(in: self)
            let start = hitTest(CGPoint(x: location.x - moved.x, y: location.y - moved.y), with: nil)
            if let button = button(containing: start), case .modifier = button.keycap.key.action,
               scrollMayBegin?(button, moved.x > 0) == false {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        guard !delaysContentTouches else { return super.touchesShouldCancel(in: view) }
        guard let button = button(containing: view) else { return true }
        switch button.keycap.key.action {
        case .joystick: return false
        case .modifier: return holdsTouch?(button) != true
        default: return true
        }
    }
}

/// Checks every coalesced sample, so a fast real swipe is never mistaken for a jump.
private func touchJumped(_ touch: UITouch, with event: UIEvent?, in view: UIView?) -> Bool {
    var previous = touch.previousLocation(in: view)
    for sample in event?.coalescedTouches(for: touch) ?? [touch] {
        let point = sample.location(in: view)
        if TerminalTouchKeyboardModel.isTouchJump(from: previous, to: point) { return true }
        previous = point
    }
    return false
}

/// Wait for a full stroke before cancelling a key's pending tap. Horizontal
/// strokes change pages; vertical ones resize, but only when `allowsVertical`
/// so the tools grid can still scroll.
private final class TerminalKeyboardPageSwipe: UIGestureRecognizer {
    private var origin = CGPoint.zero
    private var originTime: TimeInterval = 0
    var allowsVertical = false
    /// How far up a stroke travels before it grows the keyboard, where a shorter one flicks.
    var growTravel: CGFloat = 0
    var offset = 0
    var heightOffset = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, event.allTouches?.count == 1, let touch = touches.first else {
            state = .failed; return
        }
        origin = touch.location(in: view)
        originTime = touch.timestamp
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        // A second contact may have been rejected by the delegate (for example
        // over a toolbar control), so recheck the event before recognizing.
        guard event.allTouches?.count == 1, let touch = touches.first,
              !touchJumped(touch, with: event, in: view) else {
            state = .failed; return
        }
        let point = touch.location(in: view)
        let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let duration = touch.timestamp - originTime
        if let offset = TerminalTouchKeyboardModel.pageSwipe(translation: delta, duration: duration) {
            self.offset = offset
            state = .recognized
        } else if allowsVertical, let offset = TerminalTouchKeyboardModel.heightSwipe(
            translation: delta, duration: duration, growTravel: growTravel) {
            heightOffset = offset
            state = .recognized
        } else if !allowsVertical, abs(delta.y) > 35 {
            state = .failed
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
    override func reset() { super.reset(); offset = 0; heightOffset = 0 }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        // This includes UIKit's native floating-keyboard pinch recognizer on
        // an ancestor. A one-finger stroke must never lock out a later pinch.
        if preventedGestureRecognizer is UIPinchGestureRecognizer { return false }
        // UIKit may use a custom recognizer for its floating transition rather
        // than a UIPinchGestureRecognizer subclass. Yield to the hosting views
        // without depending on any private UIKit class name.
        if let host = preventedGestureRecognizer.view, let view,
           host !== view, view.isDescendant(of: host) { return false }
        return super.canPrevent(preventedGestureRecognizer)
    }
}

final class TerminalTouchKeyboardView: UIView, KeyboardButtonDelegate, UIGestureRecognizerDelegate {
    typealias Model = TerminalTouchKeyboardModel
    weak var host: TerminalTouchKeyboardHost? {
        didSet {
            updateAppearance()
            if toolPage == .dictation { configureDictationPane() }
            hostInputDidChange()
        }
    }
    private var palette: TerminalTouchKeyboardPalette?
    /// Steampunk keeps its brass-matched ivory/enamel caps unless explicitly opted in.
    /// Retro styles keep their signature colors and blend their neutrals toward the palette.
    private var keycapPalette: TerminalTouchKeyboardPalette? {
        // On glass, every style draws its keys in the system keyboard's colors unless asked otherwise.
        if keysTakeSystemColors { return nil }
        return switch keyboardStyle {
        case .steampunk: SettingsStore.shared.value(Settings.Keyboard.touchSteampunkThemeAwareKeycaps) ? palette : nil
        case .flat, .sculpted, .mechanical, .phosphor, .beigeBox, .neonGrid, .circuitBoard: palette
        }
    }
    var onAppearanceChanged: (() -> Void)?
    var containerBackgroundColor: UIColor { palette?.background ?? TerminalTouchKeyboardAppearance.background }

    /// The toolbar row takes the glass bar's look, as the system keyboard's does:
    /// clear glass and plain keys instead of this keyboard's style.
    private var toolbarUsesGlassBar: Bool {
        let manager = KeyboardToolbarManager.shared
        return manager.toolbarStyle.resolved == .glassBar && manager.terminalKeyboardUsesGlassBar
    }

    /// Docked, the whole keyboard turns to glass with it: nothing is painted in the
    /// terminal's colors, so its scrollback shows through wherever UIKit's keyboard
    /// backdrop lets it. The detached card keeps its own glass settings.
    var docksGlass: Bool {
        toolbarUsesGlassBar && !isFloating && !UIAccessibility.isReduceTransparencyEnabled
    }

    /// The toolbar row's band is left clear, with the glass bar's plate on it.
    private var clearsToolbarBand: Bool { docksGlass && !hidesToolbar }

    /// The keys sit on glass: docked with the glass bar, or on the detached card's
    /// glass. Either way they take the system keyboard's key colors by default.
    private var keysOnGlass: Bool {
        docksGlass || (isFloating && !UIAccessibility.isReduceTransparencyEnabled
            && SettingsStore.shared.value(Settings.Keyboard.touchFloatingGlassStyle) != .solid)
    }

    /// Keys on glass draw in the system keyboard's colors, unless the theme's are asked for.
    /// Mechanical's deck covers the glass, so only a glass toolbar brings its keys to it.
    private var keysTakeSystemColors: Bool {
        keysOnGlass && (keyboardStyle != .mechanical || toolbarUsesGlassBar) && !(palette != nil && SettingsStore.shared.value(Settings.Keyboard.touchGlassThemeKeys))
    }

    private var toolbarKeyStyle: Model.Style { toolbarUsesGlassBar ? .flat : keyboardStyle }
    weak var sequenceDelegate: KeyboardButtonDelegate?
    var onModifiersChanged: ((KeyModifiers) -> Void)?
    var onDismiss: (() -> Void)?
    var onPinHidden: (() -> Void)?
    /// A one-shot custom key finished sending and wants the keyboard for one input.
    var onOneShotKeyboard: (() -> Void)?
    /// A locked toolbar modifier was held.
    var onModifierDoublePress: ((KeyModifiers) -> Void)?
    var onSwitchKeyboard: (() -> Void)?
    var onCompose: (() -> Void)?
    var onPaste: (() -> Void)?
    var onTabs: (() -> Void)?
    var onCustomize: (() -> Void)?
    var onToolbarAction: ((String) -> Void)?
    var onHeightChanged: (() -> Void)?
    var onPageChanged: ((Model.ToolPage) -> Void)?
    /// SwiftUI already places embedded previews inside its safe area. Applying
    /// the window's insets again squeezes their keys to one side on iPhone Duo.
    var isEmbeddedPreview = false
    private var horizontalContentInsets: (leading: CGFloat, trailing: CGFloat) {
        if isFloating { return (0, 0) }
        // The SwiftUI host owns clearance, including reserved-region checks
        // when it extends below Duo's camera. UIKit's rectangular safe area
        // still reserves the entire camera column there.
        if isEmbeddedPreview { return (0, 0) }
        var left = max(safeAreaInsets.left, window?.safeAreaInsets.left ?? 0)
        var right = max(safeAreaInsets.right, window?.safeAreaInsets.right ?? 0)
        if let camera = cornerCamera {
            // Both sides, so the rows stay centered as the system keyboard's do.
            left = max(left, camera.clearance)
            right = max(right, camera.clearance)
        }
        return (left, right)
    }
    /// Duo's outer camera where it meets these keys. UIKit charges it to the
    /// bottom strip or to its side column, varying by window; like the system
    /// keyboard, keep the height and clear it from both sides.
    /// `bottomBand` is the height the camera explains when UIKit charged it to
    /// the bottom strip; padding beyond that band still belongs to the keys.
    private var cornerCamera: (clearance: CGFloat, bottomBand: CGFloat?)? {
        guard #available(iOS 27.1, *), DuoHingeEvents.isFrontDisplay,
              !isFloating, !isEmbeddedPreview, let window else { return nil }
        let keys = convert(bounds, to: window)
        let area = window.bounds
        let safe = window.safeAreaInsets
        // A corner camera leaves most of the row; anything wider is not one.
        let maxClearance = keys.width / 4
        var clearance: CGFloat = 0
        var bottomBand: CGFloat = 0
        // Cleared only by keeping the bottom inset: a side charge, or a bottom
        // region the side insets can't clear.
        var keepsBottom = false
        for camera in window.reservedRegions(kind: .occlusion).map(\.frame) where camera.intersects(keys) {
            if safe.left > 0, camera.maxX <= area.minX + safe.left + 1 {
                keepsBottom = true
                clearance = max(clearance, area.minX + safe.left - keys.minX)
            } else if safe.right > 0, camera.minX >= area.maxX - safe.right - 1 {
                keepsBottom = true
                clearance = max(clearance, keys.maxX - (area.maxX - safe.right))
            } else if safe.bottom > 0, camera.minY >= area.maxY - safe.bottom - 1 {
                let corner = camera.maxX <= keys.midX ? camera.maxX - keys.minX
                    : camera.minX >= keys.midX ? keys.maxX - camera.minX : .infinity
                if corner <= maxClearance {
                    clearance = max(clearance, corner)
                    bottomBand = max(bottomBand, area.maxY - camera.minY)
                } else {
                    keepsBottom = true
                }
            }
        }
        guard clearance > 0, clearance <= maxClearance else { return nil }
        return (clearance, keepsBottom || bottomBand == 0 ? nil : bottomBand)
    }
    /// Renders this style instead of the saved one (onboarding previews).
    var styleOverride: Model.Style? {
        didSet { if oldValue != styleOverride { refreshSettings() } }
    }
    /// Only the app-contained host supports our explicit placement requests.
    /// Native placement must remain under UIKit's control.
    var usesSystemPlacement = false {
        didSet {
            guard oldValue != usesSystemPlacement else { return }
            placementPinch?.isEnabled = !isToolbarOnly && !usesSystemPlacement
            placementDockTap?.isEnabled = !isToolbarOnly && !usesSystemPlacement
            pinchPlacement = nil
            cancelInteraction()
            refreshPlacementActions()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onHeightChanged?()
        }
    }
    private var placementPinch: UIPinchGestureRecognizer?
    private var placementDockTap: UITapGestureRecognizer?
    private var pinchPlacement: Model.Placement?
    var onPlacementRequested: ((Model.Placement) -> Void)? { didSet { refreshPlacementActions() } }
    var onFloatingDrag: ((CGPoint, Bool) -> Void)?
    /// UIKit's floating-keyboard handle in the system container; ours forwards to it.
    var systemFloatingHandle: (() -> UIView?)?
    var onFloatingDragCancelled: (() -> Void)?
    var onFloatingNudge: ((CGPoint) -> Void)?
    private(set) var isFloating = false
    var floatingAvailableHeight: CGFloat = 1000 {
        didSet { if abs(oldValue - floatingAvailableHeight) > 0.5 { setNeedsLayout() } }
    }
    /// UIKit fixes a docked input view's height while the Duo's fold divides
    /// the display, ignoring self-sizing. Set by the owning window.
    var fillsHostHeight = false {
        didSet {
            guard oldValue != fillsHostHeight else { return }
            if !fillsHostHeight {
                hostFill = nil
                // UIKit's reload asks for the self-sized height before the next layout.
                fillUsesDefaultMetrics = false
                invalidateIntrinsicContentSize()
            }
            setNeedsLayout()
        }
    }
    private var releasingDrawerDrag = false
    /// The fixed-height keyboard's toolbar takes the default metrics to match its
    /// filled keys, while they still leave each typing row its minimum height.
    /// Read only by layout, which applies a change in the same pass.
    private var fillUsesDefaultMetrics = false
    /// The fold in content coordinates while the keyboard is split around it.
    private var splitFoldSpan: ClosedRange<Double>?
    /// The typing rows are currently built as split halves.
    private var splitActive: Bool { splitFoldSpan != nil }
    /// Main toolbar columns around the fold; toolbar drawer rows snap to them.
    private var toolbarColumns: Model.SplitColumns?

    /// The half-open Duo's vertical fold, as UIKit reserves it in this view.
    /// Queried here: the app window's regions don't convert into the keyboard window.
    private var splitFoldFrame: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width }
    }

    /// iPad and the Duo's inner display can split without a fold, from the Placement menu.
    private var offersSplit: Bool {
        traitCollection.userInterfaceIdiom == .pad || (DuoHingeEvents.hasHinge && !DuoHingeEvents.isFrontDisplay)
    }
    private var splitsWithoutFold = SettingsStore.shared.value(Settings.Keyboard.touchSplit)

    private func splitLayout(leading: CGFloat, width: CGFloat)
        -> (rows: [Model.SplitRow], metrics: Model.SplitMetrics, fold: ClosedRange<Double>)? {
        guard !isFloating, !isEmbeddedPreview, window != nil else { return nil }
        let span: ClosedRange<Double>
        var hugsEdges = false
        if let fold = splitFoldFrame {
            guard fold.minX - leading > 0, fold.maxX - leading < width else { return nil }
            span = Double(fold.minX - leading)...Double(fold.maxX - leading)
        } else if splitsWithoutFold, offersSplit {
            span = Double(width / 2)...Double(width / 2)
            hugsEdges = traitCollection.userInterfaceIdiom == .pad
        } else { return nil }
        let rows = Model.splitRows(Model.rows(page: page, layout: layout, layoutKey: showsLayoutKey))
        return Model.splitMetrics(rows, width: Double(width), fold: span, hugsEdges: hugsEdges).map { (rows, $0, span) }
    }

    /// Safe-area insets plus the margins that center docked rows on a wide Duo display.
    private var contentInsets: (leading: CGFloat, trailing: CGFloat) {
        let (leading, trailing) = horizontalContentInsets
        guard !isFloating, !splitActive, DuoHingeEvents.hasHinge else { return (leading, trailing) }
        let margin = CGFloat(Model.dockedMargin(width: Double(bounds.width - leading - trailing)))
        return (leading + margin, trailing + margin)
    }

    private var frontWidth = SettingsStore.shared.value(Settings.Keyboard.touchWidthDuoFront)

    /// The Duo's front display takes a key width in portrait, docked.
    private var offersFrontWidth: Bool {
        guard !isFloating, DuoHingeEvents.isFrontDisplay, let window else { return false }
        return window.bounds.width < window.bounds.height
    }

    /// Extra margin beside the typing rows alone; the toolbar and tool pages keep the full width.
    private var typingMargin: CGFloat { offersFrontWidth && !splitActive ? frontWidth.margin : 0 }

    /// Thumb-sized keys (phone, detached card, iPad split) take phone touch rules.
    private var usesPhoneTouchRules: Bool {
        traitCollection.userInterfaceIdiom != .pad || isFloating || splitActive
    }

    /// Columns for a row inset 5pt on each side, as the toolbar and drawers are.
    private func splitColumns(count: Int, width: CGFloat) -> Model.SplitColumns? {
        splitFoldSpan.flatMap {
            Model.splitColumns(count: count, width: Double(width - 10), fold: ($0.lowerBound - 5)...($0.upperBound - 5))
        }
    }

    /// Row height and top remainder for a height UIKit fixed; nil when self-sizing.
    private var hostFill: (rowHeight: CGFloat, top: CGFloat)?
    private var contentTop: CGFloat { hostFill?.top ?? 0 }

    private(set) var isToolbarOnly = false
    private var toolbarBottomInset: CGFloat = 0
    private var showsRestore = false
    private var pinnedHidden = false
    private var toolbarInteractionMode: KeyboardToolbarInteractionMode = .accessory
    var toolbarContentHeight: CGFloat { toolbarHeight }
    /// Drawer rows up to the last one holding keys at this width, for a preview to open.
    var filledToolbarDrawerCount: Int { (toolbarDrawerKeys.lastIndex { !$0.isEmpty } ?? -1) + 1 }

    func setToolbarPresentation(only: Bool, bottomInset: CGFloat, showsRestore: Bool, pinned: Bool) {
        let changed = isToolbarOnly != only || toolbarBottomInset != bottomInset
        guard changed || self.showsRestore != showsRestore || pinnedHidden != pinned else { return }
        if isToolbarOnly != only { cancelInteraction(preservingModifiers: true) }
        isToolbarOnly = only
        if !only { warmPredictionDictionaries() }
        toolbarBottomInset = bottomInset
        self.showsRestore = showsRestore
        pinnedHidden = pinned
        placementPinch?.isEnabled = !only && !usesSystemPlacement
        placementDockTap?.isEnabled = !only && !usesSystemPlacement
        if only { setFloating(false) }
        refreshPlacementActions()
        publishModifiers()
        setNeedsLayout()
        if changed {
            invalidateIntrinsicContentSize()
            onHeightChanged?()
        }
    }

    func setToolbarInteractionMode(_ mode: KeyboardToolbarInteractionMode) {
        guard toolbarInteractionMode != mode else { return }
        cancelInteraction(preservingModifiers: true)
        toolbarInteractionMode = mode
        writingAssistanceButton.interactionMode = mode
        allToolbarRowButtons.forEach { $0.interactionMode = mode }
    }

    private var pendingPresentationOffsets: Model.PresentationState?

    var presentationState: Model.PresentationState {
        Model.PresentationState(modifiers: modifierState, page: page, layout: chosenLayout, preset: preset,
            toolPage: toolPage, toolbarDrawer: toolbarDrawerState,
            drawerOffset: pendingPresentationOffsets?.drawerOffset ?? drawer.contentOffset,
            toolbarOffsets: pendingPresentationOffsets?.toolbarOffsets ?? Dictionary(uniqueKeysWithValues:
                zip(toolbarDrawerIndices, toolbarDrawerRows).map { ($0, $1.contentOffset) }))
            .suspendingInput()
    }

    func restorePresentationState(_ state: Model.PresentationState) {
        cancelInteraction()
        page = state.page
        preset = state.preset
        presets.selectedSegmentIndex = Model.Preset.allCases.firstIndex(of: preset) ?? 0
        toolPage = toolPages.contains(state.toolPage) ? state.toolPage : .typing
        toolbarDrawerState = state.toolbarDrawer
        if chosenLayout != state.layout {
            // Another tab's layout: the keys, and what follows from the layout.
            chosenLayout = state.layout
            refreshSettings()
        } else {
            rebuildKeys()
            rebuildDrawer()
        }
        modifierState = state.suspendingInput().modifiers
        pendingPresentationOffsets = state
        publishModifiers()
        invalidateIntrinsicContentSize()
        onHeightChanged?()
        setNeedsLayout()
    }

    private var modifierState = Model.Modifiers()
    private var page = Model.Page.letters
    private var preset = Model.Preset.shell
    private var toolPage = Model.ToolPage.typing
    private var drawerOpen: Bool { toolPage != .typing }
    #if canImport(FluidAudio) && !CHINA_BUILD
    /// Created on first visit so the speech stack stays untouched until used.
    private var loadedDictationPane: TerminalDictationPaneView?
    private var dictationPane: TerminalDictationPaneView {
        if let pane = loadedDictationPane { return pane }
        let pane = TerminalDictationPaneView()
        pane.onFeedback = { [weak self] in self?.feedback() }
        pane.isHidden = true
        addSubview(pane)
        loadedDictationPane = pane
        return pane
    }
    #endif
    private var dictationEnabled = DictationSupport.isEnabled
    private var toolPages: [Model.ToolPage] {
        let pages = Model.ToolPage.pages(dictation: dictationEnabled)
        switch textFieldMode {
        case .off: return pages
        case .toolbar: return pages.filter { $0 != .shortcuts }
        case .keysOnly: return pages.filter { $0 == .typing || $0 == .dictation }
        case .toolbarCarried: return pages
        }
    }
    private var toolbarDrawerKeys: [[Model.Key]] = []
    private var configuredDrawerToggle: Model.Key?
    private var toolbarDrawerState = Model.ToolbarDrawerState.closed
    private var toolbarDrawerOpenByDefault = KeyboardToolbarManager.shared.drawerOpenByDefault
    private var toolbarDrawerRows: [UIScrollView] = []
    private var toolbarDrawerIndices: [Int] = []
    private var toolbarDrawerButtons: [[TerminalTouchDrawerButton]] = []
    private var toolbarDrawerCache: [Int: (UIScrollView, [TerminalTouchDrawerButton])] = [:]
    private var toolbarDrawerHeight: CGFloat { CGFloat(toolbarDrawerRows.count) * toolbarMetrics.toolbarDrawerRowHeight }
    private var toolbarHeight: CGFloat { hidesToolbar ? 0 : toolbarMetrics.toolbarRowHeight + toolbarDrawerHeight }
    private var configuredLeading: [Model.Key] = []
    private var configuredMain: [Model.Key] = []
    private var configuredTrailing: [Model.Key] = []
    /// A main row too long for its width scrolls between the pinned keys.
    private var configuredMainScrolls = false
    private var configuredMinimumKeyWidth = 0.0
    private var configuredScrollSwipes = false
    /// The scrolling middle of the toolbar row, built like a drawer row.
    private var toolbarMiddleRow: UIScrollView?
    private var toolbarMiddleButtons: [TerminalTouchDrawerButton] = []
    private var toolbarMiddleKeys: [Model.Key] = []
    /// One finger on the scrolling middle's modifiers, and the keys it has crossed.
    private struct MiddleSweep {
        var sweep: Model.ModifierSweep<TerminalTouchDrawerButton>
        var holdTask: Task<Void, Never>?
    }
    /// Each finger's sweep, by the key it went down on, so two held modifiers both count.
    private var middleSweeps: [ObjectIdentifier: MiddleSweep] = [:]
    /// One key's width while the row scrolls, which the drawers match.
    private var toolbarScrollUnit: CGFloat?
    private var allToolbarRowButtons: [TerminalTouchDrawerButton] {
        toolbarDrawerButtons.flatMap { $0 } + toolbarMiddleButtons
    }
    /// Keys at each end of the toolbar row that belong to a pinned section.
    private var toolbarPinned = (leading: 0, trailing: 0)
    /// Width the gaps beside the pinned sections take from the row.
    private var toolbarSectionGaps: CGFloat = 0
    private var configuredDrawers: [[Model.Key]] = []
    /// The layout slot each configured toolbar key stands for.
    private var slotsByToolbarKey: [Model.Key: KeySlot] = [:]

    /// The toolbar keys in the main row and the open drawers, for a settings preview to hit-test.
    func previewToolbarKeys() -> [ToolbarPreviewKey] {
        var keys: [ToolbarPreviewKey] = []
        func add(_ caps: some Sequence<TerminalTouchKeycap>) {
            for cap in caps {
                guard let slot = slotsByToolbarKey[cap.key] else { continue }
                keys.append(ToolbarPreviewKey(slot: slot, frame: cap.convert(cap.bounds, to: self), scrollView: nil))
            }
        }
        func add(_ buttons: [TerminalTouchDrawerButton], in row: UIScrollView, drawer: Int?) {
            for button in buttons {
                guard let slot = slotsByToolbarKey[button.keycap.key] else { continue }
                keys.append(ToolbarPreviewKey(slot: slot, frame: button.convert(button.bounds, to: self),
                                              scrollView: row, drawer: drawer))
            }
        }
        // In the order the row draws: a scrolling middle sits between the pinned ends.
        let leading = toolbarMiddleRow == nil ? controls.count : toolbarPinned.leading
        add(controls.prefix(leading))
        if let toolbarMiddleRow { add(toolbarMiddleButtons, in: toolbarMiddleRow, drawer: nil) }
        add(controls.dropFirst(leading))
        for (index, (row, buttons)) in zip(toolbarDrawerIndices, zip(toolbarDrawerRows, toolbarDrawerButtons)) {
            add(buttons, in: row, drawer: index)
        }
        return keys
    }

    /// The typing key at a point, for a settings preview to hit-test.
    func typingKey(at point: CGPoint) -> Model.Key? {
        cap(at: point).flatMap { isTypingKey($0) ? $0.key : nil }
    }

    /// Main-row keys this width sends to the drawer.
    var overflowedToolbarSlots: Set<KeySlot> {
        let shown = Set(controls.map(\.key) + toolbarMiddleKeys)
        let configured = configuredLeading + configuredMain + configuredTrailing
        return Set(configured.filter { !shown.contains($0) }.compactMap { slotsByToolbarKey[$0] })
    }
    private var rows: [[TerminalTouchKeycap]] = []
    private var controls: [TerminalTouchKeycap] = []
    private let background = UIView()
    private let floatingGlass = UIVisualEffectView()
    private let controlGlass = UIVisualEffectView()
    private var toolbarSectionPlates: [UIVisualEffectView] = []
    /// How the toolbar plate was last dressed, for plates made later.
    private var controlGlassStyle: (toolbar: UIColor, floating: Bool)?
    private var steampunkMachinery: TerminalTouchSteampunkMachineryView?
    private var retroBackdrop: TerminalTouchRetroBackdropView?
    private var mechanicalDeck: MechanicalDeckView?
    private struct GlassAppearance: Equatable {
        let toolbar: UIColor
        let background: UIColor
        let floating: Bool
        let style: Model.FloatingGlassStyle
        let tintOpacity: Double
        let reduceTransparency: Bool
        let clearToolbar: Bool
        let dockedGlass: Bool
    }
    private var glassAppearance: GlassAppearance?
    // Previews own their surface. Terminal controllers bind the surface from
    // the selected shared/per-tab state only while this keyboard is active.
    private var effectSurface: TerminalKeyboardEffectSurface? = TerminalKeyboardEffectSurface()

    func setBackgroundEffectSurface(_ surface: TerminalKeyboardEffectSurface?) {
        guard effectSurface !== surface else { return }
        effectSurface?.detach(from: self)
        effectSurface = surface
        updateBackgroundEffect()
    }
    private var effectPlacement = Model.BackgroundEffectPlacement.off
    private var effectsSuspended = UIApplication.shared.applicationState != .active
    private let drawer = TerminalToolbarScrollRow()
    private let pageIndicator = UIVisualEffectView()
    private let pageIndicatorTitle = UILabel()
    private var pageIndicatorDots: [UIView] = []
    private let heightIndicatorDots: [UIView] = Model.Height.allCases.map { _ in UIView() }
    /// Set while the HUD reports a height swipe, which shows a vertical dot column.
    private var pageIndicatorHeight: Model.Height?
    private var pageIndicatorHideTask: Task<Void, Never>?
    private let presets = UISegmentedControl(items: Model.Preset.allCases.map(\.rawValue))
    private let writingAssistanceButton = TerminalTouchRepeatingButton(type: .system)
    /// Covers the Apple Keyboard key: tap switches keyboards, hold opens the style menu.
    private let styleMenuButton = TerminalTouchMenuKeyButton(type: .custom)
    /// Covers the layout key: tap steps to the next enabled layout, hold lists them.
    private let layoutMenuButton = TerminalTouchMenuKeyButton(type: .custom)
    private let grabber = UIButton(type: .system)
    private var drawerButtons: [TerminalTouchDrawerButton] = []
    private var drawerColumns = 6
    private var allKeycaps: [TerminalTouchKeycap] {
        controls + rows.flatMap { $0 } + drawerButtons.map(\.keycap)
            + allToolbarRowButtons.map(\.keycap)
    }
    private let suggestions = UIStackView()
    private var keyboardStyle = SettingsStore.shared.value(Settings.Keyboard.touchStyle)
    private var preview = SettingsStore.shared.value(Settings.Keyboard.touchStyle).makePreview()
    private let accents = UIStackView()
    private struct HoldChoice {
        let key: Model.Key
        /// The key's second character, not an accent of its letter.
        var isSymbol = false
    }
    private var accentChoices: [HoldChoice] = []
    private var accentIndex = 0
    private let checker = UITextChecker()
    private var suggestionTask: Task<Void, Never>?
    private var drawerJoystickTask: Task<Void, Never>?
    private var drawerJoystickDirection: String?
    private var lastSuggestionContext: Model.SuggestionContext?
    private var observations = Set<AnyCancellable>()
    private var heightConstraint: NSLayoutConstraint!
    private var previousWidth: CGFloat = 0
    private(set) var layout = SettingsStore.shared.value(Settings.Keyboard.touchLayout)
    /// The host takes Latin letters only, so a Latin layout stands in for the
    /// one it would show and the layout key is gone. Neither the default nor
    /// the choice made with the key is touched.
    private var latinOnly = false
    /// What the layout key steps through. The key shows with two or more.
    private var enabledLayouts = SettingsStore.shared.value(Settings.Keyboard.touchLayout)
        .enabledLayouts(SettingsStore.shared.value(Settings.Keyboard.touchLayouts))
    private var showsLayoutKey: Bool { enabledLayouts.count > 1 }
    /// The layout the layout key chose for the tab or window this keyboard
    /// shows; nil follows the default. It travels in the presentation state
    /// and is never written to Settings.
    private var chosenLayout: Model.Layout?
    /// A layout chosen while a finger holds a modifier, until that finger lifts.
    private var pendingLayout = Model.PendingLayout()
    // Word suggestions are an English model and stay off for other layouts.
    private var suggestsWords = SettingsStore.shared.value(Settings.Keyboard.touchSuggestions)
        && SettingsStore.shared.value(Settings.Keyboard.touchLayout).usesEnglishTextModels
    /// Custom keys by the abbreviation that offers them.
    private var abbreviations = TerminalTouchKeyboardView.loadAbbreviations()
    private static func loadAbbreviations() -> [String: UUID] {
        Dictionary(KeyboardToolbarManager.shared.customKeys.compactMap { key in key.abbreviation.map { ($0, key.id) } },
                   uniquingKeysWith: { first, _ in first })
    }
    /// Whether the suggestion bar shows. Abbreviations need no language, but do need a terminal to run in.
    var suggestionsEnabled: Bool {
        suggestsWords || (!abbreviations.isEmpty && toolbarContext == .terminal
            && (textFieldMode == .off || textFieldMode == .toolbarCarried))
    }
    // Touch-down uses only dictionaries that have already been probed.
    private var predictionSetting = SettingsStore.shared.value(Settings.Keyboard.touchLetterPrediction)
    private var predictionTask: Task<Void, Never>?
    private var pendingPrediction: Model.PredictionSnapshot?
    private var predictionCache = Model.PredictionCache()
    private var typingGeometry = Model.TypingGeometry(targets: [], bounds: .zero)
    private var nextContactOrder: UInt64 = 0
    private var hapticsEnabled = SettingsStore.shared.value(Settings.Keyboard.touchHaptics)
    private var clickSoundEnabled = SettingsStore.shared.value(Settings.Keyboard.touchClickSound)
    private var characterPreviewEnabled = SettingsStore.shared.value(Settings.Keyboard.touchCharacterPreview)
    /// The cap showing its second character in place of a preview.
    private weak var flickedCap: TerminalTouchKeycap?
    private var flicksEnabled = SettingsStore.shared.value(Settings.Keyboard.touchFlicks)
    private var holdSymbolsEnabled = SettingsStore.shared.value(Settings.Keyboard.touchHoldSymbols)
    private var twoFingerSwipesEnabled = SettingsStore.shared.value(Settings.Keyboard.touchTwoFingerSwipes)
    private var cornerLabels = SettingsStore.shared.value(Settings.Keyboard.touchCornerLabels)
    private var heightSetting = TerminalTouchKeyboardView.resolvedHeightSetting()
    /// The detached keyboard sizes itself, so it keeps the default metrics.
    private var keyboardHeight: Model.Height { isFloating || fillUsesDefaultMetrics ? .large : heightSetting }
    /// The toolbar row's own size for this display, when one is chosen. It
    /// holds docked, detached and on a keys-folded toolbar alike.
    private var toolbarSize = KeyboardToolbarSize.current
    /// The toolbar's row heights: the chosen size's, or the keyboard's own.
    private var toolbarMetrics: (toolbarRowHeight: CGFloat, toolbarDrawerRowHeight: CGFloat) {
        if let rows = toolbarSize.terminalKeyboardRows { return (rows.toolbar, rows.drawer) }
        return (keyboardHeight.toolbarRowHeight, keyboardHeight.toolbarDrawerRowHeight)
    }
    private var glyphsEnabled = SettingsStore.shared.value(Settings.Keyboard.touchGlyphs)
    #if !os(visionOS)
    private lazy var haptics = TerminalTouchHaptics(strength: SettingsStore.shared.value(Settings.Keyboard.touchHapticStrength), view: self)
    #endif

    /// The modifiers one press acts with, as they were when it began: this
    /// keyboard's own, and the host's, such as the Glass Bar's.
    private struct CapturedModifiers {
        var own = 0
        var held: KeyModifiers = []
        var all: KeyModifiers { KeyModifiers(rawValue: own).union(held) }
        var isShifted: Bool { all.contains(.shift) }
    }
    private var modifiersNow: CapturedModifiers {
        CapturedModifiers(own: modifierState.rawValue, held: host?.touchKeyboardHeldModifiers ?? [])
    }

    private final class Contact {
        let initial: TerminalTouchKeycap
        var current: TerminalTouchKeycap?
        let origin: CGPoint
        /// The finger's latest position, where a Space-hold cursor drag starts.
        var latest: CGPoint
        var windowOrigin = CGPoint.zero
        var interactionMode: KeyboardToolbarInteractionMode = .accessory
        var cursorDrag: Model.CursorDrag?
        var task: Task<Void, Never>?
        var consumed = false
        var trackpad = false
        var accent = false
        /// Set once the finger moves off the choice its hold opened on.
        var slidesAccents = false
        var direction: String?
        var began: TimeInterval = 0
        /// Began during fast typing, when merged touches are likely.
        var fastTyping = false
        /// The key under the finger, where Letter Prediction made `initial` another.
        var touched: TerminalTouchKeycap
        /// Modifiers on at touch-down, without the one this touch is on.
        var modifiers = 0
        /// The host's own at touch-down, such as the Glass Bar's.
        var held: KeyModifiers = []
        /// A flick off a key that types no character, such as Shift. Text keys keep theirs in `selection`.
        var actionFlick: Model.Flick?
        var startModifiers: Int { selection?.modifiers ?? modifiers }
        var captured: CapturedModifiers { CapturedModifiers(own: startModifiers, held: held) }
        var isFlicked: Bool { selection?.flicked ?? (actionFlick?.active == true) }
        /// Movement held back while the contact may still be two merged taps.
        var deferredPoint: CGPoint?
        let order: UInt64
        var selection: Model.TouchSelection?
        /// Toolbar modifiers this touch has swiped across, starting with `initial`.
        var sweep: Model.ModifierSweep<TerminalTouchKeycap>?
        var drawerDrag: KeyboardToolbarDrawerDrag?
        var originalDrawerState: Model.ToolbarDrawerState?
        weak var drawerSelection: TerminalTouchDrawerButton?
        /// Set once the touch slid off a page key: the page to return to after typing.
        var pageSlide: Model.Page?
        init(key: TerminalTouchKeycap, point: CGPoint, order: UInt64, selection: Model.TouchSelection?) {
            initial = key; current = key; touched = key; origin = point; latest = point
            self.order = order; self.selection = selection
        }
    }
    private var contacts: [ObjectIdentifier: Contact] = [:]
    private struct TwoFingerDrag {
        let fingers: [ObjectIdentifier]
        var swipe: Model.TwoFingerSwipe
        /// The fingers have moved together, so neither types.
        var recognized = false
        /// Sends the arrow keys of a swipe that moves the cursor.
        var cursor: Model.CursorDrag?
        /// Latched modifiers last the whole swipe, so Shift selects all of it.
        var captured = CapturedModifiers()
        /// When each finger last moved. Its key learns of that only if this is no swipe.
        var moved: [ObjectIdentifier: TimeInterval] = [:]
        var expiry: Task<Void, Never>?
    }
    private var twoFingerDrag: TwoFingerDrag?
    /// Set while a page change lays out its typing rows, with the fingers on
    /// toolbar modifiers still down.
    private var rebuildsTypingRows = false
    /// A finger is on a modifier, or on a key that types when it lifts.
    private var fingersDown: Bool { modifierState.isHolding || !contacts.isEmpty }
    private var lastTextDown = -TimeInterval.infinity
    private var lastRelease: (point: CGPoint, time: TimeInterval)?
    private var canSend: Bool {
        !isHidden && window?.windowScene?.activationState == .foregroundActive && host?.touchKeyboardCanSend == true
    }
    /// Returns a parked card's focus to its terminal before the first key.
    var onReclaimFocus: (() -> Bool)?
    private var canSendReclaimingFocus: Bool {
        canSend || (onReclaimFocus?() == true && canSend)
    }
    private var compact: Bool { traitCollection.verticalSizeClass == .compact }
    private var rowHeight: CGFloat {
        if let hostFill, !isToolbarOnly { return hostFill.rowHeight }
        if isFloating {
            // Apple's floating keyboard uses phone rows, so the phone-tuned touch rules fit it.
            let phoneRow = Model.Height.large.rowHeight(verticallyCompact: false, pad: false)
            return min(phoneRow, max(28, (floatingAvailableHeight - toolbarHeight - bottomInset - (suggestionsEnabled ? 36 : 0)) / 4))
        }
        return keyboardHeight.rowHeight(verticallyCompact: compact, pad: traitCollection.userInterfaceIdiom == .pad)
    }
    private var deviceBottomInset: CGFloat {
        if let window, let band = cornerCamera?.bottomBand {
            // The side insets clear a camera UIKit charged to the window's bottom
            // strip. Padding the view adds beyond its overlap with that strip is
            // its own and stays; the overlap moves with the view's height, so
            // reading it raw would feed back into that height.
            let strip = window.safeAreaInsets.bottom
            let overlap = min(strip, max(0, convert(bounds, to: window).maxY - (window.bounds.maxY - strip)))
            // What is left of the strip counts only where the host reaches into
            // it. The host's bottom, unlike this view's, holds still while the
            // height settles.
            let host = superview ?? self
            let hostGap = max(0, window.bounds.maxY - host.convert(host.bounds, to: window).maxY)
            return max(0, safeAreaInsets.bottom - overlap) + max(0, strip - band - hostGap)
        }
        // An embedded settings preview must not inherit padding from the window's
        // bottom edge unless the keyboard actually reaches that edge.
        guard let window, convert(bounds, to: window).maxY >= window.bounds.maxY - 1 else {
            return safeAreaInsets.bottom
        }
        return max(safeAreaInsets.bottom, window.safeAreaInsets.bottom)
    }
    /// Shorter heights reclaim the home-indicator strip; a fixed height has room to spare.
    private var extendsIntoBottomSafeArea: Bool { heightSetting.usesBottomSafeArea && !fillsHostHeight }
    private var bottomInset: CGFloat { isFloating ? 44 : (extendsIntoBottomSafeArea ? 6 : max(6, deviceBottomInset)) }
    private var desiredHeight: CGFloat {
        // Claim all of a fixed height so the terminal pads for what UIKit shows.
        if hostFill != nil { return bounds.height }
        return isToolbarOnly ? toolbarHeight + toolbarBottomInset
            : toolbarHeight + rowHeight * 4 + bottomInset + (suggestionsEnabled ? 36 : 0)
    }

    private static func resolvedHeightSetting() -> Model.Height {
        Model.Height.resolved(
            inner: SettingsStore.shared.value(Settings.Keyboard.touchHeight),
            front: SettingsStore.shared.value(Settings.Keyboard.touchHeightDuoFront),
            isFrontDisplay: DuoHingeEvents.isFrontDisplay)
    }

    private func updateHostFill() {
        guard fillsHostHeight, !isFloating else {
            hostFill = nil
            fillUsesDefaultMetrics = false
            return
        }
        // Keep the last fill through UIKit's zero-size interim layouts.
        guard bounds.height > 0 else { return }
        let belowToolbar = isToolbarOnly ? toolbarBottomInset : bottomInset + (suggestionsEnabled ? 36 : 0)
        // Only the full keyboard: the compact toolbar sizes itself.
        if isToolbarOnly || hidesToolbar || toolbarSize.terminalKeyboardRows != nil {
            fillUsesDefaultMetrics = false
        } else if releasingDrawerDrag || contacts.values.contains(where: { $0.drawerDrag != nil }) {
            // Switching mid-drag would move the keys under the finger; the drag's
            // own relayout settles it after.
        } else {
            let large = Model.Height.large
            let largeToolbar = large.toolbarRowHeight + CGFloat(toolbarDrawerRows.count) * large.toolbarDrawerRowHeight
            fillUsesDefaultMetrics = (bounds.height - largeToolbar - belowToolbar) / 4
                >= CGFloat(Model.fixedHeightMinimumRowHeight)
        }
        let chrome = toolbarHeight + belowToolbar
        let fill = Model.fixedHeightLayout(height: bounds.height, chrome: chrome, rowCount: isToolbarOnly ? 0 : 4)
        hostFill = (CGFloat(fill.rowHeight), CGFloat(fill.top))
    }

    /// Ordinary text fields drop the Shortcuts page; keys-only also drops the
    /// toolbar, its drawers, and every page but Dictation. `toolbarCarried` hides
    /// the toolbar row, which the Glass Bar shows above the keys, but keeps every page.
    enum TextFieldMode { case off, toolbar, keysOnly, toolbarCarried }
    var textFieldMode: TextFieldMode {
        didSet {
            guard oldValue != textFieldMode else { return }
            cancelInteraction(preservingModifiers: preservesModifiersForModeChange)
            if !toolPages.contains(toolPage) {
                #if canImport(FluidAudio) && !CHINA_BUILD
                if toolPage == .dictation { loadedDictationPane?.paneWillHide() }
                #endif
                toolPage = .typing
            }
            controlGlass.isHidden = hidesToolbar
            rebuildPageIndicatorDots()
            loadToolbarConfiguration()
            rebuildKeys()
            rebuildDrawer()
            // The toolbar band's glass depends on whether the row shows.
            updateAppearance()
            invalidateIntrinsicContentSize()
            onHeightChanged?()
        }
    }
    private var hidesToolbar: Bool { textFieldMode == .keysOnly || textFieldMode == .toolbarCarried }
    private var preservesModifiersForModeChange = false

    /// Changes the row mode and republishes the keyboard's own modifiers, keeping
    /// any it has latched (the glass bar handing the row back on a Duo fold).
    func setTextFieldModePreservingModifiers(_ mode: TextFieldMode) {
        preservesModifiersForModeChange = true
        textFieldMode = mode
        preservesModifiersForModeChange = false
        publishModifiers()
    }

    /// Whose toolbar layout the toolbar row shows. One keyboard serves every
    /// pane in the window, so this follows whichever pane holds it.
    var toolbarContext = ToolbarContext.terminal {
        didSet {
            // A shared layout can contain actions specific to one context.
            guard oldValue != toolbarContext else { return }
            cancelInteraction(preservingModifiers: true)
            loadToolbarConfiguration()
            rebuildKeys()
            rebuildDrawer()
            invalidateIntrinsicContentSize()
            onHeightChanged?()
        }
    }

    init(textFieldMode: TextFieldMode = .off) {
        self.textFieldMode = textFieldMode
        // Supply one surface ourselves; UIKit's keyboard style adds another
        // material behind it, which washes out the native dark palette.
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 304))
        translatesAutoresizingMaskIntoConstraints = false
        isMultipleTouchEnabled = true
        floatingGlass.isUserInteractionEnabled = false
        floatingGlass.layer.cornerRadius = 24
        floatingGlass.layer.cornerCurve = .continuous
        floatingGlass.clipsToBounds = true
        floatingGlass.isHidden = true
        background.isUserInteractionEnabled = false
        background.layer.cornerRadius = 24
        background.layer.cornerCurve = .continuous
        background.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        addSubview(background)
        addSubview(floatingGlass)
        controlGlass.isUserInteractionEnabled = false
        controlGlass.isHidden = hidesToolbar
        controlGlass.layer.cornerRadius = 22
        controlGlass.layer.cornerCurve = .continuous
        controlGlass.clipsToBounds = true
        addSubview(controlGlass)
        heightConstraint = heightAnchor.constraint(equalToConstant: desiredHeight)
        heightConstraint.priority = .init(999)
        heightConstraint.isActive = true
        let pageSwipe = TerminalKeyboardPageSwipe(target: self, action: #selector(swipePage(_:)))
        pageSwipe.delegate = self
        pageSwipe.cancelsTouchesInView = true
        pageSwipe.delaysTouchesBegan = false
        addGestureRecognizer(pageSwipe)
        drawer.panGestureRecognizer.require(toFail: pageSwipe)
        presets.selectedSegmentIndex = Model.Preset.allCases.firstIndex(of: preset) ?? 0
        presets.addTarget(self, action: #selector(changePreset), for: .valueChanged)
        presets.accessibilityLabel = String(localized: "Keyboard preset")
        addSubview(presets)
        drawer.showsVerticalScrollIndicator = true
        drawer.alwaysBounceVertical = false
        addSubview(drawer)
        pageIndicator.layer.cornerRadius = 16
        pageIndicator.layer.cornerCurve = .continuous
        pageIndicator.clipsToBounds = true
        pageIndicator.isUserInteractionEnabled = false
        pageIndicator.accessibilityElementsHidden = true
        pageIndicator.alpha = 0
        pageIndicatorTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        pageIndicatorTitle.textAlignment = .center
        pageIndicatorTitle.textColor = .white
        pageIndicator.contentView.addSubview(pageIndicatorTitle)
        heightIndicatorDots.forEach { pageIndicator.contentView.addSubview($0) }
        rebuildPageIndicatorDots()
        addSubview(pageIndicator)
        suggestions.axis = .horizontal
        suggestions.distribution = .fillEqually
        addSubview(suggestions)
        preview.isUserInteractionEnabled = false
        preview.isHidden = true
        addSubview(preview)
        accents.axis = .horizontal
        accents.distribution = .fillEqually
        accents.layer.cornerRadius = 12
        accents.clipsToBounds = true
        accents.isUserInteractionEnabled = false
        accents.isHidden = true
        addSubview(accents)
        writingAssistanceButton.showsMenuAsPrimaryAction = true
        writingAssistanceButton.accessibilityLabel = String(localized: "Writing Assistance")
        addSubview(writingAssistanceButton)
        // Built on open, so nothing observes settings and a pick writes once.
        styleMenuButton.menu = UIMenu(title: String(localized: "Terminal Keyboard"), children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.keyboardMenuItems() ?? []) }
        ])
        styleMenuButton.isAccessibilityElement = false
        styleMenuButton.addAction(UIAction { [weak self] _ in self?.pressMenuKey(self?.keyboardSwitchCap, true) }, for: .touchDown)
        styleMenuButton.addAction(UIAction { [weak self] _ in self?.pressMenuKey(self?.keyboardSwitchCap, false) },
                                  for: [.touchUpInside, .touchUpOutside, .touchCancel, .menuActionTriggered])
        styleMenuButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.styleMenuButton.showedMenu, let cap = self.keyboardSwitchCap else { return }
            self.perform(cap.key)
        }, for: .primaryActionTriggered)
        addSubview(styleMenuButton)
        layoutMenuButton.menu = UIMenu(title: String(localized: "Keyboard Layout"), children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.layoutMenuItems() ?? []) }
        ])
        layoutMenuButton.isAccessibilityElement = false
        layoutMenuButton.isHidden = true
        layoutMenuButton.addAction(UIAction { [weak self] _ in self?.pressMenuKey(self?.layoutKeyCap, true) }, for: .touchDown)
        layoutMenuButton.addAction(UIAction { [weak self] _ in self?.pressMenuKey(self?.layoutKeyCap, false) },
                                   for: [.touchUpInside, .touchUpOutside, .touchCancel, .menuActionTriggered])
        // The key types nothing, so it needs no terminal to send to.
        layoutMenuButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.layoutMenuButton.showedMenu else { return }
            self.selectLayout(self.pendingLayout.next(after: self.layout, in: self.enabledLayouts))
        }, for: .primaryActionTriggered)
        addSubview(layoutMenuButton)
        installMenuKeyFlick(on: styleMenuButton) { [weak self] in self?.keyboardSwitchCap }
        installMenuKeyFlick(on: layoutMenuButton) { [weak self] in self?.layoutKeyCap }
        grabber.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        grabber.accessibilityLabel = String(localized: "Move keyboard")
        grabber.accessibilityHint = String(localized: "Drag to move. Double-tap to dock.")
        addSubview(grabber)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragFloatingKeyboard(_:)))
        drag.maximumNumberOfTouches = 1
        grabber.addGestureRecognizer(drag)
        let dock = UITapGestureRecognizer(target: self, action: #selector(dockKeyboard))
        dock.numberOfTapsRequired = 2
        dock.isEnabled = !usesSystemPlacement
        dock.require(toFail: drag)
        placementDockTap = dock
        grabber.addGestureRecognizer(dock)
        if traitCollection.userInterfaceIdiom == .pad {
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchKeyboard(_:)))
            pinch.cancelsTouchesInView = true
            pinch.delegate = self
            pinch.isEnabled = !usesSystemPlacement
            placementPinch = pinch
            addGestureRecognizer(pinch)
        }
        if #available(iOS 27.1, *) {
            // Folding moves the division region without resizing the keyboard.
            addInteraction(UIHingeInteraction { [weak self] _, _ in self?.setNeedsLayout() })
        }
        loadToolbarConfiguration()
        if KeyboardToolbarManager.shared.drawerOpenByDefault {
            toolbarDrawerState = .closed.toggled(rowCount: configuredDrawers.count,
                cycle: KeyboardToolbarManager.shared.drawerToggleMode == .cycle)
        }
        rebuildKeys()
        rebuildDrawer()
        ThemeManager.shared.themeDidChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateAppearance(); self?.rebuildDrawer()
        }.store(in: &observations)
        ThemeOverrideManager.shared.overridesDidChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateAppearance(); self?.rebuildDrawer()
        }.store(in: &observations)
        // The palette follows the backdrop showing through the terminal
        TransparencyManager.shared.transparencyDidChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateAppearance(); self?.rebuildDrawer()
        }.store(in: &observations)
        EffectManager.shared.effectDidChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateBackgroundEffect()
        }.store(in: &observations)
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange,
                     UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                     UIAccessibility.darkerSystemColorsStatusDidChangeNotification, Notification.Name.settingsDidChange,
                     Notification.Name.duoDisplayDidChange,
                     KeyboardToolbarManager.layoutDidChangeNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let changed = note.userInfo?[SettingsChange.userInfoKeys] as? [String]
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if changed == [Settings.Keyboard.touchNeonBrightness.name] {
                        self.refreshNeonBrightness()
                        return
                    }
                    if name == UIAccessibility.reduceMotionStatusDidChangeNotification
                        || name == Notification.Name.NSProcessInfoPowerStateDidChange {
                        // Changing visual policy must not cancel a held key,
                        // rebuild the hit grid, or consume sticky modifiers.
                        self.allKeycaps.forEach { $0.finishVisualTransition() }
                        self.updateSteampunkMachinery()
                        return
                    }
                    // Settings, theme and toolbar changes have their own notifications,
                    // so activation doesn't need to rebuild the keys.
                    if name == UIApplication.willResignActiveNotification {
                        self.cancelInteraction(preservingModifiers: true)
                        self.effectsSuspended = true
                        self.updateBackgroundEffect()
                        return
                    }
                    if name == UIApplication.didBecomeActiveNotification {
                        self.effectsSuspended = false
                        self.updateBackgroundEffect()
                        // A theme change while inactive couldn't reload UIKit's backdrop.
                        self.host?.touchKeyboardAppearanceDidChange()
                        // A dictionary can arrive or change while the app is away.
                        self.predictionCache.removeAll()
                        self.warmPredictionDictionaries()
                        return
                    }
                    self.refreshSettings()
                }
            }
            observations.insert(AnyCancellable { NotificationCenter.default.removeObserver(token) })
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitVerticalSizeClass.self, UITraitHorizontalSizeClass.self]) {
            (self: TerminalTouchKeyboardView, _: UITraitCollection) in
            self.cancelInteraction(preservingModifiers: true)
            self.updateAppearance()
            self.setNeedsLayout()
        }
        updateAppearance()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: desiredHeight) }

    func setFloating(_ floating: Bool) {
        let floating = floating && !isToolbarOnly
        guard isFloating != floating else { return }
        cancelInteraction(preservingModifiers: true)
        isFloating = floating
        rebuildKeys()
        layer.shadowColor = UIColor.black.cgColor
        layer.cornerRadius = floating ? 24 : 0
        layer.cornerCurve = .continuous
        layer.shadowOpacity = floating ? 0.25 : 0
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 6)
        refreshPlacementActions()
        updateAppearance()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// The UIInputView root owns height, including zero-height hardware mode.
    /// A second height constraint on the content competes with that collapse.
    func useContainerSizing() {
        heightConstraint.isActive = false
    }

    private func refreshPlacementActions() {
        let keyboardSwitch = rows.flatMap { $0 }.first { $0.key.action == .switchKeyboard }
        grabber.accessibilityHint = usesSystemPlacement
            ? String(localized: "Drag to move.")
            : String(localized: "Drag to move. Double-tap to dock.")
        guard !isToolbarOnly, onPlacementRequested != nil else {
            keyboardSwitch?.accessibilityCustomActions = nil
            grabber.accessibilityCustomActions = nil
            return
        }
        keyboardSwitch?.accessibilityCustomActions = usesSystemPlacement ? nil : [UIAccessibilityCustomAction(name: isFloating ? String(localized: "Dock Keyboard") : String(localized: "Float Keyboard")) { [weak self] _ in
            guard let self else { return false }
            self.cancelInteraction()
            self.onPlacementRequested?(self.isFloating ? .docked : .floating)
            return true
        }]
        // UIKit's handle has no step-by-step move to forward.
        guard !usesSystemPlacement else {
            grabber.accessibilityCustomActions = nil
            return
        }
        grabber.accessibilityCustomActions = [
            (String(localized: "Move left"), CGPoint(x: -44, y: 0)),
            (String(localized: "Move right"), CGPoint(x: 44, y: 0)),
            (String(localized: "Move up"), CGPoint(x: 0, y: -44)),
            (String(localized: "Move down"), CGPoint(x: 0, y: 44))
        ].map { name, offset in UIAccessibilityCustomAction(name: name) { [weak self] _ in
            self?.onFloatingNudge?(offset); return true
        } }
    }

    @objc private func pinchKeyboard(_ gesture: UIPinchGestureRecognizer) {
        guard !isToolbarOnly, !usesSystemPlacement, onPlacementRequested != nil else { return }
        if gesture.state == .began {
            cancelInteraction()
            pinchPlacement = isFloating ? .floating : .docked
        }
        defer {
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                pinchPlacement = nil
            }
        }
        // Reparenting or reloading an input root while recognition is still in
        // progress can cancel/reenter UIKit's own input transition. Finish the
        // gesture first, then move containers on the next main-queue turn.
        guard gesture.state == .ended, let initialPlacement = pinchPlacement else { return }
        let destination = Model.placementAfterPinch(gesture.scale, from: initialPlacement)
        guard destination != initialPlacement else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.usesSystemPlacement, self.window != nil,
                  self.isFloating == (initialPlacement == .floating) else { return }
            self.onPlacementRequested?(destination)
        }
    }

    @objc private func dockKeyboard() {
        guard !usesSystemPlacement else { return }
        onPlacementRequested?(.docked)
    }

    @objc private func dragFloatingKeyboard(_ gesture: UIPanGestureRecognizer) {
        guard isFloating, !usesSystemPlacement else { return }
        let translation = gesture.translation(in: superview)
        switch gesture.state {
        case .began, .changed: onFloatingDrag?(translation, false)
        case .ended: onFloatingDrag?(translation, true)
        case .cancelled, .failed: onFloatingDragCancelled?()
        default: break
        }
    }

    /// Prediction reads the dictionaries of the layout on screen, so it follows
    /// the layout key too, and does nothing where the device has none for it.
    private func refreshPrediction(layoutChanged: Bool) {
        let setting = SettingsStore.shared.value(Settings.Keyboard.touchLetterPrediction)
        if predictionSetting != setting {
            cancelInteraction(preservingModifiers: true)
            predictionSetting = setting
        }
        // Another layout weighs the same prefix differently.
        if layoutChanged { predictionCache.removeAll() }
        warmPredictionDictionaries()
        updatePrediction()
    }

    /// Relights the keys in place: rebuilding them for every step of the slider makes the keyboard flash.
    private func refreshNeonBrightness() {
        guard keyboardStyle == .neonGrid else { return }
        allKeycaps.forEach { $0.updateColor() }
        preview.palette = keycapPalette
        updateModifierAppearance()
        retroBackdrop?.setNeedsLayout()
    }

    private func refreshSettings() {
        let style = styleOverride ?? SettingsStore.shared.value(Settings.Keyboard.touchStyle)
        if keyboardStyle != style {
            cancelInteraction(preservingModifiers: true)
            keyboardStyle = style
            preview.removeFromSuperview()
            preview = style.makePreview()
            preview.isHidden = true
            addSubview(preview)
        }
        let defaultLayout = SettingsStore.shared.value(Settings.Keyboard.touchLayout)
        let storedLayouts = SettingsStore.shared.value(Settings.Keyboard.touchLayouts)
        latinOnly = host?.touchKeyboardTakesLatinOnly == true
        let shownLayout = defaultLayout.shown(choice: chosenLayout, stored: storedLayouts)
        // A choice Settings took out of the enabled layouts is over.
        if shownLayout != chosenLayout { chosenLayout = nil }
        let layout = latinOnly && !shownLayout.isLatin ? defaultLayout.latinLayout(storedLayouts) : shownLayout
        let enabledLayouts = latinOnly ? [layout] : defaultLayout.enabledLayouts(storedLayouts)
        // The layout key is a key like 123: Ctrl, then the key, then a letter is one chord.
        let layoutChanged = self.layout != layout
        if layoutChanged || self.enabledLayouts != enabledLayouts {
            cancelInteraction(preservingModifiers: true)
            self.layout = layout
            self.enabledLayouts = enabledLayouts
        }
        refreshPrediction(layoutChanged: layoutChanged)
        let suggestsWords = SettingsStore.shared.value(Settings.Keyboard.touchSuggestions) && layout.usesEnglishTextModels
        let abbreviations = Self.loadAbbreviations()
        if self.suggestsWords != suggestsWords || self.abbreviations != abbreviations {
            self.suggestsWords = suggestsWords
            self.abbreviations = abbreviations
            lastSuggestionContext = nil
            host?.touchKeyboardInvalidateSuggestions()
            updateSuggestions()
        }
        let dictation = DictationSupport.isEnabled
        if dictationEnabled != dictation {
            dictationEnabled = dictation
            if !dictation && toolPage == .dictation {
                #if canImport(FluidAudio) && !CHINA_BUILD
                loadedDictationPane?.paneWillHide()
                #endif
                toolPage = .typing
            }
            rebuildPageIndicatorDots()
        }
        drawer.delaysContentTouches = !keyboardStyle.keysFollowFingers
        hapticsEnabled = SettingsStore.shared.value(Settings.Keyboard.touchHaptics)
        haptics.strength = SettingsStore.shared.value(Settings.Keyboard.touchHapticStrength)
        clickSoundEnabled = SettingsStore.shared.value(Settings.Keyboard.touchClickSound)
        characterPreviewEnabled = SettingsStore.shared.value(Settings.Keyboard.touchCharacterPreview)
        flicksEnabled = SettingsStore.shared.value(Settings.Keyboard.touchFlicks)
        holdSymbolsEnabled = SettingsStore.shared.value(Settings.Keyboard.touchHoldSymbols)
        twoFingerSwipesEnabled = SettingsStore.shared.value(Settings.Keyboard.touchTwoFingerSwipes)
        cornerLabels = SettingsStore.shared.value(Settings.Keyboard.touchCornerLabels)
        let splits = SettingsStore.shared.value(Settings.Keyboard.touchSplit)
        if splitsWithoutFold != splits {
            cancelInteraction(preservingModifiers: true)
            splitsWithoutFold = splits
        }
        let frontWidth = SettingsStore.shared.value(Settings.Keyboard.touchWidthDuoFront)
        if self.frontWidth != frontWidth {
            cancelInteraction(preservingModifiers: true)
            self.frontWidth = frontWidth
        }
        let height = Self.resolvedHeightSetting()
        let glyphs = SettingsStore.shared.value(Settings.Keyboard.touchGlyphs)
        let toolbarSize = KeyboardToolbarSize.current
        let toolbarSizeChanged = self.toolbarSize != toolbarSize
        if heightSetting != height || glyphsEnabled != glyphs || toolbarSizeChanged { cancelInteraction() }
        self.toolbarSize = toolbarSize
        heightSetting = height
        glyphsEnabled = glyphs
        loadToolbarConfiguration()
        rebuildKeys()
        updateAppearance()
        rebuildDrawer()
        setNeedsLayout()
        if toolbarSizeChanged {
            invalidateIntrinsicContentSize()
            onHeightChanged?()
        }
    }

    /// The host or the field it types into changed, and with it whether
    /// only Latin letters belong.
    func hostInputDidChange() {
        // A layout that waited was chosen for what the keyboard typed into before.
        if pendingLayout.layout != nil {
            pendingLayout.cancel()
            layoutKeyCap?.selected = false
        }
        guard (host?.touchKeyboardTakesLatinOnly == true) != latinOnly else { return }
        refreshSettings()
    }

    private func updateAppearance() {
        palette = SettingsStore.shared.value(Settings.Keyboard.touchThemeAware)
            ? (host?.touchKeyboardThemeColors ?? ThemeManager.shared.currentThemeInfo?.colors).flatMap {
                TerminalTouchKeyboardPalette(colors: $0, separatesKeys: keyboardStyle == .flat || keyboardStyle == .sculpted)
            } : nil
        let style: UIUserInterfaceStyle = palette.map { $0.isLight ? .light : .dark } ?? .unspecified
        if overrideUserInterfaceStyle != style {
            overrideUserInterfaceStyle = style
            host?.touchKeyboardAppearanceDidChange()
        }
        let toolbar = palette?.background ?? TerminalTouchKeyboardAppearance.toolbar
        let floatingStyle = SettingsStore.shared.value(Settings.Keyboard.touchFloatingGlassStyle)
        let usesFloatingGlass = keysOnGlass
        // Docked, UIKit's own keyboard backdrop behind the input view is the glass;
        // another layer on it frosts the terminal twice. The detached card has none.
        floatingGlass.isHidden = !usesFloatingGlass || docksGlass
        background.isHidden = usesFloatingGlass
        background.backgroundColor = palette?.background ?? TerminalTouchKeyboardAppearance.background
        // Paint the gaps around the glass toolbar too. A clear input root lets
        // UIKit's independently styled keyboard backdrop show through here.
        backgroundColor = usesFloatingGlass || clearsToolbarBand ? .clear : containerBackgroundColor
        let tintOpacity = Model.floatingGlassTintOpacity(SettingsStore.shared.value(Settings.Keyboard.touchFloatingGlassTintOpacity))
        let nextGlassAppearance = GlassAppearance(
            toolbar: toolbar.resolvedColor(with: traitCollection),
            background: containerBackgroundColor.resolvedColor(with: traitCollection),
            floating: isFloating, style: floatingStyle, tintOpacity: tintOpacity,
            reduceTransparency: UIAccessibility.isReduceTransparencyEnabled, clearToolbar: clearsToolbarBand,
            dockedGlass: docksGlass)
        // Replacing an identical glass effect briefly rebuilds its backdrop.
        // A new terminal input target does not require a new glass material.
        if glassAppearance != nextGlassAppearance {
            glassAppearance = nextGlassAppearance
            updateGlassAppearance(toolbar: toolbar, floatingStyle: floatingStyle,
                                  usesFloatingGlass: usesFloatingGlass, tintOpacity: tintOpacity)
        }
        pageIndicator.effect = UIAccessibility.isReduceTransparencyEnabled ? nil : UIBlurEffect(style: .systemUltraThinMaterialDark)
        pageIndicator.contentView.backgroundColor = UIColor.black.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 0.9 : 0.3)
        grabber.tintColor = palette?.toolbarInk ?? .label
        let keycapPalette = self.keycapPalette
        preview.palette = keycapPalette
        accents.backgroundColor = keycapPalette?.key ?? .secondarySystemBackground
        for cap in controls + toolbarMiddleButtons.map(\.keycap) {
            configureToolbarSurface(for: cap)
        }
        renderBakedKeys {
            (controls + rows.flatMap { $0 }).forEach { $0.palette = keycapPalette }
            (drawerButtons + allToolbarRowButtons).forEach { $0.updatePalette(keycapPalette) }
        }
        refreshWritingAssistance()
        rebuildToolbarDrawers()
        updateModifierAppearance()
        updateBackgroundEffect()
        onAppearanceChanged?()
    }

    private func updateGlassAppearance(toolbar: UIColor, floatingStyle: Model.FloatingGlassStyle,
                                       usesFloatingGlass: Bool, tintOpacity: Double) {
        if usesFloatingGlass {
            let tint = containerBackgroundColor.withAlphaComponent(CGFloat(tintOpacity))
            // One material for the whole detached card lets terminal content
            // show through the gaps without blurring the key labels themselves.
            // Docked with the glass bar, the keys sit on untinted clear glass, as the
            // row above them does: frosted or tinted glass turns solid on a light theme.
            let docked = docksGlass
            if #available(iOS 26.0, *) {
                let glass = UIGlassEffect(style: docked || floatingStyle == .clear ? .clear : .regular)
                glass.tintColor = docked ? nil : tint
                floatingGlass.effect = glass
                floatingGlass.contentView.backgroundColor = .clear
            } else {
                floatingGlass.effect = UIBlurEffect(style: docked || floatingStyle == .clear ? .systemUltraThinMaterial : .systemThinMaterial)
                floatingGlass.contentView.backgroundColor = docked ? .clear : tint
            }
        }
        configureControlGlass(controlGlass, toolbar: toolbar, usesFloatingGlass: usesFloatingGlass)
        controlGlassStyle = (toolbar, usesFloatingGlass)
        toolbarSectionPlates.forEach { configureControlGlass($0, toolbar: toolbar, usesFloatingGlass: usesFloatingGlass) }
        if !usesFloatingGlass { floatingGlass.effect = nil }
    }

    /// Configure the terminal keyboard's single toolbar plate.
    private func configureControlGlass(_ plate: UIVisualEffectView, toolbar: UIColor, usesFloatingGlass: Bool) {
        plate.layer.borderWidth = 0
        if clearsToolbarBand {
            // UIKit's keyboard backdrop behind the input view is already the glass;
            // the bar keeps only its outline, so the row is frosted once.
            plate.effect = nil
            plate.contentView.backgroundColor = .clear
            plate.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
            plate.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        } else if usesFloatingGlass {
            plate.effect = nil
            plate.contentView.backgroundColor = toolbar.withAlphaComponent(0.14)
        } else if isFloating {
            plate.effect = nil
            plate.contentView.backgroundColor = toolbar
        } else if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            let glass = UIGlassEffect(style: .clear)
            glass.tintColor = toolbar.withAlphaComponent(0.8)
            plate.effect = glass
            plate.contentView.backgroundColor = .clear
        } else if UIAccessibility.isReduceTransparencyEnabled {
            plate.effect = nil
            plate.contentView.backgroundColor = toolbar
        } else {
            plate.effect = UIBlurEffect(style: .systemThinMaterial)
            plate.contentView.backgroundColor = toolbar.withAlphaComponent(0.75)
        }
        plate.backgroundColor = .clear
    }

    /// The optional instrument sits above the glass/effect but below every key.
    /// Binding visual feedback never replaces input handlers or touch geometry.
    private func updateSteampunkMachinery() {
        updateRetroBackdrop()
        updateMechanicalDeck()
        guard keyboardStyle == .steampunk else {
            steampunkMachinery?.resetContactFeedback()
            steampunkMachinery?.removeFromSuperview()
            steampunkMachinery = nil
            return
        }
        let machine: TerminalTouchSteampunkMachineryView
        if let existing = steampunkMachinery {
            machine = existing
        } else {
            machine = TerminalTouchSteampunkMachineryView()
            steampunkMachinery = machine
            insertSubview(machine, aboveSubview: controlGlass)
        }
        machine.frame = bounds
        machine.layer.cornerRadius = isFloating ? 24 : 0
        // The detached card's footer key would read as a row of open space.
        let keys = isFloating ? [] : rows.map { $0.filter { !$0.isHidden }.map(\.frame) }
        machine.configure(palette: palette, rows: styleBackdropBands, keys: keys,
                          active: window != nil && !isHidden && !effectsSuspended)
        for case let cap as TerminalTouchSteampunkKeycap in allKeycaps {
            cap.machinery = machine
        }
    }

    /// Exclude suggestion and preset rows: their original text stays on its
    /// original background, not on a style's bed or moving artwork.
    /// These are artwork bands, not hit cells: the final band includes the
    /// bottom safe area (or floating grabber) so row-based details reach the edge.
    private var styleBackdropBands: [CGRect] {
        // A clear toolbar row keeps its band free of the style's artwork.
        var bands = hidesToolbar || clearsToolbarBand ? []
            : [CGRect(x: 0, y: contentTop, width: bounds.width, height: toolbarHeight)]
        if !isToolbarOnly {
            if drawerOpen {
                bands.append(CGRect(x: 0, y: drawer.frame.minY, width: bounds.width, height: drawer.frame.height))
            } else {
                bands += rows.compactMap { row -> CGRect? in
                    guard let first = row.first, first.frame.height > 0 else { return nil }
                    return CGRect(x: 0, y: first.frame.minY, width: bounds.width, height: first.frame.height)
                }
            }
        }
        if let last = bands.indices.last {
            bands[last].size.height = max(bands[last].height, bounds.maxY - bands[last].minY)
        }
        return bands
    }

    private func updateRetroBackdrop() {
        guard let design = keyboardStyle.retroDesign else {
            retroBackdrop?.resetContactFeedback()
            retroBackdrop?.removeFromSuperview()
            retroBackdrop = nil
            return
        }
        let backdrop: TerminalTouchRetroBackdropView
        if let existing = retroBackdrop {
            backdrop = existing
        } else {
            backdrop = TerminalTouchRetroBackdropView()
            retroBackdrop = backdrop
            insertSubview(backdrop, aboveSubview: controlGlass)
        }
        backdrop.frame = bounds
        backdrop.layer.cornerRadius = isFloating ? 24 : 0
        // Typing keys light Neon Grid's floor; toolbar keys sit over its sky.
        let lights = design == .neonGrid
            ? rows.flatMap { $0 }.filter { !$0.isHidden }.compactMap { ($0 as? TerminalTouchRetroKeycap)?.floorLight } : []
        backdrop.configure(design: design, palette: palette, rows: styleBackdropBands, keys: lights,
                           wells: design == .beigeBox ? beigeWells : [],
                           active: window != nil && !isHidden && !effectsSuspended)
        for case let cap as TerminalTouchRetroKeycap in allKeycaps {
            cap.backdrop = backdrop
        }
        if design == .beigeBox { lightBeigeCaps(over: backdrop) }
    }

    /// Where Beige Box's case opens around the keys. Keys that scroll share one
    /// opening the size of what they scroll in.
    private var beigeWells: [CGRect] {
        func footprints(_ caps: [TerminalTouchKeycap]) -> [CGRect] {
            caps.filter { !$0.isHidden }.compactMap { ($0 as? TerminalTouchRetroKeycap)?.footprint }
        }
        func strip(_ row: UIScrollView) -> CGRect {
            var frame = row.frame
            frame.size.width = min(frame.width, row.contentSize.width)
            return frame.insetBy(dx: 1.25, dy: 4)
        }
        var openings: [[CGRect]] = []
        if !clearsToolbarBand {
            openings += toolbarDrawerRows.map { [strip($0)] }
            openings.append(footprints(controls) + (toolbarMiddleRow.map { [strip($0)] } ?? []))
        }
        if drawerOpen, !isToolbarOnly {
            openings += drawer.contentSize.height > drawer.bounds.height + 1 ? [[drawer.frame]]
                : [drawerButtons.map { $0.frame.offsetBy(dx: drawer.frame.minX, dy: drawer.frame.minY) }]
        }
        return TerminalTouchRetroArtwork.beigeWells(openings + rows.map(footprints))
    }

    /// Sets each cap for its place under the lamp, then renders all of them at once.
    private func lightBeigeCaps(over backdrop: UIView) {
        let scale = traitCollection.displayScale, dark = palette.map { !$0.isLight } ?? (traitCollection.userInterfaceStyle == .dark)
        for case let cap as TerminalTouchRetroKeycap in controls + rows.flatMap({ $0 }) {
            let center = CGPoint(x: cap.frame.midX, y: cap.frame.midY)
            cap.lean = TerminalTouchRetroArtwork.beigeLean(x: center.x, width: bounds.width, scale: scale)
            cap.dim = TerminalTouchRetroArtwork.beigeDim(at: center, in: bounds.size, dark: dark)
        }
        renderBakedKeys {
            backdrop.layoutIfNeeded()
            layoutKeycaps()
        }
    }

    private func layoutKeycaps() {
        (controls + rows.flatMap { $0 }).forEach { $0.layoutIfNeeded() }
        (drawerButtons + allToolbarRowButtons).forEach { $0.layoutIfNeeded() }
    }

    /// Beige Box and Mechanical surfaces that `update` leaves without an image share one trip to the GPU.
    private func renderBakedKeys(_ update: () -> Void) {
        guard TerminalTouchBakedSurface.batch(update) else { return }
        allKeycaps.forEach { $0.updateColor() }
        retroBackdrop?.setNeedsLayout()
        configureMechanicalDeck()
    }

    private func updateMechanicalDeck() {
        guard keyboardStyle == .mechanical else {
            mechanicalDeck?.removeFromSuperview()
            mechanicalDeck = nil
            return
        }
        let deck = mechanicalDeck ?? MechanicalDeckView()
        if mechanicalDeck == nil {
            mechanicalDeck = deck
            insertSubview(deck, aboveSubview: controlGlass)
        }
        deck.frame = bounds
        deck.layer.cornerRadius = isFloating ? 24 : 0
        renderBakedKeys {
            layoutKeycaps()
            configureMechanicalDeck()
        }
    }

    /// Mills an opening for each key that stays put; keys that scroll bring their own.
    private func configureMechanicalDeck() {
        guard let deck = mechanicalDeck else { return }
        func openings(_ caps: [TerminalTouchKeycap]) -> [CGRect] {
            caps.compactMap { $0 as? TerminalTouchMechanicalKeycap }.filter { !$0.isHidden }.compactMap { cap in
                cap.superview.map { convert(cap.opening, from: $0) }
            }
        }
        var all: [CGRect] = []
        if !clearsToolbarBand, toolbarKeyStyle == .mechanical {
            all += openings(controls)
            for (row, buttons) in zip(toolbarDrawerRows, toolbarDrawerButtons) where !row.overflows { all += openings(buttons.map(\.keycap)) }
        }
        var bands = styleBackdropBands
        if drawerOpen, !isToolbarOnly {
            // Dictation is plain text, which needs its original background.
            if toolPage == .dictation { bands.removeLast() }
            else if !drawer.overflows { all += openings(drawerButtons.map(\.keycap)) }
        }
        all += openings(rows.flatMap { $0 })
        deck.configure(palette: keycapPalette, openings: all.filter { $0.width > 6 && $0.height > 6 }, bands: bands,
                       highContrast: UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high)
    }

    /// Glass, ours or UIKit's, is behind the keys: an effect keeps it visible.
    private var usesGlassBackdrop: Bool { !floatingGlass.isHidden || docksGlass }

    private func updateBackgroundEffect() {
        updateSteampunkMachinery()
        effectPlacement = SettingsStore.shared.value(Settings.Shaders.keyboardBackgroundEffect)
        guard let effectSurface, window != nil, !isHidden, !effectsSuspended,
              effectPlacement != .off, let effect = EffectManager.shared.keyboardEffect else {
            removeBackgroundEffect()
            return
        }

        // Keep glass above the effect, with the existing tint and material.
        // A detached glass keyboard must retain its transparent backdrop.
        let color: UIColor = usesGlassBackdrop ? .clear : (effectPlacement == .toolbar
            ? (palette?.background ?? TerminalTouchKeyboardAppearance.toolbar) : containerBackgroundColor)
        effectSurface.attach(to: self, above: background, effectID: ObjectIdentifier(effect), backgroundColor: color) {
            AnyView(TerminalTouchKeyboardEffectBackground(appearance: effectSurface.appearance, effect: effect))
        }
        layoutBackgroundEffect()
    }

    private func layoutBackgroundEffect() {
        guard let view = effectSurface?.contentView, view.superview === self else { return }
        // A clear toolbar row stays clear of a whole-keyboard effect too.
        view.frame = effectPlacement == .toolbar ? controlGlass.frame : (clearsToolbarBand ? background.frame : bounds)
        view.layer.cornerRadius = effectPlacement == .toolbar ? 22 : (isFloating ? 24 : 0)
    }

    private func removeBackgroundEffect() {
        effectSurface?.detach(from: self)
    }

    private func configureToolbarSurface(for cap: TerminalTouchKeycap) {
        guard let flat = cap as? TerminalTouchFlatKeycap, let style = controlGlassStyle else { return }
        flat.toolbarSurface = style.floating ? nil : style.toolbar
    }

    /// `typing` for a key of the typing rows, which the detached footer draws small too.
    private func makeCap(_ key: Model.Key, small: Bool = false, typing: Bool = false, style: Model.Style? = nil) -> TerminalTouchKeycap {
        let cap = (style ?? keyboardStyle).makeKeycap(key, small: small)
        if small { configureToolbarSurface(for: cap) }
        cap.palette = keycapPalette
        cap.activate = { [weak self, weak cap] in
            guard let self, let cap, self.canSend else { return }
            if case .modifier(let mod) = key.action {
                self.modifierState.begin(mod)
                self.modifierState.end(mod, at: ProcessInfo.processInfo.systemUptime)
                self.publishModifiers()
            } else if key.action == .joystick {
                self.showPage(.navigation)
            } else {
                self.perform(cap)
            }
        }
        cap.typingActions = { [weak self] in self?.typingAccessibilityActions(for: key, isTyping: typing) ?? [] }
        addSubview(cap)
        return cap
    }

    private func accessibilityName(of key: Model.Key) -> String {
        key.accessibility ?? layout.variantAccessibilityName(key.title) ?? key.title
    }

    /// What a flick or a hold on the key offers, for the Shift that is on when VoiceOver asks.
    private func typingAccessibilityActions(for key: Model.Key, isTyping: Bool) -> [UIAccessibilityCustomAction] {
        var text: String?
        if case .text(let typed) = key.action, typed != " " { text = typed }
        let symbol = isTyping && offersSymbol(on: key) ? currentFlickKey(for: key) : nil
        let own = text.map(legend)
        let others = holdChoices(for: text, on: key, isTyping: isTyping, shifted: isShiftOn).map(\.key)
            .filter { $0.action != symbol?.action && $0.action != own.map { .text($0) } }
        return ([symbol].compactMap { $0 } + others).map { output in
            UIAccessibilityCustomAction(name: accessibilityName(of: output)) { [weak self] _ in
                guard let self, self.canSend else { return false }
                self.performSymbol(output, from: key, with: self.modifiersNow)
                return true
            }
        }
    }

    /// The key a toolbar slot stands for; nil where it is gone or has nothing to do.
    private static func key(for slot: KeySlot, in context: ToolbarContext) -> Model.Key? {
        switch slot {
        case .custom(let id):
            guard let custom = KeyboardToolbarManager.shared.customKey(for: id) else { return nil }
            return Model.Key(title: custom.label, action: .custom(id), symbol: custom.availableIconName, accessibility: custom.label)
        case .builtIn(let id):
            guard id.isAvailable(in: context) else { return nil }
            let action: Model.Action
            let title: String
            switch id {
            case .esc: action = .key("\u{1b}"); title = "Esc"
            case .ctrl: action = .modifier(.control); title = "Ctrl"
            case .alt: action = .modifier(.alt); title = "Alt"
            case .shift: action = .modifier(.shift); title = "Shift"
            case .cmd: action = .modifier(.command); title = "Cmd"
            case .tab: action = .key("\t"); title = "Tab"
            case .arrowDrawerToggle: action = .joystick; title = id.displayName
            case .drawerToggle: action = .drawer; title = "…"
            case .dismiss: action = .dismiss; title = id.displayName
            case .tabSwitcher: action = .tabs; title = id.displayName
            case .compose: action = .compose; title = id.displayName
            case .paste: action = .paste; title = id.displayName
            default:
                title = id.category == .symbol ? id.keyValue : id.displayName
                action = id.category == .symbol ? .text(id.keyValue)
                    : (id.category == .navigation ? .key(id.keyValue) : .toolbar(id.keyValue))
            }
            return Model.Key(title: title, action: action, symbol: id.iconName, accessibility: id.displayName)
        }
    }

    private func loadToolbarConfiguration() {
        guard !hidesToolbar else {
            slotsByToolbarKey.removeAll()
            configuredDrawerToggle = nil
            configuredLeading = []
            configuredMain = []
            configuredTrailing = []
            configuredMainScrolls = false
            configuredMinimumKeyWidth = 0
            configuredDrawers = []
            toolbarDrawerState = .closed
            // Showing the toolbar again opens its drawer by default, as at creation.
            toolbarDrawerOpenByDefault = false
            return
        }
        let manager = KeyboardToolbarManager.shared
        let toolbarLayout = manager.layout(for: toolbarContext)
        slotsByToolbarKey.removeAll()
        func key(for slot: KeySlot) -> Model.Key? {
            if let id = slot.keyID, toolbarLayout.hiddenKeys.contains(id) { return nil }
            var key = Self.key(for: slot, in: toolbarContext)
            key?.glyphColor = manager.glyphColorHex(for: slot)
            if let key { slotsByToolbarKey[key] = slot }
            return key
        }
        configuredDrawerToggle = key(for: .builtIn(.drawerToggle))
        configuredLeading = (toolbarLayout.pinnedLeading ?? []).compactMap(key)
        configuredMain = toolbarLayout.mainRow.compactMap(key)
        configuredTrailing = (toolbarLayout.pinnedTrailing ?? []).compactMap(key)
        configuredMainScrolls = toolbarLayout.mainRowScrolls
        configuredMinimumKeyWidth = KeyboardToolbarSize.currentMinimumKeyWidth
        configuredScrollSwipes = toolbarLayout.scrollingModifierSwipes
        configuredDrawers = toolbarLayout.drawerRows.map { $0.compactMap(key) }
        if manager.drawerOpenByDefault && !toolbarDrawerOpenByDefault && toolbarDrawerState == .closed {
            toolbarDrawerState = .closed.toggled(rowCount: configuredDrawers.count, cycle: manager.drawerToggleMode == .cycle)
        }
        toolbarDrawerOpenByDefault = manager.drawerOpenByDefault
    }

    /// The key width the system keyboard's toolbar counts with here, at the chosen height.
    private var systemToolbarKeyWidth: Double {
        // The window's size classes pick it; a settings preview's own can differ inside a sheet.
        KeyboardSizes.accessory(traitCollection: window?.traitCollection ?? traitCollection,
                                context: toolbarContext).button.normalWidth
    }

    /// The main row scrolls once it is full. Split around a fold, it keeps its
    /// columns and overflows as before.
    private var toolbarScrolls: Bool { configuredMainScrolls && splitFoldSpan == nil }

    /// Keys the toolbar row holds at a width, for the configured layout.
    private func toolbarSlots(width: CGFloat) -> Int {
        Model.toolbarCapacity(
            width: width, keyWidth: systemToolbarKeyWidth, minimumKeyWidth: configuredMinimumKeyWidth,
            leading: configuredLeading, main: configuredMain, trailing: configuredTrailing, drawers: configuredDrawers,
            drawerToggle: configuredDrawerToggle, scrolls: toolbarScrolls, fold: splitFoldSpan)
    }

    /// The width the rows are laid out in.
    private var contentWidth: CGFloat {
        let (leading, trailing) = contentInsets
        return max(0, bounds.width - leading - trailing)
    }

    /// Keys the toolbar row holds as it is drawn now, for a settings preview to report.
    var toolbarRowCapacity: Int { toolbarSlots(width: contentWidth) }

    /// The same for a proposed layout while dragging a key in settings.
    func previewToolbarCapacity(leading: [KeySlot], main: [KeySlot], trailing: [KeySlot], drawers: [[KeySlot]]) -> Int {
        Model.toolbarCapacity(
            width: contentWidth, keyWidth: systemToolbarKeyWidth, minimumKeyWidth: configuredMinimumKeyWidth,
            leading: leading, main: main, trailing: trailing, drawers: drawers,
            drawerToggle: configuredDrawerToggle == nil ? nil : .builtIn(.drawerToggle), scrolls: toolbarScrolls,
            fold: splitFoldSpan)
    }

    /// The one fitting of the configured rows. Building the keys and checking
    /// them in layout must agree, or layout rebuilds forever.
    private func fittedToolbar(width: CGFloat) -> FittedToolbar {
        let capacity = toolbarSlots(width: width)
        if toolbarScrolls,
           let scrolling = KeyboardToolbarOverflow.scrollingLayout(
               leading: configuredLeading, main: configuredMain, trailing: configuredTrailing,
               drawers: configuredDrawers, capacity: capacity,
               drawerToggle: configuredDrawerToggle ?? Model.Key(title: "…", action: .drawer),
               keepsDrawerToggleVisible: configuredDrawerToggle != nil) {
            return FittedToolbar(caps: scrolling.leading + scrolling.trailing, drawers: scrolling.drawers,
                                 middle: scrolling.middle, leading: scrolling.leading.count,
                                 trailing: scrolling.trailing.count)
        }
        let fitted = Model.toolbarKeys(leading: configuredLeading, main: configuredMain, trailing: configuredTrailing,
            drawers: configuredDrawers, capacity: capacity, drawerToggle: configuredDrawerToggle)
        return FittedToolbar(caps: fitted.main, drawers: fitted.drawers,
                             leading: fitted.main.prefix { configuredLeading.contains($0) }.count,
                             trailing: fitted.main.reversed().prefix { configuredTrailing.contains($0) }.count)
    }

    /// The toolbar row as it fits a width.
    private struct FittedToolbar {
        /// Keys drawn as caps: the whole row, or only the pinned ends while it scrolls.
        var caps: [Model.Key]
        var drawers: [[Model.Key]]
        /// Keys in the scrolling middle; empty when the row does not scroll.
        var middle: [Model.Key] = []
        /// Caps at each end that belong to a pinned section.
        var leading = 0
        var trailing = 0
    }

    private func rebuildToolbarMiddleRow(_ keys: [Model.Key]) {
        toolbarMiddleButtons.forEach { $0.cancelRepeat() }
        let offset = toolbarMiddleRow?.contentOffset ?? .zero
        toolbarMiddleRow?.removeFromSuperview()
        toolbarMiddleRow = nil
        toolbarMiddleButtons = []
        toolbarMiddleKeys = keys
        guard !keys.isEmpty else { return }
        let row = TerminalToolbarScrollRow()
        row.contentOffset = offset
        row.showsHorizontalScrollIndicator = false
        row.alwaysBounceHorizontal = false
        row.delegate = self
        row.holdsTouch = { [weak self] in self?.middleModifierHoldsTouch($0) ?? false }
        row.scrollMayBegin = { [weak self] in self?.middleScrollMayBegin(on: $0, movingRight: $1) ?? true }
        addSubview(row)
        toolbarMiddleButtons = makeToolbarRowButtons(keys, in: row, mainRow: true)
        toolbarMiddleRow = row
    }

    private func rebuildKeys() { rebuildKeysForWidth(max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right)) }

    private func rebuildKeysForWidth(_ width: CGFloat) {
        // A finger a page change left on one of these caps ends with them.
        if contacts.values.contains(where: { $0.sweep != nil }) { cancelInteraction(preservingModifiers: true) }
        controls.forEach { $0.removeFromSuperview() }
        let toolbar = fittedToolbar(width: width)
        controls = toolbar.caps.map { makeCap($0, small: true, style: toolbarKeyStyle) }
        toolbarPinned = (toolbar.leading, toolbar.trailing)
        toolbarDrawerKeys = toolbar.drawers
        rebuildToolbarMiddleRow(toolbar.middle)
        rebuildToolbarDrawers()
        if let cap = controls.first(where: { $0.key.action == .toolbar(KeyID.writingAssistance.keyValue) }) {
            cap.isAccessibilityElement = false
        }
        bringSubviewToFront(writingAssistanceButton)
        rebuildTypingRows()
    }

    /// The typing rows alone, which is all a page changes: the toolbar follows no page.
    private func rebuildTypingRows() {
        rows.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        let typingRows = splitActive
            ? Model.splitRows(Model.rows(page: page, layout: layout, layoutKey: showsLayoutKey)).map { $0.left + $0.right }
            : Model.rows(page: page, floating: isFloating, layout: layout, layoutKey: showsLayoutKey)
        // In the detached footer the switch and layout keys draw plain, like Apple's globe.
        rows = typingRows.map { $0.map {
            makeCap($0, small: isFloating && ($0.action == .switchKeyboard || $0.action == .nextLayout), typing: true)
        } }
        refreshLayoutKeyActions()
        // VoiceOver reads another script's letters in their language.
        if page == .letters, let language = layout.accessibilityLanguage {
            for cap in rows.prefix(3).joined() where cap.key.isText { cap.accessibilityLanguage = language }
        }
        bringSubviewToFront(styleMenuButton)
        bringSubviewToFront(layoutMenuButton)
        bringSubviewToFront(preview)
        bringSubviewToFront(accents)
        updateModifierAppearance()
        refreshPlacementActions()
        setNeedsLayout()
    }

    /// Pinned sections each draw on a plate of their own, and so do the open
    /// drawers. The single plate then draws nothing, though it still marks
    /// the toolbar's frame for the effects placed over it.
    private func layoutToolbarSectionPlates(leading: CGFloat, width: CGFloat, top: CGFloat) {
        var rects: [CGRect] = []
        if !hidesToolbar, toolbarColumns == nil, toolbarPinned.leading + toolbarPinned.trailing > 0 {
            if toolbarDrawerHeight > 0 {
                rects.append(CGRect(x: leading + 2, y: top + 2, width: max(0, width - 4),
                                    height: max(0, toolbarDrawerHeight - 2)))
            }
            let rowY = top + toolbarDrawerHeight + 2
            let rowHeight = max(0, toolbarMetrics.toolbarRowHeight - 4)
            // Each section's extent: its caps, or the scrolling row in the middle.
            func span(_ caps: ArraySlice<TerminalTouchKeycap>) -> ClosedRange<CGFloat>? {
                guard let first = caps.first, let last = caps.last else { return nil }
                return first.frame.minX...last.frame.maxX
            }
            let middle = toolbarMiddleRow.map { $0.frame.minX...$0.frame.maxX }
                ?? span(controls.dropFirst(toolbarPinned.leading).dropLast(toolbarPinned.trailing))
            let spans = [span(controls.prefix(toolbarPinned.leading)), middle,
                         span(controls.suffix(toolbarPinned.trailing))].compactMap { $0 }
            for (index, span) in spans.enumerated() {
                // Plates reach into each gap, and to the row's ends.
                let minX = index == 0 ? leading + 2 : span.lowerBound - 4
                let maxX = index == spans.count - 1 ? leading + width - 2 : span.upperBound + 4
                rects.append(CGRect(x: minX, y: rowY, width: max(0, maxX - minX), height: rowHeight))
            }
        }
        while toolbarSectionPlates.count < rects.count {
            let plate = UIVisualEffectView()
            plate.isUserInteractionEnabled = false
            plate.layer.cornerCurve = .continuous
            plate.clipsToBounds = true
            insertSubview(plate, aboveSubview: controlGlass)
            if let style = controlGlassStyle {
                configureControlGlass(plate, toolbar: style.toolbar, usesFloatingGlass: style.floating)
            }
            toolbarSectionPlates.append(plate)
        }
        while toolbarSectionPlates.count > rects.count {
            toolbarSectionPlates.removeLast().removeFromSuperview()
        }
        for (plate, rect) in zip(toolbarSectionPlates, rects) {
            plate.frame = rect
            plate.layer.cornerRadius = min(22, rect.height / 2)
        }
        controlGlass.alpha = rects.isEmpty ? 1 : 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousWidth != bounds.width {
            if previousWidth != 0 { cancelInteraction(preservingModifiers: true) }
            previousWidth = bounds.width
            rebuildKeys()
            rebuildDrawer()
        }
        updateHostFill()
        let top = contentTop
        let (safeLeading, safeTrailing) = horizontalContentInsets
        let split = splitLayout(leading: safeLeading, width: max(0, bounds.width - safeLeading - safeTrailing))
        let wasSplit = splitActive
        splitFoldSpan = split?.fold
        // Split rows keep the full width, so these match what `split` measured.
        let (leading, trailing) = contentInsets
        let width = max(0, bounds.width - leading - trailing)
        background.frame = isFloating ? bounds : CGRect(x: 0, y: top + toolbarHeight, width: bounds.width, height: max(0, bounds.height - top - toolbarHeight))
        background.layer.maskedCorners = isFloating ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        // Docked glass takes the panel's place below the toolbar row.
        floatingGlass.frame = background.frame
        floatingGlass.layer.maskedCorners = background.layer.maskedCorners
        if isFloating { layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 24).cgPath }
        grabber.isHidden = !isFloating
        grabber.frame = CGRect(x: (bounds.width - 88) / 2, y: bounds.height - 44, width: 88, height: 44)
        controlGlass.frame = CGRect(x: leading + 2,
            y: top + 2,
            width: max(0, width - 4),
            height: max(0, toolbarHeight - 4))
        controlGlass.layer.cornerRadius = min(22, (toolbarMetrics.toolbarRowHeight - 4) / 2)
        controlGlass.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner,
                                           .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layoutBackgroundEffect()
        if splitActive != wasSplit {
            cancelInteraction(preservingModifiers: true)
            rebuildKeysForWidth(width)
        }
        let toolbar = fittedToolbar(width: width)
        if controls.map(\.key) != toolbar.caps || toolbarDrawerKeys != toolbar.drawers
            || toolbarMiddleKeys != toolbar.middle {
            cancelInteraction(preservingModifiers: true)
            rebuildKeysForWidth(width)
            rebuildDrawer()
            setNeedsLayout()
        }
        toolbarColumns = splitColumns(count: controls.count, width: width)
        if let row = toolbarMiddleRow {
            // The pinned caps hold a key's width each at the ends, and the row
            // between them scrolls. Every key is one width, a full row's worth.
            let gap = CGFloat(Model.toolbarSectionGap)
            let slots = CGFloat(toolbarSlots(width: width))
            toolbarSectionGaps = Model.toolbarSectionGaps(leading: toolbarPinned.leading, middle: toolbarMiddleButtons.count,
                                                          trailing: toolbarPinned.trailing)
            let unit = max(1, (width - 10 - toolbarSectionGaps) / slots)
            toolbarScrollUnit = unit
            let rowY = top + toolbarDrawerHeight
            let rowHeight = toolbarMetrics.toolbarRowHeight
            for (index, cap) in controls.enumerated() {
                let x = index < toolbarPinned.leading
                    ? 5 + CGFloat(index) * unit
                    : width - 5 - CGFloat(controls.count - index) * unit
                cap.frame = CGRect(x: leading + x, y: rowY, width: unit, height: rowHeight)
            }
            let leadingWidth = CGFloat(toolbarPinned.leading) * unit + (toolbarPinned.leading > 0 ? gap : 0)
            let trailingWidth = CGFloat(toolbarPinned.trailing) * unit + (toolbarPinned.trailing > 0 ? gap : 0)
            row.frame = CGRect(x: leading + 5 + leadingWidth, y: rowY,
                               width: max(0, width - 10 - leadingWidth - trailingWidth), height: rowHeight)
            for (index, button) in toolbarMiddleButtons.enumerated() {
                button.frame = CGRect(x: CGFloat(index) * unit, y: 2, width: unit, height: rowHeight - 4)
            }
            row.contentSize = CGSize(width: CGFloat(toolbarMiddleButtons.count) * unit, height: rowHeight)
        } else {
            toolbarScrollUnit = nil
            let controlFrames = toolbarColumns.map { columns in
                controls.indices.map { CGRect(x: 5 + CGFloat(columns.x(column: $0)), y: top + toolbarDrawerHeight,
                                              width: CGFloat(columns.unit), height: toolbarMetrics.toolbarRowHeight) }
            } ?? Model.sectionedFrames(keys: controls.map(\.key), leading: toolbarPinned.leading,
                trailing: toolbarPinned.trailing, width: width, y: top + toolbarDrawerHeight,
                height: toolbarMetrics.toolbarRowHeight, inset: 5)
            // Split around a fold, the row keeps its columns and draws no gaps.
            let middleKeys = controls.count - toolbarPinned.leading - toolbarPinned.trailing
            toolbarSectionGaps = toolbarColumns == nil ? Model.toolbarSectionGaps(
                leading: toolbarPinned.leading, middle: middleKeys, trailing: toolbarPinned.trailing) : 0
            for (cap, rect) in zip(controls, controlFrames) { cap.frame = rect.offsetBy(dx: leading, dy: 0) }
        }
        layoutToolbarSectionPlates(leading: leading, width: width, top: top)
        if let cap = controls.first(where: { $0.key.action == .toolbar(KeyID.writingAssistance.keyValue) }) {
            writingAssistanceButton.frame = cap.frame
            writingAssistanceButton.isHidden = false
        } else { writingAssistanceButton.isHidden = true }
        for (index, row) in toolbarDrawerRows.enumerated() {
            layoutToolbarDrawer(row, buttons: toolbarDrawerButtons[index], position: index,
                                leading: leading, width: width)
        }
        var y = top + toolbarHeight
        let contentHeight = rowHeight * 4 + (suggestionsEnabled ? 36 : 0)
        // This HUD floats over the keys; it never contributes to keyboard height.
        pageIndicator.frame = CGRect(x: leading + (width - 160) / 2, y: y + (contentHeight - 64) / 2, width: 160, height: 64)
        let dotSpacing: CGFloat = 14
        func styleDot(_ dot: UIView, center: CGPoint, current: Bool) {
            let size: CGFloat = current ? 8 : 6
            dot.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            dot.layer.cornerRadius = size / 2
            dot.backgroundColor = UIColor.white.withAlphaComponent(current ? 1 : 0.4)
        }
        // Heights step vertically (Full on top), so their dots stack in a column.
        pageIndicatorDots.forEach { $0.isHidden = pageIndicatorHeight != nil }
        heightIndicatorDots.forEach { $0.isHidden = pageIndicatorHeight == nil }
        if let height = pageIndicatorHeight {
            pageIndicatorTitle.frame = CGRect(x: 8, y: 21, width: 124, height: 22)
            let currentHeight = Model.Height.allCases.firstIndex(of: height) ?? 0
            let heightSpacing: CGFloat = 11
            for (index, dot) in heightIndicatorDots.enumerated() {
                let y = 32 + (CGFloat(index) - CGFloat(heightIndicatorDots.count - 1) / 2) * heightSpacing
                styleDot(dot, center: CGPoint(x: 142, y: y), current: index == currentHeight)
            }
        } else {
            pageIndicatorTitle.frame = CGRect(x: 8, y: 10, width: 144, height: 22)
            let currentPage = toolPages.firstIndex(of: toolPage) ?? 0
            for (index, dot) in pageIndicatorDots.enumerated() {
                let x = 80 + (CGFloat(index) - CGFloat(pageIndicatorDots.count - 1) / 2) * dotSpacing
                styleDot(dot, center: CGPoint(x: x, y: 45), current: index == currentPage)
            }
        }
        drawer.isHidden = isToolbarOnly || !drawerOpen || toolPage == .dictation
        presets.isHidden = isToolbarOnly || toolPage != .shortcuts
        #if canImport(FluidAudio) && !CHINA_BUILD
        if toolPage == .dictation && !isToolbarOnly {
            dictationPane.isHidden = false
            dictationPane.frame = CGRect(x: leading + 5, y: y, width: max(0, width - 10), height: max(0, contentHeight))
        } else {
            loadedDictationPane?.isHidden = true
        }
        #endif
        if drawerOpen {
            if toolPage == .shortcuts {
                // Split, the picker stays left of the fold.
                let presetWidth = splitFoldSpan.map { CGFloat($0.lowerBound - Model.splitFoldClearance) - 8 } ?? width - 16
                presets.frame = CGRect(x: leading + 8, y: y + 3, width: max(0, presetWidth), height: 30)
            }
            let presetHeight: CGFloat = toolPage == .shortcuts ? 38 : 0
            drawer.frame = CGRect(x: leading + 5, y: y + presetHeight, width: max(0, width - 10), height: max(0, contentHeight - presetHeight))
            let columns = splitColumns(count: drawerColumns, width: width)
            let cellWidth = columns.map { CGFloat($0.unit) } ?? drawer.bounds.width / CGFloat(drawerColumns)
            let rowCount = (drawerButtons.count + drawerColumns - 1) / drawerColumns
            let preferredCellHeight: CGFloat = compact ? 40 : 46
            // Fit every navigation key, including F12, without scrolling.
            let cellHeight = toolPage == .navigation
                ? min(preferredCellHeight, drawer.bounds.height / CGFloat(max(1, rowCount)))
                : preferredCellHeight
            for (i, button) in drawerButtons.enumerated() {
                let x = columns.map { CGFloat($0.x(column: i % drawerColumns)) } ?? CGFloat(i % drawerColumns) * cellWidth
                button.frame = CGRect(x: x + 2, y: CGFloat(i / drawerColumns) * cellHeight + 2,
                                      width: max(0, cellWidth - 4), height: max(0, cellHeight - 4))
            }
            drawer.contentSize = CGSize(width: drawer.bounds.width, height: CGFloat(rowCount) * cellHeight)
        }
        suggestions.isHidden = isToolbarOnly || !suggestionsEnabled || drawerOpen
        if suggestionsEnabled {
            suggestions.frame = CGRect(x: leading + 8, y: y, width: width - 16, height: 36)
            y += 36
        }
        rows.flatMap { $0 }.forEach { $0.isHidden = isToolbarOnly || drawerOpen }
        let columns = Model.columns(rows.map { $0.map(\.key) })
        let typingMargin = typingMargin
        let rowLeading = leading + typingMargin
        let rowWidth = max(0, width - typingMargin * 2)
        for (index, row) in rows.enumerated() {
            let rowWeight = row.reduce(0) { $0 + $1.key.weight }
            var inset: CGFloat = index < 3 ? Model.rowInset(weight: rowWeight, columns: columns, width: rowWidth) : 2
            if index == 3, extendsIntoBottomSafeArea, !isFloating, traitCollection.userInterfaceIdiom == .phone {
                // Keep the entire bottom row at its normal height while fitting
                // its end keys inside the rounded screen corners.
                inset = max(2, min(rowWidth / 10, deviceBottomInset - min(leading, trailing) - typingMargin))
            }
            let frames = split.map {
                Model.splitFrames($0.rows[index], metrics: $0.metrics, width: rowWidth, y: y, height: rowHeight,
                                  towardFold: index == 1, outerInset: index == 3 ? inset - 2 : 0)
            } ?? Model.frames(keys: row.map(\.key), width: rowWidth, y: y, height: rowHeight, inset: inset)
            for (cap, rect) in zip(row, frames) { cap.frame = rect.offsetBy(dx: rowLeading, dy: 0) }
            y += rowHeight
        }
        if preview.isHidden, let key = rows.first?.first(where: \.key.isText) {
            // Draws the preview's artwork now instead of on the first press.
            preview.bounds.size = Model.previewSize(key: key.frame.size)
        }
        if isFloating {
            // Left of the handle and level with it, where Apple's globe sits.
            // The layout key comes first, as in the docked row, and the two
            // share the room up to the handle evenly.
            let caps = [layoutKeyCap, keyboardSwitchCap].compactMap { $0 }
            let width = caps.count > 1 ? max(0, min(52, (grabber.frame.minX - 12) / 2)) : 56
            for (index, cap) in caps.enumerated() {
                cap.frame = CGRect(x: 8 + CGFloat(index) * width, y: bounds.height - 42, width: width, height: 40)
            }
        }
        if let cap = keyboardSwitchCap, !cap.isHidden, styleOverride == nil {
            styleMenuButton.frame = cap.frame
            styleMenuButton.isHidden = false
        } else { styleMenuButton.isHidden = true }
        if let cap = layoutKeyCap, !cap.isHidden, styleOverride == nil {
            layoutMenuButton.frame = cap.frame
            layoutMenuButton.isHidden = false
        } else { layoutMenuButton.isHidden = true }
        // Only overhang the toolbar; suggestion buttons keep their full height.
        let typingKeys = rows.map { $0.map(\.key) }
        let geometry = Model.typingGeometry(keys: typingKeys,
            frames: Model.extendingOuterActions(keys: typingKeys, frames: rows.map { $0.map(\.frame) }, by: typingMargin),
            minX: leading, width: width, overhang: suggestionsEnabled ? 0 : Model.topRowOverhang,
            touchCorrection: usesPhoneTouchRules)
        if typingGeometry.bounds != geometry.bounds || typingGeometry.targets.map(\.frame) != geometry.targets.map(\.frame)
            || typingGeometry.targets.map(\.key) != geometry.targets.map(\.key) {
            // Drawer drags intentionally resize the keyboard in every placement.
            // Keep that contact while the typing rows move beneath it, and
            // through a page change the fingers on toolbar modifiers, which
            // hold no place in those rows.
            let keepsContacts = contacts.values.allSatisfy {
                $0.drawerDrag != nil || (rebuildsTypingRows && $0.sweep != nil)
            }
            if !keepsContacts { cancelInteraction() }
            typingGeometry = geometry
        }
        if let offsets = pendingPresentationOffsets {
            drawer.contentOffset = offsets.drawerOffset
            for (index, row) in zip(toolbarDrawerIndices, toolbarDrawerRows) {
                row.contentOffset = offsets.toolbarOffsets[index] ?? .zero
            }
            pendingPresentationOffsets = nil
        }
        updateSteampunkMachinery()
        if abs(heightConstraint.constant - desiredHeight) > 0.5 {
            heightConstraint.constant = desiredHeight
            invalidateIntrinsicContentSize()
            DispatchQueue.main.async { [weak self] in self?.onHeightChanged?() }
        }
    }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); setNeedsLayout() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cancelInteraction(preservingModifiers: true)
            removeBackgroundEffect()
        } else {
            warmPredictionDictionaries()
            updateBackgroundEffect()
            updateSuggestions()
            setNeedsLayout()
        }
    }

    override var isHidden: Bool {
        didSet {
            guard oldValue != isHidden else { return }
            updateBackgroundEffect()
            #if canImport(FluidAudio) && !CHINA_BUILD
            if isHidden { loadedDictationPane?.paneWillHide() }
            #endif
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point) else { return nil }
        // UIKit's own handle moves the system container and remembers the position.
        if usesSystemPlacement, !grabber.isHidden, grabber.frame.contains(point), let handle = systemFloatingHandle?() {
            return handle
        }
        // Typing bounds overhang the toolbar's bottom edge; letters win there.
        // Before the typing grid, which also covers the Apple Keyboard key.
        if !styleMenuButton.isHidden, styleMenuButton.frame.contains(point) { return styleMenuButton }
        if !layoutMenuButton.isHidden, layoutMenuButton.frame.contains(point) { return layoutMenuButton }
        if typingIndex(at: point) != nil { return self }
        if !writingAssistanceButton.isHidden, writingAssistanceButton.frame.contains(point) {
            return writingAssistanceButton.hitTest(convert(point, to: writingAssistanceButton), with: event)
        }
        if cap(at: point) != nil { return self }
        return super.hitTest(point, with: event)
    }
    private func typingIndex(at point: CGPoint) -> Int? {
        guard !isToolbarOnly, !drawerOpen else { return nil }
        return typingGeometry.hit(at: point)
    }
    private func cap(at point: CGPoint) -> TerminalTouchKeycap? {
        if let index = typingIndex(at: point) { return rows.flatMap { $0 }[index] }
        return controls.first { $0.frame.contains(point) }
    }
    private func feedback(softly: Bool = false) {
        guard hapticsEnabled else { return }
        haptics.play(softly: softly)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        hidePageIndicator()
        guard canSendReclaimingFocus else { return }
        if let sequenceDelegate { KeyMacroRunner.shared.cancel(on: sequenceDelegate) }
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) { beginContact(touch) }
        refreshContactFeedback()
    }

    private func beginContact(_ touch: UITouch) {
        let point = touch.location(in: self)
        guard twoFingerDrag?.recognized != true, var key = cap(at: point) else { return }
        if let last = lastRelease,
           Model.isTouchBounce(down: point, at: touch.timestamp, lastUp: last.point, at: last.time) { return }
        let midWord = touch.timestamp - lastTextDown < Model.typingBurst
        if midWord, controls.contains(where: { $0 === key }), !Model.isClearlyInside(point, key.frame) { return }
        endTwoFingerDrag()
        let partner = twoFingerPartner(of: key, at: touch.timestamp)
        // Tablet touches remain cancellable until release so a pinch can take over,
        // and so does the first finger of what may be a two-finger swipe.
        if traitCollection.userInterfaceIdiom != .pad, partner == nil {
            let shownPage = page
            commitPrecedingContacts(before: nextContactOrder &+ 1)
            // A committed Space can change pages; this touch lands on the new caps.
            if page != shownPage {
                guard let landed = cap(at: point) else { return }
                key = landed
            }
        }
        var selection: Model.TouchSelection?
        if !isToolbarOnly, key.key.isText {
            let snapshot = host?.touchKeyboardPredictionContext
            let allowsPrediction = modifierState.rawValue & ~Model.Modifier.shift.rawValue == 0
                && !modifierState.locked.contains(.shift)
            let prior = allowsPrediction ? snapshot.flatMap { layout.predictionPrefix($0.token) }.flatMap(predictionPrior) : nil
            if let index = typingGeometry.predictedHit(at: point, prior: prior) {
                key = rows.flatMap { $0 }[index]
                selection = Model.TouchSelection(point: point, selected: index, modifiers: modifierState.rawValue, prior: prior,
                                                 flick: flick(at: point, time: touch.timestamp))
            }
        }
        let id = ObjectIdentifier(touch)
        nextContactOrder &+= 1
        let contact = Contact(key: key, point: point, order: nextContactOrder, selection: selection)
        contact.windowOrigin = touch.location(in: window)
        contact.began = touch.timestamp
        contact.fastTyping = midWord
        contact.modifiers = modifierState.rawValue
        contact.held = host?.touchKeyboardHeldModifiers ?? []
        if selection != nil, let index = typingGeometry.hit(at: point) { contact.touched = rows.flatMap { $0 }[index] }
        // A prediction is about the letter a tap meant. What a hold does belongs to the key it is on.
        let heldAction = contact.touched.key.action
        if selection == nil, isTypingKey(key) { contact.actionFlick = flick(from: key, at: point, time: touch.timestamp) }
        // Fingers down together are a chord, whichever lifts first: its modifiers flick no more.
        for other in contacts.values {
            if case .modifier = other.initial.key.action { other.actionFlick = nil }
            if case .modifier = key.key.action { contact.actionFlick = nil }
        }
        if key.key.isText { lastTextDown = touch.timestamp }
        // Mid-word, Space waits longer before becoming the cursor trackpad.
        let holdDelay = heldAction == .text(" ") && midWord ? 630 : 420
        contact.interactionMode = controls.contains(where: { $0 === key }) ? toolbarInteractionMode : .accessory
        contacts[id] = contact
        key.pressed = true
        feedback()
        if clickSoundEnabled { TerminalTouchKeyClick.shared.play(keyboardStyle.clickProfile) }
        if key.key.action == .drawer {
            guard !contacts.values.contains(where: { $0 !== contact && $0.drawerDrag != nil }) else {
                contacts.removeValue(forKey: id)
                key.pressed = false
                return
            }
            let count: Int
            switch toolbarDrawerState {
            case .closed: count = 0
            case .stacked(let value): count = value
            case .cycling(let index): count = index + 1
            }
            contact.originalDrawerState = toolbarDrawerState
            contact.drawerDrag = KeyboardToolbarDrawerDrag(initialCount: count,
                origin: contact.windowOrigin, buttonFrame: convert(key.frame, to: window),
                rowHeight: toolbarMetrics.toolbarDrawerRowHeight)
            return
        }
        if case .modifier(let mod) = key.key.action {
            modifierState.begin(mod)
            publishModifiers()
            if controls.contains(where: { $0 === key }) {
                contact.sweep = Model.ModifierSweep(key, modifier: mod, at: touch.timestamp)
                restartSweepHold(contact)
            }
        } else {
            if let partner { beginTwoFingerDrag(partner, contact, id: id, at: touch.timestamp) }
            showPreview(key)
            let deleteRepeat = key.key.action == .key("\u{7f}")
                ? KeyRepeatTiming.touchKeyboardDelete(delay: Double(holdDelay) / 1000) : nil
            contact.task = Task { @MainActor [weak self, weak contact, key] in
                try? await Task.sleep(for: .seconds(deleteRepeat?.delay ?? Double(holdDelay) / 1000))
                // A finger that may be swiping holds nothing yet; the wait is bounded by the pair's window.
                if let drag = self?.twoFingerDrag, drag.fingers.contains(id) { await drag.expiry?.value }
                guard !Task.isCancelled, let self, let contact, self.contacts[id] === contact else { return }
                // A slide held back during the merge window still disarms the hold.
                if self.resolveDeferredMove(contact) { self.refreshContactFeedback() }
                guard !Task.isCancelled, self.canSend, !contact.consumed, contact.current === contact.initial,
                      !contact.isFlicked else { return }
                switch heldAction {
                case .key("\u{7f}"):
                    // With repeat off, the lift sends the one delete.
                    guard let deleteRepeat, deleteRepeat.isEnabled else { break }
                    contact.consumed = true
                    while !Task.isCancelled, self.contacts[id] === contact, self.canSend {
                        self.perform(key.key)
                        self.feedback()
                        try? await Task.sleep(for: .seconds(deleteRepeat.interval))
                    }
                case .text(" ") where !self.isToolbarOnly:
                    contact.trackpad = true
                    contact.consumed = true
                    contact.cursorDrag = Model.CursorDrag(at: contact.latest, time: ProcessInfo.processInfo.systemUptime,
                        speedScale: Model.cursorSpeed(SettingsStore.shared.value(Settings.Keyboard.spaceCursorSpeed)))
                    self.preview.isHidden = true
                    key.label.text = "↔  cursor  ↕"
                    self.feedback()
                case .text(let text) where !self.isToolbarOnly:
                    self.showAccents(for: text, contact: contact)
                case .key("\r") where self.isTypingKey(key), .page:
                    self.showAccents(for: nil, contact: contact)
                case .dismiss:
                    contact.consumed = true
                    self.cancelInteraction()
                    self.onPinHidden?()
                case .toolbar(let action) where action == KeyID.typePassword.keyValue:
                    contact.consumed = true
                    self.cancelInteraction()
                    self.onToolbarAction?(KeyID.typePasswordReturnKeyValue)
                default: break
                }
            }
        }
    }

    /// Marks a toolbar modifier swipe as held once the finger rests on its last key.
    private func restartSweepHold(_ contact: Contact) {
        contact.task?.cancel()
        contact.task = Task { @MainActor [weak self, weak contact] in
            try? await Task.sleep(for: .seconds(Model.Modifiers.sweepHold))
            guard !Task.isCancelled, let self, let contact, self.contacts.values.contains(where: { $0 === contact }),
                  self.canSend, let sweep = contact.sweep,
                  self.modifierState.heldSweepLocks(sweep.modifiers) != nil,
                  contact.sweep?.commitHold(at: ProcessInfo.processInfo.systemUptime) == true else { return }
            self.feedback()
            self.updateModifierAppearance()
        }
    }

    /// Types the lifted key at its last position, then presses the landing one.
    private func rollOver(_ contact: Contact, touch: UITouch) {
        contact.task?.cancel()
        // Held-back movement was part of the merge, never a slide: keep the original key.
        contact.deferredPoint = nil
        // Still registered here, so a page change from an earlier Space re-matches it.
        if canSend { commitPrecedingContacts(before: contact.order) }
        contacts.removeValue(forKey: ObjectIdentifier(touch))
        contact.current?.pressed = false
        contact.initial.pressed = false
        if canSend { commit(contact) }
        beginContact(touch)
    }

    // MARK: Two-finger swipes

    /// The finger a new touch on `key` may be swiping with: one that landed on
    /// another typing key just before, and not in the middle of a word. A held
    /// modifier is no part of the pair, so its swipe is a chord.
    private func twoFingerPartner(of key: TerminalTouchKeycap, at time: TimeInterval) -> ObjectIdentifier? {
        func isModifier(_ cap: TerminalTouchKeycap) -> Bool {
            if case .modifier = cap.key.action { return true }
            return false
        }
        guard twoFingerSwipesEnabled, isTypingKey(key), !isModifier(key) else { return nil }
        let others = contacts.filter { !isModifier($0.value.initial) }
        guard others.count == 1, let (id, other) = others.first, isTypingKey(other.initial), !other.consumed,
              !other.fastTyping, !other.isFlicked, time - other.began <= Model.TwoFingerSwipe.landing else { return nil }
        return id
    }

    private func beginTwoFingerDrag(_ partner: ObjectIdentifier, _ contact: Contact, id: ObjectIdentifier, at time: TimeInterval) {
        guard let first = contacts[partner] else { return }
        var drag = TwoFingerDrag(fingers: [partner, id],
                                 swipe: Model.TwoFingerSwipe(first: first.latest, second: contact.latest, began: time))
        // Fingers that have not swiped by now are two keys: type the first, as a second touch otherwise does.
        drag.expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Model.TwoFingerSwipe.window))
            guard !Task.isCancelled, let self, self.twoFingerDrag?.recognized == false else { return }
            self.endTwoFingerDrag()
            guard self.traitCollection.userInterfaceIdiom != .pad, self.canSend else { return }
            self.commitPrecedingContacts(before: contact.order)
            self.refreshContactFeedback()
        }
        twoFingerDrag = drag
    }

    /// Fingers that never swiped go back to their keys, with the movement those were not told of.
    private func endTwoFingerDrag() {
        guard let drag = twoFingerDrag else { return }
        drag.expiry?.cancel()
        twoFingerDrag = nil
        guard !drag.recognized else { return }
        for (id, time) in drag.moved {
            guard let contact = contacts[id], !contact.consumed,
                  !trackFlick(contact, through: [(contact.latest, time)]), contact.selection != nil else { continue }
            move(contact, to: contact.latest)
        }
        refreshContactFeedback()
    }

    private func trackTwoFingerDrag(_ touches: Set<UITouch>) {
        guard var drag = twoFingerDrag else { return }
        var time: TimeInterval = 0
        for touch in touches {
            guard let finger = drag.fingers.firstIndex(of: ObjectIdentifier(touch)) else { continue }
            let point = touch.location(in: self)
            drag.swipe.move(finger: finger, to: point)
            contacts[ObjectIdentifier(touch)]?.latest = point
            drag.moved[ObjectIdentifier(touch)] = touch.timestamp
            time = max(time, touch.timestamp)
        }
        guard time > 0 else { return }
        if drag.recognized {
            let step = drag.cursor?.move(to: drag.swipe.center, at: time)
            twoFingerDrag = drag
            guard let step, let direction = Model.TwoFingerSwipe.Direction(arrow: step.arrow),
                  twoFingerAction(direction) == .arrows else { return }
            sendArrow(step.arrow, count: step.count, with: drag.captured)
            return
        }
        guard let direction = drag.swipe.direction, canSend else { twoFingerDrag = drag; return }
        let action = twoFingerAction(direction)
        drag.expiry?.cancel()
        drag.recognized = true
        drag.captured = modifiersNow
        if action == .arrows {
            drag.cursor = Model.CursorDrag(at: drag.swipe.center, time: time,
                speedScale: Model.cursorSpeed(SettingsStore.shared.value(Settings.Keyboard.spaceCursorSpeed)),
                rowHeight: Model.TwoFingerSwipe.rowHeight, acceleratesRows: false)
        }
        twoFingerDrag = drag
        for contact in drag.fingers.compactMap({ contacts[$0] }) {
            contact.consumed = true
            contact.task?.cancel()
            contact.actionFlick = nil
            contact.current?.pressed = false
            contact.initial.pressed = false
            contact.current = nil
        }
        lastTextDown = -.infinity
        refreshContactFeedback()
        feedback()
        switch action {
        case .arrows: sendArrow(direction.arrow, count: 1, with: drag.captured)
        case .preset(let preset): sequenceDelegate?.performSwipePreset(preset)
        case .key(let output):
            guard let key = outputKey(output) else { return }
            performSymbol(key, from: key, with: drag.captured)
        }
    }

    private func sendArrow(_ arrow: String, count: Int, with captured: CapturedModifiers) {
        guard canSend else { return }
        for _ in 0..<count { host?.touchKeyboardSendExactly(arrow, modifiers: captured.all, shifted: nil) }
        spend(captured)
    }

    /// What a swipe does here. One this keyboard cannot do gives way to the arrow keys.
    private func twoFingerAction(_ direction: Model.TwoFingerSwipe.Direction) -> TwoFingerAction {
        let action = KeyboardToolbarManager.shared.touchKeys.twoFingerAction(direction)
        switch action {
        case .key(let output) where output != .none && outputKey(output) == nil: return .arrows
        case .preset where sequenceDelegate == nil: return .arrows
        default: return action
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let paired = twoFingerDrag?.fingers ?? []
        trackTwoFingerDrag(touches)
        for touch in touches where !paired.contains(ObjectIdentifier(touch)) {
            guard let contact = contacts[ObjectIdentifier(touch)] else { continue }
            guard validateToolbarContact(contact, touch: touch) else { continue }
            if contact.drawerDrag != nil {
                updateToolbarDrawerDrag(contact, touch: touch)
                continue
            }
            let point = touch.location(in: self)
            contact.latest = point
            if contact.selection != nil, !contact.trackpad, !contact.accent,
               touchJumped(touch, with: event, in: self) || (contact.fastTyping && typingGeometry.splitsMergedDrift(
                   from: contact.origin, to: point, elapsed: touch.timestamp - contact.began,
                   selected: contact.selection?.selected)) {
                rollOver(contact, touch: touch)
                continue
            }
            if contact.selection != nil && contact.consumed && !contact.accent && !contact.trackpad { continue }
            if !contact.consumed, trackFlick(contact, touch: touch, with: event) { continue }
            if contact.accent {
                // A resting finger drifts; near a cell's edge that must not pick the next one.
                if abs(point.x - contact.origin.x) > 8 { contact.slidesAccents = true }
                if contact.slidesAccents {
                    accentIndex = choiceIndex(at: point)
                    updateAccentSelection()
                }
                continue
            }
            if contact.trackpad {
                guard var drag = contact.cursorDrag else { continue }
                let step = drag.move(to: point, at: touch.timestamp)
                contact.cursorDrag = drag
                if let step {
                    for _ in 0..<step.count { keyPressed(step.arrow, modifiers: []) }
                }
                continue
            }
            if contact.initial.key.action == .joystick {
                let direction = Model.joystickArrow(dx: point.x - contact.origin.x, dy: point.y - contact.origin.y)
                if direction != contact.direction {
                    contact.task?.cancel()
                    contact.direction = direction
                    if let direction {
                        contact.consumed = true
                        contact.task = startJoystickArrow(direction) { [weak contact] in contact?.direction == direction }
                    }
                }
                continue
            }
            if case .modifier = contact.initial.key.action {
                if var sweep = contact.sweep {
                    var hovered: (cap: TerminalTouchKeycap, modifier: Model.Modifier)?
                    if let next = controls.first(where: { $0.frame.contains(point) }), case .modifier(let mod) = next.key.action {
                        hovered = (next, mod)
                    }
                    let joined = sweep.keys.count
                    let restarted = sweep.hover(hovered?.cap, modifier: hovered?.modifier, at: touch.timestamp)
                    contact.sweep = sweep
                    if let hovered, sweep.keys.count > joined {
                        modifierState.begin(hovered.modifier)
                        publishModifiers()
                        feedback()
                        if clickSoundEnabled { TerminalTouchKeyClick.shared.play(keyboardStyle.clickProfile) }
                    }
                    if restarted { restartSweepHold(contact) }
                }
                continue
            }
            if contact.selection != nil {
                // With another finger down, sliding onto an action key finishes the letter.
                if contacts.count > 1, typingGeometry.bounds.contains(point), typingGeometry.textHit(at: point) == nil {
                    commitPrecedingContacts(before: contact.order)
                    commit(contact)
                } else if contact.fastTyping, touch.timestamp - contact.began <= Model.mergeWindow {
                    // Hold the original key while the movement may still be two merged taps.
                    contact.deferredPoint = point
                } else {
                    contact.deferredPoint = nil
                    move(contact, to: point)
                }
                continue
            }
            if contact.pageSlide == nil, contact.initial.key.action == .page,
               !releases(contact.initial, at: point), canSend {
                beginPageSlide(contact, touch: touch)
            }
            if contact.pageSlide != nil {
                // Only text keys type from a slide; releasing anywhere else just keeps the page.
                let next = cap(at: point).flatMap { $0.key.isText ? $0 : nil }
                if next !== contact.current {
                    contact.current?.pressed = false
                    contact.current = next
                    next?.pressed = true
                    if let next { showPreview(next) } else { preview.isHidden = true }
                }
                continue
            }
            let next = cap(at: point)
            // Sliding adjusts the typed key, never activates a nearby action or modifier.
            let compatible: TerminalTouchKeycap? = {
                if next === contact.initial { return next }
                if case .text = contact.initial.key.action, let next, case .text = next.key.action { return next }
                return nil
            }()
            if compatible !== contact.current {
                contact.task?.cancel()
                contact.current?.pressed = false
                contact.current = compatible
                compatible?.pressed = true
                if let compatible { showPreview(compatible) } else { preview.isHidden = true }
            }
        }
        refreshContactFeedback()
    }

    /// Sends `direction` now, then repeats it while `holds` stays true.
    private func startJoystickArrow(_ direction: String, holds: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
        keyPressed(direction, modifiers: [])
        let timing = KeyRepeatTiming.touchKeyboardJoystick
        return Task { @MainActor [weak self] in
            guard timing.isEnabled else { return }
            try? await Task.sleep(for: .seconds(timing.delay))
            while !Task.isCancelled, let self, holds(), self.canSend {
                self.keyPressed(direction, modifiers: [])
                try? await Task.sleep(for: .seconds(timing.interval))
            }
        }
    }

    /// Drawer-row joysticks are buttons in a scrolling row, so they drag with a pan.
    @objc private func dragDrawerJoystick(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: self)
        let tracking = pan.state == .began || pan.state == .changed
        let direction = tracking ? Model.joystickArrow(dx: translation.x, dy: translation.y) : nil
        guard direction != drawerJoystickDirection else { return }
        drawerJoystickTask?.cancel()
        drawerJoystickDirection = direction
        guard let direction, canSend else { return }
        drawerJoystickTask = startJoystickArrow(direction) { [weak self] in self?.drawerJoystickDirection == direction }
    }

    private func move(_ contact: Contact, to point: CGPoint) {
        guard contact.selection?.move(to: point, in: typingGeometry,
                                      dockedPad: !usesPhoneTouchRules) == true else { return }
        contact.task?.cancel()
        contact.current = contact.selection?.selected.map { rows.flatMap { $0 }[$0] }
    }

    /// Applies held-back movement once the merge window has passed.
    @discardableResult
    private func resolveDeferredMove(_ contact: Contact) -> Bool {
        guard let point = contact.deferredPoint,
              ProcessInfo.processInfo.systemUptime - contact.began > Model.mergeWindow else { return false }
        contact.deferredPoint = nil
        move(contact, to: point)
        return true
    }

    private func isTypingKey(_ cap: TerminalTouchKeycap) -> Bool {
        !isToolbarOnly && !controls.contains { $0 === cap }
    }

    /// The start of a possible flick, from the text key under the finger.
    private func flick(at point: CGPoint, time: TimeInterval) -> Model.Flick? {
        guard let index = typingGeometry.hit(at: point) else { return nil }
        return flick(from: rows.flatMap { $0 }[index], index: index, at: point, time: time)
    }

    private func flick(from cap: TerminalTouchKeycap, index: Int = 0, at point: CGPoint, time: TimeInterval) -> Model.Flick? {
        guard flicksEnabled, currentFlickKey(for: cap.key) != nil else { return nil }
        // No key above the first row to slide to.
        let isTopRow = rows.first?.contains { $0 === cap } == true
        return Model.Flick(key: index, origin: point, began: time, keyHeight: cap.frame.height, slidesUp: !isTopRow)
    }

    /// Reads every sample since the last event, each at its own time: a stroke
    /// handled late, while the keys draw, is as quick as the finger made it.
    @discardableResult
    private func trackFlick(_ contact: Contact, touch: UITouch, with event: UIEvent?) -> Bool {
        trackFlick(contact, through: (event?.coalescedTouches(for: touch) ?? [touch]).map { ($0.location(in: self), $0.timestamp) })
    }

    private func trackFlick(_ contact: Contact, through samples: [(point: CGPoint, time: TimeInterval)]) -> Bool {
        // A key of the toolbar's scrolling row is a button of its own, and chords without a contact here.
        if case .modifier(let modifier) = contact.initial.key.action, modifierState.isChorded(modifier) { contact.actionFlick = nil }
        let wasFlicked = contact.isFlicked
        var owned = false
        for (point, time) in samples {
            owned = contact.selection != nil
                ? contact.selection?.trackFlick(to: point, at: time) == true
                : contact.actionFlick?.move(to: point, at: time) == true
        }
        guard owned else { return false }
        contact.deferredPoint = nil
        guard contact.isFlicked != wasFlicked else { return true }
        contact.task?.cancel()
        contact.current = contact.selection.map { $0.target.map { rows.flatMap { $0 }[$0] } } ?? contact.initial
        feedback(softly: true)
        return true
    }

    private func commit(_ contact: Contact, at point: CGPoint? = nil, time: TimeInterval? = nil) {
        guard !contact.consumed else { return }
        resolveDeferredMove(contact)
        let index: Int?
        if let point = point ?? contact.selection?.latestPoint {
            index = contact.selection?.finish(at: point, time: time, in: typingGeometry,
                dockedPad: !usesPhoneTouchRules)
        } else {
            index = contact.selection?.takeSelection()
        }
        contact.consumed = true
        contact.task?.cancel()
        guard let index else { return }
        let key = typingGeometry.targets[index].key
        if contact.selection?.flicked == true, let output = flickKey(for: key, shifted: isShifted(contact)) {
            performSymbol(output, from: key, with: contact.captured)
            return
        }
        perform(key, modifiers: KeyModifiers(rawValue: contact.selection!.modifiers))
        returnToLetters(after: key)
    }

    /// Return is a non-text key, so a tap skips the text selection commit path.
    private func perform(_ cap: TerminalTouchKeycap) {
        perform(cap.key)
        // Toolbar keys with the same action keep the current page.
        if rows.contains(where: { $0.contains { $0 === cap } }) {
            returnToLetters(after: cap.key)
        }
    }

    private func returnToLetters(after key: Model.Key) {
        guard page != .letters, key.returnsToLetters else { return }
        showKeyPage(.letters, preservingSuggestions: true, carryingTouches: true)
        updatePrediction()
    }

    private func commitPrecedingContacts(before order: UInt64) {
        // Re-read each time: a commit can change pages and drop or re-match the rest.
        while let contact = contacts.values.filter({
            $0.order < order && !$0.consumed && !$0.trackpad && !$0.accent && $0.selection != nil
        }).min(by: { $0.order < $1.order }) {
            commit(contact)
        }
    }

    private func refreshContactFeedback() {
        let active = contacts.values.sorted { $0.order < $1.order }
        var pressed = Set<ObjectIdentifier>()
        // A letter is typed once another finger lands, but a key that moves stays down until its own finger lifts.
        for contact in active where keyboardStyle.keysFollowFingers || contact.selection == nil || !contact.consumed
            || contact.trackpad || contact.accent {
            if let cap = contact.current { pressed.insert(ObjectIdentifier(cap)) }
            if contact.trackpad { contact.initial.label.text = "↔  cursor  ↕" }
        }
        for cap in controls + rows.flatMap({ $0 }) {
            let value = pressed.contains(ObjectIdentifier(cap))
            if cap.pressed != value { cap.pressed = value }
        }
        preview.isHidden = true
        if !active.contains(where: { $0.accent || $0.trackpad }),
           let contact = active.last(where: { !$0.consumed && $0.current != nil }), let cap = contact.current {
            showPreview(cap, modifiers: contact.selection?.modifiers, symbol: flickedOutput(contact))
        }
        showFlickOnCap(active)
    }

    /// The key a flick is about to type.
    private func flickedOutput(_ contact: Contact) -> Model.Key? {
        guard contact.isFlicked, let cap = contact.current else { return nil }
        return flickKey(for: cap.key, shifted: isShifted(contact))
    }

    /// With Character Preview off, the key itself shows what the flick types.
    private func showFlickOnCap(_ active: [Contact]) {
        let flicked = characterPreviewEnabled ? nil : active.last { !$0.consumed && $0.selection?.flicked == true }
        if let cap = flickedCap, cap !== flicked?.current {
            flickedCap = nil
            if case .text(let text) = cap.key.action { cap.setLegend(legend(for: text)) }
        }
        // Space keeps its name; its flick shows in a preview either way.
        guard let flicked, let cap = flicked.current, cap.key.action != .text(" "),
              let output = flickedOutput(flicked) else { return }
        flickedCap = cap
        cap.setLegend(output.shortTitle)
    }

    private func legend(for text: String) -> String { isShiftOn ? layout.shifted(text) : text }

    // MARK: Second characters

    /// What flicking up on a letter key types, as the key that types it.
    private func flickKey(for key: Model.Key, shifted: Bool = false) -> Model.Key? {
        guard let place = Model.KeyPlace(key, page: page, layout: layout) else { return nil }
        let output = KeyboardToolbarManager.shared.touchKeys.flick(at: place, shifted: shifted)
        if output == .none { return nil }
        // A key this keyboard cannot press here gives way to the default symbol.
        let fallback = TouchKeyMap.defaultFlick(at: place)
        return outputKey(output) ?? outputKey(shifted ? TouchKeyMap.defaultShifted(for: fallback) : fallback)
    }

    /// Whether a touch can reach a key's symbol: by a flick, or by a hold where the key has none of its own.
    private func offersSymbol(on key: Model.Key) -> Bool {
        flicksEnabled || (holdSymbolsEnabled && Model.KeyPlace(key, page: page, layout: layout)?.takesHold == true)
    }

    /// What a flick would type now. With Shift on, that can be something where
    /// the plain flick is nothing, and the reverse.
    private func currentFlickKey(for key: Model.Key) -> Model.Key? {
        flickKey(for: key, shifted: isShiftOn)
    }

    /// Shift on this keyboard or on a Glass Bar that carries its toolbar.
    private var isShiftOn: Bool {
        modifierState.isActive(.shift) || host?.touchKeyboardHeldModifiers.contains(.shift) == true
    }

    private func outputKey(_ output: TouchKeyOutput) -> Model.Key? {
        switch output {
        case .none: return nil
        case .text(let text): return Model.Key(title: text, action: .text(text))
        case .slot(let slot):
            guard let key = Self.key(for: slot, in: toolbarContext) else { return nil }
            // An ordinary text field takes characters, and Tab or an arrow; it has no toolbar to act for.
            if textFieldMode == .keysOnly {
                if case .custom(let id) = slot {
                    return KeyboardToolbarManager.shared.customKey(for: id)?.plainCharacter == nil ? nil : key
                }
                switch key.action {
                case .text, .key: return key
                default: return nil
                }
            }
            return key
        }
    }

    private func isShifted(_ contact: Contact) -> Bool { contact.captured.isShifted }

    /// Does what a flick or a hold chose. Text already has Shift in it. Nothing
    /// here reads the modifiers on now: one pressed since is for the next key.
    private func performSymbol(_ output: Model.Key, from letter: Model.Key, with captured: CapturedModifiers) {
        guard canSend else { return }
        switch output.action {
        case .text(let text):
            type(text, named: chord(for: text, from: letter, with: captured.all), with: captured)
        case .key(let value): send(value, modifiers: captured.all, with: captured)
        case .custom(let id): performCustom(id, with: captured)
        case .modifier(let modifier):
            // A tap on the modifier's own key: one latches it, two lock it.
            modifierState.begin(modifier)
            modifierState.end(modifier, at: ProcessInfo.processInfo.systemUptime)
            publishModifiers()
        default: perform(output)
        }
    }

    /// The key a shortcut knows a character by: Cmd-Shift-[ is the bracket key
    /// with Shift, not a brace, and Cmd-Shift-T is not Cmd with a capital.
    private func chord(for text: String, from letter: Model.Key, with modifiers: KeyModifiers) -> (text: String, modifiers: KeyModifiers) {
        guard modifiers.contains(.shift) else { return (text, modifiers) }
        if let plain = flickKey(for: letter), case .text(let base) = plain.action,
           TouchKeyMap.defaultShifted(for: .text(base)) == .text(text) { return (base, modifiers) }
        let lowercase = text.lowercased()
        if lowercase != text, lowercase.count == 1 { return (lowercase, modifiers) }
        // Shift chose this character and is spent, wherever it was pressed.
        return (text, modifiers.subtracting(.shift))
    }

    /// Inserts `text`, unless a shortcut is waiting for it or a modifier makes it
    /// a chord. Those get it as `named`.
    private func type(_ text: String, named chord: (text: String, modifiers: KeyModifiers), with captured: CapturedModifiers) {
        guard captured.all.subtracting(.shift).isEmpty else {
            return send(chord.text, modifiers: chord.modifiers, with: captured)
        }
        if host?.touchKeyboardConsumeShortcut(chord.text, modifiers: chord.modifiers) != true { host?.touchKeyboardInsert(text) }
        spend(captured)
    }

    private func send(_ key: String, modifiers: KeyModifiers, with captured: CapturedModifiers) {
        host?.touchKeyboardSendExactly(key, modifiers: modifiers,
                                       shifted: modifiers.contains(.shift) ? layout.shiftedLetter(key) : nil)
        spend(captured)
    }

    /// Ends the captured modifiers that were latched for one key.
    private func spend(_ captured: CapturedModifiers) {
        if !captured.held.isEmpty { host?.touchKeyboardConsumeHeldModifiers() }
        modifierState.consume(captured.own)
        publishModifiers()
        updateSuggestions()
        updatePrediction()
    }

    private func performCustom(_ id: UUID, with captured: CapturedModifiers) {
        guard let custom = KeyboardToolbarManager.shared.customKey(for: id) else { return }
        // A one-shot key opens the keyboard only once its own keys are out.
        var opensKeyboard: (@MainActor () -> Void)?
        if custom.showsKeyboardOnce {
            opensKeyboard = { [weak self] in self?.onOneShotKeyboard?() }
        }
        if let character = custom.plainCharacter.map(String.init) {
            type(captured.isShifted ? layout.shifted(character) : character, named: (character, captured.all), with: captured)
            opensKeyboard?()
        } else if let input = custom.plainSpecialKeyInput, !captured.all.isEmpty {
            send(input, modifiers: captured.all, with: captured)
            opensKeyboard?()
        } else {
            spend(captured)
            cancelInteraction(preservingModifiers: true)
            host?.touchKeyboardInvalidateSuggestions()
            sequenceDelegate?.sendSequenceSteps(custom.sequence, completion: opensKeyboard)
        }
    }

    /// What a hold on a key offers, with its symbol first when it has one.
    /// `text` is what the key types, nil for one like Return.
    private func holdChoices(for text: String?, on key: Model.Key, isTyping: Bool, shifted: Bool) -> [HoldChoice] {
        // A toolbar key can hold the same character as a typing key; only the typing key has more.
        let place = isTyping ? Model.KeyPlace(key, page: page, layout: layout) : nil
        let symbol = holdSymbolsEnabled && place?.takesHold == true ? flickKey(for: key, shifted: shifted) : nil
        var choices: [HoldChoice]
        if let place, let custom = KeyboardToolbarManager.shared.touchKeys.customHold(at: place, text: text, layout: layout) {
            choices = custom.compactMap { output in
                if case .text(let value) = output {
                    let value = shifted ? layout.shifted(value) : value
                    return HoldChoice(key: Model.Key(title: value, action: .text(value)))
                }
                return outputKey(output).map { HoldChoice(key: $0) }
            }
        } else if let text, let variants = layout.variants(for: text, shifted: shifted) {
            choices = variants.map { HoldChoice(key: Model.Key(title: $0, action: .text($0))) }
        } else {
            guard symbol != nil else { return [] }
            choices = text.map { shifted ? layout.shifted($0) : $0 }.map { value in [HoldChoice(key: Model.Key(title: value, action: .text(value)))] } ?? []
        }
        guard let symbol else { return choices }
        choices.removeAll { $0.key.action == symbol.action }
        return [HoldChoice(key: symbol, isSymbol: true)] + choices
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, with: event, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, with: event, cancelled: true) }
    private func finish(_ touches: Set<UITouch>, with event: UIEvent?, cancelled: Bool) {
        if let fingers = twoFingerDrag?.fingers, touches.contains(where: { fingers.contains(ObjectIdentifier($0)) }) {
            // A short swipe may be told only by where it ends.
            if !cancelled { trackTwoFingerDrag(touches) }
            endTwoFingerDrag()
        }
        // Resolve letters before released modifiers when UIKit batches the chord.
        let ordered = touches.sorted {
            let a = contacts[ObjectIdentifier($0)]?.initial.key.action
            let b = contacts[ObjectIdentifier($1)]?.initial.key.action
            if case .modifier = a { return false }
            if case .modifier = b { return true }
            return (contacts[ObjectIdentifier($0)]?.order ?? 0) < (contacts[ObjectIdentifier($1)]?.order ?? 0)
        }
        for touch in ordered {
            if !cancelled, canSend, let contact = contacts[ObjectIdentifier(touch)] {
                commitPrecedingContacts(before: contact.order)
            }
            if let contact = contacts[ObjectIdentifier(touch)], !validateToolbarContact(contact, touch: touch) { continue }
            guard let contact = contacts.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            if !cancelled { lastRelease = (touch.location(in: self), touch.timestamp) }
            contact.task?.cancel()
            // Another finger may still hold the same key down.
            for cap in [contact.current, contact.initial].compactMap({ $0 })
            where !contacts.values.contains(where: { $0.current === cap }) { cap.pressed = false }
            if !cancelled, canSend, !contact.consumed, contact.actionFlick != nil {
                trackFlick(contact, touch: touch, with: event)
                if let output = flickedOutput(contact) {
                    // Flicked, a modifier was never pressed.
                    if case .modifier(let modifier) = contact.initial.key.action {
                        modifierState.end(modifier, at: touch.timestamp, cancelled: true)
                        publishModifiers()
                    }
                    performSymbol(output, from: contact.initial.key, with: contact.captured)
                    continue
                }
            }
            if contact.drawerDrag != nil {
                // Row sizes hold through the release hit test; the drag's relayout settles them after.
                releasingDrawerDrag = true
                defer { releasingDrawerDrag = false; setNeedsLayout() }
                if !cancelled && canSend { updateToolbarDrawerDrag(contact, touch: touch) }
                if contact.drawerDrag?.isDragging == true {
                    finishToolbarDrawerDrag(contact, activate: !cancelled && canSend)
                    continue
                }
            }
            if case .modifier(let mod) = contact.initial.key.action {
                let point = touch.location(in: self)
                var doublePress: Model.Modifier?
                if let sweep = contact.sweep {
                    // Checks the timestamp too: release can arrive before a due hold task runs.
                    let holding = sweep.holding(at: touch.timestamp)
                    let sweepCancelled = cancelled || !sweep.keys.contains(where: { releases($0, at: point) })
                    if !sweepCancelled { doublePress = modifierState.heldSweepDoublePress(sweep.modifiers, holding: holding) }
                    modifierState.endSweep(sweep.modifiers, at: touch.timestamp, holding: holding, cancelled: sweepCancelled)
                } else {
                    modifierState.end(mod, at: touch.timestamp, cancelled: cancelled || !releases(contact.initial, at: point))
                }
                if cancelled { pendingLayout.cancel() }
                publishModifiers()
                if let doublePress { onModifierDoublePress?(KeyModifiers(rawValue: doublePress.rawValue)) }
            } else if !cancelled, canSend {
                if contact.accent, accents.frame.insetBy(dx: -20, dy: -70).contains(touch.location(in: self)) {
                    performSymbol(accentChoices[accentIndex].key, from: contact.touched.key, with: contact.captured)
                } else if !contact.consumed, contact.selection != nil {
                    trackFlick(contact, touch: touch, with: event)
                    commit(contact, at: touch.location(in: self), time: touch.timestamp)
                } else if let origin = contact.pageSlide {
                    // The lift point decides: the last move event can lag behind it.
                    if let landed = cap(at: touch.location(in: self)), landed.key.isText {
                        perform(landed.key)
                        showKeyPage(origin, carryingTouches: true)
                    }
                } else if !contact.consumed, let current = contact.current, releases(current, at: touch.location(in: self)) {
                    perform(current)
                }
            }
        }
        // A cancelled touch is no lift: with no modifier left to wait for, the
        // layout that waited goes too.
        if cancelled, !modifierState.isHolding { pendingLayout.cancel() }
        accents.isHidden = !contacts.values.contains { $0.accent }
        updateModifierAppearance()
        refreshContactFeedback()
        showPendingLayoutIfIdle()
    }

    /// Hit frames are shifted from the visible caps, so accept either.
    private func releases(_ key: TerminalTouchKeycap, at point: CGPoint) -> Bool {
        key.frame.contains(point) || cap(at: point) === key
    }

    private func validateToolbarContact(_ contact: Contact, touch: UITouch) -> Bool {
        let point = touch.location(in: window)
        // Joystick drags are intentional; other spaced-bottom controls are taps.
        // Modifier swipes stay in the row; leaving it vertically still cancels.
        let valid = canSend && (contact.interactionMode != .spacedBottom || contact.initial.key.action == .joystick
            || contact.drawerDrag != nil
            || (contact.sweep != nil && abs(point.y - contact.windowOrigin.y) <= 10)
            || (hypot(point.x - contact.windowOrigin.x, point.y - contact.windowOrigin.y) <= 10
                && contact.initial.frame.contains(touch.location(in: self))))
        guard valid else {
            contacts.removeValue(forKey: ObjectIdentifier(touch))
            contact.task?.cancel()
            contact.current?.pressed = false
            contact.initial.pressed = false
            if contact.drawerDrag != nil { finishToolbarDrawerDrag(contact, activate: false) }
            if case .modifier(let modifier) = contact.initial.key.action {
                if let sweep = contact.sweep {
                    modifierState.endSweep(sweep.modifiers, at: touch.timestamp, holding: false, cancelled: true)
                } else {
                    modifierState.end(modifier, at: touch.timestamp, cancelled: true)
                }
                pendingLayout.cancel()
                publishModifiers()
            }
            return false
        }
        return true
    }

    func cancelInteraction(preservingModifiers: Bool = false, preservingSuggestions: Bool = false) {
        // Every hold ends here, and a layout that waited for one goes with it.
        pendingLayout.cancel()
        endInteraction(preservingSuggestions: preservingSuggestions)
        if preservingModifiers { modifierState.cancelHeld() } else { modifierState.reset() }
        publishModifiers()
        preview.isHidden = true
        accents.isHidden = true
    }

    /// A page change leaves the toolbar's row as it is, and with it the
    /// fingers on its modifiers. The rest is cancelled as any rebuild cancels it.
    private func cancelInteractionForPageChange(preservingSuggestions: Bool) {
        // A touch on caps the toolbar has since replaced ends with the rest.
        let held = contacts.filter {
            $0.value.sweep?.keys.allSatisfy { key in controls.contains { $0 === key } } == true
        }
        endInteraction(keeping: held, keepingScrollingModifiers: true, preservingSuggestions: preservingSuggestions)
        // The scrolling row outlives its buttons' touches. A joystick's pan
        // would start its arrows again, and a scroll would go on, which a
        // rebuilt row ended. A modifier held there keeps the row its touch.
        for button in toolbarMiddleButtons where button.keycap.key.action == .joystick {
            for pan in button.gestureRecognizers ?? [] where pan is UIPanGestureRecognizer { pan.dropTouches() }
        }
        if middleSweeps.isEmpty, let row = toolbarMiddleRow {
            row.panGestureRecognizer.dropTouches()
            row.setContentOffset(row.contentOffset, animated: false)
        }
        // Shift held on the typing rows ends with its key, and with the last
        // hold goes a layout that waited for it.
        if modifierState.keepToolbarHolds(fixed: contacts.values.compactMap(\.sweep),
                                          scrolling: middleSweeps.values.map(\.sweep)) {
            pendingLayout.cancel()
        }
        publishModifiers()
        preview.isHidden = true
        accents.isHidden = true
    }

    /// What every cancellation ends, whatever becomes of the modifiers. The
    /// contacts in `kept` stay down, and with `keepingScrollingModifiers` so
    /// does a modifier's touch in the toolbar's scrolling row.
    private func endInteraction(keeping kept: [ObjectIdentifier: Contact] = [:], keepingScrollingModifiers: Bool = false,
                                preservingSuggestions: Bool) {
        hidePageIndicator()
        let drawerContacts = contacts.values.filter { $0.drawerDrag != nil }
        for (id, contact) in contacts where kept[id] == nil {
            contact.task?.cancel(); contact.initial.pressed = false; contact.current?.pressed = false
        }
        contacts = kept
        endTwoFingerDrag()
        for contact in drawerContacts { finishToolbarDrawerDrag(contact, activate: false) }
        allKeycaps.forEach { $0.finishVisualTransition() }
        // A modifier in the scrolling row is its button's own touch.
        for button in drawerButtons + allToolbarRowButtons
        where !keepingScrollingModifiers || middleSweeps[ObjectIdentifier(button)] == nil {
            button.cancelInteraction()
        }
        writingAssistanceButton.cancelInteraction()
        styleMenuButton.cancelTracking(with: nil)
        keyboardSwitchCap?.pressed = false
        layoutMenuButton.cancelTracking(with: nil)
        layoutKeyCap?.pressed = false
        steampunkMachinery?.resetContactFeedback()
        retroBackdrop?.resetContactFeedback()
        drawerJoystickTask?.cancel(); drawerJoystickTask = nil; drawerJoystickDirection = nil
        if !preservingSuggestions {
            suggestionTask?.cancel(); suggestionTask = nil
            lastSuggestionContext = nil
            suggestions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
        predictionTask?.cancel(); predictionTask = nil; pendingPrediction = nil
    }

    /// The Glass Bar latched or let go of one of its modifiers.
    func heldModifiersDidChange() { updateModifierAppearance() }

    func clearOneShotModifiers() {
        modifierState.consume()
        publishModifiers()
    }

    private func publishModifiers() {
        onModifiersChanged?(KeyModifiers(rawValue: modifierState.rawValue))
        updateModifierAppearance()
    }
    private var dismissSymbol: String {
        KeyboardToolbarView.dismissSymbolName(pinned: pinnedHidden, showsRestore: showsRestore)
    }
    private var dismissAccessibilityLabel: String {
        showsRestore ? String(localized: "Show Keyboard") : String(localized: "Hide Keyboard")
    }

    private func updateModifierAppearance() {
        // A held swipe shows the lock state it will leave on release.
        var heldLocks: [Model.Modifier: Bool] = [:]
        for contact in contacts.values {
            guard let sweep = contact.sweep, sweep.held,
                  let locks = modifierState.heldSweepLocks(sweep.modifiers) else { continue }
            for modifier in sweep.modifiers { heldLocks[modifier] = locks }
        }
        for state in middleSweeps.values {
            guard state.sweep.held, let locks = modifierState.heldSweepLocks(state.sweep.modifiers) else { continue }
            for modifier in state.sweep.modifiers { heldLocks[modifier] = locks }
        }
        for cap in controls + rows.flatMap({ $0 }) + allToolbarRowButtons.map(\.keycap) {
            if cap.key.action == .drawer { cap.selected = toolbarDrawerState != .closed }
            // The layout key stays lit while its layout waits for a held modifier.
            if cap.key.action == .nextLayout { cap.selected = pendingLayout.layout != nil }
            switch cap.key.action {
            case .key("\u{1b}"): cap.setSymbol(glyphsEnabled ? "escape" : nil)
            case .key("\t"): cap.setSymbol(glyphsEnabled ? "arrow.right.to.line" : nil)
            case .modifier(.control): cap.setSymbol(glyphsEnabled ? "control" : nil)
            case .modifier(.alt): cap.setSymbol(glyphsEnabled ? "option" : nil)
            case .modifier(.command): cap.setSymbol(glyphsEnabled ? "command" : nil)
            case .dismiss:
                cap.setSymbol(dismissSymbol)
                cap.accessibilityLabel = dismissAccessibilityLabel
                cap.accessibilityValue = pinnedHidden ? String(localized: "Pinned") : nil
            default: break
            }
            if case .modifier(let mod) = cap.key.action {
                let locked = heldLocks[mod] ?? modifierState.locked.contains(mod)
                cap.selected = modifierState.isActive(mod)
                cap.locked = locked
                cap.accessibilityValue = locked ? "Locked" : (cap.selected ? "On" : "Off")
                if mod == .shift {
                    cap.setSymbol(glyphsEnabled ? (locked ? "capslock.fill" : (cap.selected ? "shift.fill" : "shift")) : nil)
                }
            } else if case .text(let text) = cap.key.action {
                cap.updateColor()
                if text == " " {
                    // Any layout other than US English tags Space with its language code.
                    cap.setLegend("space")
                    cap.setBadge(layout.spaceBadge)
                    cap.accessibilityValue = layout == .us ? nil : layout.displayName
                } else {
                    cap.setLegend(legend(for: text))
                }
            }
        }
        for cap in rows.joined() { showCorner(on: cap) }
        for button in allToolbarRowButtons {
            button.refreshAppearance()
        }
    }

    /// The second character in a key's corner, following Shift as a flick does.
    private func showCorner(on cap: TerminalTouchKeycap) {
        // Numbers Only keeps the number keys labeled while Shift shows their symbols.
        guard cornerLabels != .off, offersSymbol(on: cap.key), let key = currentFlickKey(for: cap.key),
              cornerLabels == .all || flickKey(for: cap.key)?.title.first?.isNumber == true
        else { return cap.setCorner(nil, symbol: nil) }
        cap.setCorner(key.shortTitle, symbol: key.symbol)
    }

    private func perform(_ key: Model.Key, modifiers: KeyModifiers? = nil) {
        guard canSend else { return }
        switch key.action {
        case .text(let text):
            let mods = modifiers ?? KeyModifiers(rawValue: modifierState.rawValue)
            let held = host?.touchKeyboardHeldModifiers ?? []
            if held.isEmpty, mods.subtracting(.shift).isEmpty {
                // Shift changes letters without invoking terminal shortcut encoding.
                // A pending shortcut takes the key first: text alone drops its Shift.
                if host?.touchKeyboardConsumeShortcut(text, modifiers: mods) != true {
                    host?.touchKeyboardInsert(mods.contains(.shift) ? layout.shifted(text) : text)
                }
            } else {
                // Chords keep the base key; only the text payload follows the layout's Shift.
                // The host adds the held modifiers to the chord.
                let shifted = mods.union(held).contains(.shift) ? layout.shiftedLetter(text) : nil
                host?.touchKeyboardSend(text, modifiers: mods, shifted: shifted)
            }
            modifierState.consume(mods.rawValue); publishModifiers(); updateSuggestions(); updatePrediction()
        case .key(let value): keyPressed(value, modifiers: [])
        case .page:
            if key.title == "#+=" { showKeyPage(.symbols) }
            else if key.title == "123" { showKeyPage(.numbers) }
            else { showKeyPage(.letters) }
        case .switchKeyboard: cancelInteraction(); onSwitchKeyboard?()
        case .nextLayout: selectLayout(pendingLayout.next(after: layout, in: enabledLayouts))
        case .drawer:
            // The Glass Bar has the drawers while it carries the toolbar.
            if textFieldMode == .toolbarCarried { onToolbarAction?(KeyID.drawerToggle.keyValue) } else { toggleToolbarDrawer() }
        case .dismiss: cancelInteraction(); onDismiss?()
        case .compose: cancelInteraction(); onCompose?()
        case .paste: cancelInteraction(); onPaste?()
        case .tabs: cancelInteraction(preservingModifiers: true); onTabs?()
        case .toolbar(let action):
            guard action != KeyID.writingAssistance.keyValue else { return }
            cancelInteraction()
            if action == KeyID.dictation.keyValue { beginDictationFromToolbar(); return }
            onToolbarAction?(action)
        case .custom(let id):
            performCustom(id, with: modifiersNow)
        case .joystick:
            if isToolbarOnly { toggleToolbarDrawer() } else { showPage(.navigation) }
        case .modifier: break
        }
    }

    /// Changing pages keeps latched and locked modifiers, and one a finger holds on the toolbar,
    /// so Ctrl then 123 then [ is one chord. The toolbar's row stays under that finger: the
    /// typing rows are rebuilt, and the drawers, which hold no modifier down.
    /// Where the new page splits around the fold and the old one could not, or the reverse,
    /// layout rebuilds the toolbar too, and the hold ends there.
    /// Lays out at once: a touch landing in the same event must hit the new caps.
    private func showKeyPage(_ newPage: Model.Page, preservingSuggestions: Bool = false, carryingTouches: Bool = false) {
        let pending = carryingTouches ? contacts.filter {
            !$0.value.consumed && !$0.value.trackpad && !$0.value.accent && $0.value.selection != nil
        } : [:]
        // Typed already, with the finger still on the key.
        let resting = carryingTouches && keyboardStyle.keysFollowFingers ? contacts.filter {
            $0.value.consumed && !$0.value.trackpad && !$0.value.accent && $0.value.selection != nil
        } : [:]
        cancelInteractionForPageChange(preservingSuggestions: preservingSuggestions)
        page = newPage
        rebuildToolbarDrawers()
        bringSubviewToFront(writingAssistanceButton)
        rebuildTypingRows()
        rebuildsTypingRows = true
        layoutIfNeeded()
        rebuildsTypingRows = false
        // iPad types on release, so a finger already down types the new page's key under it.
        // Re-matched in place: callers may still hold the contact.
        for (id, contact) in pending {
            let point = contact.deferredPoint ?? contact.selection?.latestPoint ?? contact.origin
            guard let selection = contact.selection,
                  let index = typingGeometry.predictedHit(at: point, prior: nil) else {
                contact.consumed = true
                continue
            }
            contact.deferredPoint = nil
            contact.selection = Model.TouchSelection(point: point, selected: index, modifiers: selection.modifiers)
            contact.current = rows.flatMap { $0 }[index]
            contacts[id] = contact
        }
        for (id, contact) in resting {
            let action = contact.current?.key.action
            guard let cap = rows.flatMap({ $0 }).first(where: { $0.key.action == action && $0.frame.contains(contact.latest) })
            else { continue }
            contact.current = cap
            contacts[id] = contact
        }
        // Down already, so the new caps start there instead of going down again.
        for id in Array(pending.keys) + resting.keys {
            guard let cap = contacts[id]?.current else { continue }
            cap.pressed = true
            cap.finishVisualTransition()
        }
    }

    /// Sliding off a page key shows that page under the finger; release types one key and returns.
    private func beginPageSlide(_ contact: Contact, touch: UITouch) {
        let origin = page
        perform(contact.initial.key)
        guard page != origin else { return }
        contact.pageSlide = origin
        // From here the finger picks a key of the page it opened.
        contact.actionFlick = nil
        contact.current = nil
        contacts[ObjectIdentifier(touch)] = contact
    }

    func keyPressed(_ key: String, modifiers: KeyModifiers) {
        guard canSend else { return }
        host?.touchKeyboardSend(key, modifiers: modifiers.union(KeyModifiers(rawValue: modifierState.rawValue)))
        modifierState.consume(); publishModifiers(); updateSuggestions()
        updatePrediction()
    }
    func sendRawData(_ data: Data) { guard canSend else { return }; sequenceDelegate?.sendRawData(data) }
    func sendSequenceData(_ data: Data) { guard canSend else { return }; sequenceDelegate?.sendSequenceData(data) }
    var pasteIsLate: Bool { sequenceDelegate?.pasteIsLate ?? false }
    func sendKeyCombo(_ combo: SequenceStep.KeyCombo) -> Bool {
        guard canSend else { return true }
        return sequenceDelegate?.sendKeyCombo(combo) ?? false
    }

    private func showPreview(_ cap: TerminalTouchKeycap, modifiers: Int? = nil, symbol: Model.Key? = nil) {
        // Show above-finger feedback in both full-size and detached layouts.
        let showsPreview = traitCollection.userInterfaceIdiom == .phone
            || traitCollection.userInterfaceIdiom == .pad
        guard !isToolbarOnly, showsPreview, !UIAccessibility.isVoiceOverRunning else { return }
        var text = " "
        if case .text(let typed) = cap.key.action { text = typed }
        // Space, Shift and the like preview only a flick, even with Character Preview off: their caps cannot show it.
        guard text == " " ? symbol != nil : characterPreviewEnabled else { return }
        let shifted = KeyModifiers(rawValue: modifiers ?? modifierState.rawValue).contains(.shift)
            || host?.touchKeyboardHeldModifiers.contains(.shift) == true
        let size = Model.previewSize(key: cap.frame.size)
        preview.frame = CGRect(origin: CGPoint(x: min(max(2, cap.frame.midX - size.width / 2), bounds.width - size.width - 2),
                                               y: max(0, cap.frame.minY + 6 - size.height)), size: size)
        // The legend scales with the frame, so it comes second.
        if let symbol {
            preview.show(symbol.shortTitle, symbol: symbol.symbol)
        } else {
            preview.text = shifted ? layout.shifted(text) : text
        }
        // Artwork that could not draw in the background gets another try.
        preview.setNeedsLayout()
        preview.isHidden = false
        bringSubviewToFront(preview)
    }
    private func showAccents(for text: String?, contact: Contact) {
        // One popup at a time: its choices are the ones on screen. Another held key types when it lifts.
        guard !contacts.values.contains(where: { $0.accent }) else { return }
        let key = contact.touched
        var choices = holdChoices(for: text, on: key.key, isTyping: isTypingKey(key), shifted: isShifted(contact))
        guard !choices.isEmpty else { return }
        contact.accent = true; contact.consumed = true
        if contact.current !== contact.touched {
            contact.current?.pressed = false
            contact.current = contact.touched
            contact.touched.pressed = true
        }
        preview.isHidden = true
        let width = min(bounds.width - 8, CGFloat(choices.count) * 38)
        // A key wider than its choices has them over the finger, which may be far from its middle.
        let center = key.frame.width > width ? contact.origin.x : key.frame.midX
        accents.frame = CGRect(x: min(max(4, center - width / 2), bounds.width - width - 4),
                              y: max(0, key.frame.minY - 49), width: width, height: 48)
        accentChoices = choices
        accentIndex = choiceIndex(at: contact.origin)
        // The symbol goes over the finger, where lifting types it, with the rest around it in order.
        if choices[0].isSymbol {
            choices.insert(choices.removeFirst(), at: accentIndex)
            accentChoices = choices
            let cell = width / CGFloat(choices.count)
            accents.frame.origin.x = min(max(4, contact.origin.x - (CGFloat(accentIndex) + 0.5) * cell), bounds.width - width - 4)
        }
        accents.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for choice in accentChoices {
            let label = UILabel(); label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
            let title = choice.key.shortTitle
            label.font = .systemFont(ofSize: 24 * TerminalTouchLegend.scale(title), weight: TerminalTouchLegend.weight(.regular, for: title))
            label.showKey(title, symbol: choice.key.symbol, pointSize: 18)
            accents.addArrangedSubview(label)
        }
        updateAccentSelection()
        accents.isHidden = false
        bringSubviewToFront(accents)
        feedback()
    }
    private func choiceIndex(at point: CGPoint) -> Int {
        let count = accentChoices.count
        return min(count - 1, max(0, Int((point.x - accents.frame.minX) / (accents.frame.width / CGFloat(count)))))
    }
    private func updateAccentSelection() {
        // Inverted like a latched key: a hold types this one without looking for it first.
        let ink = keycapPalette?.ink ?? .label, surface = keycapPalette?.key ?? .secondarySystemBackground
        for (index, view) in accents.arrangedSubviews.enumerated() {
            guard let label = view as? UILabel else { continue }
            label.backgroundColor = index == accentIndex ? ink : .clear
            label.textColor = index == accentIndex ? surface : ink
            label.layer.cornerRadius = 9
            label.clipsToBounds = true
        }
    }

    private func showPage(_ page: Model.ToolPage) {
        guard !isToolbarOnly, page != toolPage else { return }
        cancelInteraction(preservingModifiers: true)
        #if canImport(FluidAudio) && !CHINA_BUILD
        if toolPage == .dictation { loadedDictationPane?.paneWillHide() }
        #endif
        toolPage = page
        drawer.contentOffset = .zero
        rebuildDrawer()
        updateSuggestions()
        showPageIndicator()
        UIAccessibility.post(notification: .pageScrolled, argument: page.title)
        onPageChanged?(page)
    }

    private func showPageIndicator(height: Model.Height? = nil) {
        pageIndicatorHideTask?.cancel()
        pageIndicatorHeight = height
        pageIndicatorTitle.text = height?.displayName ?? toolPage.title
        bringSubviewToFront(pageIndicator)
        setNeedsLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.15,
                       delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.pageIndicator.alpha = 1
        }
        // Match the hidden-tab-bar indicator's 1.5-second display and fade.
        pageIndicatorHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3,
                           delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.pageIndicator.alpha = 0
            }
        }
    }

    private func hidePageIndicator() {
        pageIndicatorHideTask?.cancel()
        pageIndicatorHideTask = nil
        pageIndicator.layer.removeAllAnimations()
        pageIndicator.alpha = 0
    }

    @objc private func swipePage(_ gesture: TerminalKeyboardPageSwipe) {
        if gesture.heightOffset != 0 {
            let height = heightSetting.stepped(by: gesture.heightOffset)
            guard height != heightSetting else { return }
            // settingsDidChange drives the relayout through refreshSettings.
            if DuoHingeEvents.isFrontDisplay {
                SettingsStore.shared.set(Settings.Keyboard.touchHeightDuoFront, height)
            } else {
                SettingsStore.shared.set(Settings.Keyboard.touchHeight, height)
            }
            showPageIndicator(height: height)
            return
        }
        showPage(toolPage.moved(by: gesture.offset, in: toolPages))
    }

    private func rebuildPageIndicatorDots() {
        pageIndicatorDots.forEach { $0.removeFromSuperview() }
        pageIndicatorDots = toolPages.map { _ in UIView() }
        pageIndicatorDots.forEach { pageIndicator.contentView.addSubview($0) }
        setNeedsLayout()
    }

    private func configureDictationPane() {
        #if canImport(FluidAudio) && !CHINA_BUILD
        let pane = dictationPane
        pane.target = host?.touchKeyboardDictationTarget
        pane.configure(style: keyboardStyle, palette: keycapPalette, ink: palette?.toolbarInk ?? .label)
        bringSubviewToFront(pageIndicator)
        #endif
    }

    /// The host's dictation target was replaced: end this pane's session, then
    /// point a showing page at the new target.
    func dictationTargetDidChange() {
        #if canImport(FluidAudio) && !CHINA_BUILD
        loadedDictationPane?.paneWillHide()
        if toolPage == .dictation { configureDictationPane() }
        #endif
    }

    /// Opens the Dictation page and starts listening, or stops if already
    /// listening there. False when only the toolbar is showing.
    @discardableResult
    func beginDictation() -> Bool {
        #if canImport(FluidAudio) && !CHINA_BUILD
        guard dictationEnabled, !isToolbarOnly else { return false }
        if toolPage == .dictation, DictationController.shared.isActive {
            DictationController.shared.stop()
            return true
        }
        showPage(.dictation)
        dictationPane.startListening()
        return true
        #else
        return false
        #endif
    }

    /// The toolbar mic key; toolbar-only mode falls back to the HUD.
    private func beginDictationFromToolbar() {
        // The HUD fallback dictates into a terminal, never a text field.
        guard !beginDictation(), textFieldMode == .off else { return }
        NotificationCenter.default.post(name: .toggleDictation, object: host)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !isToolbarOnly else { return false }
        guard let swipe = gestureRecognizer as? TerminalKeyboardPageSwipe else { return true }
        // Floating always uses the compact height, and tool pages scroll vertically.
        // Below the Duo's fold UIKit fixes the height, so a resize has nothing to change.
        swipe.allowsVertical = !isFloating && !fillsHostHeight && toolPage == .typing
        let point = touch.location(in: self)
        swipe.growTravel = flicksEnabled && toolPage == .typing && cap(at: point).flatMap({ currentFlickKey(for: $0.key) }) != nil
            ? Model.flickGrowTravel(rowHeight: rowHeight) : 0
        // Toolbar joysticks, presets, and the floating handle
        // keep their own gestures. Only the key surface changes pages.
        guard point.y >= contentTop + toolbarHeight, point.y < bounds.height - bottomInset,
              touch.view !== presets, touch.view?.isDescendant(of: presets) != true else { return false }
        #if canImport(FluidAudio) && !CHINA_BUILD
        // A held mic is push-to-talk; sliding off it must not change pages.
        if let pane = loadedDictationPane, !pane.isHidden, touch.view is UIControl,
           touch.view?.isDescendant(of: pane) == true { return false }
        #endif
        // A stroke that starts mid-word is typing, never a page change.
        guard touch.timestamp - lastTextDown >= Model.typingBurst else { return false }
        // A page key's stroke is a slide onto the next page's keys.
        if cap(at: point)?.key.action == .page { return false }
        return !contacts.values.contains { $0.trackpad || $0.accent || $0.consumed }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let other: UIGestureRecognizer
        if gestureRecognizer === placementPinch {
            other = otherGestureRecognizer
        } else if otherGestureRecognizer === placementPinch {
            other = gestureRecognizer
        } else {
            return false
        }
        // Adding a second finger while scrolling a tools page must still allow
        // the app-contained keyboard's placement pinch.
        if other === drawer.panGestureRecognizer || other is TerminalKeyboardPageSwipe { return true }
        return false
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === placementPinch, twoFingerDrag?.recognized == true { return false }
        guard gestureRecognizer is TerminalKeyboardPageSwipe else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        // A held Space or accent selection owns the contact even if its drag
        // later travels far enough to look like a page swipe.
        return !contacts.values.contains { $0.trackpad || $0.accent || $0.consumed }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard !isToolbarOnly, direction == .left || direction == .right else { return super.accessibilityScroll(direction) }
        showPage(toolPage.moved(by: direction == .left ? 1 : -1, in: toolPages))
        return true
    }
    @objc private func changePreset() {
        guard Model.Preset.allCases.indices.contains(presets.selectedSegmentIndex) else { return }
        preset = Model.Preset.allCases[presets.selectedSegmentIndex]
        drawer.contentOffset = .zero
        rebuildDrawer()
    }
    @discardableResult
    private func drawerButton(_ title: String, subtitle: String? = nil, repeats: Bool = false,
                              key: Model.Key? = nil, in container: UIView? = nil, feedbackOnRelease: Bool = false,
                              action: @escaping () -> Void) -> TerminalTouchDrawerButton {
        let button = (container != nil ? toolbarKeyStyle : keyboardStyle).makeDrawerButton(
            key: key ?? Model.Key(title: title, action: toolPage == .symbols ? .text(title) : .key(title)),
            subtitle: subtitle, toolbar: container != nil, palette: keycapPalette)
        if container != nil { configureToolbarSurface(for: button.keycap) }
        button.accessibilityLabel = [title, subtitle].compactMap { $0 }.joined(separator: ", ")
        // A scroll can take the touch back, and a key it took back must stay silent.
        // Nor does a drawer key that takes its touch at once, before a scroll could.
        func waitsForLift(_ button: UIView?) -> Bool {
            guard !feedbackOnRelease, let row = button?.superview as? UIScrollView else { return feedbackOnRelease }
            return !row.delaysContentTouches && row.overflows
        }
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, !waitsForLift(button) else { return }
            self.feedback()
        }, for: .touchDown)
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, self.canSendReclaimingFocus else { return }
            if waitsForLift(button) { self.feedback() }
            action()
        }, for: .touchUpInside)
        if repeats { button.enableRepeat { [weak self] in guard self?.canSend == true else { return }; action() } }
        (container ?? drawer).addSubview(button)
        if container == nil { drawerButtons.append(button) }
        return button
    }
    private func refreshWritingAssistance() {
        // Read when VoiceOver asks: whether the layout has a dictionary is not known before.
        writingAssistanceButton.accessibilityValueBlock = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                let enabled = [
                    (self.predictionSetting && self.layout.cachedPredictionDictionaries?.isEmpty == false, String(localized: "Letter Prediction")),
                    (self.suggestsWords, String(localized: "Suggestions")),
                    (SettingsStore.shared.value(Settings.Keyboard.doubleSpaceForPeriod),
                     String(localized: "Double-Space Period Shortcut"))
                ].filter { $0.0 }.map { $0.1 }
                return enabled.isEmpty ? String(localized: "Off") : enabled.joined(separator: ", ")
            }
        }
        writingAssistanceButton.menu = writingAssistanceMenu()
    }

    private var keyboardSwitchCap: TerminalTouchKeycap? {
        rows.last?.first { $0.key.action == .switchKeyboard }
    }

    private var layoutKeyCap: TerminalTouchKeycap? {
        rows.last?.first { $0.key.action == .nextLayout }
    }

    /// The switch and layout keys take their touches through a menu button over the cap.
    /// A flick on a key whose tap and menu belong to a button over its cap.
    private func installMenuKeyFlick(on button: TerminalTouchMenuKeyButton, cap: @escaping () -> TerminalTouchKeycap?) {
        var captured = CapturedModifiers()
        button.makeFlick = { [weak self] point, time in
            guard let self, let cap = cap(), self.canSendReclaimingFocus else { return nil }
            captured = self.modifiersNow
            return self.flick(from: cap, at: point, time: time)
        }
        button.onFlickChanged = { [weak self] active in
            guard let self, let cap = cap() else { return }
            self.feedback(softly: true)
            if active, let output = self.flickKey(for: cap.key, shifted: captured.isShifted) {
                self.showPreview(cap, symbol: output)
            } else {
                self.preview.isHidden = true
            }
        }
        button.onFlickEnded = { [weak self] in self?.preview.isHidden = true }
        button.onFlick = { [weak self] in
            guard let self, self.canSend, let cap = cap(),
                  let output = self.flickKey(for: cap.key, shifted: captured.isShifted) else { return }
            self.performSymbol(output, from: cap.key, with: captured)
        }
    }

    private func pressMenuKey(_ cap: TerminalTouchKeycap?, _ pressed: Bool) {
        cap?.pressed = pressed
        guard pressed else { return }
        feedback()
        if clickSoundEnabled { TerminalTouchKeyClick.shared.play(keyboardStyle.clickProfile) }
    }

    /// Back to the default layout: Settings just picked one for the window
    /// this keyboard serves.
    func resetLayoutChoice() {
        guard chosenLayout != nil else { return }
        chosenLayout = nil
        refreshSettings()
    }

    /// Shows one of the enabled layouts, from the layout key or either menu.
    /// That is this keyboard's state, per tab or per window like its page:
    /// Settings and the config file are not written. While a finger holds a
    /// modifier the layout waits for it: the rebuild would end the hold, and
    /// until then the keys go on sending what they show.
    private func selectLayout(_ layout: Model.Layout) {
        let waited = pendingLayout.layout != nil
        let shown = pendingLayout.request(layout, showing: self.layout, holding: modifierState.isHolding,
                                          fingersDown: fingersDown)
        // The layout key is lit while its layout waits.
        if (pendingLayout.layout != nil) != waited { layoutKeyCap?.selected = !waited }
        if let shown { showLayout(shown) }
    }

    private func showLayout(_ layout: Model.Layout) {
        guard layout != self.layout else { return }
        // A new layout opens on its letters, as Apple's keyboards do, in one
        // rebuild with the layout: the old layout's letters are never shown.
        if page != .letters {
            cancelInteraction(preservingModifiers: true)
            page = .letters
        }
        chosenLayout = layout
        refreshSettings()
        // Laid out at once: a touch landing in the same event must hit the new caps.
        layoutIfNeeded()
        UIAccessibility.post(notification: .announcement, argument: layout.displayName)
    }

    /// Shows the layout that waited for a modifier, once every finger is up:
    /// a letter still down was pressed on the layout it saw.
    private func showPendingLayoutIfIdle() {
        guard let layout = pendingLayout.release(fingersDown: fingersDown) else { return }
        showLayout(layout)
    }

    /// What picking a layout outside the enabled ones would save; nil when
    /// the config file leaves no way to enable it.
    private func enablingChoice(_ layout: Model.Layout) -> Model.Layout.Choice? {
        let store = SettingsStore.shared
        return store.value(Settings.Keyboard.touchLayout).enabling(
            layout, stored: store.value(Settings.Keyboard.touchLayouts),
            layoutLocked: SettingFileLock.isReadOnly(Settings.Keyboard.touchLayout.name),
            layoutsLocked: SettingFileLock.isReadOnly(Settings.Keyboard.touchLayouts.name))
    }

    /// Shows a layout from the list of every layout. One of the enabled
    /// layouts is the layout key's own step. Any other is enabled first, and
    /// that, unlike the layout key, changes Settings as picking it there would.
    private func pickLayout(_ layout: Model.Layout) {
        if let choice = enablingChoice(layout) {
            let store = SettingsStore.shared
            if let layouts = choice.savedLayouts { store.set(Settings.Keyboard.touchLayouts, layouts) }
            if let saved = choice.saved { store.set(Settings.Keyboard.touchLayout, saved) }
        }
        selectLayout(layout)
    }

    private func layoutMenuItems() -> [UIMenuElement] {
        let current = layout
        return enabledLayouts.map { layout in
            UIAction(title: layout.displayName, state: layout == current ? .on : .off) { [weak self] _ in
                self?.selectLayout(layout)
            }
        }
    }

    /// VoiceOver cannot hold the layout key, so its list is the key's actions.
    private func refreshLayoutKeyActions() {
        guard let cap = layoutKeyCap else { return }
        let current = layout
        cap.accessibilityValue = current.displayName
        cap.accessibilityCustomActions = enabledLayouts.filter { $0 != current }.map { layout in
            UIAccessibilityCustomAction(name: layout.displayName) { [weak self] _ in
                self?.selectLayout(layout)
                return true
            }
        }
    }

    /// Placement (when this host can move the keyboard), Width (Duo's front display), Style, and Layout submenus.
    private func keyboardMenuItems() -> [UIMenuElement] {
        var menus: [UIMenuElement] = []
        // UIKit places the system container; only the in-app card can be requested,
        // but a docked system container can still split its keys.
        // The Duo's laptop pose keeps it docked below the fold, split or not.
        let movable = !usesSystemPlacement && onPlacementRequested != nil
        let detaches = movable && !fillsHostHeight
        let splits = offersSplit && (movable || !isFloating)
        if !isToolbarOnly, !isEmbeddedPreview, detaches || splits {
            enum Choice { case docked, split, detached }
            let current: Choice = isFloating ? .detached : (offersSplit && splitsWithoutFold ? .split : .docked)
            var choices: [(Choice, String)] = [(.docked, String(localized: "Docked"))]
            if splits { choices.append((.split, String(localized: "Split"))) }
            if detaches { choices.append((.detached, String(localized: "Detached"))) }
            let placements = choices.map { choice, title in
                UIAction(title: title, state: choice == current ? .on : .off) { [weak self] _ in
                    guard let self, choice != current else { return }
                    self.cancelInteraction()
                    // Move containers after the menu has finished dismissing.
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if choice != .detached, self.offersSplit {
                            SettingsStore.shared.set(Settings.Keyboard.touchSplit, choice == .split)
                        }
                        if (choice == .detached) != self.isFloating {
                            self.onPlacementRequested?(choice == .detached ? .floating : .docked)
                        }
                    }
                }
            }
            menus.append(UIMenu(title: String(localized: "Placement"),
                                subtitle: choices.first { $0.0 == current }?.1,
                                image: UIImage(systemName: "keyboard.badge.ellipsis"), children: placements))
        }
        if offersFrontWidth {
            let currentWidth = frontWidth
            let widths = Model.FrontWidth.allCases.map { width in
                UIAction(title: width.displayName, state: width == currentWidth ? .on : .off) { _ in
                    guard SettingsStore.shared.value(Settings.Keyboard.touchWidthDuoFront) != width else { return }
                    SettingsStore.shared.set(Settings.Keyboard.touchWidthDuoFront, width)
                }
            }
            menus.append(UIMenu(title: String(localized: "Width", comment: "Terminal keyboard menu"),
                                subtitle: currentWidth.displayName,
                                image: UIImage(systemName: "arrow.left.and.right"), children: widths))
        }
        let currentStyle = keyboardStyle
        let styles = Model.Style.allCases.map { style in
            UIAction(title: style.displayName, state: style == currentStyle ? .on : .off) { _ in
                guard SettingsStore.shared.value(Settings.Keyboard.touchStyle) != style else { return }
                SettingsStore.shared.set(Settings.Keyboard.touchStyle, style)
            }
        }
        menus.append(UIMenu(title: String(localized: "Style"), subtitle: currentStyle.displayName,
                            image: UIImage(systemName: "paintpalette"), children: styles))
        let currentLayout = layout
        let store = SettingsStore.shared
        let settingsLayouts = store.value(Settings.Keyboard.touchLayout).enabledLayouts(store.value(Settings.Keyboard.touchLayouts))
        func action(_ layout: Model.Layout) -> UIAction {
            // Greyed out when the config file leaves no way to enable it.
            let available = settingsLayouts.contains(layout) || enablingChoice(layout) != nil
            return UIAction(title: layout.displayName, attributes: available ? [] : .disabled,
                            state: layout == currentLayout ? .on : .off) { [weak self] _ in
                self?.pickLayout(layout)
            }
        }
        // The layouts the layout key steps through come first, in its order.
        let enabled = showsLayoutKey ? enabledLayouts : []
        let others = Model.Layout.allCases.filter { !enabled.contains($0) && (!latinOnly || $0.isLatin) }
        let layouts: [UIMenuElement] = enabled.isEmpty ? others.map(action)
            : [UIMenu(options: .displayInline, children: enabled.map(action))] + others.map(action)
        menus.append(UIMenu(title: String(localized: "Layout"), subtitle: currentLayout.displayName,
                            image: UIImage(systemName: "globe"), children: layouts))
        return menus
    }

    private func writingAssistanceMenu() -> UIMenu {
        func toggle(_ setting: SettingKey<Bool>, title: String, icon: String, available: Bool = true) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: icon), attributes: available ? [] : .disabled,
                     state: available && SettingsStore.shared.value(setting) ? .on : .off) { _ in
                let store = SettingsStore.shared
                store.set(setting, !store.value(setting))
            }
        }
        return UIMenu(children: [
            // Asked each time the menu opens, where a dictionary that has arrived since is found too.
            UIDeferredMenuElement.uncached { [weak self] completion in
                Task { @MainActor in
                    let found = await self?.layout.loadPredictionDictionaries(retryMissing: true)
                    completion([toggle(Settings.Keyboard.touchLetterPrediction, title: String(localized: "Letter Prediction"),
                                       icon: "textformat.abc", available: found?.isEmpty == false)])
                }
            },
            toggle(Settings.Keyboard.touchSuggestions, title: String(localized: "Suggestions"), icon: "text.bubble",
                   available: layout.usesEnglishTextModels),
            toggle(Settings.Keyboard.doubleSpaceForPeriod, title: String(localized: "Double-Space Period Shortcut"), icon: "character.cursor.ibeam")
        ])
    }

    private func rebuildDrawer() {
        refreshWritingAssistance()
        drawerButtons.forEach { $0.cancelRepeat(); $0.removeFromSuperview() }; drawerButtons.removeAll()
        drawerColumns = toolPage == .symbols ? 8 : 4
        switch toolPage {
        case .typing: break
        case .dictation: configureDictationPane()
        case .symbols:
            for char in "`~^_\\|[]{}<>/=-\"';:()@$%&*+?!#" {
                let text = String(char)
                drawerButton(text) { [weak self] in self?.perform(Model.Key(title: text, action: .text(text))) }
            }
        case .navigation:
            let keys = [("←", "\u{1b}[D"), ("↓", "\u{1b}[B"), ("↑", "\u{1b}[A"), ("→", "\u{1b}[C"),
                        ("Home", "\u{1b}[H"), ("End", "\u{1b}[F"), ("PgUp", "\u{1b}[5~"), ("PgDn", "\u{1b}[6~"), ("Delete", "\u{1b}[3~")]
            for (title, key) in keys { drawerButton(title, repeats: true) { [weak self] in self?.keyPressed(key, modifiers: []) } }
            for index in 1...12 { drawerButton("F\(index)") { [weak self] in self?.keyPressed("F\(index)", modifiers: []) } }
        case .shortcuts:
            for shortcut in preset.shortcuts {
                drawerButton(shortcut.title, subtitle: shortcut.chord) { [weak self] in
                    self?.keyPressed(shortcut.key, modifiers: KeyModifiers(rawValue: shortcut.modifiers))
                }
            }
            if preset == .agent {
                drawerButton("Compose") { [weak self] in self?.perform(Model.Key(title: "Compose", action: .compose)) }
                drawerButton("Paste") { [weak self] in self?.perform(Model.Key(title: "Paste", action: .paste)) }
            }
            for command in preset.slashCommands {
                drawerButton(command) { [weak self] in
                    guard let self else { return }
                    // Commands stay literal even with Shift or Control latched.
                    self.modifierState.consume()
                    self.perform(Model.Key(title: command, action: .text(command)), modifiers: [])
                }
            }
        }
        updateModifierAppearance()
        setNeedsLayout()
    }

    private func layoutToolbarDrawer(_ row: UIScrollView, buttons: [TerminalTouchDrawerButton],
                                     position: Int, leading: CGFloat, width: CGFloat) {
        let rowHeight = toolbarMetrics.toolbarDrawerRowHeight
        row.frame = CGRect(x: leading + 5,
            y: contentTop + CGFloat(position) * rowHeight,
            width: max(0, width - 10), height: rowHeight)
        // Snap to the main toolbar row's columns so drawer keys sit under its keys,
        // whether or not the row scrolls. Long titles span whole columns.
        let unit = toolbarColumns.map { CGFloat($0.unit) } ?? toolbarScrollUnit
            ?? max(1, (row.bounds.width - toolbarSectionGaps) / max(1, controls.reduce(0) { $0 + $1.key.weight }))
        let widths = buttons.map { button -> CGFloat in
            let title = button.keycap.icon.image == nil ? button.keycap.key.title : ""
            let titleWidth = title.count <= 4 ? 0 : (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .medium)]).width + 20
            return unit * max(1, (min(120, titleWidth) / unit).rounded(.up))
        }
        // Split, keys continue past the fold's block, as the main row does.
        let origins = toolbarColumns?.positions(widths: widths.map { Double($0) }).map { CGFloat($0) }
            ?? widths.indices.map { widths[..<$0].reduce(0, +) }
        for (button, (x, width)) in zip(buttons, zip(origins, widths)) {
            button.frame = CGRect(x: x, y: 2, width: width, height: rowHeight - 4)
        }
        row.contentSize = CGSize(width: zip(origins, widths).map { $0 + $1 }.max() ?? 0, height: rowHeight)
    }

    private func updateToolbarDrawerDrag(_ contact: Contact, touch: UITouch) {
        guard canSend, var drag = contact.drawerDrag else { return }
        let wasDragging = drag.isDragging
        let location = touch.location(in: window)
        guard let selection = drag.update(at: location) else { return }
        contact.drawerDrag = drag
        if !wasDragging {
            contact.consumed = true
            contact.task?.cancel()
            preview.isHidden = true
        }
        let count = min(selection, toolbarDrawerKeys.count)
        let state: Model.ToolbarDrawerState = count == 0 ? .closed
            : KeyboardToolbarManager.shared.drawerToggleMode == .cycle ? .cycling(count - 1) : .stacked(count)
        if state != toolbarDrawerState {
            setToolbarDrawerSelection(nil, contact: contact)
            toolbarDrawerState = state
            rebuildToolbarDrawers(preservingRows: true).forEach { $0.removeFromSuperview() }
            updateModifierAppearance()
            feedback()
            heightConstraint.constant = desiredHeight
            invalidateIntrinsicContentSize()
            onHeightChanged?()
        }
        setNeedsLayout()
        layoutIfNeeded()
        guard contact.drawerDrag != nil else { return }
        let selected = drag.isQuickSelection ? toolbarDrawerRows.enumerated().compactMap { index, row -> TerminalTouchDrawerButton? in
            guard row.bounds.contains(row.convert(location, from: window)) else { return nil }
            return toolbarDrawerButtons[index].first {
                !$0.showsMenuAsPrimaryAction && $0.bounds.contains($0.convert(location, from: window))
            }
        }.first : nil
        setToolbarDrawerSelection(selected, contact: contact)
    }

    private func setToolbarDrawerSelection(_ button: TerminalTouchDrawerButton?, contact: Contact) {
        guard button !== contact.drawerSelection else { return }
        UIView.performWithoutAnimation {
            contact.drawerSelection?.isHighlighted = false
            contact.drawerSelection?.keycap.pressed = false
            contact.drawerSelection = button
            button?.isHighlighted = true
            button?.keycap.pressed = true
        }
    }

    private func finishToolbarDrawerDrag(_ contact: Contact, activate: Bool) {
        guard let drag = contact.drawerDrag else { return }
        let selected = activate && drag.isQuickSelection ? contact.drawerSelection?.keycap.key : nil
        setToolbarDrawerSelection(nil, contact: contact)
        contact.drawerDrag = nil
        guard drag.isDragging else { return }
        let oldHeight = toolbarDrawerHeight
        if drag.isQuickSelection, let original = contact.originalDrawerState {
            toolbarDrawerState = original
            rebuildToolbarDrawers(preservingRows: true).forEach { $0.removeFromSuperview() }
        }
        updateModifierAppearance()
        heightConstraint.constant = desiredHeight
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        if oldHeight != toolbarDrawerHeight { onHeightChanged?() }
        if let selected {
            if case .modifier(let modifier) = selected.action {
                modifierState.begin(modifier)
                modifierState.end(modifier, at: ProcessInfo.processInfo.systemUptime)
                publishModifiers()
            } else { perform(selected) }
            feedback()
        }
    }

    private func toggleToolbarDrawer() {
        cancelInteraction(preservingModifiers: true, preservingSuggestions: true)
        // UIKit sizes a self-sizing input's hosting item when the keyboard window lays out.
        let layoutRoot: UIView = window ?? superview ?? self
        layoutRoot.layoutIfNeeded()
        layoutIfNeeded()
        let oldRows = toolbarDrawerRows
        let oldHeight = toolbarDrawerHeight
        toolbarDrawerState = toolbarDrawerState.toggled(rowCount: toolbarDrawerKeys.count,
            cycle: KeyboardToolbarManager.shared.drawerToggleMode == .cycle)
        let outgoing = rebuildToolbarDrawers(preservingRows: true)
        let incoming = toolbarDrawerRows.filter { !oldRows.contains($0) }
        // UIKit resizes the system container inside an animation block, but the card
        // mask cannot follow it, so its backdrop would show through for a moment.
        let animated = window != nil && !UIAccessibility.isReduceMotionEnabled && !(isFloating && usesSystemPlacement)

        // Lay out new keys before fading them in. Existing rows retain their
        // frames and horizontal scroll offsets until the animation starts.
        let (leading, trailing) = contentInsets
        for (index, row) in toolbarDrawerRows.enumerated() where incoming.contains(row) {
            layoutToolbarDrawer(row, buttons: toolbarDrawerButtons[index], position: index,
                                leading: leading, width: max(0, bounds.width - leading - trailing))
            row.alpha = animated ? 0 : 1
        }
        for row in outgoing {
            row.isUserInteractionEnabled = false
            row.accessibilityElementsHidden = true
        }
        updateModifierAppearance()
        let heightDelta = toolbarDrawerHeight - oldHeight
        let changes = {
            // Publish synchronously so UIKit's self-sizing input root and the
            // content move in the same animation, without reloadInputViews().
            self.heightConstraint.constant = self.desiredHeight
            self.invalidateIntrinsicContentSize()
            if heightDelta != 0 { self.onHeightChanged?() }
            self.setNeedsLayout()
            layoutRoot.layoutIfNeeded()
            self.layoutIfNeeded()
            incoming.forEach { $0.alpha = 1 }
            outgoing.forEach {
                $0.alpha = 0
                $0.transform = CGAffineTransform(translationX: 0, y: heightDelta)
            }
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: changes) { _ in
                outgoing.filter { !self.toolbarDrawerRows.contains($0) }.forEach { $0.removeFromSuperview() }
            }
        } else {
            UIView.performWithoutAnimation(changes)
            outgoing.forEach { $0.removeFromSuperview() }
        }
    }

    /// The keys of one scrolling toolbar row: a drawer, or the main row's middle.
    /// Main-row modifiers are down from first contact, like the row's fixed keys.
    private func makeToolbarRowButtons(_ keys: [Model.Key], in row: UIScrollView,
                                       mainRow: Bool = false) -> [TerminalTouchDrawerButton] {
        var buttons: [TerminalTouchDrawerButton] = []
        for key in keys {
            let repeats: Bool = { if case .key = key.action { return true }; return false }()
            let heldModifier: Model.Modifier? = {
                if mainRow, case .modifier(let modifier) = key.action { return modifier }
                return nil
            }()
            let button = drawerButton(key.title, repeats: repeats, key: key, in: row,
                                      feedbackOnRelease: mainRow && heldModifier == nil) { [weak self] in
                guard let self, heldModifier == nil else { return }
                if case .modifier(let modifier) = key.action {
                    self.modifierState.begin(modifier)
                    self.modifierState.end(modifier, at: ProcessInfo.processInfo.systemUptime)
                    self.publishModifiers()
                } else { self.perform(key) }
            }
            if heldModifier != nil { trackToolbarModifier(on: button) }
            if mainRow { addHoldAction(for: key, to: button) }
            button.interactionMode = toolbarInteractionMode
            if key.action == .joystick {
                // Overflow puts the joystick here in narrow cards; its drags must not scroll the row.
                let drag = UIPanGestureRecognizer(target: self, action: #selector(dragDrawerJoystick(_:)))
                button.addGestureRecognizer(drag)
                row.panGestureRecognizer.require(toFail: drag)
            }
            button.accessibilityLabel = key.accessibility ?? key.title
            if key.action == .toolbar(KeyID.writingAssistance.keyValue) {
                button.showsMenuAsPrimaryAction = true
                button.menu = writingAssistanceMenu()
            }
            buttons.append(button)
        }
        return buttons
    }

    /// As long as a fixed toolbar key waits before its hold acts.
    private static let toolbarKeyHoldDelay: TimeInterval = 0.42

    /// The holds a fixed main-row key answers, for the same key while it scrolls.
    private func addHoldAction(for key: Model.Key, to button: TerminalTouchDrawerButton) {
        let held: (() -> Void)?
        switch key.action {
        case .dismiss:
            held = { [weak self] in self?.onPinHidden?() }
        case .toolbar(let action) where action == KeyID.typePassword.keyValue:
            held = { [weak self] in self?.onToolbarAction?(KeyID.typePasswordReturnKeyValue) }
        default:
            held = nil
        }
        guard let held else { return }
        button.enableHold(after: Self.toolbarKeyHoldDelay) { [weak self] in
            guard let self, self.canSend else { return }
            self.cancelInteraction()
            held()
        }
    }

    /// A main-row modifier in the scrolling middle behaves as a fixed one does:
    /// down from first contact so a key typed meanwhile chords, a tap latches,
    /// a rest locks, and a drag across neighboring modifiers takes them all.
    private func trackToolbarModifier(on button: TerminalTouchDrawerButton) {
        button.allowsHorizontalTravel = true
        button.addTarget(self, action: #selector(middleModifierDown(_:event:)), for: .touchDown)
        button.addTarget(self, action: #selector(middleModifierMoved(_:event:)),
                         for: [.touchDragInside, .touchDragOutside])
        button.addTarget(self, action: #selector(middleModifierUp(_:event:)),
                         for: [.touchUpInside, .touchUpOutside])
        let cancel = { [weak self, weak button] in
            guard let self, let button else { return }
            self.endMiddleSweep(from: button, cancelled: true)
        }
        button.addAction(UIAction { _ in cancel() }, for: .touchCancel)
        button.onInteractionCancelled = cancel
    }

    @objc private func middleModifierDown(_ button: TerminalTouchDrawerButton, event: UIEvent) {
        // A key another finger's sweep already took stays that finger's.
        guard canSendReclaimingFocus, case .modifier(let modifier) = button.keycap.key.action,
              !middleSweeps.values.contains(where: { $0.sweep.keys.contains(button) }) else { return }
        let time = event.touches(for: button)?.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        modifierState.begin(modifier)
        middleSweeps[ObjectIdentifier(button)] = MiddleSweep(sweep: Model.ModifierSweep(button, modifier: modifier, at: time))
        publishModifiers()
        restartMiddleSweepHold(from: button)
    }

    @objc private func middleModifierMoved(_ button: TerminalTouchDrawerButton, event: UIEvent) {
        let id = ObjectIdentifier(button)
        guard var sweep = middleSweeps[id]?.sweep, let row = toolbarMiddleRow,
              let touch = event.touches(for: button)?.first else { return }
        // In the row's content coordinates, as the keys' frames are.
        let point = touch.location(in: row)
        var hovered: (button: TerminalTouchDrawerButton, modifier: Model.Modifier)?
        if point.y >= -10, point.y <= row.bounds.height + 10,
           let next = toolbarMiddleButtons.first(where: { point.x >= $0.frame.minX && point.x < $0.frame.maxX }),
           case .modifier(let modifier) = next.keycap.key.action, row.bounds.intersects(next.frame),
           configuredScrollSwipes || next === button,
           !middleSweeps.contains(where: { $0.key != id && $0.value.sweep.keys.contains(next) }) {
            hovered = (next, modifier)
        }
        let joined = sweep.keys.count
        let restarted = sweep.hover(hovered?.button, modifier: hovered?.modifier, at: touch.timestamp)
        middleSweeps[id]?.sweep = sweep
        if let hovered, sweep.keys.count > joined {
            modifierState.begin(hovered.modifier)
            publishModifiers()
            feedback()
            if clickSoundEnabled { TerminalTouchKeyClick.shared.play(keyboardStyle.clickProfile) }
        }
        if restarted { restartMiddleSweepHold(from: button) }
    }

    @objc private func middleModifierUp(_ button: TerminalTouchDrawerButton, event: UIEvent) {
        let touch = event.touches(for: button)?.first
        endMiddleSweep(from: button, cancelled: false, at: touch?.timestamp,
                       point: toolbarMiddleRow.flatMap { touch?.location(in: $0) })
        showPendingLayoutIfIdle()
    }

    private func endMiddleSweep(from button: TerminalTouchDrawerButton, cancelled: Bool,
                                at time: TimeInterval? = nil, point: CGPoint? = nil) {
        guard let state = middleSweeps.removeValue(forKey: ObjectIdentifier(button)) else { return }
        state.holdTask?.cancel()
        let time = time ?? ProcessInfo.processInfo.systemUptime
        let sweep = state.sweep
        let holding = sweep.holding(at: time)
        // Lifted off every key it crossed, the sweep is dropped.
        let onKey = point.map { point in sweep.keys.contains { $0.frame.insetBy(dx: -8, dy: -12).contains(point) } } ?? true
        let dropped = cancelled || !onKey
        let doublePress = dropped ? nil : modifierState.heldSweepDoublePress(sweep.modifiers, holding: holding)
        modifierState.endSweep(sweep.modifiers, at: time, holding: holding, cancelled: dropped)
        if cancelled { pendingLayout.cancel() }
        publishModifiers()
        if let doublePress { onModifierDoublePress?(KeyModifiers(rawValue: doublePress.rawValue)) }
    }

    /// Marks the sweep as held once the finger rests on its last key.
    private func restartMiddleSweepHold(from button: TerminalTouchDrawerButton) {
        let id = ObjectIdentifier(button)
        middleSweeps[id]?.holdTask?.cancel()
        middleSweeps[id]?.holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Model.Modifiers.sweepHold))
            guard !Task.isCancelled, let self, self.canSend, let sweep = self.middleSweeps[id]?.sweep,
                  self.modifierState.heldSweepLocks(sweep.modifiers) != nil,
                  self.middleSweeps[id]?.sweep.commitHold(at: ProcessInfo.processInfo.systemUptime) == true else { return }
            self.feedback()
            self.updateModifierAppearance()
        }
    }

    /// Whether a modifier's touch has become a hold or a sweep, which a scroll may not take.
    private func middleModifierHoldsTouch(_ button: TerminalTouchDrawerButton) -> Bool {
        guard let sweep = middleSweeps[ObjectIdentifier(button)]?.sweep else { return false }
        return sweep.held || sweep.keys.count > 1
    }

    /// A drag that began on a modifier scrolls the row unless the modifier is
    /// held. Where sweeps are on, one heading onto a neighboring modifier is a sweep.
    private func middleScrollMayBegin(on button: TerminalTouchDrawerButton, movingRight: Bool) -> Bool {
        guard !middleModifierHoldsTouch(button) else { return false }
        guard configuredScrollSwipes else { return true }
        guard let row = toolbarMiddleRow, let index = toolbarMiddleButtons.firstIndex(of: button) else { return true }
        let neighborIndex = movingRight ? index + 1 : index - 1
        guard toolbarMiddleButtons.indices.contains(neighborIndex) else { return true }
        let neighbor = toolbarMiddleButtons[neighborIndex]
        guard case .modifier = neighbor.keycap.key.action else { return true }
        return !row.bounds.intersects(neighbor.frame)
    }

    /// Reuse rows during a toggle; configuration and appearance changes rebuild
    /// them. The caller keeps outgoing rows alive only for their exit animation.
    @discardableResult
    private func rebuildToolbarDrawers(preservingRows: Bool = false) -> [UIScrollView] {
        allToolbarRowButtons.forEach { $0.cancelRepeat() }
        let previousRows = Dictionary(uniqueKeysWithValues: zip(toolbarDrawerIndices, zip(toolbarDrawerRows, toolbarDrawerButtons)))
        if preservingRows {
            toolbarDrawerCache.merge(previousRows) { _, current in current }
        } else {
            toolbarDrawerCache.removeAll()
        }
        toolbarDrawerState = toolbarDrawerState.clamped(rowCount: toolbarDrawerKeys.count)
        let indices = toolbarDrawerState.visibleRows(rowCount: toolbarDrawerKeys.count)
        let outgoing = toolbarDrawerIndices.compactMap { index -> UIScrollView? in
            preservingRows && indices.contains(index) ? nil : previousRows[index]?.0
        }
        if !preservingRows { outgoing.forEach { $0.removeFromSuperview() } }
        toolbarDrawerRows.removeAll()
        toolbarDrawerButtons.removeAll()
        toolbarDrawerIndices = indices
        for index in indices {
            if preservingRows, let (row, buttons) = toolbarDrawerCache[index] {
                if row.superview !== self { addSubview(row) }
                row.layer.removeAllAnimations()
                row.alpha = 1
                row.transform = .identity
                row.isUserInteractionEnabled = true
                row.accessibilityElementsHidden = false
                toolbarDrawerRows.append(row)
                toolbarDrawerButtons.append(buttons)
                continue
            }
            let row = TerminalToolbarScrollRow()
            row.delaysContentTouches = !keyboardStyle.keysFollowFingers
            row.contentOffset = previousRows[index]?.0.contentOffset ?? .zero
            row.showsHorizontalScrollIndicator = false
            row.alwaysBounceHorizontal = false
            addSubview(row)
            toolbarDrawerRows.append(row)
            let buttons = makeToolbarRowButtons(toolbarDrawerKeys[index], in: row)
            toolbarDrawerButtons.append(buttons)
            toolbarDrawerCache[index] = (row, buttons)
        }
        setNeedsLayout()
        return outgoing
    }

    func updateSuggestions() {
        if !isToolbarOnly, suggestionsEnabled, !abbreviations.isEmpty, canSend,
           let context = host?.touchKeyboardAbbreviation(among: Set(abbreviations.keys)),
           let id = abbreviations[context.word], let custom = KeyboardToolbarManager.shared.customKey(for: id) {
            guard lastSuggestionContext != context else { return }
            lastSuggestionContext = context
            suggestionTask?.cancel()
            suggestions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            addSuggestion(custom.label, symbol: custom.availableIconName,
                          accessibility: String(localized: "Replace \(context.word) with \(custom.label)")) { [weak self] in
                guard let self, self.host?.touchKeyboardErase(context) == true else { return }
                self.performCustom(id, with: CapturedModifiers())
                self.updateSuggestions()
            }
            return
        }
        guard !isToolbarOnly, suggestsWords, canSend, let context = host?.touchKeyboardSuggestionContext else {
            suggestionTask?.cancel(); lastSuggestionContext = nil
            suggestions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            return
        }
        guard lastSuggestionContext != context else { return }
        lastSuggestionContext = context
        suggestionTask?.cancel()
        suggestions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        suggestionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.canSend, self.host?.touchKeyboardSuggestionContext == context else { return }
            let language = UITextChecker.availableLanguages.first { $0.hasPrefix("en") } ?? "en_US"
            let wordRange = NSRange(location: 0, length: context.word.utf16.count)
            let completions = self.checker.completions(forPartialWordRange: wordRange, in: context.word, language: language) ?? []
            let guesses = self.checker.guesses(forWordRange: wordRange, in: context.word, language: language) ?? []
            var seen: Set<String> = [context.word]
            let candidates = (guesses + completions).filter {
                $0.count <= 32 && $0.allSatisfy { $0.isLetter } && seen.insert($0).inserted
            }.prefix(3)
            for candidate in candidates {
                self.addSuggestion(candidate, accessibility: "Replace \(context.word) with \(candidate)") { [weak self] in
                    self?.host?.touchKeyboardAccept(candidate, context: context)
                    self?.updateSuggestions()
                }
            }
        }
    }

    private func addSuggestion(_ title: String, symbol: String? = nil, accessibility: String, action: @escaping () -> Void) {
        let button = UIButton(type: .system)
        button.setTitle(symbol == nil ? title : " \(title)", for: .normal)
        button.setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
        button.tintColor = .label
        button.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { [weak self] _ in self?.feedback() }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in
            guard self?.canSend == true else { return }
            action()
        }, for: .touchUpInside)
        suggestions.addArrangedSubview(button)
    }

    private func warmPredictionDictionaries() {
        guard window != nil, !isToolbarOnly, predictionSetting, layout.cachedPredictionDictionaries == nil else { return }
        Task { @MainActor [layout] in _ = await layout.loadPredictionDictionaries() }
    }

    func updatePrediction() {
        guard !isToolbarOnly, predictionSetting, canSend,
              let snapshot = host?.touchKeyboardPredictionContext,
              let prefix = layout.predictionPrefix(snapshot.token) else {
            predictionTask?.cancel(); predictionTask = nil; pendingPrediction = nil
            return
        }
        guard predictionCache[prefix] == nil, pendingPrediction != snapshot else { return }
        predictionTask?.cancel()
        pendingPrediction = snapshot
        // Warm between events; a rollover can commit the preceding letter and
        // need its new prefix before this task has had a chance to run.
        predictionTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self, self.canSend,
                  self.host?.touchKeyboardPredictionContext == snapshot else { return }
            if self.layout.cachedPredictionDictionaries == nil {
                await self.layout.loadPredictionDictionaries()
                guard !Task.isCancelled, self.canSend, self.host?.touchKeyboardPredictionContext == snapshot else { return }
            }
            _ = self.predictionPrior(for: prefix)
            self.pendingPrediction = nil
            self.predictionTask = nil
        }
    }

    private func predictionPrior(for prefix: String) -> Model.LetterPrior? {
        guard predictionSetting, let dictionaries = layout.cachedPredictionDictionaries, !dictionaries.isEmpty else { return nil }
        let checker = checker, layout = layout
        return predictionCache.prior(for: prefix) {
            let range = NSRange(location: 0, length: prefix.utf16.count)
            return Model.LetterPrior(merging: dictionaries.map { dictionary in
                let completions = checker.completions(forPartialWordRange: range, in: prefix,
                                                      language: dictionary.language) ?? []
                let isWord = dictionary.spells && checker.rangeOfMisspelledWord(
                    in: prefix, range: range, startingAt: 0, wrap: false, language: dictionary.language).location == NSNotFound
                return Model.LetterPrior(prefix: prefix, completions: completions, isCompleteWord: isWord, layout: layout)
            })
        }
    }
}

extension TerminalTouchKeyboardView: UIScrollViewDelegate {
    /// The scrolling toolbar row comes to rest on a whole key.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === toolbarMiddleRow, let unit = toolbarScrollUnit, unit > 0 else { return }
        targetContentOffset.pointee.x = Model.snappedScrollOffset(
            target: targetContentOffset.pointee.x, velocity: velocity.x, unit: unit,
            furthest: scrollView.contentSize.width - scrollView.bounds.width)
    }
}
#endif
