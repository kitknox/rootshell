//
//  KeyRepeatDeskCard.swift
//  rootshell
//
//  The live desk at the top of Settings → Key Repeat. A scripted hand types
//  for a while; a hardware key or a touch on a drawn key takes over, and the
//  drawn hands press what was pressed with the timing it really got.
//

import SwiftUI
import UIKit

struct KeyRepeatDeskCard: View {
    let bench: KeyRepeatBench
    let timing: KeyRepeatTiming

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.self) private var environment
    @State private var isVisible = false
    /// The scripted hand stops after a while; the scene is expensive to keep moving for nobody.
    @State private var playUntil = Date.distantPast
    /// A tap on the desk swaps the rig for as long as the page is open.
    @State private var rigOverride: KeyRepeatRig?

    private static let playTime: TimeInterval = 14

    var body: some View {
        let theme = ThemeManager.shared.currentThemeInfo
        let palette = palette(theme)
        let rig = rigOverride ?? KeyRepeatRig(themeName: theme?.name ?? "", isLight: palette.isLight)
        let reduceMotion = reduceMotion
        let displayScale = Double(displayScale)
        let still = reduceMotion && !bench.isLive
        let idle = !bench.isLive && Date() > playUntil

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isVisible || scenePhase != .active || still || idle)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let frame = still ? KeyRepeatFrame.still(timing: timing, now: now) : bench.frame(at: now, timing: timing)
            let time = now.truncatingRemainder(dividingBy: 3600)
            Canvas { context, size in
                KeyRepeatArt(size: size, frame: frame, rig: rig, palette: palette, time: time, reduceMotion: reduceMotion).draw(&context)
            }
            .visualEffect { content, proxy in
                content.layerEffect(
                    KeyRepeatScene.shader(ShaderLibrary.keyRepeatDesk, size: proxy.size, frame: frame, rig: rig, palette: palette,
                                          art: KeyRepeatArtLayout(size: proxy.size), time: time, reduceMotion: reduceMotion,
                                          displayScale: displayScale),
                    maxSampleOffset: proxy.size)
            }
        }
        .aspectRatio(KeyRepeatCamera.designWidth / KeyRepeatCamera.designHeight, contentMode: .fit)
        .frame(maxHeight: 340)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            let all = KeyRepeatRig.allCases
            rigOverride = all[((all.firstIndex(of: rig) ?? 0) + 1) % all.count]
            play()
        }
        .overlay { KeyRepeatTouchPad(bench: bench, rig: rig, onTouch: play) }
        .background { KeyRepeatProbe(bench: bench, onPress: play) }
        .accessibilityElement()
        .accessibilityLabel(Text("Key repeat preview"))
        .accessibilityHint(Text("Hold a key on a hardware keyboard to try the current settings."))
        .onAppear {
            isVisible = true
            play()
        }
        .onDisappear {
            isVisible = false
            bench.stop()
        }
        .onChange(of: timing) { _, _ in play() }
        .task(id: playUntil) {
            // Wakes the view when play time runs out, so the timeline pauses.
            let remaining = playUntil.timeIntervalSinceNow
            guard remaining > 0 else { return }
            try? await Task.sleep(for: .seconds(remaining + 0.05))
            if !Task.isCancelled { playUntil = .distantPast }
        }
    }

    private func play() {
        playUntil = Date().addingTimeInterval(Self.playTime)
    }

    private func palette(_ theme: ThemeManager.ThemeInfo?) -> KeyRepeatPalette {
        func hex(_ value: String?, _ fallback: PreviewRGB) -> PreviewRGB { value.flatMap(PreviewRGB.init(hex:)) ?? fallback }
        let fallback = [PreviewRGB(0.27, 0.28, 0.35), PreviewRGB(0.95, 0.55, 0.66), PreviewRGB(0.65, 0.89, 0.63), PreviewRGB(0.98, 0.89, 0.69),
                        PreviewRGB(0.54, 0.71, 0.98), PreviewRGB(0.96, 0.76, 0.91), PreviewRGB(0.58, 0.89, 0.84), PreviewRGB(0.73, 0.76, 0.87)]
        let colors = theme?.colors
        let ansi = (0..<8).map { index in
            hex(colors.flatMap { index < $0.palette.count ? $0.palette[index] : nil }, fallback[index])
        }
        let foreground = hex(colors?.foreground, PreviewRGB(0.8, 0.84, 0.96))
        let accent = (sheetThemeColors?.accentColor ?? Color.accentColor).resolve(in: environment)
        return KeyRepeatPalette(background: hex(colors?.background, PreviewRGB(0.12, 0.12, 0.18)), foreground: foreground,
                                cursor: hex(colors?.cursor, foreground), ansi: ansi, accent: PreviewRGB(accent))
    }
}

