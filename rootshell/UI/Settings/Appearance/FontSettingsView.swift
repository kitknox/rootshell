//
//  FontSettingsView.swift
//  rootshell
//
//  Font selection and import settings.
//

import SwiftUI
import UniformTypeIdentifiers

struct FontSettingsView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @ObservedObject private var fontManager = FontManager.shared
    @State private var showingFileImporter = false
    @State private var importError: String?
    @State private var showingImportError = false
    @State private var showingFontPicker = false
    @State private var notMonospaceFamily: String?
    @State private var showingNotMonospace = false
    @State private var sampleFonts = SampleFontCache()

    var body: some View {
        List {
            renderingSection

            // MARK: - Bundled Fonts
            Section("Bundled Fonts") {
                // Ghostty Default option
                Button(action: {
                    fontManager.currentFontFamily = nil
                }) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Ghostty Default")
                                .foregroundColor(.primary)
                            Text("The quick brown fox 0123456789")
                                .font(.system(size: 14, design: .monospaced))
                                .themedForeground(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if fontManager.currentFontFamily == nil {
                            Image(systemName: "checkmark")
                                .themedForeground(.blue, minimum: 3)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .themedRow()

                if !fontManager.isCatalogLoaded && fontManager.availableFamilies.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Loading fonts…")
                            .themedForeground(.secondary)
                    }
                    .themedRow()
                }

                // Bundled fonts
                ForEach(fontManager.availableFamilies) { family in
                    Button(action: {
                        fontManager.currentFontFamily = family.configName
                    }) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(family.displayName)
                                    .foregroundColor(.primary)
                                // Inline sample text preview
                                if let sampleFont = sampleFonts.font(for: family, revision: fontManager.catalogRevision) {
                                    Text("The quick brown fox 0123456789")
                                        .font(Font(fontManager.applyEnabledFeatures(to: sampleFont, for: family.configName)))
                                        .themedForeground(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text("The quick brown fox 0123456789")
                                        .font(.system(size: 14, design: .monospaced))
                                        .themedForeground(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if fontManager.currentFontFamily == family.configName {
                                Image(systemName: "checkmark")
                                    .themedForeground(.blue, minimum: 3)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .themedRow()
                }
            }

            // MARK: - System Fonts
            if !fontManager.systemFontFamilies.isEmpty {
                Section {
                    ForEach(fontManager.systemFontFamilies) { family in
                        Button(action: {
                            fontManager.currentFontFamily = family.configName
                        }) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(family.displayName)
                                        .foregroundColor(.primary)
                                    if let sampleFont = sampleFonts.font(for: family, revision: fontManager.catalogRevision) {
                                        Text("The quick brown fox 0123456789")
                                            .font(Font(fontManager.applyEnabledFeatures(to: sampleFont, for: family.configName)))
                                            .themedForeground(.secondary)
                                            .lineLimit(1)
                                    } else {
                                        Text("The quick brown fox 0123456789")
                                            .font(.system(size: 14, design: .monospaced))
                                            .themedForeground(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if fontManager.currentFontFamily == family.configName {
                                    Image(systemName: "checkmark")
                                        .themedForeground(.blue, minimum: 3)
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .themedRow()
                    }

                    #if !targetEnvironment(macCatalyst)
                    Button {
                        showingFontPicker = true
                    } label: {
                        Label("Choose Installed Font...", systemImage: "textformat")
                    }
                    .themedRow()
                    #endif
                } header: {
                    Text("System Fonts")
                } footer: {
                    #if targetEnvironment(macCatalyst)
                    Text("Monospace fonts installed on your device via apps like Font Case.")
                        .font(.caption)
                        .themedForeground(.secondary)
                    #else
                    Text("Monospace fonts installed on your device. A font from an app like Font Case appears here once you choose it.")
                        .font(.caption)
                        .themedForeground(.secondary)
                    #endif
                }
            }

            // MARK: - Custom Fonts
            Section {
                ForEach(fontManager.customFontFamilies) { family in
                    Button(action: {
                        fontManager.currentFontFamily = family.configName
                    }) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(family.displayName)
                                    .foregroundColor(.primary)
                                if let sampleFont = fontManager.sampleFontForCustomFamily(family) {
                                    Text("The quick brown fox 0123456789")
                                        .font(Font(fontManager.applyEnabledFeatures(to: sampleFont, for: family.configName)))
                                        .themedForeground(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text("The quick brown fox 0123456789")
                                        .font(.system(size: 14, design: .monospaced))
                                        .themedForeground(.secondary)
                                        .lineLimit(1)
                                }
                                let styleCount = family.fontFiles.count
                                Text("\(styleCount) style\(styleCount == 1 ? "" : "s")")
                                    .font(.caption2)
                                    .themedForeground(.secondary)
                            }
                            Spacer()
                            if fontManager.currentFontFamily == family.configName {
                                Image(systemName: "checkmark")
                                    .themedForeground(.blue, minimum: 3)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .themedRow()
                }
                .onDelete { indexSet in
                    let families = fontManager.customFontFamilies
                    let ids = indexSet.filter { families.indices.contains($0) }.map { families[$0].id }
                    for id in ids {
                        fontManager.deleteCustomFontFamily(id: id)
                    }
                }

                Button {
                    showingFileImporter = true
                } label: {
                    Label("Import Font...", systemImage: "plus.circle")
                }
                .themedRow()
            } header: {
                Text("Custom Fonts")
            } footer: {
                if fontManager.customFontFamilies.isEmpty {
                    #if targetEnvironment(macCatalyst)
                    Text("Import your own TTF or OTF font files. Select multiple files at once to import all weights of a font family. If your font came as a ZIP file, extract it first using Finder.")
                        .font(.caption)
                        .themedForeground(.secondary)
                    #else
                    Text("Import your own TTF or OTF font files. Select multiple files at once to import all weights of a font family. If your font came as a ZIP file, extract it first using the Files app.")
                        .font(.caption)
                        .themedForeground(.secondary)
                    #endif
                }
            }

            Section("Font Size") {
                HStack {
                    Text("\(Int(fontManager.currentFontSize))")
                        .frame(width: 40)
                        .monospacedDigit()
                        .settingRow(Settings.Font.size)
                    Slider(value: $fontManager.currentFontSize, in: 4...24, step: 1)
                }
                .themedRow()
            }

            if let axis = fontManager.weightAxis(for: fontManager.currentFontFamily) {
                FontWeightSection(fontManager: fontManager, family: fontManager.currentFontFamily,
                                  displayName: fontManager.currentFontFamilyDisplayName, axis: axis)
                    .id(fontManager.currentFontFamily)
            } else if let family = fontManager.currentFontFamily {
                let options = fontManager.faceChoices(for: family)
                if !options.faces.isEmpty {
                    FontFaceSection(fontManager: fontManager, family: family,
                                    displayName: fontManager.currentFontFamilyDisplayName, options: options)
                }
            }

            cellSpacingSection

            Section {
                SettingToggle(Settings.Font.ligatures, isOn: $fontManager.ligaturesEnabled, title: "Enable Ligatures")
                    .padding(.vertical, 4)
                    .themedRow()

                NavigationLink {
                    FontFeatureSettingsView()
                        .settingsCloseItem()
                } label: {
                    HStack {
                        Text("Stylistic Sets")
                        SettingPinTag(Settings.Font.featurePrefs.erased)
                        Spacer()
                        let count = fontManager.enabledFeatureTags(for: fontManager.currentFontFamily).count
                        if count > 0 {
                            Text("\(count) enabled")
                                .themedForeground(.secondary)
                        }
                    }
                }
                .themedRow()
                .settingContextMenu(Settings.Font.featurePrefs)
            } header: {
                Text("Font Features")
            } footer: {
                Text("Ligatures combine multiple characters into single glyphs (e.g., != becomes ≠). Stylistic sets control alternate letterforms like slashed zero and alternate characters.")
                    .font(.caption)
                    .themedForeground(.secondary)
            }

            // Footer with font count
            Section {
                let bundledCount = fontManager.availableFamilies.count
                let systemCount = fontManager.systemFontFamilies.count
                let customCount = fontManager.customFontFamilies.count
                let parts = [
                    "\(bundledCount) bundled",
                    systemCount > 0 ? "\(systemCount) system" : nil,
                    customCount > 0 ? "\(customCount) custom" : nil
                ].compactMap { $0 }
                Text("\(parts.joined(separator: " + ")) font families")
                    .font(.caption)
                    .themedForeground(.secondary)
                    .themedRow()
            }
        }
        .themedList()
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.font]) }
        .task {
            await fontManager.ensureFontsLoaded()
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.font, UTType(filenameExtension: "ttf")!, UTType(filenameExtension: "otf")!],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                do {
                    let imported = try fontManager.importFonts(from: urls)
                    // Auto-select the first imported family
                    if let first = imported.first {
                        fontManager.currentFontFamily = first.configName
                    }
                } catch {
                    importError = error.localizedDescription
                    showingImportError = true
                }
            case .failure(let error):
                importError = error.localizedDescription
                showingImportError = true
            }
        }
        .sheet(isPresented: $showingFontPicker) {
            InstalledFontPicker { descriptor in
                showingFontPicker = false
                guard let descriptor else { return }
                Task {
                    if case .notMonospace(let family) = await fontManager.selectInstalledFont(descriptor) {
                        notMonospaceFamily = family
                        showingNotMonospace = true
                    }
                }
            }
            .themedSubSheet(sheetThemeColors)
        }
        .alert("Not a Monospace Font", isPresented: $showingNotMonospace) {
            Button("OK") {}
        } message: {
            Text("\(notMonospaceFamily ?? "") has characters of different widths, so it can't be used in the terminal.")
        }
        .alert("Import Failed", isPresented: $showingImportError) {
            Button("OK") {}
        } message: {
            Text(importError ?? String(localized: "An unknown error occurred", comment: "Generic error fallback message"))
        }
    }

    // MARK: - Rendering

    @ViewBuilder
    private var renderingSection: some View {
        let spacing = fontManager.cellAdjustments(for: fontManager.currentFontFamily)
        let height = CGFloat(fontManager.currentFontSize) * (1 + CGFloat(spacing.heightPercent) / 100)
        if let app = Ghostty.App.shared {
            FontRenderingPreview(
                app: app,
                lightTheme: ThemeManager.shared.currentThemeInfo?.isLight ?? false,
                improveTextContrast: PaletteManager.shared.improveTextContrast
            )
                .frame(height: max(126, height * 9 + 20))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12))
                }
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Terminal font and contrast preview")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }

        Section {
            SettingToggle(Settings.Font.smoothing, isOn: $fontManager.fontSmoothing, title: "Font Smoothing")
                .themedRow()
            Menu {
                Picker("Text Blending", selection: $fontManager.textBlending) {
                    ForEach(TerminalTextBlending.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack {
                    Text("Text Blending").foregroundStyle(Color.primary)
                    Spacer()
                    Text(fontManager.textBlending.displayName).themedForeground(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .themedForeground(.secondary)
                }
                .contentShape(Rectangle())
            }
            .settingRow(Settings.Font.blending)
            .disabled(SettingFileLock.isReadOnly(Settings.Font.blending.name))
            .themedRow()
            SettingToggle(Settings.Palette.improveTextContrast,
                          isOn: Bindable(PaletteManager.shared).improveTextContrast,
                          title: "Improve Text Contrast")
                .themedRow()
        } header: {
            Text("Text Rendering")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                switch fontManager.textBlending {
                case .native:
                    Text("Native blends text edges like system apps. HDR brightness boost uses Linear Corrected for this mode.")
                case .linear:
                    Text("Linear can make light text look heavier and dark text look thinner.")
                case .linearCorrected:
                    Text("Linear Corrected reduces dark fringes around colored text while keeping stroke weight close to Native.")
                }
                #if os(iOS) && !targetEnvironment(macCatalyst)
                Text("Font smoothing slightly thickens the edges of terminal letters. Compare Linear with Native to see the largest difference in blending.")
                #else
                Text("Font smoothing can make strokes heavier on supported displays.")
                #endif
            }
            .themedForeground(.secondary)
        }
    }

    // MARK: - Cell Spacing

    @ViewBuilder
    private var cellSpacingSection: some View {
        let family = fontManager.currentFontFamily
        let displayName = fontManager.currentFontFamilyDisplayName
        let current = fontManager.cellAdjustments(for: family)

        let widthBinding = Binding<Double>(
            get: { Double(fontManager.cellAdjustments(for: family).widthPercent) },
            set: { fontManager.setCellWidth(Int($0.rounded()), for: family) }
        )
        let heightBinding = Binding<Double>(
            get: { Double(fontManager.cellAdjustments(for: family).heightPercent) },
            set: { fontManager.setCellHeight(Int($0.rounded()), for: family) }
        )

        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Width")
                        .settingRow(Settings.Font.cellAdjustmentPrefs)
                    Spacer()
                    Text(current.widthPercent, format: .percent)
                        .monospacedDigit()
                        .themedForeground(.secondary)
                }
                Slider(value: widthBinding, in: -25...25, step: 1)
            }
            .padding(.vertical, 4)
            .themedRow()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Height")
                        .settingRow(Settings.Font.cellAdjustmentPrefs)
                    Spacer()
                    Text(current.heightPercent, format: .percent)
                        .monospacedDigit()
                        .themedForeground(.secondary)
                }
                Slider(value: heightBinding, in: -25...25, step: 1)
            }
            .padding(.vertical, 4)
            .themedRow()

            if !current.isZero {
                Button("Reset to \(0.formatted(.percent))") {
                    fontManager.setCellAdjustments(.zero, for: family)
                }
                .themedRow()
            }
        } header: {
            Text("Cell Spacing — \(displayName)")
        } footer: {
            Text("Adjusts the cell box around each glyph for the selected font. Negative values tighten spacing; positive values loosen it. Settings are saved per font.")
                .font(.caption)
                .themedForeground(.secondary)
        }
    }
}

