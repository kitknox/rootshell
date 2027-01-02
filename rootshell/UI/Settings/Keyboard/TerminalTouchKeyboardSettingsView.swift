#if !os(visionOS) && !targetEnvironment(macCatalyst)
import SwiftUI

struct TerminalTouchKeyboardSettingsView: View {
    @Setting(Settings.Keyboard.touchEnabled) private var touchEnabled
    @Setting(Settings.Keyboard.touchStyle) private var keyboardStyle
    @Setting(Settings.Keyboard.touchLayout) private var keyboardLayout
    @Setting(Settings.Keyboard.touchLayouts) private var keyboardLayouts
    @Setting(Settings.Keyboard.touchThemeAware) private var themeAware
    @Setting(Settings.Keyboard.touchPhosphorColor) private var phosphorColor
    @Setting(Settings.Keyboard.touchNeonBrightness) private var neonBrightness
    @Setting(Settings.Keyboard.touchHaptics) private var hapticsEnabled
    @Setting(Settings.Keyboard.touchHapticStrength) private var hapticStrength
    @State private var hapticSample = TerminalTouchHaptics(strength: .light)
    @Setting(Settings.Keyboard.touchHeight) private var keyboardHeight
    @Setting(Settings.Keyboard.touchHeightDuoFront) private var frontKeyboardHeight
    @Setting(Settings.Keyboard.touchWidthDuoFront) private var frontKeyboardWidth
    @Environment(\.duoLayout) private var duoLayout
    @Setting(Settings.Keyboard.touchFloatingGlassStyle) private var floatingGlassStyle
    @Setting(Settings.Keyboard.touchFloatingGlassTintOpacity) private var floatingGlassTintOpacity
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sample = ""
    @State private var previewHeight: CGFloat = 280
    @State private var previewFloating = false
    private var layoutsWithoutDictionary: [Model.Layout] {
        enabledLayouts.filter(\.predictionDictionaryMissing)
    }
    /// Counts returns to the app: a dictionary can arrive while it is away.
    @State private var activations = 0

    private typealias Model = TerminalTouchKeyboardModel

    private var tintOpacity: Binding<Double> {
        Binding(
            get: { Model.floatingGlassTintOpacity(floatingGlassTintOpacity) },
            set: { floatingGlassTintOpacity = $0 }
        )
    }

    private var neonLevel: Binding<Double> {
        Binding(
            get: { Model.neonBrightness(neonBrightness) },
            set: { neonBrightness = $0 }
        )
    }

    /// Choosing a strength plays it.
    private var sampledHapticStrength: Binding<Model.HapticStrength> {
        Binding(
            get: { hapticStrength },
            set: {
                hapticStrength = $0
                hapticSample.strength = $0
                hapticSample.play()
            }
        )
    }

    private var enabledLayouts: [Model.Layout] { keyboardLayout.enabledLayouts(keyboardLayouts) }

    private var frontHeight: Binding<Model.Height> {
        Binding(
            get: { frontKeyboardHeight ?? keyboardHeight },
            set: { frontKeyboardHeight = $0 }
        )
    }

    private var showsDuoHeights: Bool {
        if #available(iOS 27.1, *) { return duoLayout.hasHinge }
        return false
    }

