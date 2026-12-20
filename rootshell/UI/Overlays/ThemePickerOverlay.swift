//
//  ThemePickerOverlay.swift
//  rootshell
//
//  Floating overlay for quick theme selection with favorites and per-tab/window overrides
//

import SwiftUI

/// Floating theme picker overlay that can be opened via keyboard shortcut
/// or presented as a sheet when the available HUD area cannot fit a selectable row.
struct ThemePickerOverlay: View {
    enum Style { case hud, sheet }

    /// Minimum HUD container height needed for the 24pt host inset, the
    /// ultra-compact top row, and at least one 48pt selectable theme row.
    static let minimumHUDHeight: CGFloat = 24 + ultraCompactChromeHeight + 48

    var style: Style = .hud
    @Binding var isPresented: Bool
    let windowId: String
    let currentTabId: UUID?
    /// The panel size the resizable HUD host gives the picker, already clamped
    /// to narrow displays, landscape, tabletop mode, and on-screen keyboards.
    var panelSize: CGSize = .zero
    let onThemeSelected: (String, ThemePickerScope) -> Void

    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var themeManager = ThemeManager.shared
    @ObservedObject private var favoriteManager = FavoriteThemesManager.shared
    var overrideManager = ThemeOverrideManager.shared

    @State private var scope: ThemePickerScope = .global
    @State private var searchText = ""
    @State private var isSearchFocused = false
    @State private var keyboardSelection: ScrollTarget?
    @State private var arrowKeyRepeatManager = ArrowKeyRepeatManager()
    /// Size of the list region the room floats over.
    @State private var scrollerSize: CGSize = .zero
    @State private var roomFold = ThemeRoomFold()
    /// A row to select once clearing the search rebuilds the list.
    @State private var pendingLocate: ScrollTarget?

    private static let roomTopPadding: CGFloat = 8
    private static let roomCollapsedHeight: CGFloat = 44
    private static let minRoomHeight: CGFloat = 88

