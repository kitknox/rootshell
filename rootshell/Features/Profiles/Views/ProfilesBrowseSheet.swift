//
//  ProfilesBrowseSheet.swift
//  rootshell
//
//  Sheet for browsing and managing connection profiles
//

import SwiftUI

// MARK: - Selection Result

/// Result of selecting a profile from the browse sheet
struct ProfileSelection {
    let profile: ConnectionProfile
    let splitOption: SSHConnectionView.SplitOption
}

// MARK: - Tag Item (for FilterChipBar)

/// Wraps a tag name as an Identifiable item for use with FilterChipBar.
private struct TagItem: Identifiable {
    let name: String
    var id: String { name }
}

// MARK: - Profiles Browse Sheet

/// Sheet for browsing connection profiles with folder and tag organization
struct ProfilesBrowseSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var splitOption: SSHConnectionView.SplitOption = .newTab
    @State private var folderPath: [ProfileFolderRoute] = []

    var onProfileSelected: ((ProfileSelection) -> Void)? = nil

    var body: some View {
        NavigationStack(path: $folderPath) {
            ProfilesBrowser(
                splitOption: $splitOption,
                folderPath: $folderPath,
                embedded: false,
                onProfileSelected: { profile, option in
                    onProfileSelected?(ProfileSelection(profile: profile, splitOption: option))
                    dismiss()
                },
                onCancel: { dismiss() }
            )
        }
        .profileShortcutEditorHost()
        .overlay {
            Button("") {
                if folderPath.isEmpty { dismiss() } else { folderPath.removeLast() }
            }
            .keyboardShortcut(.escape, modifiers: [])
            .opacity(0)
            .accessibilityHidden(true)
        }
    }
}

struct ProfileFolderRoute: Hashable {
    let path: String
}

