//
//  FloatingTaskbarView.swift
//  rootshell
//
//  A tab's minimized floating panes, lined up as chips in a corner of the
//  tab, dressed as the tab bar's selected tab with the pane's logo. A tap
//  brings one back; its menu closes it or moves the row, and a drag carries
//  the row to another corner.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

final class FloatingTaskbarView: UIView {

    struct Item: Equatable {
        let id: String
        let title: String
        let mark: BrandMark?
    }

    static let margin: CGFloat = 10
    private static let spacing: CGFloat = 6
    private static let capsuleHeight: CGFloat = 30
    private static let maxCapsuleWidth: CGFloat = 220

    var onRestore: ((String) -> Void)?
    var onRestoreAll: (() -> Void)?
    var onClose: ((String) -> Void)?
    /// The tab bar's look, which the chips wear.
    var look = FloatingPaneTheme.fallback {
        didSet {
            guard oldValue != look else { return }
            for item in items { if let capsule = capsules[item.id] { style(capsule, as: item) } }
        }
    }

    private(set) var items: [Item] = []
    private var capsules: [String: UIButton] = [:]
    private var order: [String] = []
    private var dragStart: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragRow(_:)))
        drag.maximumNumberOfTouches = 1
        addGestureRecognizer(drag)
        accessibilityLabel = String(localized: "Minimized Floating Panes", comment: "Rex: the row of minimized floating panes")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static var corner: FloatingTaskbarCorner {
        SettingsStore.shared.value(Settings.Multiplexer.rexMinimizedCorner)
    }

    /// Shows `items` in the chosen corner of `area`.
    func place(_ items: [Item], in area: CGRect) {
        if items != self.items { update(items) }
        guard dragStart == nil else { return }
        let size = layoutCapsules(maxWidth: max(0, area.width - Self.margin * 2))
        frame = Self.frame(of: size, in: area, corner: Self.corner)
    }

    private func update(_ items: [Item]) {
        self.items = items
        let live = Set(items.map(\.id))
        for (id, capsule) in capsules where !live.contains(id) {
            capsule.removeFromSuperview()
            capsules.removeValue(forKey: id)
        }
        for item in items {
            style(capsules[item.id] ?? makeCapsule(id: item.id), as: item)
        }
        order = items.map(\.id)
    }

    private func makeCapsule(id: String) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.imagePadding = 6
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 12)
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13, weight: .medium)
            return attributes
        }
        let capsule = UIButton(configuration: configuration)
        capsule.layer.shadowColor = UIColor.black.cgColor
        capsule.layer.shadowOpacity = 0.25
        capsule.layer.shadowRadius = 6
        capsule.layer.shadowOffset = CGSize(width: 0, height: 2)
        capsule.addAction(UIAction { [weak self] _ in self?.onRestore?(id) }, for: .primaryActionTriggered)
        // Built when it opens, so the list and the corner are current.
        capsule.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.menuElements(for: id) ?? [])
        }])
        capsule.showsMenuAsPrimaryAction = false
        capsule.isContextMenuInteractionEnabled = true
        capsules[id] = capsule
        addSubview(capsule)
        return capsule
    }

    /// The selected tab's fill and title, in the tab style's shape.
    private func style(_ capsule: UIButton, as item: Item) {
        let theme = look.theme
        let ink = theme.improveContrast ? ThemeContrast.ink(theme.tabText, on: theme.selectedBackground) : theme.tabText
        let text = UIColor(ink)
        guard var configuration = capsule.configuration else { return }
        configuration.title = item.title
        configuration.baseForegroundColor = text
        configuration.cornerStyle = look.style.usesStripLayout ? .fixed : .capsule
        configuration.background.cornerRadius = 8
        configuration.background.backgroundColor = UIColor(theme.selectedBackground)
        configuration.background.strokeColor = look.keyline
        configuration.background.strokeWidth = 1 / max(1, traitCollection.displayScale)
        configuration.image = item.mark.flatMap { markImage($0, tint: ink) }
            ?? UIImage(systemName: "macwindow", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        capsule.configuration = configuration
        capsule.accessibilityLabel = String(localized: "Show \(item.title)", comment: "Rex: bring back a minimized floating pane")
    }

    /// The pane's logo drawn as its tab draws it.
    private func markImage(_ mark: BrandMark, tint: Color) -> UIImage? {
        let scheme = ColorScheme(lightSurface: look.theme.selectedBackground.isLight)
        let renderer = ImageRenderer(content: AgentBrandMark(mark: mark, size: 14, tint: tint, surfaceScheme: scheme))
        renderer.scale = max(1, traitCollection.displayScale)
        return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
    }

    /// Where each chip is, in `view`'s coordinates.
    func capsuleFrames(in view: UIView) -> [String: CGRect] {
        capsules.mapValues { convert($0.frame, to: view) }
    }

    func capsuleFrame(for id: String, in view: UIView) -> CGRect? {
        capsules[id].map { convert($0.frame, to: view) }
    }

    private func menuElements(for id: String) -> [UIMenuElement] {
        var actions: [UIMenuElement] = [
            UIAction(title: String(localized: "Show", comment: "Rex: bring back a minimized floating pane"),
                     image: UIImage(systemName: "macwindow")) { [weak self] _ in self?.onRestore?(id) },
        ]
        if items.count > 1 {
            actions.append(UIAction(
                title: String(localized: "Show All", comment: "Rex: bring back every minimized floating pane"),
                image: UIImage(systemName: "macwindow.on.rectangle")) { [weak self] _ in self?.onRestoreAll?() })
        }
        let current = Self.corner
        let corners = FloatingTaskbarCorner.allCases.map { corner in
            UIAction(title: corner.displayName, state: corner == current ? .on : .off) { _ in
                SettingsStore.shared.set(Settings.Multiplexer.rexMinimizedCorner, corner)
            }
        }
        actions.append(UIMenu(
            title: String(localized: "Move Minimized Panes To", comment: "Rex: pick the corner for minimized floating panes"),
            image: UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right"), children: corners))
        actions.append(UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Close", comment: "Rex: close a minimized floating pane"),
                     image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in self?.onClose?(id) },
        ]))
        UIMenu.showContextMenuImages(in: actions)
        return actions
    }

    /// Wraps the capsules into rows no wider than `maxWidth`, aligned to the
    /// corner's side, and returns the row block's size.
    private func layoutCapsules(maxWidth: CGFloat) -> CGSize {
        let leading = Self.corner.isLeading
        var rows: [[(UIButton, CGFloat)]] = [[]]
        var rowWidth: CGFloat = 0
        for id in order {
            guard let capsule = capsules[id] else { continue }
            let fitting = capsule.sizeThatFits(CGSize(width: Self.maxCapsuleWidth, height: Self.capsuleHeight))
            let width = min(max(fitting.width, Self.capsuleHeight), Self.maxCapsuleWidth, maxWidth)
            let needed = rows[rows.count - 1].isEmpty ? width : rowWidth + Self.spacing + width
            if needed > maxWidth, !rows[rows.count - 1].isEmpty {
                rows.append([(capsule, width)])
                rowWidth = width
            } else {
                rows[rows.count - 1].append((capsule, width))
                rowWidth = needed
            }
        }
        let widths = rows.map { row in row.reduce(0) { $0 + $1.1 } + Self.spacing * CGFloat(max(row.count - 1, 0)) }
        let total = CGSize(
            width: widths.max() ?? 0,
            height: CGFloat(rows.count) * Self.capsuleHeight + CGFloat(max(rows.count - 1, 0)) * Self.spacing)
        for (index, row) in rows.enumerated() {
            var x = leading ? 0 : total.width - widths[index]
            let y = CGFloat(index) * (Self.capsuleHeight + Self.spacing)
            for (capsule, width) in row {
                capsule.frame = CGRect(x: x, y: y, width: width, height: Self.capsuleHeight)
                x += width + Self.spacing
            }
        }
        return total
    }

    private static func frame(of size: CGSize, in area: CGRect, corner: FloatingTaskbarCorner) -> CGRect {
        let x = corner.isLeading ? area.minX + margin : area.maxX - margin - size.width
        let y = corner.isTop ? area.minY + margin : area.maxY - margin - size.height
        return CGRect(origin: CGPoint(x: x, y: y), size: size).integral
    }

    /// Only the capsules take touches; the gaps between them pass through.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { !$0.isHidden && $0.frame.insetBy(dx: -2, dy: -2).contains(point) }
    }

    // MARK: - Moving to another corner

    @objc private func dragRow(_ recognizer: UIPanGestureRecognizer) {
        guard let area = superview.map({ $0.bounds.inset(by: $0.safeAreaInsets) }) else { return }
        switch recognizer.state {
        case .began:
            dragStart = center
        case .changed:
            guard let start = dragStart else { return }
            let translation = recognizer.translation(in: superview)
            center = CGPoint(x: start.x + translation.x, y: start.y + translation.y)
        case .ended:
            dragStart = nil
            let corner: FloatingTaskbarCorner = switch (center.y < area.midY, center.x < area.midX) {
            case (true, true): .topLeading
            case (true, false): .topTrailing
            case (false, true): .bottomLeading
            case (false, false): .bottomTrailing
            }
            if corner != Self.corner { SettingsStore.shared.set(Settings.Multiplexer.rexMinimizedCorner, corner) }
            let size = layoutCapsules(maxWidth: max(0, area.width - Self.margin * 2))
            let target = Self.frame(of: size, in: area, corner: corner)
            UIView.animate(springDuration: 0.35, bounce: 0.15) { self.frame = target }
        default:
            dragStart = nil
            superview?.superview?.setNeedsLayout()
        }
    }
}
