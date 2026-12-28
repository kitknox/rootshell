//
//  PaneImageStackView.swift
//  rootshell
//
//  The newest image a pane's program showed, in the pane's corner for a few
//  seconds. Tap for the gallery, swipe to put it away.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

struct PaneImageStackView: View {
    enum Content {
        case image(UIImage, id: UUID, name: String, count: Int)
        case note(String)
    }

    let content: Content
    let side: CGFloat
    let onOpen: () -> Void
    let onDismiss: () -> Void
    let onHover: (Bool) -> Void

    @State private var offset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch content {
        case .image(let image, let id, let name, let count):
            stack(image, id: id, count: count)
                .offset(offset)
                .opacity(1 - min(0.7, Double(max(abs(offset.width), -offset.height)) / 160))
                // A short swipe also passes for a tap unless it is ruled out first.
                .gesture(swipe.exclusively(before: TapGesture().onEnded(onOpen)))
                .onHover(perform: onHover)
                .accessibilityElement()
                .accessibilityAddTraits([.isButton, .isImage])
                .accessibilityLabel(Text("Image \(name)", comment: "Accessibility label of an image preview; argument is a file name"))
                .accessibilityValue(count > 1 ? Text("\(count) images", comment: "Accessibility value: images in a pane's history") : Text(verbatim: ""))
                .accessibilityHint(Text("Opens the image gallery", comment: "Accessibility hint of an image preview"))
                .accessibilityAction(.default, onOpen)
                .accessibilityAction(.escape, onDismiss)
        case .note(let text):
            Text(text)
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .floatingHUDPanelBackground(cornerRadius: 18)
                .padding(6)
                .onTapGesture(perform: onDismiss)
        }
    }

    private func stack(_ image: UIImage, id: UUID, count: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            if count > 2 { card(shape).rotationEffect(.degrees(7)).opacity(0.55) }
            if count > 1 { card(shape).rotationEffect(.degrees(-5)).opacity(0.8) }
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                // Transparent images need something behind them.
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .id(id)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
        }
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .overlay(alignment: .bottomTrailing) {
            if count > 1 {
                Text(count, format: .number)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(5)
            }
        }
        .animation(.snappy(duration: 0.25), value: id)
        .padding(10)
        .contentShape(Rectangle())
    }

    private func card(_ shape: RoundedRectangle) -> some View {
        shape.fill(Color(uiColor: .tertiarySystemBackground))
            .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .frame(width: side, height: side)
    }

    /// Up or right, toward the corner's edges.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { offset = CGSize(width: max(0, $0.translation.width), height: min(0, $0.translation.height)) }
            .onEnded { value in
                if value.predictedEndTranslation.width > 60 || value.predictedEndTranslation.height < -50 {
                    onDismiss()
                } else {
                    withAnimation(.snappy(duration: 0.2)) { offset = .zero }
                }
            }
    }
}

/// Holds the stack in a pane. A plain content view, not a hosting controller:
/// removing a hosted child leaves the status bar in the system's colors.
final class PaneImageStackHostView: UIView {
    static let lifetime: TimeInterval = 8
    static let noteLifetime: TimeInterval = 2.5

    var onOpen: (() -> Void)?
    var onExpired: (() -> Void)?
    /// The pointer left, so its time starts over.
    var onExtended: ((Date) -> Void)?
    private var expiry: Task<Void, Never>?
    private var content: PaneImageStackView.Content?
    private var contentView: (UIView & UIContentView)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        alpha = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(_ content: PaneImageStackView.Content, side: CGFloat, until end: Date) {
        self.content = content
        let configuration = UIHostingConfiguration {
            PaneImageStackView(
                content: content, side: side,
                onOpen: { [weak self] in self?.onOpen?() },
                onDismiss: { [weak self] in self?.onExpired?() },
                onHover: { [weak self] in self?.hover($0) })
        }.margins(.all, 0)
        if let contentView {
            contentView.configuration = configuration
        } else {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            contentView = view
        }
        isHidden = false
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.alpha = 1 }
        expire(at: end)
    }

    func dismiss() {
        expiry?.cancel()
        guard content != nil else { return }
        content = nil
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.alpha = 0
        } completion: { _ in
            // Shown again meanwhile, it stays.
            guard self.content == nil else { return }
            self.isHidden = true
            self.contentView?.removeFromSuperview()
            self.contentView = nil
        }
    }

    private func hover(_ inside: Bool) {
        guard content != nil else { return }
        let end: Date = inside ? .distantFuture : .now.addingTimeInterval(Self.lifetime)
        onExtended?(end)
        expire(at: end)
    }

    private func expire(at end: Date) {
        expiry?.cancel()
        guard end != .distantFuture else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.onExpired?()
        }
    }
}
