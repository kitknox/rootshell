//
//  SwipeAreasOverlay.swift
//  rootshell
//

import UIKit

/// Outlines the swipe areas and fills the one a swipe started in. It is on the
/// window, so it stays put while the tab slides or its zoom changes.
final class SwipeAreasOverlay: UIView {
    private static weak var current: SwipeAreasOverlay?
    private weak var pan: UIPanGestureRecognizer?

    static func show(
        _ start: TerminalSwipeArea, in frame: CGRect, of window: UIWindow, color: UIColor,
        during pan: UIPanGestureRecognizer?
    ) {
        current?.removeFromSuperview()
        let overlay = SwipeAreasOverlay(frame: frame)
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityElementsHidden = true
        for area in start.grid.areas {
            let tile = UIView(frame: area.frame(in: overlay.bounds).insetBy(dx: 2, dy: 2))
            tile.layer.cornerRadius = 8
            tile.layer.borderWidth = 1
            tile.layer.borderColor = color.withAlphaComponent(0.35).cgColor
            if area == start { tile.backgroundColor = color.withAlphaComponent(0.14) }
            overlay.addSubview(tile)
        }
        overlay.alpha = 0
        window.addSubview(overlay)
        current = overlay
        overlay.pan = pan
        pan?.addTarget(overlay, action: #selector(panChanged(_:)))
        UIView.animate(withDuration: 0.1, delay: 0, options: .allowUserInteraction) { overlay.alpha = 1 }
        if pan == nil { overlay.fade(after: 0.45) }
    }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        if pan.state != .began, pan.state != .changed { fade(after: 0.1) }
    }

    private func fade(after delay: TimeInterval) {
        UIView.animate(withDuration: 0.3, delay: delay, options: .allowUserInteraction) {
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
