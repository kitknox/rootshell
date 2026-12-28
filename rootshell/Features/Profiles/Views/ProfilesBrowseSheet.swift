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
    @State private var navigationPath: [ProfileRoute] = []

    var onProfileSelected: ((ProfileSelection) -> Void)? = nil

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ProfilesBrowser(
                splitOption: $splitOption,
                navigationPath: $navigationPath,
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
                if navigationPath.isEmpty { dismiss() } else { navigationPath.removeLast() }
            }
            .keyboardShortcut(.escape, modifiers: [])
            .opacity(0)
            .accessibilityHidden(true)
        }
    }
}

/// Push editors on the same stack as folders so dismissing an editor
/// returns to the folder where the action began.
enum ProfileRoute: Hashable {
    case folder(String)
    case create(in: String)
    indirect case edit(ConnectionProfile)
    indirect case duplicate(ConnectionProfile)
}

struct ProfilesBrowser: View {
    @Binding var splitOption: SSHConnectionView.SplitOption
    @Binding var navigationPath: [ProfileRoute]
    let embedded: Bool
    let onProfileSelected: (ConnectionProfile, SSHConnectionView.SplitOption) -> Void
    var onProfileNewWindow: ((ConnectionProfile) -> Void)? = nil
    var onSwitchSession: ((UUID) -> Void)? = nil
    let onCancel: () -> Void

    private var showsKeys: Bool { KeyboardTracker.shared.isHardwareKeyboard || navigatedByKey }
    private var activeFolder: String? {
        guard let last = navigationPath.last else { return "" }
        guard case .folder(let folder) = last else { return nil }
        return folder
    }
    private var profileManager: ConnectionProfileManager { ConnectionProfileManager.shared }
    private var availableTags: [ProfileTag] {
        profileManager.tags(showAllPlatforms: showAllPlatforms)
    }

    // State
    @State private var searchQuery: String = ""
    @State private var selectedTags: Set<String> = []
    @State private var showAllPlatforms = false
    @Setting(Settings.Connections.profilesSortOrder) private var sortOrder
    @State private var profileToDelete: ConnectionProfile?
    @State private var deletionFailure: DeletionFailure?

    private struct DeletionFailure {
        let profile: ConnectionProfile
        let message: String
    }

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

    private func results(in folder: String) -> ProfileBrowseResults {
        ProfileBrowseResults(profileManager.profiles, in: folder, query: searchQuery,
                             tags: selectedTags, showAllPlatforms: showAllPlatforms, order: sortOrder)
    }

    private func navigableItems(_ results: ProfileBrowseResults) -> [NavigableItem] {
        results.folders.map(NavigableItem.folder) + results.profiles.map(NavigableItem.profile)
    }

