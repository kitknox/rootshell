import RootshellEffects
import SwiftUI
import UIKit

struct PaneFocusEffectSettingsView: View {
    @Setting(Settings.Shaders.paneFocusEffect) private var effect
    @Setting(Settings.Shaders.paneFocusMoment) private var moment
    @Setting(Settings.Shaders.paneFocusStrength) private var strength
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            Section {
                PaneFocusPreview(effect: reduceMotion ? .off : effect, moment: moment, strength: strength)
                    .aspectRatio(2.1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                    .themedRow()
            } footer: {
                if reduceMotion {
                    Text("Pane focus effects are paused while Reduce Motion is on.")
                } else {
                    Text("Tap a pane to move the focus.")
                }
            }

            Section {
                Picker(selection: $moment) {
                    ForEach(PaneFocusMoment.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Play On").settingRow(Settings.Shaders.paneFocusMoment)
                }
                .themedRow()

                Picker(selection: $strength) {
                    ForEach(PaneFocusStrength.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Strength").settingRow(Settings.Shaders.paneFocusStrength)
                }
                .themedRow()
            }
            .disabled(effect == .off)

            Section {
                Picker("Pane Focus Effects", selection: $effect) {
                    ForEach(PaneFocusEffect.allCases, id: \.self) { choice in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title)
                            if !choice.summary.isEmpty {
                                Text(choice.summary)
                                    .font(.caption)
                                    .themedForeground(.secondary)
                            }
                        }
                        .tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .themedRow()
            } footer: {
                Text("Plays when the focus moves between split or floating panes. Colors follow the Split Focus Border.")
            }
        }
        .themedList()
        .navigationTitle("Pane Focus Effects")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Preview

/// Two sample panes that run the real effect on the current theme.
private struct PaneFocusPreview: UIViewRepresentable {
    let effect: PaneFocusEffect
    let moment: PaneFocusMoment
    let strength: PaneFocusStrength

    func makeUIView(context: Context) -> PaneFocusPreviewView { PaneFocusPreviewView() }

    func updateUIView(_ view: PaneFocusPreviewView, context: Context) {
        view.colors = ThemeManager.shared.currentThemeInfo?.colors ?? .default
        view.show(effect: effect, moment: moment, strength: strength)
    }

    static func dismantleUIView(_ view: PaneFocusPreviewView, coordinator: ()) { view.stop() }
}

private final class PaneFocusPreviewView: UIView {
    var colors = ThemeManager.ThemeInfo.ThemeColors.default {
        didSet {
            guard colors != oldValue else { return }
            renderedSize = .zero
            setNeedsLayout()
        }
    }

    private static let gap: CGFloat = 8
    private static let cornerRadius: CGFloat = 10

    private let panes = [SamplePane(), SamplePane()]
    private let pictures = [CALayer(), CALayer()]
    private let stage = PaneFocusStage(drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic })
    private var focusedIndex = 0
    private var shown: (effect: PaneFocusEffect, moment: PaneFocusMoment, strength: PaneFocusStrength)?
    private var renderedSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for (index, pane) in panes.enumerated() {
            pane.clipsToBounds = true
            pane.layer.cornerRadius = Self.cornerRadius
            pane.layer.cornerCurve = .continuous
            pane.layer.addSublayer(pictures[index])
            pane.accessibilityLabel = String(localized: "Sample pane \(index + 1)")
            pane.isAccessibilityElement = true
            pane.addAction(UIAction { [weak self, weak pane] _ in self?.focus(index, touch: pane?.touch) }, for: .touchUpInside)
            addSubview(pane)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stop() { stage.stop() }

    /// A changed choice shows itself at once.
    func show(effect: PaneFocusEffect, moment: PaneFocusMoment, strength: PaneFocusStrength) {
        let isFirst = shown == nil
        let changed = shown.map { $0 != (effect, moment, strength) } ?? true
        shown = (effect, moment, strength)
        guard changed else { return }
        PaneFocusStage.warm(effect)
        if !isFirst, effect != .off { focus(1 - focusedIndex, touch: nil) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = bounds.insetBy(dx: Self.gap, dy: Self.gap)
        let width = ((inset.width - Self.gap) / 2).rounded(.down)
        guard width > 0, inset.height > 0 else { return }
        for (index, pane) in panes.enumerated() {
            pane.frame = CGRect(x: inset.minX + CGFloat(index) * (width + Self.gap), y: inset.minY, width: width, height: inset.height)
        }
        render()
        applyFocus()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        renderedSize = .zero
        setNeedsLayout()
    }

    private func render() {
        let size = panes[0].bounds.size, scale = traitCollection.displayScale
        guard size != renderedSize, scale > 0 else { return }
        renderedSize = size
        stage.stop()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, picture) in pictures.enumerated() {
            let renderer = ImageRenderer(content: PaneFocusSample(colors: colors, second: index == 1)
                .frame(width: size.width, height: size.height))
            renderer.scale = scale
            renderer.isOpaque = true
            picture.contents = renderer.cgImage
            picture.contentsScale = scale
            picture.contentsGravity = .topLeft
            picture.frame = CGRect(origin: .zero, size: size)
        }
        let paper = Color(uiColor: background)
        backgroundColor = UIColor(paper.blended(toward: paper.isLight ? .black : .white, amount: 0.08))
    }

    private var background: UIColor { UIColor(hex: colors.background) ?? .black }

    private func focus(_ index: Int, touch: CGPoint?) {
        guard index != focusedIndex, let shown else { return }
        let from = pane(focusedIndex), to = pane(index)
        focusedIndex = index
        let plays = !from.frame.isEmpty && stage.play(
            shown.effect, moment: shown.moment, strength: shown.strength,
            change: PaneFocusChange(from: from, to: to, touch: touch.map { panes[index].convert($0, to: self) }, tint: tint),
            in: self, maximumFrameRate: PowerManager.shared.momentaryEffectFrameRate)
        guard plays else { return applyFocus() }
        UIView.animate(withDuration: 0.28, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.applyFocus() }
    }

    private var tint: UIColor { SplitTreeHostingView.focusBorderColor(accent: tintColor) }

    private func pane(_ index: Int) -> PaneFocusPane {
        PaneFocusPane(frame: panes[index].frame, cornerRadius: Self.cornerRadius, background: background, picture: pictures[index])
    }

    private func applyFocus() {
        let dims = SettingsStore.shared.value(Settings.Window.dimInactivePanes)
        for (index, pane) in panes.enumerated() {
            let isFocused = index == focusedIndex
            pane.alpha = isFocused || !dims ? 1 : SplitTreeHostingView.inactiveTerminalOpacity
            pane.layer.borderWidth = isFocused ? 1.5 : 0
            pane.layer.borderColor = tint.withAlphaComponent(0.7).resolvedColor(with: traitCollection).cgColor
            pane.accessibilityTraits = isFocused ? [.button, .selected] : .button
        }
    }
}

/// Remembers where its touch landed, for effects that start under the finger.
private final class SamplePane: UIControl {
    private(set) var touch: CGPoint?

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        self.touch = touch.location(in: self)
        return super.beginTracking(touch, with: event)
    }
}

/// A few lines of terminal in the current theme.
private struct PaneFocusSample: View {
    let colors: ThemeManager.ThemeInfo.ThemeColors
    let second: Bool

    private var background: Color { Color(hex: colors.background) ?? .black }

    private func ink(_ index: Int?) -> Color {
        let foreground = Color(hex: colors.foreground) ?? .white
        let color = index.flatMap { colors.palette.indices.contains($0) ? Color(hex: colors.palette[$0]) : nil }
        return ThemeContrast.ink(color ?? foreground, on: background)
    }

    /// Text and its palette index, nil for the foreground.
    private var lines: [[(String, Int?)]] {
        second
            ? [[("~/dev ", 4), ("$ ", 5), ("make test", nil)],
               [("PASS ", 2), ("parser", nil)],
               [("PASS ", 2), ("renderer", nil)],
               [("WARN ", 3), ("slow: sync 1.2s", nil)],
               [("PASS ", 2), ("focus", nil)],
               [("42 passed", 2), (" in 3.1s", nil)],
               [("~/dev ", 4), ("$ ", 5)]]
            : [[("~/dev ", 4), ("$ ", 5), ("git log", nil)],
               [("a41f09 ", 3), ("Fix the parser", nil)],
               [("77c0de ", 3), ("Add pane focus", nil)],
               [("1b9e2d ", 3), ("Tidy the docs", nil)],
               [("~/dev ", 4), ("$ ", 5), ("ls", nil)],
               [("Sources  Tests", 6)],
               [("~/dev ", 4), ("$ ", 5)]]
    }

    var body: some View {
        GeometryReader { geometry in
            let size = max(6, min(geometry.size.width / 14.8, geometry.size.height / 11.5))
            VStack(alignment: .leading, spacing: size * 0.34) {
                ForEach(lines.indices, id: \.self) { index in
                    lines[index].reduce(Text(verbatim: "")) { line, part in
                        Text("\(line)\(Text(verbatim: part.0).foregroundStyle(ink(part.1)))")
                    }
                    .lineLimit(1)
                }
            }
            .font(.system(size: size, design: .monospaced))
            .fixedSize()
            .padding(size * 0.9)
        }
        .background(background)
        .clipped()
    }
}