    // An iPadOS feature, not a question of room.
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        List {
            generalSection
            previewSection
            appearanceSection
            layoutSection
            typingSection
            effectSection
            detachedSection
            gesturesSection
        }
        .themedList()
        .navigationTitle("Terminal Keyboard")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: enabledLayouts.map(\.rawValue) + [String(activations)]) {
            for layout in enabledLayouts {
                guard !Task.isCancelled, await layout.loadPredictionDictionaries(retryMissing: true) != nil else { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            activations += 1
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Keyboard.touchEnabled,
                title: "Terminal Keyboard",
                description: "A compact keyboard built for the terminal. Apple’s keyboard stays a tap away for emoji, swipe typing, and other languages."
            )
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchInTextFields,
                title: "Use in Text Fields",
                description: "Type in rootshell’s other fields too. Password and number fields keep Apple’s keyboard."
            )
            .disabled(!touchEnabled)
            .themedRow()
        }
    }

    // MARK: - Try it

    private var previewSection: some View {
        Section {
            Picker("Preview Placement", selection: $previewFloating) {
                Text("Docked").tag(false)
                Text("Detached").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            .themedRow()
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Text("❯").foregroundStyle(.secondary)
                    // Two fixed lines showing the tail, so the keys never move while typing.
                    Text(sample.isEmpty ? "Type a command or prompt…" : sample)
                        .foregroundStyle(sample.isEmpty ? .secondary : .primary)
                        .lineLimit(2, reservesSpace: true)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { sample = "" } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.borderless)
                        .opacity(sample.isEmpty ? 0 : 1)
                        .disabled(sample.isEmpty)
                        .accessibilityLabel("Clear keyboard preview")
                }
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 20)
                TerminalTouchKeyboardPreview(sample: $sample, height: $previewHeight, floating: previewFloating)
                    .frame(height: previewHeight)
                    .frame(maxWidth: previewFloating ? 320 : .infinity)
                    .padding(.horizontal, previewFloating ? 12 : 0)
                    .padding(.bottom, previewFloating ? 12 : 0)
                    .frame(maxWidth: .infinity)
            }
            .listRowInsets(EdgeInsets())
            .themedRow()
        } header: {
            Text("Try It")
        } footer: {
            Text("Nothing you type here is sent to a terminal.")
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Keyboard Style")
                        .settingRow(Settings.Keyboard.touchStyle)
                    Spacer()
                    Text(keyboardStyle.displayName)
                        .foregroundStyle(.secondary)
                }
                KeyboardStyleCarousel(selection: $keyboardStyle)
                    .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.touchStyle.name))
                Text(KeyboardChoice.custom(keyboardStyle).tagline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .themedRow()
            if keyboardStyle == .phosphor {
                Picker(selection: $phosphorColor) {
                    ForEach(Model.PhosphorColor.allCases, id: \.self) { color in
                        Text(color.displayName).tag(color)
                    }
                } label: {
                    Text("Phosphor Color")
                        .settingRow(Settings.Keyboard.touchPhosphorColor)
                }
                .pickerStyle(.menu)
                .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.touchPhosphorColor.name))
                .themedRow()
            }
            if keyboardStyle == .neonGrid {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Neon Brightness")
                            .settingRow(Settings.Keyboard.touchNeonBrightness)
                        Spacer()
                        Text(neonLevel.wrappedValue, format: .wholePercent)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: neonLevel, in: Model.neonBrightnessRange, step: 0.05) {
                        Text("Neon Brightness")
                    }
                }
                .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.touchNeonBrightness.name))
                .themedRow()
            }
            SettingDescribedToggle(
                Settings.Keyboard.touchThemeAware,
                title: "Follow Terminal Theme",
                description: "Match the active terminal’s colors, including tab and window themes."
            )
            .themedRow()
            if keyboardStyle == .steampunk {
                SettingDescribedToggle(
                    Settings.Keyboard.touchSteampunkThemeAwareKeycaps,
                    title: "Theme-Aware Keycaps",
                    description: "Also match the ivory and dark enamel keycaps to the theme."
                )
                .disabled(!themeAware)
                .themedRow()
            }
            SettingDescribedToggle(
                Settings.Keyboard.touchGlassThemeKeys,
                title: "Theme Keys on Glass",
                description: "On the detached keyboard and Glass Bar, color keys from the theme instead of the system keyboard."
            )
            .disabled(!themeAware)
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchGlyphs,
                title: "Key Glyphs",
                description: "Show symbols for Escape, Tab, and modifiers instead of their names."
            )
            .themedRow()
        } header: {
            Text("Appearance")
        } footer: {
            if keyboardStyle.isAnimated {
                Text("Animations pause when idle, with Reduce Motion, or in Low Power Mode.")
            }
        }
    }

    // MARK: - Layout

    private var layoutSection: some View {
        Section {
            // One row for the default layout and the ones the layout key steps
            // through: the screen behind it picks, adds, orders and removes.
            NavigationLink {
                TerminalTouchKeyboardLayoutsView()
                    .settingsCloseItem()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Keyboard Layouts")
                            .settingRow(Settings.Keyboard.touchLayouts)
                        Spacer()
                        Text(keyboardLayout.displayName)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    if enabledLayouts.count > 1 {
                        Text(enabledLayouts.map(\.displayName).formatted(.list(type: .and, width: .narrow)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .themedRow()
            if showsDuoHeights {
                heightPicker("Inner Display Height", key: Settings.Keyboard.touchHeight, selection: $keyboardHeight)
                heightPicker("Front Display Height", key: Settings.Keyboard.touchHeightDuoFront, selection: frontHeight)
                frontWidthPicker
            } else {
                heightPicker("Keyboard Height", key: Settings.Keyboard.touchHeight, selection: $keyboardHeight)
            }
            NavigationLink(value: SettingsSearchDestination.toolbarKeys) {
                DescribedLabel(
                    title: "Customize Toolbar",
                    description: "The keyboard’s top row and its … drawer use your toolbar layout."
                )
            }
            .themedRow()
            NavigationLink(value: SettingsSearchDestination.touchKeys) {
                DescribedLabel(
                    title: "Keyboard Keys",
                    description: "Choose what a flick up, a hold or a two-finger swipe does, and which keys show their symbol in the corner."
                )
            }
            .themedRow()
        } header: {
            Text("Layout")
        } footer: {
            if showsDuoHeights {
                Text("Each display keeps its own height. The front display follows the inner one until you change it.")
            }
        }
    }

    private func heightPicker<V: SettingValue>(
        _ title: LocalizedStringKey, key: SettingKey<V>, selection: Binding<Model.Height>
    ) -> some View {
        sizePicker(title, key: key, selection: selection, choices: Model.Height.allCases,
                   name: \.displayName, summary: selection.wrappedValue.summary)
    }

    private var frontWidthPicker: some View {
        sizePicker("Front Display Width", key: Settings.Keyboard.touchWidthDuoFront, selection: $frontKeyboardWidth,
                   choices: Model.FrontWidth.allCases, name: \.displayName, summary: frontKeyboardWidth.summary)
    }

    private func sizePicker<V: SettingValue, Choice: Hashable>(
        _ title: LocalizedStringKey, key: SettingKey<V>, selection: Binding<Choice>,
        choices: [Choice], name: KeyPath<Choice, String>, summary: String
    ) -> some View {
        // The caption sits outside the picker's label: inside it, a narrow row
        // drops the value onto a line of its own.
        VStack(alignment: .leading, spacing: 0) {
            LabeledContent {
                Picker(title, selection: selection) {
                    ForEach(choices, id: \.self) { choice in
                        Text(choice[keyPath: name]).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            } label: {
                Text(title)
                    .settingRow(key)
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                // The menu button's own height already spaces the two lines.
                .padding(.top, -6)
                .padding(.bottom, 4)
        }
        .disabled(SettingFileLock.isReadOnly(key.name))
        .themedRow()
    }

    // MARK: - Typing

    private var typingSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Keyboard.touchLetterPrediction,
                title: "Letter Prediction",
                description: "Uses recent typing to choose between nearby keys. Turn it off for literal key targeting."
            )
            .disabled(enabledLayouts.allSatisfy(\.predictionDictionaryMissing))
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchSuggestions,
                title: "Suggestions",
                description: "Spelling guesses and completions you tap to apply. Words are never replaced automatically."
            )
            .disabled(!keyboardLayout.usesEnglishTextModels)
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchCharacterPreview,
                title: "Character Preview",
                description: "Show the pressed letter above your finger. Turn it off to only highlight the key."
            )
            .themedRow()
            SettingToggle(Settings.Keyboard.touchHaptics, title: "Haptic Feedback")
                .themedRow()
            if hapticsEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Haptic Strength")
                        .settingRow(Settings.Keyboard.touchHapticStrength)
                    Picker("Haptic Strength", selection: sampledHapticStrength) {
                        ForEach(Model.HapticStrength.allCases, id: \.self) { strength in
                            Text(strength.displayName).tag(strength)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.touchHapticStrength.name))
                .themedRow()
            }
            SettingDescribedToggle(
                Settings.Keyboard.touchClickSound,
                title: "Key Click Sounds",
                description: "Sounds match the keyboard style and are muted in Silent Mode."
            )
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchStatePerTab,
                title: "Separate State per Tab",
                description: "Each tab remembers its own page, drawers, sticky modifiers, and keyboard choice. Panes in a tab share one."
            )
            .themedRow()
        } header: {
            Text("Typing")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !layoutsWithoutDictionary.isEmpty {
                    let names = layoutsWithoutDictionary.map(\.displayName).formatted(.list(type: .and))
                    Text("Letter Prediction has no system dictionary for \(names).")
                }
                if !keyboardLayout.usesEnglishTextModels {
                    Text("Suggestions need an English layout.")
                }
            }
        }
    }

    // MARK: - Background effect

    private var effectSection: some View {
        Section {
            KeyboardBackgroundEffectPicker()
                .themedRow()
        } header: {
            Text("Background Effect")
        } footer: {
            Text("Runs behind the keys, independent of the terminal’s effect. Areas that use the same effect share its settings.")
        }
    }

    // MARK: - Detached keyboard

    private var detachedSection: some View {
        Section {
            if isPad {
                SettingDescribedToggle(
                    Settings.Keyboard.touchSystemFloating,
                    title: "Use System Detached Keyboard",
                    description: "Let the keyboard float beyond the app window. To float or dock it, change placement on Apple’s keyboard, then switch back."
                )
                .themedRow()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Glass Style")
                    .settingRow(Settings.Keyboard.touchFloatingGlassStyle)
                Picker("Glass Style", selection: $floatingGlassStyle) {
                    ForEach(Model.FloatingGlassStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.touchFloatingGlassStyle.name))
            .themedRow()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Tint Strength")
                        .settingRow(Settings.Keyboard.touchFloatingGlassTintOpacity)
                    Spacer()
                    Text(tintOpacity.wrappedValue, format: .wholePercent)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: tintOpacity, in: 0...1, step: 0.05) {
                    Text("Tint Strength")
                }
            }
            .disabled(floatingGlassStyle == .solid || reduceTransparency)
            .themedRow()
            if _floatingGlassStyle.isUserSet || _floatingGlassTintOpacity.isUserSet {
                Button {
                    _floatingGlassStyle.reset()
                    _floatingGlassTintOpacity.reset()
                } label: {
                    Text("Reset to Defaults")
                }
                .themedRow()
            }
        } header: {
            Text("Detached Keyboard")
        } footer: {
            if reduceTransparency {
                Text("Reduce Transparency is on, so the background stays solid.")
            } else {
                Text("Clear shows more of the terminal behind the keyboard. Solid removes transparency.")
            }
        }
    }

    // MARK: - Gestures

    private var gesturesSection: some View {
        Section {
            KeyboardTipRow(
                symbol: "hand.draw", title: "Switch pages",
                detail: DictationSupport.isEnabled
                    ? "Swipe left or right across the keys for Dictation, Symbols, Navigation, and Shortcuts."
                    : "Swipe left or right across the keys for Symbols, Navigation, and Shortcuts."
            )
            .themedRow()
            KeyboardTipRow(
                symbol: "arrow.up", title: "Type symbols",
                detail: "Flick up on a letter, or hold it, for the symbol in its corner. Shift gives the shifted symbol."
            )
            .themedRow()
            KeyboardTipRow(
                symbol: "arrow.up.and.down", title: "Change height",
                detail: "Swipe down across the keys to shrink them. A long swipe up, past two rows, makes them larger."
            )
            .themedRow()
            KeyboardTipRow(
                symbol: "arrow.left.and.right", title: "Move the cursor",
                detail: "Hold Space and drag. Drag faster to move farther."
            )
            .themedRow()
            KeyboardTipRow(
                symbol: "hand.draw.fill", title: "Two-finger swipes",
                detail: "Slide two fingers across the keys to send arrow keys. Keyboard Keys can give each direction its own action."
            )
            .themedRow()
            KeyboardTipRow(
                symbol: "control", title: "Modifiers",
                detail: "Tap for one key, double-tap to lock, or hold while typing."
            )
            .themedRow()
            // With two layouts the layout key takes the place beside 123.
            if enabledLayouts.count > 1 {
                KeyboardTipRow(
                    symbol: "keyboard", title: "Keyboard switch key",
                    detail: "Tap the keyboard key beside Space for Apple’s keyboard. Long-press it to change layout, style, or placement."
                )
                .themedRow()
                KeyboardTipRow(
                    symbol: "globe", title: "Layout key",
                    detail: "Tap the globe key beside 123 for the next layout. Long-press it to choose one."
                )
                .themedRow()
            } else {
                KeyboardTipRow(
                    symbol: "keyboard", title: "Keyboard switch key",
                    detail: "Tap the key beside 123 for Apple’s keyboard. Long-press it to change layout, style, or placement."
                )
                .themedRow()
            }
            if isPad {
                KeyboardTipRow(
                    symbol: "arrow.down.right.and.arrow.up.left", title: "Float or dock",
                    detail: "With Use System Detached Keyboard off, pinch inward to float the keyboard and spread two fingers to dock it. Drag the … handle to move it."
                )
                .themedRow()
                KeyboardTipRow(
                    symbol: "rectangle.split.2x1", title: "Split",
                    detail: "Long-press the keyboard switch key and choose Placement, then Split, for thumb typing at the screen edges."
                )
                .themedRow()
            } else {
                KeyboardTipRow(
                    symbol: "pip", title: "Detach",
                    detail: "Long-press the keyboard switch key and choose Placement, then Detached. Drag the … handle to move it; double-tap the handle to dock."
                )
                .themedRow()
            }
            KeyboardTipRow(
                symbol: "apple.terminal", title: "App shortcuts",
                detail: "On the Shortcuts page, choose Agent, Shell, Vim, Emacs, or Nano. Shortcuts use each app’s standard bindings."
            )
            .themedRow()
            NavigationLink(value: SettingsSearchDestination.gestureHelp) {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "hand.tap")
                    Text("Gesture Help")
                }
            }
            .themedRow()
        } header: {
            Text("Gestures")
        }
    }
}