    var body: some View {
        profileListView(folder: "")
            .navigationDestination(for: ProfileRoute.self) { route in
                switch route {
                case .folder(let path):
                    profileListView(folder: path)
                case .create(let folder):
                    ProfileEditorSheet(folderPath: folder, embedded: true)
                case .edit(let profile):
                    ProfileEditorSheet(profile: profile, embedded: true)
                case .duplicate(let profile):
                    ProfileEditorSheet(duplicating: profile, embedded: true)
                }
            }
            .onDisappear {
                arrowKeyRepeatManager.stop()
                pendingFocusTask?.cancel()
                pendingFocusTask = nil
            }
            .onChange(of: navigationPath) { _, _ in
                resetSelection()
                isSearchFocused = false
                if let activeFolder { scheduleSearchFocus(for: activeFolder) }
            }
            .onChange(of: KeyboardTracker.shared.isHardwareKeyboard) { _, connected in
                navigatedByKey = false
                arrowKeyRepeatManager.stop()
                if connected, let activeFolder { scheduleSearchFocus(for: activeFolder) }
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
    }

    // MARK: - Profile List View

    @ViewBuilder
    private func profileListView(folder: String) -> some View {
        let results = results(in: folder)
        let ids = results.folders.map { NavigableItem.folder($0).id }
            + results.profiles.map { NavigableItem.profile($0).id }
        let showSelection = folder == activeFolder && showsKeys
        let selectedID = showSelection ? (highlightedID ?? ids.first) : nil

        ScrollViewReader { scrollProxy in
            List {
                if !embedded {
                    Section {
                        ConnectionPlacementPicker(
                            selection: $splitOption, options: ConnectionPaneOptions.all.choices
                        )
                            .themedRow()
                    }
                }

                // Search section
                searchSection(in: folder)

                // Folders in current location
                foldersSection(results.folders, selectedID: selectedID)

                // Profiles in current location
                profilesSection(results.profiles, selectedID: selectedID)

                // No results message
                if ids.isEmpty { noResultsSection(in: folder) }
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
        .alert("Couldn’t Delete Profile", isPresented: Binding(
            get: { activeFolder == folder && deletionFailure != nil },
            set: { if !$0 { deletionFailure = nil } }
        ), presenting: deletionFailure) { failure in
            Button("Retry", role: .destructive) {
                Task { @MainActor in deleteProfile(failure.profile) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { failure in
            Text("“\(failure.profile.name)” is still in Profiles. \(failure.message)")
        }
        .navigationTitle(folder.isEmpty ? "Profiles" : folderName(from: folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .topBarLeading) {
                    PanelBarButton.close("Cancel", action: onCancel)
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
                    navigationPath.append(.create(in: folder))
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
    }

    #if !os(visionOS)
    private func handleListKey(_ press: KeyPress, in folder: String, scrollProxy: ScrollViewProxy) -> KeyPress.Result {
        guard folder == activeFolder, !isSearchFocused,
              profileToDelete == nil, deletionFailure == nil else { return .ignored }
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
            if !availableTags.isEmpty {
                tagFilterMenu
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

    // MARK: - Tag Filters

    private var tagFilterMenu: some View {
        MenuWithIcons {
            Button("Clear") { selectedTags.removeAll() }
                .disabled(selectedTags.isEmpty)
            Divider()
            ForEach(availableTags) { tag in
                Toggle("\(tag.name) (\(tag.usageCount))", isOn: Binding(
                    get: { selectedTags.contains(tag.name) },
                    set: { selected in
                        if selected {
                            selectedTags.insert(tag.name)
                        } else {
                            selectedTags.remove(tag.name)
                        }
                    }
                ))
            }
        } label: {
            Label("Filter by Tag", systemImage: selectedTags.isEmpty ? "tag" : "tag.fill")
                .labelStyle(.iconOnly)
                .font(.title3)
        }
        .menuActionDismissBehavior(.disabled)
    }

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
                        FolderRow(folder: folder, showPath: !searchQuery.isEmpty)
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
                    HStack(spacing: 8) {
                        Button { selectProfile(profile) } label: {
                            ProfileRow(profile: profile, showContext: !searchQuery.isEmpty || !selectedTags.isEmpty,
                                       currentFolder: activeFolder)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        ProfileSessionButton(profileID: profile.id, profileName: profile.displayStringWithFolder,
                                             onSwitch: onSwitchSession)
                    }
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
                            navigationPath.append(.edit(profile))
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)

                        Button {
                            navigationPath.append(.duplicate(profile))
                        } label: {
                            Label("Duplicate & Edit", systemImage: "doc.on.doc")
                        }
                        .tint(.orange)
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
    private func noResultsSection(in folder: String) -> some View {
        Section {
            Group {
                if !searchQuery.isEmpty || !selectedTags.isEmpty {
                    NoResultsRow(message: "No profiles match your search")
                } else {
                    NoResultsRow(icon: "star", message: "No profiles yet")
                    Button {
                        navigationPath.append(.create(in: folder))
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
            navigationPath.append(.edit(profile))
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        Button {
            navigationPath.append(.duplicate(profile))
        } label: {
            Label("Duplicate & Edit", systemImage: "doc.on.doc")
        }

        Divider()

        ForgetRemoteScreenSnapshotButton(profileID: profile.id)

        Button(role: .destructive) {
            profileToDelete = profile
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: - Actions

    @discardableResult
    private func activateHighlightedItem() -> Bool {
        guard let activeFolder else { return false }
        let items = navigableItems(results(in: activeFolder))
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
            navigationPath.append(.edit(profile))
            return
        }
        onProfileSelected(profile, splitOption)
    }

    private func deleteProfile(_ profile: ConnectionProfile) {
        do {
            try profileManager.deleteProfile(id: profile.id)
        } catch {
            deletionFailure = DeletionFailure(profile: profile, message: ProfileWriteError.message(for: error))
        }
    }

    private func folderName(from path: String) -> String {
        guard let lastSlash = path.lastIndex(of: "/") else {
            return path
        }
        return String(path[path.index(after: lastSlash)...])
    }

    private func handleEscapeKey() {
        if !navigationPath.isEmpty {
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
        guard let activeFolder else { return }
        let items = navigableItems(results(in: activeFolder))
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
        if searchQuery.isEmpty {
            navigationPath.append(.folder(path))
        } else {
            // A search result can be anywhere in the tree. Back should go
            // to its parent even if the search started in another folder.
            searchQuery = ""
            let parts = path.split(separator: "/")
            navigationPath = parts.indices.map { .folder(parts[...$0].joined(separator: "/")) }
        }
    }

    private func navigateToParentFolder() {
        guard !navigationPath.isEmpty else { return }
        isSearchFocused = false
        navigationPath.removeLast()
    }
}

// MARK: - Folder Row

struct FolderRow: View {
    let folder: ProfileFolder
    let showPath: Bool

    var body: some View {
        HStack {
            Image(systemName: "folder.fill")
                .foregroundStyle(.tint)
                .frame(width: 24)

            Text(showPath ? folder.path : folder.name)

            Spacer()

            Text("\(folder.totalProfileCount)")
                .font(.caption)
                .themedDetail()
        }
    }
}

// MARK: - Profile Row

/// A pill sets a tag apart from the address and folder text.
private struct ProfileTagChip: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fill = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.05)
        Text(text)
            .themedDetail()
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .themedSurface(fill)
            .background(Capsule().fill(fill))
    }
}

struct ProfileRow: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.themeLabels) private var labels
    let profile: ConnectionProfile
    let showContext: Bool
    /// The folder being browsed. Results inside it don't repeat its path.
    let currentFolder: String?

    @ObservedObject private var keybindManager = KeybindManager.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Icon
            profileIcon

            // Title + subtitle
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .foregroundColor(.primary)

                route
                if profile.connectionProtocol == .local && !profile.isAvailableOnCurrentPlatform {
                    Text("Unavailable on this device · Tap to edit")
                        .font(.caption)
                        .themedDetail()
                }
                if showContext {
                    contextLine
                }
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
                    .themedForeground(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
            }

            // Key availability warning badge
            ProfileKeyAvailabilityBadge(profile: profile)
        }
    }

    /// The address and its jump hosts share a line wherever both fit.
    private var route: some View {
        let address = summary
        let jump = profile.sshConfig.jumpChainDisplayName.map { Text("via \($0)") }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                address
                jump
            }
            VStack(alignment: .leading, spacing: 2) {
                address
                jump
            }
        }
        .font(.caption)
        .themedDetail()
        .lineLimit(1)
        .truncationMode(.middle)
    }

    /// A local shell has no address. Name the devices it runs on instead.
    private var summary: Text {
        let kind = Text(profile.displayStringWithProtocol)
        guard profile.connectionProtocol == .local else { return kind }
        let platform = Text(profile.localConfig?.platform.displayName ?? String(localized: "Unavailable"))
        let warning = labels?.adjusted(.orange) ?? .orange
        return Text("\(kind) · \(profile.isAvailableOnCurrentPlatform ? platform : platform.foregroundStyle(warning))")
    }

    @ViewBuilder
    private var contextLine: some View {
        let folder = profile.folderPath == currentFolder ? "" : profile.folderPath
        let tags = profile.tags.sorted()
        if !folder.isEmpty || !tags.isEmpty {
            HStack(spacing: 6) {
                if !folder.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                            .imageScale(.small)
                        Text(folder)
                            .truncationMode(.middle)
                    }
                    .themedDetail()
                    .padding(.trailing, 2)
                }
                ForEach(tags.prefix(3), id: \.self) { tag in
                    ProfileTagChip(text: tag)
                }
                if tags.count > 3 {
                    ProfileTagChip(text: "+\(tags.count - 3)")
                }
            }
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var profileIcon: some View {
        let iconColor: Color = if let colorTag = profile.colorTag {
            color(for: colorTag)
        } else {
            sheetThemeColors?.rowAccent ?? .accentColor
        }

        ProfileIconView(storageString: profile.iconName, tint: labels?.adjusted(iconColor, minimum: 3) ?? iconColor,
                        host: profile.sshConfig.host)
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
        let accent = colors?.rowAccent ?? .accentColor
        // Row text resolves its contrast against the row, not the sheet.
        let row = content
            .themedSurface(selected ? accent.opacity(0.12) : .clear)
            .environment(\.themeLabels, colors?.rowLabels)
            .transformEnvironment(\.colorScheme) { scheme in
                if let labels = colors?.rowLabels { scheme = labels.scheme }
            }
            .themeTint(colors?.rowAccent)
        if selected {
            row.listRowBackground(
                ZStack(alignment: .leading) {
                    colors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
                    accent.opacity(0.12)
                    Capsule().fill(accent).frame(width: 3).padding(.vertical, 12)
                }
            )
        } else {
            row.listRowBackground(colors?.rowBackground)
        }
    }
}
