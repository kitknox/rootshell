//
//  ColorCubeCard.swift
//  rootshell
//
//  The live header of Settings → Colors. Drag to turn the cube, tap a color to
//  see its text with and without Improve Text Contrast, or open the cube into a
//  chart and slide over it.
//

import SwiftUI
import UIKit

struct ColorCubeCard: View {
    let look: ColorCubeLook
    let theme: ThemeManager.ThemeInfo?
    /// The original colors are being held up against the adjusted ones.
    let isComparing: Bool
    /// Shrinks through this range as the list under it scrolls. Read here, so the page itself stays still.
    let height: ClosedRange<CGFloat>
    let fold: ThemeRoomFold

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var stage: ColorCubeStage
    @State private var width: CGFloat = 0
    @State private var isVisible = false
    @State private var backdrop: ColorCubeBackdrop?
    @State private var dragged = CGPoint.zero

    init(look: ColorCubeLook, theme: ThemeManager.ThemeInfo?, isComparing: Bool, height: ClosedRange<CGFloat>, fold: ThemeRoomFold) {
        self.look = look
        self.theme = theme
        self.isComparing = isComparing
        self.height = height
        self.fold = fold
        _stage = State(initialValue: ColorCubeStage(look))
    }

    private var size: CGSize { CGSize(width: width, height: height.upperBound + (height.lowerBound - height.upperBound) * fold.collapse) }

