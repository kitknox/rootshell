//
//  KeyboardAccessoryView.swift
//  rootshell
//
//  UIInputView wrapper for keyboard toolbar
//

import UIKit

class KeyboardAccessoryView: UIInputView {
    // MARK: - Properties

    private(set) var toolbarView: KeyboardToolbarView
    weak var delegate: KeyboardButtonDelegate? {
        didSet {
            toolbarView.delegate = delegate
        }
    }

    /// Callback when toolbar modifiers change
    var onModifiersChanged: ((KeyModifiers) -> Void)? {
        didSet {
            toolbarView.onModifiersChanged = onModifiersChanged
        }
    }

    /// Callback when dismiss button is tapped
    var onDismissRequested: (() -> Void)? {
        didSet {
            toolbarView.onDismissRequested = onDismissRequested
        }
    }

    /// Callback when toolbar collapse is requested
    var onCollapseRequested: (() -> Void)? {
        didSet {
            toolbarView.onCollapseRequested = onCollapseRequested
        }
    }

    /// Callback when the dismiss button is long-pressed to pin the keyboard hidden
    var onPinHiddenRequested: (() -> Void)? {
        didSet {
            toolbarView.onPinHiddenRequested = onPinHiddenRequested
        }
    }

    /// A one-shot custom key finished sending and wants the keyboard for one input.
    var onOneShotKeyboardRequested: (() -> Void)? {
        didSet {
            toolbarView.onOneShotKeyboardRequested = onOneShotKeyboardRequested
        }
    }

    /// Callback when tab switcher button is tapped
    var onTabSwitcherRequested: (() -> Void)? {
        didSet {
            toolbarView.onTabSwitcherRequested = onTabSwitcherRequested
        }
    }

    /// Callback when compose button is tapped
    var onComposeRequested: (() -> Void)? {
        didSet {
            toolbarView.onComposeRequested = onComposeRequested
        }
    }

    /// Callback when toolbar settings button is tapped
    var onToolbarSettingsRequested: (() -> Void)? {
        didSet {
            toolbarView.onToolbarSettingsRequested = onToolbarSettingsRequested
        }
    }

    /// Callback when paste button is tapped
    var onPasteRequested: (() -> Void)? {
        didSet {
            toolbarView.onPasteRequested = onPasteRequested
        }
    }

    /// Callback when toggle full screen button is tapped
    var onToggleFullScreenRequested: (() -> Void)? {
        didSet {
            toolbarView.onToggleFullScreenRequested = onToggleFullScreenRequested
        }
    }

    /// Callback when toggle tab bar button is tapped
    var onToggleTabBarRequested: (() -> Void)? {
        didSet {
            toolbarView.onToggleTabBarRequested = onToggleTabBarRequested
        }
    }

    var onChoosePaneToZoomRequested: (() -> Void)? {
        didSet {
            toolbarView.onChoosePaneToZoomRequested = onChoosePaneToZoomRequested
        }
    }

    var onTogglePaneZoomRequested: (() -> Void)? {
        didSet {
            toolbarView.onTogglePaneZoomRequested = onTogglePaneZoomRequested
        }
    }

    var onEqualizePanesRequested: (() -> Void)? {
        didSet {
            toolbarView.onEqualizePanesRequested = onEqualizePanesRequested
        }
    }

    /// Callback when new connection button is tapped
    var onNewConnectionRequested: (() -> Void)? {
        didSet {
            toolbarView.onNewConnectionRequested = onNewConnectionRequested
        }
    }

    /// Callback when app settings button is tapped
    var onAppSettingsRequested: (() -> Void)? {
        didSet {
            toolbarView.onAppSettingsRequested = onAppSettingsRequested
        }
    }

    /// Callback when toggle mouse capture button is tapped
    var onToggleMouseCaptureRequested: (() -> Void)? {
        didSet {
            toolbarView.onToggleMouseCaptureRequested = onToggleMouseCaptureRequested
        }
    }

    /// Callback when the trackpad cursor button is tapped
    var onTrackpadCursorRequested: (() -> Void)? {
        didSet {
            toolbarView.onTrackpadCursorRequested = onTrackpadCursorRequested
        }
    }

    /// Callback when AI agent button is tapped
    var onAIAgentRequested: (() -> Void)? {
        didSet {
            toolbarView.onAIAgentRequested = onAIAgentRequested
        }
    }

    /// Callback when the brightness-boost button is tapped
    var onBrightnessBoostRequested: (() -> Void)? {
        didSet {
            toolbarView.onBrightnessBoostRequested = onBrightnessBoostRequested
        }
    }

    var onRemoteDisplaysRequested: (() -> Void)? {
        didSet {
            toolbarView.onRemoteDisplaysRequested = onRemoteDisplaysRequested
        }
    }

    var onPictureInPictureRequested: (() -> Void)? {
        didSet {
            toolbarView.onPictureInPictureRequested = onPictureInPictureRequested
        }
    }