private extension TerminalTouchKeyboardModel.Style {
    var isAnimated: Bool {
        switch self {
        case .mechanical, .steampunk, .beigeBox, .neonGrid, .circuitBoard: true
        case .flat, .sculpted, .phosphor: false
        }
    }
}

private extension TerminalTouchKeyboardModel.Height {
    var summary: String {
        switch self {
        case .extraLarge:
            String(localized: "Full-size keys, kept above the Home indicator.",
                   comment: "Terminal keyboard height description")
        case .large:
            String(localized: "Full-size keys that reach down into the Home indicator area.",
                   comment: "Terminal keyboard height description")
        case .medium, .small, .extraSmall:
            String(localized: "Shorter keys and toolbar, leaving more room for the terminal.",
                   comment: "Terminal keyboard height description")
        }
    }
}

private extension TerminalTouchKeyboardModel.FrontWidth {
    var summary: String {
        switch self {
        case .full:
            String(localized: "Wider keys that reach the sides of the display.",
                   comment: "Terminal keyboard width description")
        case .narrow:
            String(localized: "Keys keep clear of the sides, as on Apple’s keyboard. Applies in portrait.",
                   comment: "Terminal keyboard width description")
        }
    }
}

/// A title over a caption line, for rows that are not toggles.
private struct DescribedLabel: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct KeyboardTipRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SettingsIcon(systemName: symbol)
            DescribedLabel(title: title, description: detail)
                .padding(.top, 3)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every style as a live miniature, so the choice needs no description.