/// The installed face that draws regular text, for static families with several weights.
private struct FontFaceSection: View {
    @ObservedObject var fontManager: FontManager
    let family: String
    let displayName: String
    /// Computed once by the parent; listing faces walks CoreText.
    let options: (defaultName: String, faces: [FontManager.FontFace])

    var body: some View {
        let stored = fontManager.fontFace(for: family)
        let current = options.faces.contains { $0.styleName == stored } ? stored : nil
        let selection = Binding<String?>(
            get: { current },
            set: { fontManager.setFontFace($0, for: family) }
        )

        Section {
            Menu {
                Picker("Face", selection: selection) {
                    Text(options.defaultName).tag(String?.none)
                    ForEach(options.faces) { face in
                        Text(face.styleName).tag(Optional(face.styleName))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack {
                    Text("Face").foregroundStyle(Color.primary)
                    Spacer()
                    Text(current ?? options.defaultName).themedForeground(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .themedForeground(.secondary)
                }
                .contentShape(Rectangle())
            }
            .settingRow(Settings.Font.facePrefs)
            .disabled(SettingFileLock.isReadOnly(Settings.Font.facePrefs.name))
            .themedRow()
        } header: {
            Text("Font Face — \(displayName)")
        } footer: {
            Text("Chooses the installed face that draws regular text. Italic text uses the matching italic face when the font has one; bold text keeps the font's Bold. Settings are saved per font.")
                .font(.caption)
                .themedForeground(.secondary)
        }
    }
}

/// Weight of a variable font. A drag applies on release so terminals don't rebuild
/// their glyphs at every step; keyboard and VoiceOver steps apply at once.
private struct FontWeightSection: View {
    @ObservedObject var fontManager: FontManager
    /// nil for the built-in default font.
    let family: String?
    let displayName: String
    let axis: FontManager.FontWeightAxis
    @State private var draft: Double?
    @State private var isDragging = false

    private var isLocked: Bool { SettingFileLock.isReadOnly(Settings.Font.weightPrefs.name) }

    var body: some View {
        let saved = fontManager.fontWeight(for: family).map(axis.clamped) ?? axis.defaultValue
        let shown = draft.map { Int($0.rounded()) } ?? saved
        let bounds = Double(axis.range.lowerBound)...Double(axis.range.upperBound)
        let binding = Binding<Double>(
            get: { draft ?? Double(saved) },
            set: { value in
                draft = value
                if !isDragging { commit() }
            }
        )

        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Weight")
                        .settingRow(Settings.Font.weightPrefs)
                    Spacer()
                    Text(FontManager.weightName(shown).map { "\(shown) \($0)" } ?? "\(shown)")
                        .monospacedDigit()
                        .themedForeground(.secondary)
                }
                Slider(value: binding, in: bounds, step: 1) { editing in
                    isDragging = editing
                    if !editing { commit() }
                }
                .disabled(isLocked)
            }
            .padding(.vertical, 4)
            .themedRow()

            if fontManager.fontWeight(for: family) != nil {
                Button("Reset to \(axis.defaultValue)") {
                    fontManager.setFontWeight(nil, for: family)
                }
                .disabled(isLocked)
                .themedRow()
            }
        } header: {
            Text("Font Weight — \(displayName)")
        } footer: {
            Text("Sets the stroke weight of this variable font. Bold text stays heavier than regular text. Settings are saved per font.")
                .font(.caption)
                .themedForeground(.secondary)
        }
    }

