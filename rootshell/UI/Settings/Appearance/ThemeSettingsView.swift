//
//  ThemeSettingsView.swift
//  rootshell
//
//  Theme selection and import settings.
//

import SwiftUI
import UniformTypeIdentifiers

struct ThemeSettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    var themeManager = ThemeManager.shared
    @ObservedObject private var dayNightManager = DayNightThemeManager.shared
    @ObservedObject private var favoriteManager = FavoriteThemesManager.shared
    @ObservedObject private var customThemeManager = CustomThemeManager.shared
    @State private var searchText = ""
    @State private var filterMode: ThemeManager.ThemeFilterMode = .all
    // The room animates slot changes, so its first frame needs the active slot.
    @State private var editingMode: ThemeEditingMode = .active
    @State private var activeEditorMode: ThemeEditorView.EditorMode?
    @State private var showingFilePicker = false
    @State private var showingImportNameSheet = false
    @State private var pendingImportURL: URL?
    @State private var importName = ""
    @State private var showingImportError = false
    @State private var importErrorMessage = ""
    @State private var showingDeleteConfirmation = false
    @State private var themeToDelete: ThemeManager.ThemeInfo?
    @State private var uiOverridesEditTarget: ThemeManager.ThemeInfo?
    @State private var roomFold = ThemeRoomFold()
    @State private var modeHeight: CGFloat = 0
    @State private var filterHeight: CGFloat = 0
    @State private var locateRequest = 0

    private let roomTopPadding: CGFloat = 8

    private var customBadgeInk: Color {
        guard let labels = sheetThemeColors?.rowLabels else { return .white }
        // The translucent capsule sits on the row, not the page background.
        var environment = EnvironmentValues()
        environment.colorScheme = labels.scheme
        let fill = Color(Color.blue.resolve(in: environment)).opacity(0.7)
        return ThemeContrast.ink(.white, on: fill.composited(over: labels.background))
    }

    private func rowIcon(_ color: Color) -> Color {
        guard let labels = sheetThemeColors?.rowLabels else { return color }
        return ThemeContrast.ink(color, on: labels.background, minimum: 3, scheme: labels.scheme)
    }

    private let cardStarDisc = Color.black.opacity(0.3)

    /// The star sits on a translucent disc over the card's own theme, not the page.
    private func cardStarInk(_ theme: ThemeManager.ThemeInfo, isFavorite: Bool) -> Color {
        let disc = cardStarDisc.composited(over: Color(hex: theme.colors.background) ?? .black)
        return ThemeContrast.ink(isFavorite ? .yellow : .white.opacity(0.7), on: disc, minimum: 3)
    }

    @State private var containerSize: CGSize = .zero

    /// The room keeps its 360 × 150 proportions as the card widens, and grows
    /// a little taller (up to 1.4×) in tall, narrow panels such as the Mac sheet,
    /// within about a third of the height so the list keeps room to scroll.
    private var roomMetrics: (expanded: CGFloat, collapsed: CGFloat) {
        let collapsed: CGFloat = verticalSizeClass == .compact ? 44 : (horizontalSizeClass == .compact ? 52 : 56)
        let width = containerSize.width - 32
        guard width > 0, containerSize.height > 0 else {
            return (verticalSizeClass == .compact ? 110 : 150, collapsed)
        }
        let tallness = min(max(1 + (containerSize.height / width - 2) * 0.3, 1), 1.4)
        var natural = width * 150 / 360 * tallness
        // iPhone portrait: enough headroom that the name chip sits above the wall art.
        if horizontalSizeClass == .compact, verticalSizeClass != .compact {
            natural = max(natural, ThemeRoomScene.heightClearingChip(width: width))
        }
        let cap = min(300, max(110, containerSize.height * 0.38))
        return (min(max(natural, 110), cap), collapsed)
    }

    private func locateTheme() {
        guard let theme = displayedTheme else { return }
        if !theme.name.localizedCaseInsensitiveContains(searchText) { searchText = "" }
        if (filterMode == .light && !theme.isLight) || (filterMode == .dark && theme.isLight) {
            filterMode = .all
        }
        roomFold.setPeek(false, reduceMotion: reduceMotion)
        locateRequest += 1
    }

    /// The theme for the slot being chosen, which the room shows.
    private var displayedTheme: ThemeManager.ThemeInfo? {
        editingMode.selectedTheme
    }

    /// Which theme slot we're editing when day/night mode is enabled
    enum ThemeEditingMode: String, CaseIterable {
        case day = "Day"
        case night = "Night"

        @MainActor static var active: Self {
            DayNightThemeManager.shared.isCurrentlyLight ? .day : .night
        }

        var localizedName: String {
            switch self {
            case .day: return String(localized: "Day")
            case .night: return String(localized: "Night")
            }
        }

        var icon: String {
            switch self {
            case .day: return "sun.max.fill"
            case .night: return "moon.fill"
            }
        }

        /// The theme chosen for this slot, or the one theme in use when there are no slots.
        @MainActor var selectedThemeName: String {
            let dayNight = DayNightThemeManager.shared
            guard dayNight.enabled else { return ThemeManager.shared.currentTheme }
            return self == .day ? dayNight.dayTheme : dayNight.nightTheme
        }

        @MainActor var selectedTheme: ThemeManager.ThemeInfo? {
            let name = selectedThemeName
            return ThemeManager.shared.availableThemes.first { $0.name == name }
        }
    }

    var body: some View {
        PanelSideRailReader { inRail in
            // The room and controls float over the list, which reserves room
            // for them fully expanded, so rows stay attached as the room shrinks.
            ZStack(alignment: .top) {
                Group {
                    if horizontalSizeClass == .compact {
                        // iPhone: List layout with inline terminal preview
                        themeList
                    } else {
                        // iPad/Mac/unfolded Duo: 2-column grid
                        themeGrid
                    }
                }
                .themeRoomScrolling(roomFold, inset: modeHeight + roomMetrics.expanded + roomTopPadding + filterHeight,
                                    range: roomMetrics.expanded - roomMetrics.collapsed)

                VStack(spacing: 0) {
                    themeMode
                        .padding(.leading, 16)
                        .padding(.trailing, inRail && horizontalSizeClass == .compact ? 0 : 16)
                        .padding(.top, 8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { modeHeight = $0 }

                    ThemeSettingsRoom(
                        slot: editingMode,
                        fold: roomFold,
                        expandedHeight: roomMetrics.expanded,
                        collapsedHeight: roomMetrics.collapsed,
                        slotSymbol: dayNightManager.enabled ? editingMode.icon : nil,
                        onLocate: locateTheme
                    )
                    .padding(.top, roomTopPadding)
                    .padding(.leading, 16)
                    .padding(.trailing, inRail && horizontalSizeClass == .compact ? 0 : 16)

                    filterHeader(inRail: inRail)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { filterHeight = $0 }
                }
                .background {
                    (sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground))
                        .ignoresSafeArea(edges: .top)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
        }
        // Awaits the background parse if the browser is opened before it lands;
        // normally it has already finished and this returns immediately.
        .task { await themeManager.ensureThemesLoaded() }
        .background((sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground)).ignoresSafeArea())
        .onChange(of: dayNightManager.enabled) { _, enabled in
            if enabled {
                editingMode = .active
            }
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MenuWithIcons {
                    Button {
                        activeEditorMode = .new()
                    } label: {
                        Label("Create Theme", systemImage: "paintbrush")
                    }

                    Button {
                        showingFilePicker = true
                    } label: {
                        Label("Import Theme File...", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Label("Add Theme", systemImage: "plus")
                }
                .labelStyle(.iconOnly)
            }
            SettingsScreenPinMenu(groups: [.theme])
        }
        .sheet(item: $activeEditorMode) { mode in
            ThemeEditorView(mode: mode)
                .presentationDragIndicator(.visible)
                .themedSubSheet(sheetThemeColors)
        }
        .sheet(item: $uiOverridesEditTarget) { theme in
            ThemeUIOverridesEditorView(theme: theme)
                .presentationDragIndicator(.visible)
                .themedSubSheet(sheetThemeColors)
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: [.plainText, .item],
            allowsMultipleSelection: false
        ) { result in
            handleThemeFileImport(result: result)
        }
        .sheet(isPresented: $showingImportNameSheet) {
            themeImportNameSheet
                .presentationDragIndicator(.visible)
                .themedSubSheet(sheetThemeColors)
        }
        .alert("Import Error", isPresented: $showingImportError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importErrorMessage)
        }
        .alert("Delete Theme", isPresented: $showingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                if let theme = themeToDelete,
                   let custom = customThemeManager.customThemes.first(where: { $0.name == theme.name }) {
                    customThemeManager.deleteTheme(id: custom.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let theme = themeToDelete {
                Text("Are you sure you want to delete \"\(theme.name)\"? This cannot be undone.")
            }
        }
    }

    // MARK: - Theme mode

    private var themeMode: some View {
        VStack(spacing: 6) {
            Picker("Theme Mode", selection: $dayNightManager.enabled) {
                Text("Static").tag(false)
                Text("Day & Night").tag(true)
            }
            .pickerStyle(.segmented)

            if verticalSizeClass != .compact {
                Group {
                    if dayNightManager.enabled {
                        Text("Use Day in Light Mode and Night in Dark Mode.")
                    } else {
                        Text("Use one theme in both Light and Dark Mode.")
                    }
                }
                .font(.caption)
                .themedDetail()
                .multilineTextAlignment(.center)
            }
        }
    }

    private var themeSlots: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            ForEach(ThemeEditingMode.allCases, id: \.self) { mode in
                let selected = mode == editingMode
                let active = mode == .active
                Button {
                    editingMode = mode
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: mode.icon)
                            Text(mode.localizedName)
                            if active {
                                Text("Active")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                            }
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(sheetThemeColors?.rowAccent ?? Color.accentColor)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(sheetThemeColors?.rowLabels?.primary ?? Color.primary)
                        Text(mode == .day ? dayNightManager.dayTheme : dayNightManager.nightTheme)
                            .font(.caption)
                            .foregroundStyle(sheetThemeColors?.rowLabels?.secondary ?? Color.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(sheetThemeColors?.rowAccent ?? Color.accentColor, lineWidth: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("Choose a theme for this appearance from the list.")
            }
        }
    }

    // MARK: - Filter Header

    private func filterHeader(inRail: Bool) -> some View {
        let isShort = verticalSizeClass == .compact
        let layout = isShort ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            if dayNightManager.enabled {
                themeSlots
            }

            HStack {
                // Search bar
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(sheetThemeColors?.rowLabels?.secondary ?? .secondary)
                    TextField("Search themes", text: $searchText, prompt: sheetThemeColors?.rowLabels.map {
                        Text("Search themes").foregroundStyle($0.secondary)
                    })
                        .foregroundColor(sheetThemeColors?.rowLabels?.primary)
                        .themeTint(sheetThemeColors?.rowAccent)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(sheetThemeColors?.rowLabels?.secondary ?? .secondary)
                                .panelTouchTarget(PanelTouch.isTouchPlatform, minWidth: 32, minHeight: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Clear search"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, isShort ? 8 : 10)
                .background(sheetThemeColors?.rowBackground ?? Color(uiColor: .systemGray6))
                .cornerRadius(10)

                Picker("Filter", selection: $filterMode) {
                    ForEach(ThemeManager.ThemeFilterMode.allCases, id: \.self) { mode in
                        Text(mode.localizedName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            if !isShort {
                Text("\(filteredThemes.count) themes")
                    .font(.caption)
                    .themedForeground(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 16)
        // Inset-grouped lists align flush with the side rail's safe edge on Duo;
        // matching that trailing inset prevents the header from looking indented.
        .padding(.trailing, inRail && horizontalSizeClass == .compact ? 0 : 16)
        .padding(.vertical, isShort ? 8 : 12)
    }

    // MARK: - Theme Selection

    private func selectTheme(_ theme: ThemeManager.ThemeInfo) {
        if dayNightManager.enabled {
            switch editingMode {
            case .day:
                dayNightManager.dayTheme = theme.name
            case .night:
                dayNightManager.nightTheme = theme.name
            }
        } else {
            themeManager.currentTheme = theme.name
        }
    }

    // MARK: - List Layout (iPhone)

    private var showFavoritesSection: Bool {
        !favoriteManager.favoriteThemeIds.isEmpty && searchText.isEmpty
    }

    private var themeList: some View {
        ScrollViewReader { proxy in
            List {
                // Favorites section (only show if favorites exist and not searching)
                if showFavoritesSection {
                    Section {
                        ForEach(favoriteManager.favoriteThemes()) { theme in
                            themeRow(theme)
                        }
                    } header: {
                        Label("Favorites", systemImage: "star.fill")
                            .themedForeground(.yellow)
                    }
                }

                // All themes section
                Section {
                    ForEach(filteredThemes) { theme in
                        themeRow(theme)
                            .id(theme.id)
                    }
                } header: {
                    if showFavoritesSection {
                        Text("All Themes")
                            .themedForeground(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .themedList()
            .onChange(of: locateRequest) { _, _ in
                scrollToSelectedTheme(proxy: proxy)
            }
        }
    }

    private func scrollToSelectedTheme(proxy: ScrollViewProxy) {
        if let selectedTheme = filteredThemes.first(where: { $0.name == editingMode.selectedThemeName }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(reduceMotion ? nil : .default) {
                    proxy.scrollTo(selectedTheme.id, anchor: .center)
                }
            }
        }
    }

    private func themeRow(_ theme: ThemeManager.ThemeInfo) -> some View {
        let isFavorite = favoriteManager.isFavorite(theme.id)
        return Button {
            selectTheme(theme)
        } label: {
            HStack(spacing: 10) {
                // Terminal preview (compact)
                TerminalSnippetView(colors: theme.colors, compact: true)
                    .frame(width: 108, height: 45)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                // Theme name and family
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(theme.displayName)
                            .foregroundColor(sheetThemeColors?.rowLabels?.primary ?? .primary)
                            .lineLimit(2)
                        if theme.isCustom {
                            Text("Custom")
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundColor(customBadgeInk)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(.blue.opacity(0.7)))
                        }
                    }
                    if theme.family != theme.displayName {
                        Text(theme.family)
                            .font(.caption)
                            .themedForeground(.secondary)
                    } else {
                        Text(" ")
                            .font(.caption)
                            .foregroundColor(.clear)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    // Favorite button
                    Button {
                        favoriteManager.toggleFavorite(theme.id)
                    } label: {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .foregroundColor(rowIcon(isFavorite ? .yellow : .secondary.opacity(0.5)))
                            .panelTouchTarget(PanelTouch.isTouchPlatform, minWidth: 36, minHeight: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFavorite
                        ? Text("Remove from Favorites")
                        : Text("Add to Favorites"))

                    IfThemeSelected(name: theme.name, slot: editingMode) {
                        Image(systemName: "checkmark")
                            .foregroundColor(rowIcon(.blue))
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenuWithIcons { themeContextMenu(theme) }
        .swipeActions(edge: .trailing) {
            if theme.isCustom {
                Button(role: .destructive) {
                    themeToDelete = theme
                    showingDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    if let custom = customThemeManager.customThemes.first(where: { $0.name == theme.name }) {
                        activeEditorMode = .edit(custom)
                    }
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.orange)
            } else {
                Button {
                    activeEditorMode = .duplicate(theme)
                } label: {
                    Label("Duplicate", systemImage: "doc.on.doc")
                }
                .tint(.blue)
                Button {
                    uiOverridesEditTarget = theme
                } label: {
                    Label("UI Colors", systemImage: "paintpalette")
                }
                .tint(.purple)
            }
        }
        .themedRow()
    }

    // MARK: - Grid Layout (iPad/Mac)

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var themeGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    // Favorites section
                    if showFavoritesSection {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Favorites", systemImage: "star.fill")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .themedForeground(.yellow)

                            LazyVGrid(columns: gridColumns, spacing: 12) {
                                ForEach(favoriteManager.favoriteThemes()) { theme in
                                    themeCard(theme)
                                }
                            }
                        }

                        Divider()
                            .padding(.vertical, 4)

                        Text("All Themes")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .themedForeground(.secondary)
                    }

                    // Main theme grid
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(filteredThemes) { theme in
                            themeCard(theme)
                                .id(theme.id)
                        }
                    }
                }
                .padding()
            }
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .id(searchText + filterMode.rawValue)
            .onChange(of: locateRequest) { _, _ in
                scrollToSelectedTheme(proxy: proxy)
            }
        }
    }

    private func themeCard(_ theme: ThemeManager.ThemeInfo) -> some View {
        let isFavorite = favoriteManager.isFavorite(theme.id)
        return Button {
            selectTheme(theme)
        } label: {
            VStack(spacing: 0) {
                // Terminal preview with favorite button overlay
                ZStack(alignment: .topTrailing) {
                    TerminalSnippetView(colors: theme.colors, compact: false)
                        .frame(height: 70)

                    // Favorite button
                    Button {
                        favoriteManager.toggleFavorite(theme.id)
                    } label: {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .font(.system(size: 14))
                            .foregroundColor(cardStarInk(theme, isFavorite: isFavorite))
                            .padding(6)
                            .background(cardStarDisc)
                            .clipShape(Circle())
                            .panelTouchTarget(PanelTouch.isTouchPlatform, minWidth: 36, minHeight: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFavorite
                        ? Text("Remove from Favorites")
                        : Text("Add to Favorites"))
                    .padding(PanelTouch.isTouchPlatform ? 0 : 4)
                }

                // Theme name
                HStack {
                    Text(theme.displayName)
                        .font(.caption)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundColor(sheetThemeColors?.rowLabels?.primary ?? .primary)
                    if theme.isCustom {
                        Text("Custom")
                            .font(.system(size: 9))
                            .fontWeight(.medium)
                            .foregroundColor(customBadgeInk)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.blue.opacity(0.7)))
                    }
                    Spacer()
                    IfThemeSelected(name: theme.name, slot: editingMode) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(rowIcon(.blue))
                            .font(.caption)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .transformEnvironment(\.colorScheme) { scheme in
                if let labels = sheetThemeColors?.rowLabels { scheme = labels.scheme }
            }
            .background(sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                IfThemeSelected(name: theme.name, slot: editingMode) {
                    RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenuWithIcons { themeContextMenu(theme) }
    }

    // MARK: - Theme Import

    private var themeImportNameSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Theme Name", text: $importName)
                        .textInputAutocapitalization(.words)
                        .themedRow()
                } header: {
                    Text("Name")
                        .themedForeground(.secondary)
                } footer: {
                    Text("Give your imported theme a name.")
                        .themedForeground(.secondary)
                }
            }
            .themedList()
            .navigationTitle("Import Theme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") {
                        showingImportNameSheet = false
                        pendingImportURL = nil
                        importName = ""
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Import") {
                        performThemeImport()
                    }
                    .disabled(importName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func handleThemeFileImport(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let filename = url.deletingPathExtension().lastPathComponent
            importName = filename.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
            pendingImportURL = url
            showingImportNameSheet = true
        case .failure(let error):
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func performThemeImport() {
        guard let url = pendingImportURL else { return }
        let name = importName.trimmingCharacters(in: .whitespaces)
        do {
            _ = try customThemeManager.importFromFile(url: url, name: name)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
        showingImportNameSheet = false
        pendingImportURL = nil
        importName = ""
    }

    // MARK: - Custom Theme Context Menu

    private func themeContextMenu(_ theme: ThemeManager.ThemeInfo) -> some View {
        Group {
            Button {
                uiOverridesEditTarget = theme
            } label: {
                Label("Customize UI Colors…", systemImage: "paintpalette")
            }

            Divider()

            if theme.isCustom {
                Button {
                    if let custom = customThemeManager.customThemes.first(where: { $0.name == theme.name }) {
                        activeEditorMode = .edit(custom)
                    }
                } label: {
                    Label("Edit", systemImage: "pencil")
                }

                Button {
                    if let custom = customThemeManager.customThemes.first(where: { $0.name == theme.name }) {
                        let duplicate = CustomTheme(
                            id: UUID(),
                            name: "\(custom.name) Copy",
                            createdDate: Date(),
                            modifiedDate: Date(),
                            background: custom.background,
                            foreground: custom.foreground,
                            cursorColor: custom.cursorColor,
                            cursorText: custom.cursorText,
                            selectionBackground: custom.selectionBackground,
                            selectionForeground: custom.selectionForeground,
                            palette: custom.palette,
                            extendedPalette: custom.extendedPalette
                        )
                        activeEditorMode = .edit(duplicate)
                    }
                } label: {
                    Label("Duplicate", systemImage: "doc.on.doc")
                }

                if let custom = customThemeManager.customThemes.first(where: { $0.name == theme.name }),
                   let url = customThemeManager.exportURL(for: custom.id) {
                    ShareLink(item: url) {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    themeToDelete = theme
                    showingDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } else {
                Button {
                    activeEditorMode = .duplicate(theme)
                } label: {
                    Label("Duplicate as Custom Theme", systemImage: "doc.on.doc")
                }
            }
        }
    }

    // MARK: - Filtering

    private var filteredThemes: [ThemeManager.ThemeInfo] {
        var themes = themeManager.availableThemes

        // Apply search filter
        if !searchText.isEmpty {
            themes = themes.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }

        // Apply light/dark filter
        switch filterMode {
        case .all:
            break
        case .light:
            themes = themes.filter { $0.isLight }
        case .dark:
            themes = themes.filter { !$0.isLight }
        }

        return themes
    }
}

// MARK: - Selection

/// The room for the slot being edited. It follows the selection itself: were the page to read it,
/// every change of theme would rebuild the whole list.
private struct ThemeSettingsRoom: View {
    let slot: ThemeSettingsView.ThemeEditingMode
    let fold: ThemeRoomFold
    let expandedHeight: CGFloat
    let collapsedHeight: CGFloat
    let slotSymbol: String?
    let onLocate: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var dayNightManager = DayNightThemeManager.shared

    var body: some View {
        let theme = slot.selectedTheme
        ThemeRoomHeader(theme: theme, fold: fold, expandedHeight: expandedHeight, collapsedHeight: collapsedHeight,
                        slotSymbol: slotSymbol, onLocate: onLocate)
            .onChange(of: theme?.id) { _, _ in fold.themeChanged(reduceMotion: reduceMotion) }
    }
}

/// Marks the row of the theme in use, following the selection on its own.
private struct IfThemeSelected<Mark: View>: View {
    let name: String
    let slot: ThemeSettingsView.ThemeEditingMode
    @ViewBuilder let mark: () -> Mark

    @ObservedObject private var dayNightManager = DayNightThemeManager.shared

    var body: some View {
        if slot.selectedThemeName == name { mark() }
    }
}

// MARK: - Font Settings