private struct KeyboardStyleCarousel: View {
    @Binding var selection: TerminalTouchKeyboardModel.Style

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(TerminalTouchKeyboardModel.Style.allCases, id: \.self) { style in
                        KeyboardStyleTile(style: style, isSelected: style == selection) {
                            selection = style
                        }
                        .id(style)
                    }
                }
            }
            .scrollIndicators(.hidden)
            // Tiles slide under the row's insets to the edge of its card.
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, style in
                withAnimation { proxy.scrollTo(style, anchor: .center) }
            }
        }
    }
}

private struct KeyboardStyleTile: View {
    let style: TerminalTouchKeyboardModel.Style
    let isSelected: Bool
    let action: () -> Void
    @State private var keyboardHeight: CGFloat = 280

    /// The keys are laid out at a phone's width, then scaled down to the tile.
    private static let keyboardWidth: CGFloat = 360
    private static let tileWidth: CGFloat = 132

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                thumbnail
                Text(style.displayName)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var thumbnail: some View {
        let scale = Self.tileWidth / Self.keyboardWidth
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return TerminalTouchKeyboardPreview(
            sample: .constant(""), height: $keyboardHeight, floating: false, style: style)
            .frame(width: Self.keyboardWidth, height: keyboardHeight)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: Self.tileWidth, height: keyboardHeight * scale, alignment: .topLeading)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                   lineWidth: isSelected ? 2 : 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct TerminalTouchKeyboardPreview: UIViewRepresentable {
    @Binding var sample: String
    @Binding var height: CGFloat
    var floating: Bool
    var style: TerminalTouchKeyboardModel.Style?
    var onPageChanged: ((TerminalTouchKeyboardModel.ToolPage) -> Void)?

    final class Coordinator: TerminalTouchKeyboardHost {
        var parent: TerminalTouchKeyboardPreview
        var predictionContext = TerminalTouchKeyboardModel.PredictionContext()
        var lastSample = ""
        init(_ parent: TerminalTouchKeyboardPreview) { self.parent = parent }
        var touchKeyboardCanSend: Bool { true }
        var touchKeyboardSuggestionContext: TerminalTouchKeyboardModel.SuggestionContext? { nil }
        var touchKeyboardPredictionContext: TerminalTouchKeyboardModel.PredictionSnapshot? { predictionContext.snapshot }
        func touchKeyboardInsert(_ text: String) {
            parent.sample = String((parent.sample + text).suffix(180))
            lastSample = parent.sample
            predictionContext.append(text)
        }
        func touchKeyboardSend(_ key: String, modifiers: KeyModifiers, shifted: Character?) {
            if key == "\u{7f}", modifiers.isEmpty {
                if !parent.sample.isEmpty { parent.sample.removeLast() }
                lastSample = parent.sample
                predictionContext.backspace()
                return
            }
            if modifiers.isEmpty, key == "\r" { touchKeyboardInsert("\n"); return }
            if modifiers.isEmpty, key == "\t" { touchKeyboardInsert("    "); return }
            let label = ["\u{1b}": "Esc", "\u{1b}[A": "↑", "\u{1b}[B": "↓", "\u{1b}[C": "→", "\u{1b}[D": "←", "\r": "Return", "\t": "Tab"][key] ?? key
            touchKeyboardInsert("⟨" + (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.alt) ? "⌥" : "")
                                + (modifiers.contains(.shift) ? "⇧" : "") + label + "⟩")
            predictionContext.reset()
        }
        func touchKeyboardAccept(_ text: String, context: TerminalTouchKeyboardModel.SuggestionContext) {}
        func touchKeyboardInvalidateSuggestions() { predictionContext.reset() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> TerminalTouchKeyboardView {
        let view = TerminalTouchKeyboardView()
        view.isEmbeddedPreview = true
        view.useContainerSizing()
        view.styleOverride = style
        view.host = context.coordinator
        view.setFloating(floating)
        view.onHeightChanged = { [weak view, weak coordinator = context.coordinator] in
            guard let view else { return }
            coordinator?.parent.height = view.intrinsicContentSize.height
        }
        view.onPageChanged = { [weak coordinator = context.coordinator] page in
            coordinator?.parent.onPageChanged?(page)
        }
        // A docked preview may already have its final height at creation, so
        // onHeightChanged alone never replaces the caller's placeholder height.
        DispatchQueue.main.async { [weak view] in view?.onHeightChanged?() }
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalTouchKeyboardView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: uiView.intrinsicContentSize.height)
    }
    func updateUIView(_ view: TerminalTouchKeyboardView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        view.styleOverride = style
        view.setFloating(floating)
        if coordinator.lastSample != sample {
            coordinator.predictionContext.reset()
            coordinator.lastSample = sample
        }
        view.updatePrediction()
    }
    static func dismantleUIView(_ view: TerminalTouchKeyboardView, coordinator: Coordinator) { view.cancelInteraction() }
}

#endif