    /// Callback when a locked modifier is held
    var onModifierDoublePressRequested: ((KeyModifiers) -> Void)? {
        didSet {
            toolbarView.onModifierDoublePressRequested = onModifierDoublePressRequested
        }
    }

    /// Callback when the type-password button is tapped or held (true adds Return)
    var onTypePasswordRequested: ((Bool) -> Void)? {
        didSet {
            toolbarView.onTypePasswordRequested = onTypePasswordRequested
        }
    }

    /// Callback when the clipboard manager button is tapped
    var onClipboardManagerRequested: (() -> Void)? {
        didSet {
            toolbarView.onClipboardManagerRequested = onClipboardManagerRequested
        }
    }

    /// Callback when the file manager button is tapped
    var onFileManagerRequested: (() -> Void)? {
        didSet {
            toolbarView.onFileManagerRequested = onFileManagerRequested
        }
    }

    /// Callback when the HTTP capture button is tapped
    var onHTTPCaptureRequested: (() -> Void)? {
        didSet {
            toolbarView.onHTTPCaptureRequested = onHTTPCaptureRequested
        }
    }

    /// Callback when the git diff button is tapped
    var onGitDiffRequested: (() -> Void)? {
        didSet {
            toolbarView.onGitDiffRequested = onGitDiffRequested
        }
    }

    /// Callback when the image gallery button is tapped
    var onImageGalleryRequested: (() -> Void)? {
        didSet {
            toolbarView.onImageGalleryRequested = onImageGalleryRequested
        }
    }

    /// Callback when accessory layout changes and input views should refresh
    var onLayoutInvalidated: (() -> Void)?

    private var layoutChangeObserver: NSObjectProtocol?
    private var toolbarBottomConstraint: NSLayoutConstraint?

    /// Continuation of the toolbar's glass plate over the reserved
    /// home-indicator strip. Without it the strip exposes the system keyboard
    /// backdrop (UIKit draws one behind any input view), which reads as a
    /// foreign gray band under the toolbar. Hidden while nothing is reserved.
    private let bottomStripBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let bottomStripTintView = UIView()

    /// Height held open below the toolbar row so the row clears the home
    /// indicator. Owned by the accessory controller; 0 runs the row flush.
    /// UIKit pins the accessory's bottom edge and grows it upward, so the
    /// extra height lifts the row off the edge rather than pushing it under.
    private(set) var reservedBottomSafeArea: CGFloat = 0

    #if !os(visionOS) && !targetEnvironment(macCatalyst)
    private var bottomEdgePanGesture: UIScreenEdgePanGestureRecognizer?
    #endif

    // MARK: - Initialization

    init(sizes: KeyboardSizes) {
        toolbarView = KeyboardToolbarView(sizes: sizes)

        let frame = CGRect(
            x: 0,
            y: 0,
            width: 0,
            height: sizes.toolbar.height
        )

        super.init(frame: frame, inputViewStyle: .keyboard)

        setupView()
        observeLayoutChanges()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = layoutChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Setup

    private func setupView() {
        // Both the terminal and VNC responders return this as inputAccessoryView.
        // Disable autoresizing-mask constraints so UIKit re-queries the intrinsic
        // height when drawer rows open or close and keeps the bottom keyboard edge
        // anchored while the accessory grows upward.
        translatesAutoresizingMaskIntoConstraints = false
        allowsSelfSizing = true
        backgroundColor = .clear

        bottomStripBlurView.translatesAutoresizingMaskIntoConstraints = false
        bottomStripBlurView.isUserInteractionEnabled = false
        bottomStripBlurView.isHidden = true
        bottomStripTintView.translatesAutoresizingMaskIntoConstraints = false
        bottomStripTintView.backgroundColor = toolbarView.glassTintColor(for: traitCollection)
        addSubview(bottomStripBlurView)
        bottomStripBlurView.contentView.addSubview(bottomStripTintView)
        attachToolbar()
        NSLayoutConstraint.activate([
            bottomStripBlurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomStripTintView.topAnchor.constraint(equalTo: bottomStripBlurView.contentView.topAnchor),
            bottomStripTintView.leadingAnchor.constraint(equalTo: bottomStripBlurView.contentView.leadingAnchor),
            bottomStripTintView.trailingAnchor.constraint(equalTo: bottomStripBlurView.contentView.trailingAnchor),
            bottomStripTintView.bottomAnchor.constraint(equalTo: bottomStripBlurView.contentView.bottomAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: KeyboardAccessoryView, _: UITraitCollection) in
            self.bottomStripTintView.backgroundColor = self.toolbarView.glassTintColor(for: self.traitCollection)
        }

        // Propagate drawer state changes for height updates
        toolbarView.onDrawerStateChanged = { [weak self] in
            self?.invalidateLayoutAndNotify()
        }

        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        let bottomEdgePanGesture = UIScreenEdgePanGestureRecognizer(
            target: self,
            action: #selector(handleBottomEdgePan(_:))
        )
        bottomEdgePanGesture.edges = .bottom
        bottomEdgePanGesture.cancelsTouchesInView = true
        bottomEdgePanGesture.isEnabled = false
        addGestureRecognizer(bottomEdgePanGesture)
        self.bottomEdgePanGesture = bottomEdgePanGesture
        #endif
    }

    /// Toolbar constraints, including the strip's, which hang off its plate.
    private func attachToolbar() {
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbarView)
        let toolbarBottom = toolbarView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -reservedBottomSafeArea)
        NSLayoutConstraint.activate([
            toolbarView.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbarView.topAnchor.constraint(equalTo: topAnchor),
            toolbarBottom,
            bottomStripBlurView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            bottomStripBlurView.leadingAnchor.constraint(equalTo: toolbarView.plateLeadingAnchor),
            bottomStripBlurView.trailingAnchor.constraint(equalTo: toolbarView.plateTrailingAnchor),
        ])
        toolbarBottomConstraint = toolbarBottom
    }