struct ProfilesBrowser: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Binding var splitOption: SSHConnectionView.SplitOption
    @Binding var folderPath: [ProfileFolderRoute]
    let embedded: Bool
    let onProfileSelected: (ConnectionProfile, SSHConnectionView.SplitOption) -> Void
    var onProfileNewWindow: ((ConnectionProfile) -> Void)? = nil
    let onCancel: () -> Void

    private var showsKeys: Bool { KeyboardTracker.shared.isHardwareKeyboard || navigatedByKey }
    private var activeFolder: String { folderPath.last?.path ?? "" }
    private var profileManager: ConnectionProfileManager { ConnectionProfileManager.shared }
    private var availableTags: [ProfileTag] {
        profileManager.tags(showAllPlatforms: showAllPlatforms)
    }

    // State
    @State private var searchQuery: String = ""
    @State private var selectedTags: Set<String> = []
    @State private var showAllPlatforms = false
    @State private var showTagFilter: Bool = false
    @Setting(Settings.Connections.profilesSortOrder) private var sortOrder
    @State private var showingNewProfileSheet: Bool = false
    @State private var editingProfile: ConnectionProfile?
    @State private var profileToDelete: ConnectionProfile?
    // Focus state for search field
    @State private var isSearchFocused: Bool = false
    @State private var searchBarFrame: CGRect = .zero

    @FocusState private var focusedList: String?

    // Keyboard navigation
    @State private var highlightedID: String?
    @State private var navigatedByKey = false
    @State private var scrollTargetID: String?
    @State private var searchFocusRequestID: Int = 0
    @State private var arrowKeyRepeatManager = ArrowKeyRepeatManager()
    @State private var pendingFocusTask: Task<Void, Never>?

    // MARK: - Navigable Items

    private enum NavigableItem: Identifiable {
        case folder(ProfileFolder)
        case profile(ConnectionProfile)

        var id: String {
            switch self {
            case .folder(let f): return "folder:\(f.id)"
            case .profile(let p): return "profile:\(p.id.uuidString)"
            }
        }
    }

    private func navigableItems(in folder: String) -> [NavigableItem] {
        var items: [NavigableItem] = []
        if searchQuery.isEmpty && selectedTags.isEmpty {
            items.append(contentsOf: filteredFolders(in: folder).map { .folder($0) })
        }
        items.append(contentsOf: filteredProfiles(in: folder).map { .profile($0) })
        return items
    }

    var body: some View {
        profileListView(folder: "")
            .navigationDestination(for: ProfileFolderRoute.self) { route in
                profileListView(folder: route.path)
            }
            .onDisappear {
                arrowKeyRepeatManager.stop()
                pendingFocusTask?.cancel()
                pendingFocusTask = nil
            }
            .onChange(of: folderPath) { _, _ in
                resetSelection()
                isSearchFocused = false
                scheduleSearchFocus(for: activeFolder)
            }
            .onChange(of: KeyboardTracker.shared.isHardwareKeyboard) { _, connected in
                navigatedByKey = false
                arrowKeyRepeatManager.stop()
                if connected { scheduleSearchFocus(for: activeFolder) }
            }
            .onChange(of: isSearchFocused) { _, _ in arrowKeyRepeatManager.stop() }
            .onChange(of: searchQuery) { _, _ in
                resetSelection()
            }
            .onChange(of: selectedTags) { _, _ in
                resetSelection()
            }
            .onChange(of: Set(availableTags.map(\.name))) { _, names in
                selectedTags.formIntersection(names)
                if names.isEmpty { showTagFilter = false }
            }
            .onChange(of: profileManager.hasUnavailableProfiles) { _, hasUnavailable in
                if !hasUnavailable { showAllPlatforms = false }
            }
            .onChange(of: showAllPlatforms) { _, _ in
                resetSelection()
            }
            .onChange(of: sortOrder) { _, _ in
                resetSelection()
            }
            .navigationDestination(isPresented: $showingNewProfileSheet) {
                ProfileEditorSheet(folderPath: activeFolder, embedded: true)
            }
            .navigationDestination(item: $editingProfile) { profile in
                ProfileEditorSheet(profile: profile, embedded: true)
            }
    }

    // MARK: - Profile List View

    @ViewBuilder
    private func profileListView(folder: String) -> some View {
        let filtering = !searchQuery.isEmpty || !selectedTags.isEmpty
        let folders = filtering ? [] : filteredFolders(in: folder)
        let profiles = filteredProfiles(in: folder)
        let ids = folders.map { NavigableItem.folder($0).id } + profiles.map { NavigableItem.profile($0).id }
        let showSelection = folder == activeFolder && showsKeys
        let selectedID = showSelection ? (highlightedID ?? ids.first) : nil

        ScrollViewReader { scrollProxy in
            List {
                if !embedded {
                    Section("Open As") {
                        Picker("Open As", selection: $splitOption) {
                            ForEach(SSHConnectionView.SplitOption.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .themedRow()
                    }
                }

                // Search section
                searchSection(in: folder)

                // Folders in current location
                foldersSection(folders, selectedID: selectedID)

                // Profiles in current location
                profilesSection(profiles, selectedID: selectedID)

                // No results message
                if ids.isEmpty { noResultsSection }
            }
            .themedList()
            .listStyle(.insetGrouped)
            #if !os(visionOS)
            .scrollDismissesKeyboard(KeyboardTracker.shared.isHardwareKeyboard ? .never : .immediately)
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                    guard !searchBarFrame.contains(tap.location) else { return }
                    isSearchFocused = false
                },
                including: folder == activeFolder && isSearchFocused && !KeyboardTracker.shared.isHardwareKeyboard
                    ? .all : .subviews
            )
            .focusable()
            .focusEffectDisabled()
            .focused($focusedList, equals: folder)
            .onKeyPress(phases: [.down, .up]) { press in
                handleListKey(press, in: folder, scrollProxy: scrollProxy)
            }
            .onChange(of: focusedList) { _, _ in arrowKeyRepeatManager.stop() }
            #endif
            .onDisappear { arrowKeyRepeatManager.stop() }
            .onChange(of: ids) { previous, current in
                guard folder == activeFolder else { return }
                arrowKeyRepeatManager.stop()
                guard let id = highlightedID, !current.contains(id) else { return }
                let index = previous.firstIndex(of: id) ?? 0
                highlightedID = current.isEmpty ? nil : current[min(index, current.count - 1)]
            }
            .onChange(of: scrollTargetID) { _, target in
                guard folder == activeFolder, let target else { return }
                scrollProxy.scrollTo(target)
            }
        }
        .confirmationDialog(
            "Delete Profile",
            isPresented: Binding(
                get: { activeFolder == folder && profileToDelete != nil },
                set: { if !$0 { profileToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: profileToDelete
        ) { profile in
            Button("Delete", role: .destructive) {
                deleteProfile(profile)
                profileToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                profileToDelete = nil
            }
        } message: { profile in
            Text("Are you sure you want to delete \"\(profile.name)\"?")
        }
        .navigationTitle(folder.isEmpty ? "Profiles" : folderName(from: folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                }
            }

            if profileManager.hasUnavailableProfiles {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Toggle("Show All Platforms", isOn: $showAllPlatforms)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Platform Filter")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingNewProfileSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
    }

    #if !os(visionOS)
    private func handleListKey(_ press: KeyPress, in folder: String, scrollProxy: ScrollViewProxy) -> KeyPress.Result {
        guard folder == activeFolder, !isSearchFocused, !showTagFilter,
              profileToDelete == nil, editingProfile == nil, !showingNewProfileSheet else { return .ignored }
        let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
        let backTab = press.key == .tab && modifiers == .shift
        let slash = (press.characters == "/" || press.key == "/") && modifiers.subtracting(.shift).isEmpty
        if press.phase == .down && (backTab || slash) {
            focusedList = nil
            scrollProxy.scrollTo(searchID(for: folder), anchor: .top)
            isSearchFocused = true
            searchFocusRequestID &+= 1
            return .handled
        }

        let direction: ArrowKeyRepeatManager.Direction?
        let shortcut = PositionalKeyMap.shortcutKey(for: String(press.key.character))
        switch (press.key, shortcut) {
        case (.downArrow, _), (_, "j"): direction = .down
        case (.upArrow, _), (_, "k"): direction = .up
        case (.return, _), (.home, _), (.end, _): direction = nil
        default: return .ignored
        }
        if press.phase == .up {
            guard let direction, arrowKeyRepeatManager.activeDirection == direction else { return .ignored }
            arrowKeyRepeatManager.stop(direction: direction)
            return .handled
        }
        guard modifiers.isEmpty else { return .ignored }
        if let direction {
            startMoving(direction)
        } else if press.key == .return {
            return activateHighlightedItem() ? .handled : .ignored
        } else {
            arrowKeyRepeatManager.stop()
            move(press.key == .home ? .first : .last)
        }
        return .handled
    }
    #endif

    // MARK: - Search Section

    @ViewBuilder
    private func searchSection(in folder: String) -> some View {
        Section {
            Group {
                searchBar(in: folder)

                if !selectedTags.isEmpty {
                    activeTagChips
                }
            }
            .themedRow()
        } footer: {
            #if !os(visionOS)
            if folder == activeFolder && showsKeys {
                HStack(spacing: 12) {
                    if isSearchFocused {
                        KeyHintBadge(key: "Tab", label: String(localized: "List"), compact: true)
                    } else {
                        KeyHintBadge(key: "/", label: String(localized: "Search"), compact: true)
                    }
                    KeyHintBadge(key: "↑↓", label: String(localized: "Move"), compact: true)
                    KeyHintBadge(key: "↩", label: String(localized: "Open"), compact: true)
                }
            }
            #endif
        }
    }

    private func searchFocusBinding(for folder: String) -> Binding<Bool> {
        Binding(
            get: { folder == activeFolder && isSearchFocused },
            set: { newValue in
                guard folder == activeFolder else { return }
                isSearchFocused = newValue
            }
        )
    }

    // MARK: - Search Bar

    private func searchID(for folder: String) -> String { "profiles-search:\(folder)" }

    private func searchBar(in folder: String) -> some View {
        BrowseSearchBar(
            searchQuery: $searchQuery,
            placeholder: String(localized: "Search profiles..."),
            focusedBinding: searchFocusBinding(for: folder),
            focusRequestID: searchFocusRequestID,
            onEscape: { handleEscapeKey() },
            onMoveUp: { startMoving(.up) },
            onMoveDown: { startMoving(.down) },
            onTab: {
                pendingFocusTask?.cancel()
                isSearchFocused = false
                navigatedByKey = true
                // Allow UIKit to resign the field before SwiftUI claims list focus.
                pendingFocusTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled, activeFolder == folder, !isSearchFocused else { return }
                    focusedList = folder
                }
            },
            onMoveToBoundary: { first in
                arrowKeyRepeatManager.stop()
                move(first ? .first : .last)
            },
            onStopMoveUp: { arrowKeyRepeatManager.stop(direction: .up) },
            onStopMoveDown: { arrowKeyRepeatManager.stop(direction: .down) },
            onSubmit: { activateHighlightedItem() }
        ) {
            // Tag filter button (only show if tags exist)
            if !availableTags.isEmpty {
                Button {
                    isSearchFocused = false
                    showTagFilter = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "tag")
                            .font(.title3)
                        if !selectedTags.isEmpty {
                            Circle()
                                .fill(.tint)
                                .frame(width: 8, height: 8)
                                .offset(x: 2, y: -2)
                        }
                    }
                }
                .accessibilityLabel("Filter by Tag")
                .popover(isPresented: $showTagFilter, arrowEdge: .top) {
                    TagFilterPopover(
                        tags: availableTags,
                        selectedTags: $selectedTags
                    )
                    .themedSubSheet(sheetThemeColors)
                }
            }

            MenuWithIcons {
                Picker("Sort By", selection: $sortOrder) {
                    ForEach(ProfileSortOrder.allCases, id: \.rawValue) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                if SettingPinActions.hasActions(for: Settings.Connections.profilesSortOrder.erased) {
                    Section {
                        SettingPinActions(definition: Settings.Connections.profilesSortOrder.erased)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.title3)
            }
        }
        .id(searchID(for: folder))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            if folder == activeFolder { searchBarFrame = frame }
        }
        .onAppear {
            guard folder == activeFolder, focusedList != folder else { return }
            scheduleSearchFocus(for: folder)
        }
    }

    // MARK: - Active Tag Chips

    private var activeTagChips: some View {
        FilterChipBar(
            items: Array(selectedTags).sorted().map { TagItem(name: $0) },
            label: { $0.name },
            icon: { _ in
                Image(systemName: "tag.fill")
                    .font(.caption2)
            },
            onRemove: { selectedTags.remove($0.name) }
        )
    }

    // MARK: - Folders Section

    @ViewBuilder
    private func foldersSection(_ subfolders: [ProfileFolder], selectedID: String?) -> some View {
        if !subfolders.isEmpty {
            Section("Folders") {
                ForEach(subfolders) { folder in
                    Button {
                        navigateIntoFolder(folder.path)
                    } label: {
                        FolderRow(folder: folder)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .profileBrowserRow(id: NavigableItem.folder(folder).id, selectedID: selectedID)
                }
            }
        }
    }

    // MARK: - Profiles Section

    @ViewBuilder
    private func profilesSection(_ profiles: [ConnectionProfile], selectedID: String?) -> some View {
        if !profiles.isEmpty {
            Section(searchQuery.isEmpty && selectedTags.isEmpty ? "Profiles" : "Results") {
                ForEach(profiles) { profile in
                    ProfileRow(profile: profile)
                        .prefetchesDNS(for: profile)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                profileToDelete = profile
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button {
                                editingProfile = profile
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.blue)

                            Button {
                                duplicateProfile(profile)
                            } label: {
                                Label("Duplicate", systemImage: "doc.on.doc")
                            }
                            .tint(.orange)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectProfile(profile)
                        }
                        .contextMenuWithIcons {
                            profileContextMenu(profile)
                        }
                        .profileBrowserRow(id: NavigableItem.profile(profile).id, selectedID: selectedID)
                }
            }
        }
    }

    // MARK: - No Results Section

    @ViewBuilder
    private var noResultsSection: some View {
        Section {
            Group {
                if !searchQuery.isEmpty || !selectedTags.isEmpty {
                    NoResultsRow(message: "No profiles match your search")
                } else {
                    NoResultsRow(icon: "star", message: "No profiles yet")
                    Button {
                        showingNewProfileSheet = true
                    } label: {
                        Label("Create Profile", systemImage: "plus")
                    }
                }
            }
            .themedRow()
        }
    }

    // MARK: - Context Menu

    @ViewBuilder
    private func profileContextMenu(_ profile: ConnectionProfile) -> some View {
        if let onProfileNewWindow, profile.isAvailableOnCurrentPlatform {
            Button {
                onProfileNewWindow(profile)
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
            Divider()
        }

        if HostAddressCopyActions.hasActions(
            hostname: profile.sshConfig.host,
            ipAddress: nil
        ) {
            HostAddressCopyActions(hostname: profile.sshConfig.host)
            Divider()
        }

        Button {
            editingProfile = profile
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        Button {
            duplicateProfile(profile)
        } label: {
            Label("Duplicate", systemImage: "doc.on.doc")
        }

        Divider()

        ForgetRemoteScreenSnapshotButton(profileID: profile.id)

        Button(role: .destructive) {
            profileToDelete = profile
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: - Filtering

    private func filteredFolders(in parentPath: String) -> [ProfileFolder] {
        profileManager.subfolders(of: parentPath, showAllPlatforms: showAllPlatforms)
    }

    private func filteredProfiles(in folder: String) -> [ConnectionProfile] {
        var profiles: [ConnectionProfile]

        if !searchQuery.isEmpty {
            // Search across all profiles
            profiles = profileManager.profiles(matching: searchQuery)
        } else if !selectedTags.isEmpty {
            // Filter by tags across all profiles
            profiles = profileManager.profiles.filter { profile in
                !selectedTags.isDisjoint(with: profile.tags)
            }
        } else {
            // Show profiles in current folder only
            profiles = profileManager.profiles(inFolder: folder)
        }

        return profiles.filter { showAllPlatforms || $0.isAvailableOnCurrentPlatform }
            .sorted(by: sortOrder.compare)
    }

    // MARK: - Actions

    @discardableResult
    private func activateHighlightedItem() -> Bool {
        let items = navigableItems(in: activeFolder)
        arrowKeyRepeatManager.stop()
        guard let item = items.first(where: { $0.id == highlightedID }) ?? items.first else { return false }
        switch item {
        case .folder(let folder):
            navigateIntoFolder(folder.path)
        case .profile(let profile):
            selectProfile(profile)
        }
        return true
    }

    private func selectProfile(_ profile: ConnectionProfile) {
        guard profile.isAvailableOnCurrentPlatform else {
            editingProfile = profile
            return
        }
        onProfileSelected(profile, splitOption)
    }

    private func duplicateProfile(_ profile: ConnectionProfile) {
        _ = try? profileManager.duplicateProfile(id: profile.id)
    }

    private func deleteProfile(_ profile: ConnectionProfile) {
        try? profileManager.deleteProfile(id: profile.id)
    }

    private func folderName(from path: String) -> String {
        guard let lastSlash = path.lastIndex(of: "/") else {
            return path
        }
        return String(path[path.index(after: lastSlash)...])
    }

    private func handleEscapeKey() {
        if !folderPath.isEmpty {
            navigateToParentFolder()
            return
        }
        onCancel()
    }

    private func restoreSearchFocus() {
        guard KeyboardTracker.shared.isHardwareKeyboard else {
            isSearchFocused = false
            return
        }
        isSearchFocused = true
        searchFocusRequestID &+= 1
    }

    private func scheduleSearchFocus(for folder: String) {
        pendingFocusTask?.cancel()
        pendingFocusTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, activeFolder == folder else { return }
            restoreSearchFocus()
        }
    }

    private func resetSelection() {
        arrowKeyRepeatManager.stop()
        highlightedID = nil
        scrollTargetID = nil
    }

    private enum Movement { case up, down, first, last }

    private func move(_ movement: Movement) {
        let items = navigableItems(in: activeFolder)
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == highlightedID } ?? 0
        let index: Int
        switch movement {
        case .up: index = current == 0 ? items.count - 1 : current - 1
        case .down: index = (current + 1) % items.count
        case .first: index = 0
        case .last: index = items.count - 1
        }
        navigatedByKey = true
        highlightedID = items[index].id
        scrollTargetID = highlightedID
    }

    private func startMoving(_ direction: ArrowKeyRepeatManager.Direction) {
        let movement: Movement = direction == .up ? .up : .down
        move(movement)
        arrowKeyRepeatManager.start(direction: direction) { move(movement) }
    }

    private func navigateIntoFolder(_ path: String) {
        isSearchFocused = false
        folderPath.append(ProfileFolderRoute(path: path))
    }

    private func navigateToParentFolder() {
        guard !folderPath.isEmpty else { return }
        isSearchFocused = false
        folderPath.removeLast()
    }
}

// MARK: - Folder Row

struct FolderRow: View {
    let folder: ProfileFolder

    var body: some View {
        HStack {
            Image(systemName: "folder.fill")
                .foregroundStyle(.tint)
                .frame(width: 24)

            Text(folder.name)

            Spacer()

            Text("\(folder.totalProfileCount)")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Profile Row

struct ProfileRow: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    let profile: ConnectionProfile
    var action: (() -> Void)? = nil

    @ObservedObject private var sessionTracker = SessionTracker.shared
    @ObservedObject private var keybindManager = KeybindManager.shared

    var body: some View {
        rowContent
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack(alignment: .center, spacing: 12) {
            // Icon
            profileIcon

            // Title + subtitle
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .foregroundColor(.primary)

                if profile.connectionProtocol == .local {
                    Text(profile.localConfig?.platform.displayName ?? String(localized: "Unavailable"))
                        .font(.caption)
                        .foregroundStyle(profile.isAvailableOnCurrentPlatform ? Color.secondary : Color.orange)
                    if !profile.isAvailableOnCurrentPlatform {
                        Text("Unavailable on this device · Tap to edit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(profile.displayString)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            // Last screen seen on a Screen Sharing or KVM profile.
            if RemoteScreenSnapshotStore.shared.capturedAt[profile.id] != nil,
               let endpoint = profile.remoteScreenSnapshotEndpoint {
                RemoteScreenProfileThumbnail(profileID: profile.id, endpoint: endpoint)
            }

            // Keyboard shortcut — trailing, sized to read clearly beside the text block
            if let shortcut = keybindManager.shortcutDescription(forProfileID: profile.id) {
                Text(shortcut)
                    .font(.system(.title3, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
            }

            // Key availability warning badge
            ProfileKeyAvailabilityBadge(profile: profile)

            // Active session count
            if let count = sessionTracker.profileSessionCounts[profile.id], count > 0 {
                Text("\(count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private var profileIcon: some View {
        let iconColor: Color = if let colorTag = profile.colorTag {
            color(for: colorTag)
        } else {
            sheetThemeColors?.accentColor ?? .accentColor
        }

        ProfileIconView(storageString: profile.iconName, tint: iconColor, host: profile.sshConfig.host)
            .frame(width: 24)
    }

    private func color(for tag: ProfileColorTag) -> Color {
        switch tag {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .gray: return .gray
        }
    }
}

// MARK: - Tag Filter Popover

struct TagFilterPopover: View {
    let tags: [ProfileTag]
    @Binding var selectedTags: Set<String>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button("Clear") { selectedTags.removeAll() }
                    .disabled(selectedTags.isEmpty)
                    .themedRow()

                ForEach(tags) { tag in
                    Button {
                        toggleTag(tag.name)
                    } label: {
                        HStack {
                            Image(systemName: "tag.fill")
                                .foregroundStyle(.tint)

                            Text(tag.name)
                                .foregroundColor(.primary)

                            Spacer()

                            Text("\(tag.usageCount)")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            if selectedTags.contains(tag.name) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .themedRow()
                }
            }
            .themedList()
            .navigationTitle("Filter by Tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .frame(idealWidth: 320, idealHeight: 360)
    }

    private func toggleTag(_ name: String) {
        if selectedTags.contains(name) {
            selectedTags.remove(name)
        } else {
            selectedTags.insert(name)
        }
    }
}

private extension View {
    func profileBrowserRow(id: String, selectedID: String?) -> some View {
        let selected = id == selectedID
        return self
            .id(id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .modifier(ProfileRowBackground(selected: selected))
    }
}

private struct ProfileRowBackground: ViewModifier {
    @Environment(\.sheetThemeColors) private var colors
    let selected: Bool

    func body(content: Content) -> some View {
        if selected {
            let accent = colors?.accentColor ?? .accentColor
            content.listRowBackground(
                ZStack(alignment: .leading) {
                    colors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
                    accent.opacity(0.12)
                    Capsule().fill(accent).frame(width: 3).padding(.vertical, 12)
                }
            )
        } else {
            content.listRowBackground(colors?.rowBackground)
        }
    }
}