    private func commit() {
        guard let value = draft else { return }
        draft = nil
        let weight = axis.clamped(Int(value.rounded()))
        fontManager.setFontWeight(weight == axis.defaultValue ? nil : weight, for: family)
    }
}

/// The system font picker, which lists fonts other apps installed before this
/// app has access. Unfiltered: some monospace fonts (GNU Unifont) lack the trait.
private struct InstalledFontPicker: UIViewControllerRepresentable {
    /// Called with the picked font, or nil on cancel.
    let onFinish: (UIFontDescriptor?) -> Void

    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let picker = UIFontPickerViewController()
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIFontPickerViewController, context: Context) {
        context.coordinator.onFinish = onFinish
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        var onFinish: (UIFontDescriptor?) -> Void

        init(onFinish: @escaping (UIFontDescriptor?) -> Void) {
            self.onFinish = onFinish
        }

        func fontPickerViewControllerDidPickFont(_ picker: UIFontPickerViewController) {
            onFinish(picker.selectedFontDescriptor)
        }

        func fontPickerViewControllerDidCancel(_ picker: UIFontPickerViewController) {
            onFinish(nil)
        }
    }
}

/// Use Ghostty so the sample reflects the selected font, blending and contrast.
/// Unlike a scaled-down pane thumbnail, this surface is displayed at full size.
private struct FontRenderingPreview: UIViewRepresentable {
    let app: Ghostty.App
    let lightTheme: Bool
    let improveTextContrast: Bool