    var body: some View {
        card
            .sensoryFeedback(.selection, trigger: stage.chosen) { _, new in new != nil }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .onChange(of: reduceMotion, initial: true) { _, value in stage.reduceMotion = value }
            .onChange(of: look) { _, look in stage.show(look, at: now, quickly: isComparing) }
            .task(id: theme.map(ObjectIdentifier.init)) { await prepare() }
            .task(id: stage.movingUntil) {
                // The timeline stops once everything has arrived.
                let remaining = stage.movingUntil - now
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining + 0.05)) }
                if !Task.isCancelled { stage.settle() }
            }
    }

    private var card: some View {
        let size = size
        return view(size: size)
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard !stage.isOpen else { return }
                let index = scene(size: size, at: now).index(at: point)
                stage.choose(index == stage.chosen ? nil : index, at: now)
            }
            .onCubeTurn(isEnabled: !stage.isOpen, isOnCube: { scene(size: size, at: now).isNearCube($0) }, action: turn)
            .overlay(alignment: .topLeading) { if stage.isOpen { chartPad(size: size) } }
            .accessibilityElement()
            .accessibilityLabel(Text("256 Colors"))
            .accessibilityValue(stage.chosen.map { Text(spoken($0)) } ?? Text("No color selected"))
            .accessibilityHint(Text("Swipe up or down to go through the colors."))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                stage.choose(stage.chosen.map { ($0 + step + 256) % 256 } ?? 16, at: now)
            }
            .overlay(alignment: .bottom) { controls }
    }

    private func view(size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        // The picture lies over the card and never sizes it, or a card could not get narrower again.
        return look.palette.background.mix(.black, look.palette.isLight ? 0.06 : 0.3).color()
        .overlay {
            if let backdrop, width > 1 {
                picture(backdrop, size: size)
                    // A new room fades in over the old. Under Reduce Motion the chart does the same over the cube.
                    .id([backdrop.id.hashValue, reduceMotion && stage.isOpen ? 1 : 0])
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: size.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
    }

    private var now: TimeInterval { Date.timeIntervalSinceReferenceDate }

    private func prepare() async {
        // Lets the push start before the room is painted.
        if backdrop == nil { try? await Task.sleep(for: .milliseconds(30)) }
        guard !Task.isCancelled, let next = await ColorCubeBackdrop.make(theme), !Task.isCancelled else { return }
        guard backdrop == nil else {
            withAnimation(.easeInOut(duration: 0.4)) { backdrop = next }
            return
        }
        // The first visit after an install has to build the shader, so the scene fades in once it can draw.
        let sample = CGSize(width: 360, height: 296)
        try? await ColorCubeScene(size: sample, wood: next.wood, frame: stage.frame(at: now))
            .shader(displayScale: displayScale, art: ColorCubeArtLayout(size: sample)).compile(as: .layerEffect)
        guard !Task.isCancelled else { return }
        stage.enter(at: now)
        withAnimation(.easeOut(duration: 0.3)) { backdrop = next }
    }

    // MARK: Picture

    private func scene(size: CGSize, at time: TimeInterval) -> ColorCubeScene {
        ColorCubeScene(size: size, wood: backdrop?.wood ?? PreviewRGB(0.45, 0.3, 0.2), frame: stage.frame(at: time))
    }

    @ViewBuilder
    private func picture(_ backdrop: ColorCubeBackdrop, size: CGSize) -> some View {
        // A timeline mounted paused can stay blank on macOS 26, so a still is its own view.
        if stage.isMoving, isVisible, scenePhase == .active {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                still(backdrop, scene(size: size, at: timeline.date.timeIntervalSinceReferenceDate))
            }
        } else {
            still(backdrop, scene(size: size, at: now))
        }
    }

    private func still(_ backdrop: ColorCubeBackdrop, _ scene: ColorCubeScene) -> some View {
        let layout = ColorCubeArtLayout(size: scene.size)
        return Canvas { context, _ in
            ColorCubeTerminal(palette: scene.frame.palette, state: scene.frame.terminal)
                .draw(&context, in: layout.terminal)
            context.clip(to: Path(layout.room))
            context.draw(backdrop.room, in: layout.room)
        }
        .frame(width: scene.size.width, height: scene.size.height)
        .layerEffect(scene.shader(displayScale: displayScale, art: layout), maxSampleOffset: scene.size)
    }

    // MARK: Touch

    private func turn(_ phase: UIGestureRecognizer.State, _ point: CGPoint) {
        // A finger's width across the cube is that much of it turned.
        let perPoint = 0.0115 * ColorCubeScene.designSize.width / max(1, min(width, size.height * 1.22))
        switch phase {
        case .began, .changed:
            if phase == .began { dragged = .zero }
            stage.drag(by: SIMD2(point.x - dragged.x, point.y - dragged.y) * perPoint, at: now)
            dragged = point
        case .ended:
            stage.release(velocity: SIMD2(point.x, point.y) * perPoint, at: now)
        case .cancelled:
            stage.release(velocity: .zero, at: now)
        default:
            break
        }
    }

    /// Any touch on the open chart picks a color, so it covers only the chart and the page still scrolls beside it.
    private func chartPad(size: CGSize) -> some View {
        let area = scene(size: size, at: now).chartRect.intersection(CGRect(origin: .zero, size: size))
        return Color.clear
            .frame(width: area.width, height: area.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let point = CGPoint(x: value.location.x + area.minX, y: value.location.y + area.minY)
                if let index = scene(size: size, at: now).index(at: point) { stage.choose(index, at: now) }
            })
            .offset(x: area.minX, y: area.minY)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 8) {
            if let chosen = stage.chosen {
                ColorCubeReadout(index: chosen, palette: look.palette, improves: look.improvesContrast) {
                    stage.choose(nil, at: now)
                }
                .transition(.opacity)
            } else {
                Text(stage.isOpen ? "Slide to compare contrast" : "Drag to turn, tap to compare contrast")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(.regularMaterial, in: Capsule())
                    // It would cover the gray steps once the card is small.
                    .opacity(1 - min(1, Double((height.upperBound - size.height) / 50)))
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            Button {
                if reduceMotion {
                    withAnimation(.easeInOut(duration: 0.3)) { stage.setOpen(!stage.isOpen, at: now) }
                } else {
                    stage.setOpen(!stage.isOpen, at: now)
                }
            } label: {
                Image(systemName: stage.isOpen ? "cube.fill" : "square.grid.3x3.fill")
                    .font(.footnote.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
                    .background(.regularMaterial, in: Circle())
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .accessibilityLabel(stage.isOpen ? Text("Close Chart") : Text("Open as Chart"))
        }
        .padding(.leading, 10)
        .padding([.trailing, .bottom], 4)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.colorScheme, look.palette.isLight && !stage.isOpen ? .light : .dark)
        .animation(.easeOut(duration: 0.2), value: stage.chosen == nil)
    }

    private func spoken(_ index: Int) -> String {
        let color = look.palette.colors[index]
        let background = look.palette.background, ratio = color.contrastText(with: background)
        let improved = TerminalPalette.readable(color, on: background)
        if improved == color {
            return String(localized: "Color \(index), \(color.hex), contrast \(ratio) to 1, easy to read", comment: "VoiceOver: one of the 256 terminal colors, its hex value, and its contrast with the background")
        }
        return String(localized: "Color \(index), \(color.hex), contrast \(ratio) to 1, improved to \(improved.contrastText(with: background)) to 1", comment: "VoiceOver: one of the 256 terminal colors, its hex value, and its contrast with the background before and after Improve Text Contrast")
    }
}