    /// UIKit wraps this accessory in its own view controller, so the accessory
    /// cannot join another hierarchy. Its toolbar row can (below the Duo's fold).
    func lendToolbar() -> KeyboardToolbarView {
        toolbarView.removeFromSuperview()
        return toolbarView
    }

    func reclaimToolbar() {
        guard toolbarView.superview !== self else { return }
        toolbarView.removeFromSuperview()
        attachToolbar()
        setNeedsLayout()
        invalidateIntrinsicContentSize()
    }

    /// The strip continues a flat plate to the screen edge. A glass capsule
    /// ends above it and leaves the keyboard's backdrop showing.
    private func updateBottomStrip() {
        let extendsPlate = reservedBottomSafeArea > 0 && !toolbarView.usesGlassPlate
            && !toolbarView.usesSectionPlates
        bottomStripBlurView.isHidden = !extendsPlate
        toolbarView.setBottomEdgeSquared(extendsPlate)
    }

    #if !os(visionOS) && !targetEnvironment(macCatalyst)
    @objc private func handleBottomEdgePan(_: UIScreenEdgePanGestureRecognizer) {
        // Recognition itself is the behavior: it cancels the toolbar control's
        // touch before touch-up, without performing an app action.
    }
    #endif

    /// Invalidate the intrinsic height before asking the active responder to
    /// reload its input views. UIKit then grows the accessory upward from the
    /// keyboard instead of retaining a stale concrete frame.
    private func invalidateLayoutAndNotify() {
        toolbarView.setNeedsLayout()
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        onLayoutInvalidated?()
    }

    private func observeLayoutChanges() {
        layoutChangeObserver = NotificationCenter.default.addObserver(
            forName: KeyboardToolbarManager.layoutDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildToolbar()
        }
    }

    /// Rebuild the toolbar view in response to a layout configuration change.
    private func rebuildToolbar() {
        toolbarView.rebuildForCurrentWidth()
        updateBottomStrip()
        invalidateLayoutAndNotify()
    }

    // MARK: - Layout

    override var intrinsicContentSize: CGSize {
        var size = toolbarView.intrinsicContentSize
        size.height += reservedBottomSafeArea
        return size
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(
            width: size.width,
            height: toolbarView.intrinsicContentSize.height + reservedBottomSafeArea
        )
    }

    // MARK: - Public Methods

    func updateForTraitCollection(_ traitCollection: UITraitCollection) {
        updateSizes(KeyboardSizes.current(traitCollection: traitCollection))
    }

    func updateSizes(_ sizes: KeyboardSizes) {
        toolbarView.updateSizes(sizes)
        invalidateLayoutAndNotify()
    }

    /// Apply a new reserved strip height. Returns true when it changed, so the
    /// caller can decide whether the responder needs a `reloadInputViews()`.
    /// Deliberately does not fire `onLayoutInvalidated` — the controller applies
    /// this from inside its `inputAccessoryView` getter, and reloading the input
    /// views from there would reenter UIKit's accessory query.
    @discardableResult
    func setReservedBottomSafeArea(_ reserve: CGFloat) -> Bool {
        let clamped = max(0, reserve)
        guard abs(clamped - reservedBottomSafeArea) > 0.5 else { return false }
        reservedBottomSafeArea = clamped
        toolbarBottomConstraint?.constant = -clamped
        updateBottomStrip()
        toolbarView.setNeedsLayout()
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        return true
    }

    func setInteractionMode(_ mode: KeyboardToolbarInteractionMode) {
        toolbarView.setInteractionMode(mode)
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        bottomEdgePanGesture?.isEnabled = mode == .screenEdge
        #endif
    }

    func setDismissButtonPinned(_ pinned: Bool) {
        toolbarView.setDismissButtonPinned(pinned)
    }

    func setDismissButtonShowsRestore(_ showsRestore: Bool) {
        toolbarView.setDismissButtonShowsRestore(showsRestore)
    }

    func setMouseCaptureOverrideActive(_ active: Bool) {
        toolbarView.setMouseCaptureOverrideActive(active)
    }
}