    func makeUIView(context: Context) -> Surface {
        Surface(ghosttyApp: app)
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.backgroundColor = GlyphOnlySurfaceFill.color ?? .clear
        view.lightTheme = lightTheme
        view.improveTextContrast = improveTextContrast
        view.setNeedsLayout()
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.cleanup()
    }

    final class Surface: Ghostty.TmuxPreviewView {
        private var lastFrame: String?
        var lightTheme = false
        // Ghostty applies the live palette config. Repaint the same ANSI input
        // on a toggle so this otherwise static preview gets a fresh draw.
        var improveTextContrast = false {
            didSet {
                if oldValue != improveTextContrast { lastFrame = nil }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let grid = gridSize else { return }
            let sample = Self.sample(columns: grid.columns, rows: grid.rows, lightTheme: lightTheme)
            guard sample != lastFrame else { return }
            lastFrame = sample
            writeFrame(sample, cursor: nil)
        }

        static func sample(columns: Int, rows: Int, lightTheme: Bool) -> String {
            let reset = "\u{1b}[0m"
            let prompt = columns >= 34 ? "\u{1b}[1;36m~/rootshell \(reset)" : ""
            let file = columns >= 24 ? " Auth.swift" : ""
            // Muted diff colors on tinted backgrounds start below 4.5:1 in
            // either theme. Only the terminal renderer adjusts their contrast.
            let removed = lightTheme
                ? "\u{1b}[48;2;255;235;235;38;2;204;119;119m"
                : "\u{1b}[48;2;60;33;38;38;2;161;76;83m"
            let added = lightTheme
                ? "\u{1b}[48;2;226;248;233;38;2;84;163;111m"
                : "\u{1b}[48;2;24;51;36;38;2;55;123;81m"
            let compact = columns < 20
            var lines = [
                "\(prompt)\u{1b}[1;32m❯\(reset) git diff\(file)",
                "\u{1b}[36m" + (compact ? "@@ -1 +1 @@" : "@@ -10,2 +10,2 @@") + reset,
                removed + (compact ? "- id == 0" : "- if id == \"O0Il1\" {") + reset,
                added + (compact ? "+ id != 0" : "+ if id != \"O0Il1\" {") + reset,
            ]
            if !compact { lines.append("      \u{1b}[3mreturn\(reset) false") }
            let top = max(0, (rows - lines.count) / 2)
            let inset = columns >= 21 ? " " : ""
            // Disable wrapping so a large font never pushes the prompt offscreen.
            return "\u{1b}[?7l" + String(repeating: "\n", count: top)
                + lines.prefix(rows).map { inset + $0 }.joined(separator: "\n")
        }
    }
}

/// Preview fonts built on first display and released with the settings screen.
/// A reference type so filling it during body evaluation doesn't invalidate the view.
private final class SampleFontCache {
    private var fonts: [String: UIFont?] = [:]
    private var revision = 0

    func font(for family: FontManager.FontFamilyInfo, revision catalogRevision: Int) -> UIFont? {
        if revision != catalogRevision {
            fonts.removeAll()
            revision = catalogRevision
        }
        if let cached = fonts[family.id] { return cached }
        let font = family.makeSampleFont()
        fonts[family.id] = font
        return font
    }
}

// MARK: - Cursor Settings

