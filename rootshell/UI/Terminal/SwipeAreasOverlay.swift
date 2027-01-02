//
//  SwipeAreasOverlay.swift
//  rootshell
//

import SwiftUI
import UIKit

/// Lights up the area a swipe started in and names its action, for as long as the
/// swipe lasts. It is on the window, so it stays put while the tab slides or its
/// zoom changes.
final class SwipeAreasOverlay: UIView {
    /// How far a translation and velocity are toward committing, where 1 commits
    /// at rest, and whether letting go now would commit.
    typealias Motion = (_ translation: CGFloat, _ velocity: CGFloat) -> (toward: CGFloat, commits: Bool)

    private static weak var current: SwipeAreasOverlay?

    private let progress = SwipeProgress()
    private let host: UIHostingController<SwipeAreasView>
    private weak var pan: UIPanGestureRecognizer?
    private var motion: Motion?

    /// Follows `pan` until it ends.
    static func follow(
        _ pan: UIPanGestureRecognizer, motion: @escaping Motion,
        from start: TerminalSwipeArea, direction: SwipeDirection, action: String, in frame: CGRect, of window: UIWindow
    ) {
        let overlay = present(start, direction: direction, action: action, in: frame, of: window)
        overlay.pan = pan
        overlay.motion = motion
        pan.addTarget(overlay, action: #selector(panChanged(_:)))
    }

    /// For a swipe that is already over.
    static func flash(
        _ start: TerminalSwipeArea, direction: SwipeDirection, action: String, triggered: Bool,
        in frame: CGRect, of window: UIWindow
    ) {
        present(start, direction: direction, action: action, in: frame, of: window).finish(triggered: triggered)
    }

    private static func present(
        _ start: TerminalSwipeArea, direction: SwipeDirection, action: String, in frame: CGRect, of window: UIWindow
    ) -> SwipeAreasOverlay {
        current?.removeFromSuperview()
        let overlay = SwipeAreasOverlay(start, direction: direction, action: action, frame: frame)
        window.addSubview(overlay)
        current = overlay
        overlay.alpha = 0
        UIView.animate(withDuration: 0.12, delay: 0, options: .allowUserInteraction) { overlay.alpha = 1 }
        return overlay
    }

    private init(_ start: TerminalSwipeArea, direction: SwipeDirection, action: String, frame: CGRect) {
        host = UIHostingController(rootView: SwipeAreasView(
            start: start, direction: direction, action: action, progress: progress))
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = bounds
        addSubview(host.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        guard let motion else { return }
        let state = motion(pan.translation(in: window).x, pan.velocity(in: window).x)
        switch pan.state {
        case .began, .changed: progress.level = state.toward
        case .ended: finish(triggered: state.commits)
        default: finish(triggered: false)
        }
    }

    /// A triggered action flashes its area; anything else just leaves.
    private func finish(triggered: Bool) {
        pan?.removeTarget(self, action: nil)
        motion = nil
        progress.isNamed = triggered || pan == nil
        if triggered {
            progress.level = max(progress.level, 1)
            progress.isFlashing = true
            // Later, or the flash would never be drawn.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [progress] in
                withAnimation(.easeOut(duration: 0.4)) { progress.isFlashing = false }
            }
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

@MainActor
@Observable
private final class SwipeProgress {
    /// 0 where the swipe starts, 1 where letting go commits, and more past that.
    /// It falls again as the swipe goes back.
    var level: CGFloat = 0
    /// Just committed.
    var isFlashing = false
    /// Reads clearly at any level.
    var isNamed = false
}

/// The area and its action start out of focus and sharpen with the swipe, while color
/// sweeps across. Both are crisp from the point where letting go commits. There is no
/// outline, which would read as pane focus.
private struct SwipeAreasView: View {
    let start: TerminalSwipeArea
    let direction: SwipeDirection
    let action: String
    let progress: SwipeProgress

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var manager: SwipeGestureManager { .shared }

    private var along: CGFloat { min(max(progress.level, 0), 1) }
    private var past: CGFloat { min(max(progress.level - 1, 0), 1) }
    private var commits: Bool { progress.level >= 1 }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            if manager.showsAllAreas {
                ForEach(start.grid.areas.filter { $0 != start }, id: \.self) { area in
                    let blur = blur(of: area, in: bounds)
                    place(area, in: bounds) {
                        manager.color(for: area).opacity(0.1).padding(blur).blur(radius: blur)
                    }
                }
            }
            place(start, in: bounds) {
                box(blur: commits ? 0 : blur(of: start, in: bounds) * (1 - 0.7 * along))
                    .overlay(alignment: .top) { name.padding(.top, 12) }
                    .scaleEffect(commits || reduceMotion ? 1 : 0.96)
                    .animation(.spring(duration: 0.25, bounce: reduceMotion ? 0 : 0.5), value: commits)
            }
        }
        // The same sides as on screen, in every language.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func place(_ area: TerminalSwipeArea, in bounds: CGRect, @ViewBuilder content: () -> some View) -> some View {
        let frame = area.frame(in: bounds)
        return content()
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private func blur(of area: TerminalSwipeArea, in bounds: CGRect) -> CGFloat {
        let size = area.frame(in: bounds).size
        return min(size.width, size.height) * 0.1
    }

    private func box(blur: CGFloat) -> some View {
        let color = manager.color(for: start)
        return ZStack {
            color.opacity(0.12)
            color.opacity(progress.isFlashing ? 0.5 : 0.2 + 0.12 * past)
                .scaleEffect(x: along, anchor: direction == .left ? .trailing : .leading)
        }
        .clipShape(.rect(cornerRadius: 10))
        .padding(max(blur, 3))
        .blur(radius: blur)
    }

    private var name: some View {
        Text(verbatim: (direction == .left ? "\u{2190} " : "\u{2192} ") + action)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(commits ? .black : .white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(commits ? .white : .black.opacity(0.65), in: .rect(cornerRadius: 8))
            .blur(radius: progress.isNamed ? 0 : 3 * (1 - along))
            .opacity(progress.isNamed ? 1 : 0.6 + 0.4 * along)
            .padding(.horizontal, 4)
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
