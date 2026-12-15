import UIKit

/// A split host owns at most one transient trail. Neither the trail nor its
/// completion keeps a pane (and therefore its Ghostty surface) alive.
@MainActor
final class PaneCursorTransition {
    private weak var overlay: UIView?

    /// Ghostty's IME point is the bottom center of the cursor cell in points.
    /// The IME width describes preedit text, so use the grid's pixel width.
    static func cell(in pane: UIView, host: UIView, imePoint: CGPoint, height: CGFloat,
                     widthPixels: CGFloat, scale: CGFloat, scrollOffsetPixels: CGFloat,
                     inScrollback: Bool) -> CGRect? {
        guard !inScrollback, scale > 0, height > 0, widthPixels > 0,
              pane.isDescendant(of: host) else { return nil }
        let width = widthPixels / scale
        let cell = CGRect(x: imePoint.x - width / 2, y: imePoint.y - height - scrollOffsetPixels / scale,
                          width: width, height: height)
        let rect = pane.convert(cell, to: host)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard host.bounds.contains(center), pane.bounds.contains(pane.convert(center, from: host)) else { return nil }
        var ancestor: UIView? = pane
        while let view = ancestor, view !== host {
            if view.isHidden || view.alpha == 0 { return nil }
            if view.clipsToBounds && !view.bounds.contains(view.convert(center, from: host)) { return nil }
            ancestor = view.superview
        }
        return rect.offsetBy(dx: -host.bounds.minX, dy: -host.bounds.minY)
    }

    func show(_ view: UIView, in host: UIView, duration: TimeInterval) {
        cancel()
        view.frame = host.bounds
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = true
        host.addSubview(view)
        overlay = view
        // A later switch can replace this view before the deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak view] in
            view?.removeFromSuperview()
        }
    }

    func layout(in host: UIView) {
        guard let overlay, overlay.superview === host else { return }
        guard overlay.frame == host.bounds else { return cancel() }
        host.bringSubviewToFront(overlay)
    }

    func cancel() {
        overlay?.removeFromSuperview()
        overlay = nil
    }
}