    private var shouldAutoFocusSearch: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        KeyboardTracker.shared.isHardwareKeyboard
        #endif
    }

    private static let fullChromeHeight: CGFloat = 156
    private static let compactChromeHeight: CGFloat = 112
    private static let ultraCompactChromeHeight: CGFloat = 54
    private static let minPinnedListHeight: CGFloat = 120
    private static let minCompactListHeight: CGFloat = 80

    private var maxPanelHeight: CGFloat? {
        panelSize.height > 0 ? panelSize.height : nil
    }

    /// When the host is too short for the full chrome + a usable list (e.g.,
    /// landscape with the on-screen keyboard visible), fold the scope picker
    /// into the scroll view.
    private var scrollsScope: Bool {
        guard let maxPanelHeight else { return false }
        return maxPanelHeight < Self.fullChromeHeight + Self.minPinnedListHeight
    }

    /// When even the header + search row would starve the results list (e.g.,
    /// a landscape phone with the software keyboard up), collapse the drag
    /// handle, search field, and close button onto one row so the list retains
    /// usable height.
    private var isUltraCompact: Bool {
        guard let maxPanelHeight else { return false }
        return maxPanelHeight < Self.compactChromeHeight + Self.minCompactListHeight
    }

    /// Allow the full scene and name chip to fit as the HUD widens, while
    /// keeping most of the scroller available for results on short panels.
    private var roomMetrics: (expanded: CGFloat, collapsed: CGFloat)? {
        let width = scrollerSize.width - 24
        guard !isUltraCompact, width > 0, scrollerSize.height > 0 else { return nil }
        let natural = ThemeRoomScene.heightClearingChip(width: width)
        let expanded = min(natural, scrollerSize.height * 0.45)
        guard expanded >= Self.minRoomHeight else { return nil }
        return (expanded, Self.roomCollapsedHeight)
    }

    /// How much of the top of the list region the room hides.
    private var roomCoverHeight: CGFloat {
        guard let room = roomMetrics else { return 0 }
        return Self.roomTopPadding + room.expanded + (room.collapsed - room.expanded) * roomFold.shownCollapse
    }

    /// The keyboard-highlighted row previews in the room; otherwise the theme in effect.
    private var roomTheme: ThemeManager.ThemeInfo? {
        if isSearchFocused, let id = keyboardSelection?.themeID,
           let theme = themeManager.availableThemes.first(where: { $0.id == id }) {
            return theme
        }
        return currentThemeInfo
    }

    private enum ScrollTarget: Hashable {
        case current(String)
        case favorite(String)
        case theme(String)

        var themeID: String {
            switch self {
            case .current(let id), .favorite(let id), .theme(let id): return id
            }
        }
    }

    enum ThemePickerScope: String, CaseIterable {
        case tab = "Tab"
        case window = "Window"
        case global = "Global"

        var displayName: String {
            switch self {
            case .tab: return String(localized: "Tab", comment: "Theme picker scope: apply to current tab")
            case .window: return String(localized: "Window", comment: "Theme picker scope: apply to current window")
            case .global: return String(localized: "Global", comment: "Theme picker scope: apply globally")
            }
        }
    }

    var body: some View {
        // Positioning + dragging is handled by the hosting DraggableHUDContainer
        // in `.hud` mode; `.sheet` mode is used as a fallback when the HUD area
        // is too short to display a selectable row (e.g., tabletop + bottom tabs).
        Group {
            switch style {
            case .hud:
                pickerContent
            case .sheet:
                sheetContent
            }
        }
            .onDisappear {
                arrowKeyRepeatManager.stop()
            }
            .onChange(of: searchText) { _, _ in
                arrowKeyRepeatManager.stop()
                keyboardSelection = pendingLocate ?? navigationRows.first?.id
                pendingLocate = nil
            }
            .onChange(of: navigationRows.map(\.id)) { _, ids in
                if let keyboardSelection, !ids.contains(keyboardSelection) {
                    self.keyboardSelection = ids.first
                }
            }
            .onChange(of: currentThemeInfo?.id) { _, _ in roomFold.themeChanged(reduceMotion: reduceMotion) }
            // Awaits the background parse if the picker is opened before it
            // lands; normally it has already finished and this returns at once.
            .task { await themeManager.ensureThemesLoaded() }
    }

    private var pickerContent: some View {
        VStack(spacing: 0) {
            // Outside the ScrollView so the HUD stays draggable by its header;
            // hidden in ultra-compact mode where the drag handle and close
            // button share the search row below.
            if !isUltraCompact {
                pickerHeader
            }

            if !scrollsScope {
                scopePicker
            }

            // Always kept at the same structural slot (and searchFieldBox at
            // the same HStack slot) so SidebarSearchField stays mounted and
            // retains first responder when the software keyboard shrinks height.
            pickerSearchRow

            Divider()

            // Theme list (plus scope picker when compact) takes what the chrome leaves.
            themeScroller(scopeInList: scrollsScope)
                .frame(maxHeight: .infinity)
        }
        .frame(width: panelSize.width, height: panelSize.height)
        // Keep terminal text from showing through the theme names and swatches.
        .background(sheetThemeColors?.background ?? .clear)
        .background(Color(uiColor: .systemBackground))
        .floatingPanelGlass()
        // Theme shortcut / Escape dismissal is handled by host-level UIKeyCommands in
        // DraggableHUDContainer — a SwiftUI .onKeyPress here is preempted on macOS by
        // the app's registered theme menu shortcut.
    }

    private var sheetContent: some View {
        NavigationStack {
            VStack(spacing: 0) {
                scopePicker
                    .padding(.top, 12)

                searchFieldBox
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)

                Divider()

                themeScroller(scopeInList: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background((sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground)).ignoresSafeArea())
            .navigationTitle("Theme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Done") { isPresented = false }
                }
            }
        }
    }

    // MARK: - Room

    /// The list with the room floating over its top. The list reserves the
    /// expanded room, so rows stay attached as the room shrinks to a band.
    private func themeScroller(scopeInList: Bool) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(spacing: 0) {
                        if scopeInList {
                            scopePicker
                                .padding(.top, 8)
                        }
                        themeListContent(proxy: proxy)
                    }
                }
                #if !os(visionOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
                .themeRoomScrolling(roomFold, inset: roomMetrics.map { $0.expanded + Self.roomTopPadding } ?? 0,
                                    range: roomMetrics.map { $0.expanded - $0.collapsed } ?? 0)
                // The panel is translucent, so rows passing under the room are cut off
                // rather than covered, a little below its edge. The list's own top
                // padding keeps that gap clear of the first row at rest.
                .mask {
                    Rectangle().padding(.top, roomCoverHeight + (roomMetrics == nil ? 0 : 4))
                }
                // Reset the scroll offset even when narrowing the query keeps
                // the same first match. The search field stays mounted.
                .id(searchText)
                .onChange(of: keyboardSelection) { _, target in
                    guard let target else { return }
                    // Centering a short result set leaves a gap below the room.
                    // Only scroll far enough to reveal the highlighted row.
                    proxy.scrollTo(target, anchor: selectionAnchor(for: target))
                }

                if let room = roomMetrics {
                    roomHeader(room, proxy: proxy)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { scrollerSize = $0 }
        }
    }

    private func roomHeader(_ room: (expanded: CGFloat, collapsed: CGFloat), proxy: ScrollViewProxy) -> some View {
        ThemeRoomHeader(
            theme: roomTheme,
            fold: roomFold,
            expandedHeight: room.expanded,
            collapsedHeight: room.collapsed,
            slotSymbol: nil,
            onLocate: { locateRoomTheme(proxy: proxy) }
        )
        .padding(.horizontal, 12)
        .padding(.top, Self.roomTopPadding)
        // Masked rows still take taps; keep the gutters around the room from reaching them.
        .background(Color.primary.opacity(0.001))
    }

    private func selectionAnchor(for target: ScrollTarget) -> UnitPoint? {
        // Keep locate-in-catalog behavior when jumping past pinned sections.
        if searchText.isEmpty, case .theme = target { return .center }
        return nil
    }

    private func locateRoomTheme(proxy: ScrollViewProxy) {
        guard let theme = roomTheme else { return }
        roomFold.setPeek(false, reduceMotion: reduceMotion)
        let target = ScrollTarget.theme(theme.id)
        if filteredThemes.contains(where: { $0.id == theme.id }) {
            keyboardSelection = target
            withAnimation { proxy.scrollTo(target, anchor: selectionAnchor(for: target)) }
        } else {
            pendingLocate = target
            searchText = ""
        }
    }

    private var pickerHeader: some View {
        HStack {
            Text("Theme")
                .font(.headline)
                .fontWeight(.semibold)

            Spacer()

            closeButton
        }
        .padding(.leading, 16)
        .padding(.trailing, PanelTouch.isTouchPlatform ? 6 : 16)
        .padding(.top, PanelTouch.isTouchPlatform ? 4 : 12)
        .padding(.bottom, PanelTouch.isTouchPlatform ? 0 : 8)
    }

    private var closeButton: some View {
        Button(action: { isPresented = false }) {
            Image(systemName: "xmark.circle.fill")
                .font(.title2)
                .foregroundColor(.secondary)
                .panelTouchTarget(PanelTouch.isTouchPlatform)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.escape, modifiers: [])
        .accessibilityLabel(Text("Close"))
    }

    private var scopePicker: some View {
        Picker("Scope", selection: $scope) {
            ForEach(ThemePickerScope.allCases, id: \.self) { s in
                Text(s.displayName).tag(s)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var pickerSearchRow: some View {
        HStack(spacing: isUltraCompact ? 6 : 0) {
            if isUltraCompact {
                // Non-control drag handle so the HUD remains repositionable when
                // the header collapses onto this single row.
                Image(systemName: "line.3.horizontal")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 36)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }

            searchFieldBox

            if isUltraCompact {
                closeButton
            }
        }
        .padding(.leading, isUltraCompact ? 10 : 16)
        .padding(.trailing, isUltraCompact ? (PanelTouch.isTouchPlatform ? 4 : 10) : 16)
        .padding(.top, isUltraCompact ? 4 : 0)
        .padding(.bottom, isUltraCompact ? 4 : 12)
    }

    private var searchFieldBox: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            SidebarSearchField(
                text: $searchText,
                placeholder: String(localized: "Search themes"),
                fontSize: 17,
                canFocus: isPresented,
                focusRequestID: shouldAutoFocusSearch ? 1 : 0,
                onMoveUpBegan: { beginKeyboardMovement(by: -1, direction: .up) },
                onMoveUpEnded: { arrowKeyRepeatManager.stop(direction: .up) },
                onMoveDownBegan: { beginKeyboardMovement(by: 1, direction: .down) },
                onMoveDownEnded: { arrowKeyRepeatManager.stop(direction: .down) },
                onEscape: { isPresented = false },
                onSubmit: activateKeyboardSelection,
                onFocusChange: { focused in
                    DispatchQueue.main.async {
                        isSearchFocused = focused
                        if !focused { arrowKeyRepeatManager.stop() }
                    }
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            if !searchText.isEmpty {
                Button(action: { searchText = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .panelTouchTarget(PanelTouch.isTouchPlatform, minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, PanelTouch.isTouchPlatform ? 8 : 10)
        .background(Color.primary.opacity(0.08))
        .cornerRadius(8)
    }

    @ViewBuilder
    private func themeListContent(proxy: ScrollViewProxy) -> some View {
        LazyVStack(spacing: 4) {
            // Current override info (if any)
            if let overrideInfo = currentOverrideInfo {
                overrideInfoSection(overrideInfo)
            }

            // Tap the pinned theme to reveal it in the full list.
            if searchText.isEmpty, let current = currentThemeInfo {
                currentSection(current) {
                    keyboardSelection = .theme(current.id)
                    withAnimation {
                        proxy.scrollTo(ScrollTarget.theme(current.id), anchor: .center)
                    }
                }
            }

            // Favorites section
            if searchText.isEmpty, !visibleFavoriteThemes.isEmpty {
                favoritesSection(visibleFavoriteThemes)
            }

            // All themes (filtered)
            themesSection
        }
        .padding(.vertical, 8)
    }

    // MARK: - Current Override Info

    private var currentOverrideInfo: (themeName: String, source: ThemeOverrideManager.ThemeSource)? {
        let (themeName, source) = overrideManager.resolveTheme(tabId: currentTabId, windowId: windowId)
        if source != .global {
            return (themeName, source)
        }
        return nil
    }

    @ViewBuilder
    private func overrideInfoSection(_ info: (themeName: String, source: ThemeOverrideManager.ThemeSource)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "paintbrush.fill")
                    .foregroundColor(.accentColor)
                Text("Current Override")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                Spacer()
            }

            HStack {
                Text(info.themeName)
                    .font(.subheadline)
                    .fontWeight(.medium)

                Text("(\(info.source == .tab ? String(localized: "Tab", comment: "Theme override source: tab") : String(localized: "Window", comment: "Theme override source: window")))")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button("Clear") {
                    clearCurrentOverride()
                }
                .font(.caption)
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.1))
        .cornerRadius(8)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func clearCurrentOverride() {
        if let tabId = currentTabId, overrideManager.hasTabOverride(tabId: tabId) {
            overrideManager.clearTabOverride(tabId: tabId)
        } else if overrideManager.hasWindowOverride(windowId: windowId) {
            overrideManager.clearWindowOverride(windowId: windowId)
        }
    }

    // MARK: - Current Section

    private var currentThemeInfo: ThemeManager.ThemeInfo? {
        let (currentName, _) = overrideManager.resolveTheme(tabId: currentTabId, windowId: windowId)
        return themeManager.availableThemes.first { $0.name == currentName }
    }

    @ViewBuilder
    private func currentSection(_ theme: ThemeManager.ThemeInfo, onTap: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.accentColor)
                Text("Current")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            themeRow(theme, isFavorite: favoriteManager.isFavorite(theme.id),
                     target: .current(theme.id), onTap: onTap)
                .id(ScrollTarget.current(theme.id))

            Divider()
                .padding(.vertical, 4)
        }
    }

    // MARK: - Favorites Section

    private var visibleFavoriteThemes: [ThemeManager.ThemeInfo] {
        let currentThemeId = currentThemeInfo?.id
        return favoriteManager.favoriteThemes().filter { $0.id != currentThemeId }
    }

    @ViewBuilder
    private func favoritesSection(_ themes: [ThemeManager.ThemeInfo]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "star.fill")
                    .foregroundColor(.yellow)
                Text("Favorites")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            ForEach(themes) { theme in
                themeRow(theme, isFavorite: true, target: .favorite(theme.id))
                    .id(ScrollTarget.favorite(theme.id))
            }

            Divider()
                .padding(.vertical, 4)
        }
    }

    // MARK: - Themes Section

    private var filteredThemes: [ThemeManager.ThemeInfo] {
        let allThemes = themeManager.availableThemes
        if searchText.isEmpty {
            return allThemes
        }
        return allThemes.filter { theme in
            theme.name.localizedCaseInsensitiveContains(searchText) ||
            theme.family.localizedCaseInsensitiveContains(searchText)
        }
    }

    @ViewBuilder
    private var themesSection: some View {
        let themes = filteredThemes
        if themes.isEmpty {
            Text("No themes found")
                .foregroundColor(.secondary)
                .padding()
        } else {
            ForEach(themes) { theme in
                themeRow(theme, isFavorite: favoriteManager.isFavorite(theme.id), target: .theme(theme.id))
                    .id(ScrollTarget.theme(theme.id))
            }
        }
    }

    // MARK: - Theme Row

    @ViewBuilder
    private func themeRow(_ theme: ThemeManager.ThemeInfo, isFavorite: Bool,
                          target: ScrollTarget, onTap: (() -> Void)? = nil) -> some View {
        Button(action: {
            if let onTap {
                onTap()
            } else {
                selectTheme(theme, target: target)
            }
        }) {
            HStack(spacing: 12) {
                // Color preview
                colorPreview(theme)

                // Theme name
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.displayName)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if theme.family != theme.displayName {
                        Text(theme.family)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                // Current indicator
                if isCurrentTheme(theme) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.accentColor)
                }

                // Favorite button
                Button(action: { toggleFavorite(theme) }) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .foregroundColor(isFavorite ? .yellow : .secondary.opacity(0.5))
                        .panelTouchTarget(PanelTouch.isTouchPlatform, minWidth: 40, minHeight: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite
                    ? Text("Remove from Favorites")
                    : Text("Add to Favorites"))
            }
            .padding(.leading, 12)
            .padding(.trailing, PanelTouch.isTouchPlatform ? 4 : 12)
            .padding(.vertical, PanelTouch.isTouchPlatform ? 4 : 8)
            .contentShape(Rectangle())
            .background(isSearchFocused && keyboardSelection == target
                        ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.001))
        }
        .buttonStyle(.plain)
    }

    private func colorPreview(_ theme: ThemeManager.ThemeInfo) -> some View {
        HStack(spacing: 2) {
            // Background color
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(hex: theme.colors.background) ?? .black)
                .frame(width: 20, height: 20)

            // Foreground color
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(hex: theme.colors.foreground) ?? .white)
                .frame(width: 20, height: 20)

            // First palette color (if available)
            if let firstPalette = theme.colors.palette.first {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(hex: firstPalette) ?? .gray)
                    .frame(width: 20, height: 20)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05))
        .cornerRadius(6)
    }

    private func isCurrentTheme(_ theme: ThemeManager.ThemeInfo) -> Bool {
        let (currentTheme, _) = overrideManager.resolveTheme(tabId: currentTabId, windowId: windowId)
        return theme.name == currentTheme
    }

    // MARK: - Actions

    private var navigationRows: [(id: ScrollTarget, theme: ThemeManager.ThemeInfo)] {
        var rows: [(id: ScrollTarget, theme: ThemeManager.ThemeInfo)] = []
        if searchText.isEmpty {
            if let current = currentThemeInfo {
                rows.append((.current(current.id), current))
            }
            rows += visibleFavoriteThemes.map { (.favorite($0.id), $0) }
        }
        rows += filteredThemes.map { (.theme($0.id), $0) }
        return rows
    }

    private func beginKeyboardMovement(by offset: Int, direction: ArrowKeyRepeatManager.Direction) {
        moveKeyboardSelection(by: offset)
        arrowKeyRepeatManager.start(direction: direction) {
            moveKeyboardSelection(by: offset)
        }
    }

    private func moveKeyboardSelection(by offset: Int) {
        let rows = navigationRows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == keyboardSelection }
        let nextIndex = index.map { min(max($0 + offset, 0), rows.count - 1) } ?? 0
        keyboardSelection = rows[nextIndex].id
    }

    private func activateKeyboardSelection() {
        let rows = navigationRows
        guard let row = rows.first(where: { $0.id == keyboardSelection }) ?? rows.first else { return }
        if case .current = row.id {
            arrowKeyRepeatManager.stop()
            keyboardSelection = .theme(row.theme.id)
        } else {
            selectTheme(row.theme, target: row.id)
        }
    }

    /// Stays open so the room repaints and the next theme is a tap away.
    private func selectTheme(_ theme: ThemeManager.ThemeInfo, target: ScrollTarget) {
        arrowKeyRepeatManager.stop()
        // A tap can leave search focused, so the room still follows the
        // highlighted row. Keep it in sync with the theme we apply.
        keyboardSelection = isSearchFocused ? target : nil
        onThemeSelected(theme.name, scope)
    }

    private func toggleFavorite(_ theme: ThemeManager.ThemeInfo) {
        favoriteManager.toggleFavorite(theme.id)
    }

}

extension HUDResizing {
    static let themePicker = HUDResizing(
        minSize: CGSize(width: 280, height: 240),
        widthKey: Settings.Window.themePickerHUDWidth,
        heightKey: Settings.Window.themePickerHUDHeight)
}
