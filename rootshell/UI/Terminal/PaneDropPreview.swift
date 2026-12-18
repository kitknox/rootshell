import SwiftUI

/// A noninteractive overlay. The outline tracks the actual drop area. At
/// the tab strip the caption sits on the content side, clear of the finger.
@MainActor
final class PaneDropPreview {
    private let outline = UIView()
    private let caption = UILabel()
    private weak var previews: TabHoverPreviewController?
    enum Target: Equatable {
        case tab(PaneTabMove.Destination)
        case pane(UUID, PaneDropZone)
    }
    private var selection: Target?
    #if !os(visionOS) && !targetEnvironment(macCatalyst)
    private lazy var feedback = UISelectionFeedbackGenerator()
    #endif

    init() {
        for view in [outline, caption] {
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.layer.cornerCurve = .continuous
        }
        outline.layer.borderWidth = 2
        caption.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        caption.textAlignment = .center
        caption.clipsToBounds = true
        caption.lineBreakMode = .byTruncatingTail
        caption.layer.borderWidth = 1
    }

    func begin(in host: SplitTreeHostingView) {
        previews = host.tabMove?.previews
        previews?.paneDropPreview = self
        previews?.resetHover()
        let color = host.highlightColor
        outline.layer.borderColor = color.cgColor
        outline.backgroundColor = color.withAlphaComponent(0.2)
        caption.backgroundColor = UIColor(host.floatingTheme.theme.selectedBackground).withAlphaComponent(1)
        caption.textColor = UIColor(host.floatingTheme.theme.tabText)
        caption.layer.borderColor = host.floatingTheme.keyline.cgColor
    }

    func end() {
        if previews?.paneDropPreview === self { previews?.paneDropPreview = nil }
        previews = nil
        clear()
    }

    func clear() {
        selection = nil
        outline.removeFromSuperview()
        caption.removeFromSuperview()
    }

    /// A hit on the current or an incompatible tab cancels the drag instead
    /// of accidentally parking a floating card against the edge of the tab.
    func tab(at point: CGPoint, in host: SplitTreeHostingView, pane: SplitPaneView) -> (destination: PaneTabMove.Destination, accepts: Bool)? {
        guard let move = host.tabMove, let window = host.window,
              let hit = move.previews.anchors.dropTarget(at: host.convert(point, to: window), in: window)
        else { return nil }
        guard move.route(for: pane, to: hit.destination) != nil else {
            clear()
            return (hit.destination, false)
        }
        let label: String
        switch hit.destination {
        case .newTab:
            label = String(localized: "Move to New Tab")
        case .tab(let id):
            let title = move.model.tab(withID: id)?.menuTitleSnapshot ?? ""
            let name = title.isEmpty ? String(localized: "Tab") : title
            label = String(localized: "Move to \(name)")
        }
        show(in: window, frame: hit.frame, label: label, target: .tab(hit.destination), tab: hit.source)
        return (hit.destination, true)
    }

    func show(in host: UIView, frame: CGRect, label: String, target: Target, tab: TabHoverPreviewSource? = nil) {
        let area = frame.insetBy(dx: 2, dy: 2)
        guard area.width > 0, area.height > 0 else { clear(); return }
        if outline.superview !== host {
            host.addSubview(outline)
            host.addSubview(caption)
        }
        // An animated title must not retrigger the haptic or resize the caption.
        if selection != target {
            selection = target
            caption.text = label
            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            feedback.selectionChanged()
            #endif
        }
        outline.frame = area
        outline.layer.cornerRadius = min(tab == .topBar ? 16 : 10, area.height / 2)
        let text = caption.intrinsicContentSize
        let width = min(text.width + 28, max(0, host.bounds.width - 24))
        let height = ceil(text.height) + 14
        var center = CGPoint(x: area.midX, y: area.midY)
        switch tab {
        case .topBar:
            center.y = area.midY < host.bounds.midY ? area.maxY + 14 + height / 2 : area.minY - 14 - height / 2
        case .sidebar, .sidebarPane:
            center.x = area.midX < host.bounds.midX ? area.maxX + 14 + width / 2 : area.minX - 14 - width / 2
        case nil: break
        }
        caption.frame = CGRect(x: min(max(12, center.x - width / 2), host.bounds.width - width - 12),
                               y: max(0, min(center.y - height / 2, host.bounds.height - height)),
                               width: width, height: height).integral
        caption.layer.cornerRadius = height / 2
    }
}