// MARK: - Readout

private extension PreviewRGB {
    func contrastText(with background: PreviewRGB) -> String {
        contrast(with: background).formatted(.number.precision(.fractionLength(1)))
    }
}

/// The chosen color as text, without and with Improve Text Contrast. The one in use is ringed.
private struct ColorCubeReadout: View {
    let index: Int
    let palette: TerminalPalette
    let improves: Bool
    let onClear: () -> Void

    @State private var copied = 0
    @State private var showsCheck = false

    var body: some View {
        let color = palette.colors[index], improved = TerminalPalette.readable(color, on: palette.background)
        MenuWithIcons {
            Button { copy(color.hex) } label: { Label("Copy \(color.hex)", systemImage: "number") }
            Button { copy("\\e[38;5;\(index)m") } label: { Label("Copy Text Escape Code", systemImage: "textformat") }
            Button { copy("\\e[48;5;\(index)m") } label: { Label("Copy Background Escape Code", systemImage: "a.square.fill") }
            Divider()
            Button(action: onClear) { Label("Deselect", systemImage: "xmark") }
        } label: {
            // Large text leaves no room for the name, and the comparison matters more.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { name(color); samples(color, improved) }
                HStack(spacing: 8) { samples(color, improved) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: copied)
        .task(id: copied) {
            guard copied > 0 else { return }
            showsCheck = true
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { showsCheck = false }
        }
        .onChange(of: index) { _, _ in showsCheck = false }
    }

    private func name(_ color: PreviewRGB) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Color \(index)", comment: "One of the 256 terminal colors, by number")
                .font(.footnote.weight(.semibold))
            Group {
                if showsCheck { Text("Copied") } else { Text(verbatim: color.hex).monospaced() }
            }
            .font(.caption)
        }
        .monospacedDigit()
        .padding(.leading, 5)
    }

    @ViewBuilder
    private func samples(_ color: PreviewRGB, _ improved: PreviewRGB) -> some View {
        if improved == color {
            sample(color, label: Text("Easy to read"), isInUse: false)
        } else {
            sample(color, label: Text("Original"), isInUse: !improves)
            sample(improved, label: Text("Improved"), isInUse: improves)
        }
    }

    private func sample(_ ink: PreviewRGB, label: Text, isInUse: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous), background = palette.background
        return VStack(spacing: 0) {
            Text(verbatim: "Abc 123")
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .foregroundStyle(ink.color())
            Text("\(label) \(Text(verbatim: ink.contrastText(with: background)).monospacedDigit())", comment: "A word for how text in a color looks, then its contrast ratio, as in Original 1.7")
                .font(.caption2)
                .foregroundStyle(TerminalPalette.readable(palette.foreground, on: background).color())
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(background.color(), in: shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(isInUse ? 0.9 : 0.15), lineWidth: isInUse ? 2 : 1) }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied += 1
    }
}

// MARK: - Turning