extension KeyRepeatRig {
    /// The desk that goes with a theme, as its room does.
    init(themeName: String, isLight: Bool) {
        let room = ThemeRoom(name: themeName, isLight: isLight)
        if room.center == .retroDesk {
            self = .retro
            return
        }
        switch room.style {
        case .apartment, .adobe: self = .custom
        case .arcade, .station: self = .gamer
        case .loft: self = .lowProfile
        case .cafe, .garden, .seaside: self = .laptop
        case .lodge, .castle, .machineRoom: self = .retro
        }
    }
}

// MARK: - Touch

/// Touches on the drawn keys. Sized to the board alone, so the rest of the card still scrolls the page.
private struct KeyRepeatTouchPad: View {
    let bench: KeyRepeatBench
    let rig: KeyRepeatRig
    let onTouch: () -> Void

    @State private var pressed: Int?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Color.clear
                .contentShape(board(size: size))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            // A finger that slides to another key presses that one instead.
                            let key = KeyRepeatScene.key(at: value.location, size: size, rig: rig)
                            guard key != pressed else { return }
                            if pressed != nil { bench.touchUp() }
                            pressed = key
                            if let key {
                                bench.touchDown(key: key)
                                onTouch()
                            }
                        }
                        .onEnded { _ in
                            if pressed != nil { bench.touchUp() }
                            pressed = nil
                        }
                )
        }
    }

    private func board(size: CGSize) -> Path {
        let camera = KeyRepeatCamera(size: size, rig: rig)
        let board = KeyRepeatBoard(rig: rig)
        let corners = [(0.0, 0.0), (KeyRepeatKeyboard.columns, 0.0), (KeyRepeatKeyboard.columns, 5.0), (0.0, 5.0)]
        var path = Path()
        for (index, corner) in corners.enumerated() {
            let point = camera.project(KeyRepeatPoint(corner.0, board.capTopY(z: corner.1, travel: 0), corner.1))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Hardware keys

/// Takes hardware key presses while the page is open, and repeats them the way the terminal does.
private struct KeyRepeatProbe: UIViewRepresentable {
    let bench: KeyRepeatBench
    let onPress: () -> Void

    func makeUIView(context: Context) -> KeyRepeatProbeView {
        let view = KeyRepeatProbeView()
        view.bench = bench
        view.onPress = onPress
        return view
    }

    func updateUIView(_ view: KeyRepeatProbeView, context: Context) {
        view.bench = bench
        view.onPress = onPress
    }

    static func dismantleUIView(_ view: KeyRepeatProbeView, coordinator: ()) {
        view.release()
    }
}

final class KeyRepeatProbeView: UIView {
    var bench: KeyRepeatBench?
    var onPress: (() -> Void)?
    /// The terminal's own repeat owner, so what the desk shows is what the terminal does.
    private let repeater = TerminalKeyRepeatManager(timing: { .hardware })
    private var down: [ObjectIdentifier: Int] = [:]

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        // After the push settles; a responder taken mid-transition is taken back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.window != nil else { return }
            self.becomeFirstResponder()
        }
    }

    func release() {
        repeater.stop()
        for key in down.values { bench?.hardwareUp(key: key) }
        down.removeAll()
        resignFirstResponder()
    }

    /// The drawn key for a press, or nil for ones that belong to the app: shortcuts, Escape, Tab.
    private func drawnKey(_ press: UIPress) -> Int? {
        guard let key = press.key else { return nil }
        let usage = Int(key.keyCode.rawValue)
        guard usage != 41, usage != 43 else { return nil }
        let isModifier = (224...231).contains(usage)
        if !isModifier, !key.modifierFlags.isDisjoint(with: [.command, .control]) { return nil }
        return KeyRepeatKeyboard.index(usage: usage)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var passed = Set<UIPress>()
        for press in presses {
            guard let bench, let key = drawnKey(press) else {
                passed.insert(press)
                continue
            }
            down[ObjectIdentifier(press)] = key
            onPress?()
            bench.hardwareDown(key: key)
            guard KeyRepeatKeyboard.keys[key].repeats else { continue }
            repeater.begin(press)
            repeater.start(for: press) { [weak self] in
                self?.bench?.hardwareRepeat(key: key)
            }
        }
        if !passed.isEmpty { super.pressesBegan(passed, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passed = finish(presses)
        if !passed.isEmpty { super.pressesEnded(passed, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passed = finish(presses)
        if !passed.isEmpty { super.pressesCancelled(passed, with: event) }
    }

    /// Ends the presses this view took, and returns the ones it never did.
    private func finish(_ presses: Set<UIPress>) -> Set<UIPress> {
        var passed = Set<UIPress>()
        for press in presses {
            guard let key = down.removeValue(forKey: ObjectIdentifier(press)) else {
                passed.insert(press)
                continue
            }
            repeater.stopIfMatches(press)
            bench?.hardwareUp(key: key)
        }
        return passed
    }
}
