//
//  SwipeAreasOverlay.swift
//  rootshell
//

import UIKit

/// Outlines the swipe areas and names the action of the one a swipe started in.
/// That area fills as the finger nears the point where letting go commits, then
/// its name inverts. It is on the window, so it stays put while the tab slides
/// or its zoom changes.
final class SwipeAreasOverlay: UIView {
    /// How far a translation and velocity are toward committing, where 1 commits
    /// at rest, and whether letting go now would commit.
    typealias Motion = (_ translation: CGFloat, _ velocity: CGFloat) -> (toward: CGFloat, commits: Bool)

    private static weak var current: SwipeAreasOverlay?

    private let color: UIColor
    private let tile = UIView()
    private let pill = UIView()
    private let label = UILabel()
    private weak var pan: UIPanGestureRecognizer?
    private var motion: Motion?
    private var isArmed = false

    /// Follows `pan` until it ends.
    static func follow(
        _ pan: UIPanGestureRecognizer, motion: @escaping Motion,
        from start: TerminalSwipeArea, action: String, in frame: CGRect, of window: UIWindow, color: UIColor
    ) {
        let overlay = present(start, action: action, in: frame, of: window, color: color)
        overlay.pan = pan
        overlay.motion = motion
        pan.addTarget(overlay, action: #selector(panChanged(_:)))
        overlay.update(toward: 0)
    }

    /// For a swipe that is already over.
    static func flash(
        _ start: TerminalSwipeArea, action: String, triggered: Bool,
        in frame: CGRect, of window: UIWindow, color: UIColor
    ) {
        present(start, action: action, in: frame, of: window, color: color).finish(triggered: triggered)
    }

    private static func present(
        _ start: TerminalSwipeArea, action: String, in frame: CGRect, of window: UIWindow, color: UIColor
    ) -> SwipeAreasOverlay {
        current?.removeFromSuperview()
        let overlay = SwipeAreasOverlay(start, action: action, frame: frame, color: color)
        window.addSubview(overlay)
        current = overlay
        overlay.alpha = 0
        UIView.animate(withDuration: 0.12, delay: 0, options: .allowUserInteraction) { overlay.alpha = 1 }
        return overlay
    }

    private init(_ start: TerminalSwipeArea, action: String, frame: CGRect, color: UIColor) {
        self.color = color
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        for area in start.grid.areas {
            let view = area == start ? tile : UIView()
            view.frame = area.frame(in: bounds).insetBy(dx: 2, dy: 2)
            view.layer.cornerRadius = 8
            view.layer.borderWidth = 1
            view.layer.borderColor = color.withAlphaComponent(0.35).cgColor
            addSubview(view)
        }
        tile.backgroundColor = color.withAlphaComponent(0.15)

        label.text = action
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        pill.layer.cornerRadius = 8
        pill.addSubview(label)
        tile.addSubview(pill)
        pill.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        // At the top of the tile, clear of most fingers and the pane map.
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: tile.topAnchor, constant: 8),
            pill.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            pill.widthAnchor.constraint(lessThanOrEqualTo: tile.widthAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
        ])
        setArmed(false)
        layoutIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        guard let motion else { return }
        let state = motion(pan.translation(in: window).x, pan.velocity(in: window).x)
        switch pan.state {
        case .began, .changed: update(toward: state.toward)
        case .ended: finish(triggered: state.commits)
        default: finish(triggered: false)
        }
    }

    private func update(toward: CGFloat) {
        let toward = min(max(toward, 0), 1)
        pill.alpha = 0.5 + 0.5 * toward
        tile.backgroundColor = color.withAlphaComponent(0.05 + 0.15 * toward)
        guard isArmed != (toward == 1) else { return }
        UIView.animate(withDuration: 0.12, delay: 0, options: .allowUserInteraction) {
            self.setArmed(toward == 1)
        }
    }

    private func setArmed(_ armed: Bool) {
        isArmed = armed
        pill.backgroundColor = armed ? .white : .black.withAlphaComponent(0.65)
        pill.transform = armed ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
        label.textColor = armed ? .black : .white
    }

    /// A triggered action flashes its area; anything else just leaves.
    private func finish(triggered: Bool) {
        pan?.removeTarget(self, action: nil)
        motion = nil
        if triggered {
            pill.alpha = 1
            setArmed(true)
            tile.backgroundColor = color.withAlphaComponent(0.5)
            UIView.animate(withDuration: 0.35, delay: 0, options: .allowUserInteraction) {
                self.tile.backgroundColor = self.color.withAlphaComponent(0.15)
            }
        } else {
            setArmed(false)
        }
        // A swipe that was never followed has not been read yet.
        let delay = triggered || pan == nil ? 0.5 : 0
        UIView.animate(withDuration: 0.25, delay: delay, options: .allowUserInteraction) {
            self.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { pan?.removeTarget(self, action: nil) }
    }
}

/// Ticks when a swipe reaches the point where letting go commits, as the overlay's
/// label inverts.
final class SwipeCommitHaptic: NSObject {
    /// Gesture recognizers don't keep their targets.
    private static var current: SwipeCommitHaptic?

    private let motion: SwipeAreasOverlay.Motion
    private var isArmed = false
    #if !os(visionOS) && !targetEnvironment(macCatalyst)
    private let feedback = UISelectionFeedbackGenerator()
    #endif

    static func follow(_ pan: UIPanGestureRecognizer, motion: @escaping SwipeAreasOverlay.Motion) {
        let haptic = SwipeCommitHaptic(motion: motion)
        current = haptic
        pan.addTarget(haptic, action: #selector(panChanged(_:)))
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        haptic.feedback.prepare()
        #endif
    }

    private init(motion: @escaping SwipeAreasOverlay.Motion) {
        self.motion = motion
    }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            let wasArmed = isArmed
            isArmed = motion(pan.translation(in: pan.view?.window).x, 0).toward >= 1
            guard isArmed, !wasArmed else { return }
            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            feedback.selectionChanged()
            #endif
        default:
            pan.removeTarget(self, action: nil)
            if Self.current === self { Self.current = nil }
        }
    }
}