private extension View {
    /// A drag that starts on the cube turns it any way, and so does any drag with a mouse. A finger
    /// beside the cube turns it only sideways, and the rest is left to the sheet. `action` gets how far
    /// the drag has gone, or how fast it was let go.
    func onCubeTurn(isEnabled: Bool, isOnCube: @escaping (CGPoint) -> Bool,
                    action: @escaping (UIGestureRecognizer.State, CGPoint) -> Void) -> some View {
        #if os(visionOS)
        modifier(ColorCubeTurn(isEnabled: isEnabled, isOnCube: isOnCube, action: action))
        #else
        gesture(ColorCubeTurn(isEnabled: isEnabled, isOnCube: isOnCube, action: action))
        #endif
    }
}

#if os(visionOS)
// visionOS has no UIGestureRecognizerRepresentable.
private struct ColorCubeTurn: ViewModifier {
    let isEnabled: Bool
    let isOnCube: (CGPoint) -> Bool
    let action: (UIGestureRecognizer.State, CGPoint) -> Void

    /// Whether the current drag turns the cube; nil between drags.
    @State private var turns: Bool?
    /// Resets even when the drag is cancelled, which never reaches `onEnded`.
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        content
            .gesture(drag, isEnabled: isEnabled)
            .onChange(of: isDragging) { _, isDragging in
                guard !isDragging else { return }
                if turns == true { action(.cancelled, .zero) }
                turns = nil
            }
    }

    private var drag: some Gesture {
        DragGesture()
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { value in
                let moved = value.translation
                let isFirst = turns == nil
                let turnsCube = turns ?? (abs(moved.width) > abs(moved.height) || isOnCube(value.startLocation))
                turns = turnsCube
                if turnsCube { action(isFirst ? .began : .changed, CGPoint(x: moved.width, y: moved.height)) }
            }
            .onEnded { value in
                if turns == true { action(.ended, CGPoint(x: value.velocity.width, y: value.velocity.height)) }
                turns = nil
            }
    }
}
#else
private struct ColorCubeTurn: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let isOnCube: (CGPoint) -> Bool
    let action: (UIGestureRecognizer.State, CGPoint) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var isOnCube: (CGPoint) -> Bool = { _ in false }
        private var isPointer = false

        init(converter: CoordinateSpaceConverter) { self.converter = converter }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            isPointer = touch.type == .indirectPointer
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            // A mouse scrolls the page with its wheel, so every drag of it is for the cube.
            guard let pan = recognizer as? UIPanGestureRecognizer, !isPointer else { return true }
            // `pan.view` is the whole page, so only the converter knows where on the card this is.
            let velocity = pan.velocity(in: pan.view), moved = pan.translation(in: pan.view), at = converter.localLocation
            return abs(velocity.x) > abs(velocity.y) || isOnCube(CGPoint(x: at.x - moved.x, y: at.y - moved.y))
        }

        /// Otherwise pulling the cube down would pull the sheet down with it.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.isOnCube = isOnCube
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = isEnabled
        context.coordinator.isOnCube = isOnCube
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        action(pan.state, pan.state == .ended ? pan.velocity(in: pan.view) : pan.translation(in: pan.view))
    }
}
#endif

// MARK: - Backdrop

/// The theme's room, out of focus, and the wood its furniture is made of.
struct ColorCubeBackdrop {
    let id = UUID()
    let room: Image
    let wood: PreviewRGB

    static func make(_ theme: ThemeManager.ThemeInfo?) async -> ColorCubeBackdrop? {
        try? await ThemeRoomPicture.library.themeRoomLight(.float(2), .float(1), .floatArray([0])).compile(as: .layerEffect)
        guard !Task.isCancelled else { return nil }
        let state = (theme.map { ThemeRoomState($0) } ?? .current).painted()
        let size = CGSize(width: 360, height: 200)
        let renderer = ImageRenderer(content: ThemeRoomPicture(size: size, to: state, time: 3.4, reduceMotion: true)
            .blur(radius: 3.2, opaque: true)
            .frame(width: size.width, height: size.height)
            .clipped()
            .environment(\.displayScale, 2))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        let oak = PreviewRGB(0.72, 0.55, 0.38)
        return ColorCubeBackdrop(room: Image(decorative: image, scale: 2), wood: state.palette.wood.mix(oak, state.palette.isLight ? 0.6 : 0.25))
    }
}
