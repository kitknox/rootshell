//
//  FilePaneModel.swift
//  rootshell
//
//  One side of the file manager: an endpoint, a directory, its listing,
//  history, filter and selection. Survives the UI being hidden.
//

import Foundation
import os.log

extension RFEntry {
    /// Byte-exact row identity so canonically equivalent UTF-8 paths (NFC vs NFD)
    /// and a file sharing a name with a folder remain distinct across merging,
    /// rendering, and selection.
    nonisolated var rowID: FileEntryID {
        FileEntryID(path: path, isDirectory: isDirectory)
    }
}

@MainActor
@Observable
final class FilePaneModel: Identifiable {
    enum Side: String, CaseIterable {
        case left
        case right

        var other: Side { self == .left ? .right : .left }
    }

    enum Status: Equatable {
        case idle
        case connecting
        case loading
        case failed(String)
    }

    private enum LoadMoreTarget: Equatable {
        case base
        case prefix(String)
    }

    private static let logger = Logger(subsystem: "com.rootshell", category: "FileManagerPane")
    private static let prefixSearchDebounce: Duration = .milliseconds(250)

    let id: Side
    private let prompts: FileManagerPrompts

    private(set) var endpoint: FileEndpoint = .local
    private(set) var path = ""
    private(set) var entries: [RFEntry] = []
    private(set) var visibleEntries: [RFEntry] = []
    private(set) var status: Status = .idle
    private(set) var nextCursor: String?
    private(set) var isLoadingMore = false
    private(set) var loadMoreError: String?
    private(set) var supportsServerPrefixSearch = false
    private(set) var prefixEntries: [RFEntry] = []
    private(set) var prefixNextCursor: String?
    private(set) var activePrefixQuery: String?
    private(set) var isSearchingPrefix = false
    private(set) var prefixSearchError: String?
    var selection = FileRowSelection<FileEntryID>()
    /// Touch Select mode: taps toggle rows. Here so the touch bar and the side rail can drive it.
    var isSelecting = false

    var filterText = "" {
        didSet { if !filterText.utf8.elementsEqual(oldValue.utf8) { handleFilterChange() } }
    }

    var sortOrder: RFSortOrder = .nameAsc {
        didSet { if sortOrder != oldValue { applyFilter() } }
    }

    var showHidden: Bool {
        didSet { if showHidden != oldValue { applyFilter(keepingPosition: true) } }
    }

    // Observed: a failed navigation still grows history, and Back must enable.
    private var backStack: [String] = []
    private var forwardStack: [String] = []
    /// The folder a load in flight is opening; `path` only changes once it lists.
    /// Observed, since a failed load clearing it can re-enable Back.
    private var requestedPath: String?
    /// What the error on show is about, for Retry. Set with every `.failed` status.
    private enum FailedAction {
        case load(String?, focus: FileEntryID?)
        case goTo(String)
        case reveal(String, baseDirectories: @MainActor () async -> [String])
    }
    @ObservationIgnored private var failedAction: FailedAction?
    /// Where the cursor was in each folder left behind, so coming back lands there.
    @ObservationIgnored private var lastCursors: [FileEntryID: FileEntryID] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var loadingMoreTarget: LoadMoreTarget?
    @ObservationIgnored private var prefixSearchTask: Task<Void, Never>?
    @ObservationIgnored private var seenBaseCursors: Set<[UInt8]> = []
    @ObservationIgnored private var seenPrefixCursors: Set<[UInt8]> = []
    @ObservationIgnored private var lastEffectiveFilterBytes: [UInt8] = []
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var prefixSearchGeneration: UInt64 = 0
    @ObservationIgnored private var retainedEndpoint: FileEndpoint?

    init(side: Side, prompts: FileManagerPrompts) {
        id = side
        self.prompts = prompts
        showHidden = SettingsStore.shared.value(Settings.Transfer.fileManagerShowHidden)
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var isBusy: Bool { status == .connecting || status == .loading }
    var visibleRowIDs: [FileEntryID] { visibleEntries.map(\.rowID) }
    var trimmedFilterQuery: String { filterText.trimmingCharacters(in: .whitespaces) }
    var hasMoreBaseEntries: Bool { nextCursor != nil }
    var isTruncatedServerListing: Bool { supportsServerPrefixSearch && hasMoreBaseEntries }
    var isPrefixQueryValid: Bool { S3KeyLogic.isValidChildPrefix(trimmedFilterQuery) }

    /// True when the active filter is backed by a completed S3 prefix search
    /// (either exact match or a narrower UTF-8 prefix of an already-exhausted search).
    var hasActivePrefixResults: Bool {
        guard let activePrefixQuery, !trimmedFilterQuery.isEmpty else { return false }
        return trimmedFilterQuery.utf8.starts(with: activePrefixQuery.utf8)
    }

    var hasMorePrefixEntries: Bool {
        guard let activePrefixQuery else { return false }
        return activePrefixQuery.utf8.elementsEqual(trimmedFilterQuery.utf8) && prefixNextCursor != nil
    }

    var canLoadMore: Bool {
        status == .idle && !isLoadingMore && !isSearchingPrefix && (hasMorePrefixEntries || hasMoreBaseEntries)
    }

    var showsPaginationBar: Bool {
        guard status == .idle else { return false }
        // The empty-state view already owns full-pane prefix search progress and errors.
        if visibleEntries.isEmpty, isSearchingPrefix || (prefixSearchError != nil && !trimmedFilterQuery.isEmpty) {
            return false
        }
        return hasMoreBaseEntries || hasMorePrefixEntries || hasActivePrefixResults
            || isLoadingMore || isSearchingPrefix || loadMoreError != nil || prefixSearchError != nil
    }

    var showsListFooter: Bool {
        status == .idle && (
            isLoadingMore || loadMoreError != nil || hasMorePrefixEntries
                || (hasMoreBaseEntries && !hasActivePrefixResults && !isSearchingPrefix)
        )
    }

    /// An error message covers the listing, so its rows can't be acted on.
    var hasFailed: Bool { if case .failed = status { true } else { false } }

    var cursorEntry: RFEntry? {
        guard !hasFailed else { return nil }
        return selection.cursor.flatMap { cursor in visibleEntries.first { $0.rowID == cursor } }
    }

    /// Selected entries, or the cursor row when nothing is selected.
    var actionEntries: [RFEntry] {
        guard !hasFailed else { return [] }
        let ids = Set(selection.effectiveIDs(in: visibleRowIDs))
        return visibleEntries.filter { ids.contains($0.rowID) }
    }

    var locationTitle: String {
        path.isEmpty ? endpoint.displayName : "\(endpoint.displayName):\(path)"
    }

    func fileSystem(purpose: FileConnectionPool.Purpose = .browse) async throws -> FileSystemEndpoint {
        try await FileConnectionPool.shared.fileSystem(for: endpoint, purpose: purpose, prompts: prompts)
    }

    // MARK: - Navigation

    /// Points the pane at `endpoint`, starting at `path` or its home directory.
    func connect(to endpoint: FileEndpoint, path: String? = nil) {
        let pool = FileConnectionPool.shared
        if let retainedEndpoint { pool.release(retainedEndpoint) }
        pool.retain(endpoint)
        retainedEndpoint = endpoint
        // An explicit target wins over a remembered one still waiting to connect.
        pendingRestore = nil

        self.endpoint = endpoint
        backStack = []
        forwardStack = []
        lastCursors = [:]
        entries = []
        visibleEntries = []
        resetPaginationState()
        selection = FileRowSelection<FileEntryID>()
        filterText = ""
        lastEffectiveFilterBytes = []
        self.path = ""
        load(path, resolvingHome: true)
    }

    func navigate(to newPath: String, focus: FileEntryID? = nil) {
        if let requestedPath {
            // Pressed again before the folder listed: keep that load and its history.
            if newPath.utf8.elementsEqual(requestedPath.utf8), !newPath.utf8.elementsEqual(path.utf8) {
                if let focus { pendingCursor = focus }
                return
            }
            // Back to the folder on show: drop the load instead of adding history.
            if newPath.utf8.elementsEqual(path.utf8), !requestedPath.utf8.elementsEqual(path.utf8) {
                return returnToShownFolder(focus: focus)
            }
        }
        if newPath.utf8.elementsEqual(path.utf8) {
            if let focus {
                if visibleEntries.contains(where: { $0.rowID == focus }) {
                    selection.setCursor(focus)
                    return
                }
                if !filterText.isEmpty {
                    filterText = ""
                    if visibleEntries.contains(where: { $0.rowID == focus }) {
                        selection.setCursor(focus)
                        return
                    }
                }
                if entries.contains(where: { $0.rowID == focus }) {
                    return
                }
                return refresh(focus: focus)
            }
            return refresh()
        }
        if !path.isEmpty { backStack.append(requestedPath ?? path) }
        forwardStack = []
        rememberCursor()
        filterText = ""
        load(newPath, focus: focus)
    }

    /// Climbs from the folder being opened, so quick presses on a slow link count.
    func goUp() {
        // A folder that wouldn't open: up is the listing it was opened from.
        if hasFailed, !path.isEmpty, !failedToListShownFolder {
            return returnToShownFolder(focus: nil)
        }
        let location = requestedPath ?? path
        guard !location.isEmpty, location != "/" else { return }
        let child = FileEntryID(path: location, isDirectory: true)
        navigate(to: FileTransferLogic.parent(of: location), focus: child)
    }

    private var failedToListShownFolder: Bool {
        guard case .load(let target, _) = failedAction else { return false }
        return target?.utf8.elementsEqual(path.utf8) ?? true
    }

    /// Abandons a folder that is still loading or failed, and lists `path` again.
    private func returnToShownFolder(focus: FileEntryID?) {
        if let previous = backStack.last, previous.utf8.elementsEqual(path.utf8) { backStack.removeLast() }
        refresh(focus: focus)
    }

    /// Tries what failed again, reconnecting if the first connection never worked.
    func retry() {
        switch failedAction {
        case .load(let target, let focus):
            if path.isEmpty { connect(to: endpoint, path: target) } else { load(target ?? path, focus: focus) }
        case .goTo(let typed):
            Task { await goTo(typed) }
        case .reveal(let terminalPath, let baseDirectories):
            reveal(terminalPath: terminalPath, baseDirectories: baseDirectories)
        case nil:
            path.isEmpty ? connect(to: endpoint) : refresh()
        }
    }

    private func fail(_ message: String, _ action: FailedAction) {
        failedAction = action
        status = .failed(message)
    }

    /// Call before leaving a folder, and before clearing its filter: that drops
    /// server search results, and the cursor with them.
    private func rememberCursor() {
        guard !path.isEmpty, requestedPath.map({ $0.utf8.elementsEqual(path.utf8) }) ?? true,
              let cursor = selection.cursor else { return }
        lastCursors[FileEntryID(path: path, isDirectory: true)] = cursor
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(requestedPath ?? path)
        rememberCursor()
        load(previous, focus: nil)
    }

    /// Where touch's single Back goes: the previous folder, else the parent.
    var touchBackTarget: String? {
        if let previous = backStack.last { return previous }
        let location = requestedPath ?? path
        guard !location.isEmpty, location != "/" else { return nil }
        return FileTransferLogic.parent(of: location)
    }

    /// Touch's single Back. Climbing to the parent records no history, so
    /// repeated taps walk up to the root instead of bouncing back down.
    func goBackOrUp() {
        guard backStack.isEmpty else { return goBack() }
        guard let parent = touchBackTarget else { return }
        let child = requestedPath ?? path
        forwardStack = []
        rememberCursor()
        filterText = ""
        load(parent, focus: FileEntryID(path: child, isDirectory: true))
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(requestedPath ?? path)
        rememberCursor()
        load(next, focus: nil)
    }

    func refresh(focus: FileEntryID? = nil) {
        load(path.isEmpty ? nil : path, focus: focus, resolvingHome: path.isEmpty)
    }

    /// Enters a directory; returns false for files so the caller can preview them.
    @discardableResult
    func open(_ entry: RFEntry) -> Bool {
        guard entry.isDirectory else { return false }
        navigate(to: entry.path)
        return true
    }

    /// Resolves a typed path (relative, `~`) against the current directory.
    func goTo(_ typed: String) async {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            let fs = try await fileSystem()
            let resolved = try await fs.canonicalPath(trimmed, relativeTo: path.isEmpty ? "/" : path)
            let info = try await fs.info(resolved)
            show(resolved, isDirectory: info.isDirectory)
        } catch {
            fail(error.localizedDescription, .goTo(typed))
        }
    }

    @ObservationIgnored private var revealTask: Task<Void, Never>?

    /// Shows a path detected in terminal output. A relative path is tried against
    /// each of `baseDirectories` (the shell's folder first, then earlier ones),
    /// then home; the first place it exists wins. When it exists nowhere, the
    /// nearest existing folder above the first guess opens instead. A newer
    /// reveal, a navigation or a host change in the meantime drops the result.
    func reveal(terminalPath: String, baseDirectories: @escaping @MainActor () async -> [String]) {
        revealTask?.cancel()
        let generation = loadGeneration
        let endpoint = endpoint
        revealTask = Task { [weak self] in
            let directories = await baseDirectories()
            do {
                try await self?.performReveal(terminalPath, relativeTo: directories, generation: generation, endpoint: endpoint)
            } catch {
                guard let self, !Task.isCancelled, self.loadGeneration == generation, self.endpoint == endpoint else { return }
                self.fail(error.localizedDescription, .reveal(terminalPath, baseDirectories: baseDirectories))
            }
        }
    }

    private func performReveal(
        _ terminalPath: String,
        relativeTo directories: [String],
        generation: UInt64,
        endpoint: FileEndpoint
    ) async throws {
        let isCurrent = { !Task.isCancelled && self.loadGeneration == generation && self.endpoint == endpoint }
        let target = Self.terminalLinkTarget(terminalPath)
        guard !target.isEmpty, isCurrent() else { return }
        let fs = try await fileSystem()
        let home = try await fs.homeDirectory()
        let isRelative = !target.hasPrefix("/") && target != "~" && !target.hasPrefix("~/")
        var bases: [String] = []
        for base in (isRelative ? directories : []) + [home] where !bases.contains(base) {
            bases.append(base)
        }
        // Only a confirmed missing path moves on; anything else is shown, not
        // papered over with a same-named file somewhere else.
        for base in bases {
            guard isCurrent() else { return }
            do {
                let resolved = try await fs.canonicalPath(target, relativeTo: base)
                let info = try await fs.info(resolved)
                guard isCurrent() else { return }
                show(resolved, isDirectory: info.isDirectory)
                return
            } catch where Self.isMissingPath(error) {
                continue
            }
        }
        var folder = FileTransferLogic.normalize(
            Self.lexicalTarget(target, base: bases.first ?? home, home: home))
        while folder != "/" {
            guard isCurrent() else { return }
            do {
                if try await fs.info(folder).isDirectory { break }
            } catch where Self.isMissingPath(error) {
            } catch {
                // Exists but unreadable: open it so the listing says why.
                break
            }
            folder = FileTransferLogic.parent(of: folder)
        }
        guard isCurrent() else { return }
        navigate(to: folder)
    }

    /// Ghostty's match with a compiler-style `:line[:column]` dropped and a
    /// leading `$HOME/` or `$PWD/` expanded.
    private static func terminalLinkTarget(_ link: String) -> String {
        var target = link.trimmingCharacters(in: .whitespaces)
        for _ in 0..<2 {
            guard let colon = target.lastIndex(of: ":") else { break }
            let suffix = target[target.index(after: colon)...]
            guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            target = String(target[..<colon])
        }
        if target.hasPrefix("$HOME/") {
            target = "~/" + target.dropFirst(6)
        } else if target.hasPrefix("$PWD/") {
            target = "./" + target.dropFirst(5)
        }
        return target
    }

    /// Reveals run on the local disk or SFTP, which report a missing path these ways.
    private static func isMissingPath(_ error: Error) -> Bool {
        if let sftp = error as? SFTPError, case .fileNotFound = sftp { return true }
        if let posix = error as? POSIXError { return posix.code == .ENOENT || posix.code == .ENOTDIR }
        return false
    }

    /// Absolute form of `target` without asking the host, for a path that may not exist.
    private static func lexicalTarget(_ target: String, base: String, home: String) -> String {
        if target.hasPrefix("/") { return target }
        if target == "~" { return home }
        if target.hasPrefix("~/") { return FileTransferLogic.join(home, String(target.dropFirst(2))) }
        return FileTransferLogic.join(base, target)
    }

    /// A hidden file asked for by name, listed despite `showHidden` until the next load.
    @ObservationIgnored private var revealedHiddenID: FileEntryID?

    /// A folder opens; a file is focused in its folder.
    private func show(_ resolved: String, isDirectory: Bool) {
        if isDirectory {
            navigate(to: resolved)
            return
        }
        let targetID = FileEntryID(path: resolved, isDirectory: false)
        navigate(to: FileTransferLogic.parent(of: resolved), focus: targetID)
        guard !showHidden, FileTransferLogic.lastComponent(of: resolved).hasPrefix(".") else { return }
        // Set after navigate, whose load clears it. Already in that folder, no
        // load runs, so list and focus the file now.
        revealedHiddenID = targetID
        applyFilter()
        if visibleRowIDs.contains(targetID) { selection.setCursor(targetID) }
    }

    @ObservationIgnored private var pendingCursor: FileEntryID?

    private func load(_ requested: String?, focus: FileEntryID? = nil, resolvingHome: Bool = false) {
        loadTask?.cancel()
        revealedHiddenID = nil
        failedAction = nil
        requestedPath = requested.flatMap { $0.isEmpty ? nil : $0 }
        resetPaginationState()
        loadGeneration &+= 1
        let generation = loadGeneration
        // A plain refresh keeps the cursor, wherever it has moved by the time it lists.
        let isRefresh = requested.map { !path.isEmpty && $0.utf8.elementsEqual(path.utf8) } ?? false
        let keepsCursor = isRefresh && focus == nil
        pendingCursor = focus ?? (isRefresh
            ? nil
            : requested.flatMap { lastCursors[FileEntryID(path: $0, isDirectory: true)] })
        let endpoint = endpoint
        status = FileConnectionPool.shared.isConnected(endpoint) ? .loading : .connecting
        loadTask = Task { [weak self] in
            guard let self else { return }
            var connected = false
            do {
                let fs = try await self.fileSystem()
                connected = true
                var target = requested ?? ""
                if resolvingHome, target.isEmpty { target = try await fs.homeDirectory() }
                try Task.checkCancellation()
                guard self.endpoint == endpoint, self.loadGeneration == generation else { return }
                self.status = .loading
                let page = try await fs.listPage(target)
                try Task.checkCancellation()
                guard self.endpoint == endpoint, self.loadGeneration == generation else { return }
                if keepsCursor { self.pendingCursor = self.selection.cursor }
                var loadedEntries = page.entries
                let supportsPrefix = fs.supportsServerPrefixSearch(at: target)
                if page.hasMore,
                   let focus = self.pendingCursor,
                   FileTransferLogic.normalize(FileTransferLogic.parent(of: focus.path)).utf8
                    .elementsEqual(FileTransferLogic.normalize(target).utf8),
                   !loadedEntries.contains(where: { $0.rowID == focus }),
                   let focusedEntry = try await Self.fetchTargetEntry(
                       focus,
                       in: target,
                       on: fs,
                       supportsPrefixSearch: supportsPrefix
                   ) {
                    loadedEntries = S3KeyLogic.mergePage(loadedEntries, with: [focusedEntry]) { $0.rowID }
                }
                // Check cancellation and generation unconditionally before publishing,
                // including when `fetchTargetEntry` returned nil after a cancellation race.
                try Task.checkCancellation()
                guard self.endpoint == endpoint, self.loadGeneration == generation else { return }
                self.cancelLoadMore()
                self.cancelPrefixSearch(clearResults: true)
                self.path = target
                self.requestedPath = nil
                self.entries = loadedEntries
                self.nextCursor = page.nextCursor
                self.seenBaseCursors = page.nextCursor.map { [Array($0.utf8)] } ?? []
                self.supportsServerPrefixSearch = supportsPrefix
                self.loadMoreError = nil
                self.status = .idle
                if keepsCursor { self.pendingCursor = self.selection.cursor }
                self.applyFilter(keepingPosition: true)
                self.pendingCursor = nil
                if self.isTruncatedServerListing && self.isPrefixQueryValid {
                    self.schedulePrefixSearch(for: self.trimmedFilterQuery, immediate: true)
                }
            } catch is CancellationError {
                // A newer load cancelled this one and owns the state. Otherwise
                // the connection closed under it (another window disconnected).
                // The load already dropped pagination, so the old rows can't pass
                // as complete: show the retryable error, with Back still working.
                guard self.endpoint == endpoint, self.loadGeneration == generation else { return }
                self.failLoad(String(localized: "The connection was closed.", comment: "File manager: a listing stopped because its connection closed"))
            } catch {
                guard self.endpoint == endpoint, self.loadGeneration == generation, !Task.isCancelled else { return }
                Self.logger.error("Listing failed: \(error.localizedDescription, privacy: .public)")
                if connected, resolvingHome, let requested, !requested.isEmpty {
                    // A remembered folder that no longer exists: fall back to home.
                    // Not after a failed connect, which would prompt all over again.
                    self.load(nil, resolvingHome: true)
                    return
                }
                self.failLoad(error.localizedDescription)
            }
        }
    }

    private func failLoad(_ message: String) {
        fail(message, .load(requestedPath, focus: pendingCursor))
        requestedPath = nil
        pendingCursor = nil
    }

    /// Fetches a known target item that fell past page one of a truncated S3 folder
    /// or paginated bucket root (for Go to Path, Up, rename, or new folder) so it can
    /// be focused accurately.
    private static func fetchTargetEntry(
        _ target: FileEntryID,
        in directory: String,
        on fs: FileSystemEndpoint,
        supportsPrefixSearch: Bool
    ) async throws -> RFEntry? {
        let name = FileTransferLogic.lastComponent(of: target.path)
        if supportsPrefixSearch, S3KeyLogic.isValidChildPrefix(name) {
            do {
                let page = try await fs.listPage(directory, cursor: nil, namePrefix: name)
                if let match = page.entries.first(where: { $0.rowID == target }) {
                    return match
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // Fall back to direct metadata lookup below.
            }
        }
        try Task.checkCancellation()
        do {
            let info = try await fs.info(target.path, isDirectory: target.isDirectory)
            guard info.isDirectory == target.isDirectory else { return nil }
            return RFEntry(
                name: name,
                path: target.path,
                isDirectory: info.isDirectory,
                isSymlink: info.isSymlink,
                isHidden: name.hasPrefix("."),
                isExecutable: false,
                size: Int64(clamping: info.size),
                modifiedDate: info.modified,
                gitStatus: nil,
                permissions: info.permissions
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    // MARK: - Pagination and S3 prefix search

    /// Loads the next page of the active server prefix search, or of the base folder listing.
    func loadMore() {
        guard status == .idle, !isLoadingMore, !isSearchingPrefix else { return }
        let target: LoadMoreTarget
        let cursor: String
        if hasMorePrefixEntries, let prefixCursor = prefixNextCursor {
            target = .prefix(trimmedFilterQuery)
            cursor = prefixCursor
        } else if let baseCursor = nextCursor {
            target = .base
            cursor = baseCursor
        } else {
            return
        }

        let endpoint = endpoint
        let currentPath = path
        let generation = loadGeneration
        let prefixGeneration = prefixSearchGeneration
        isLoadingMore = true
        loadingMoreTarget = target
        loadMoreError = nil

        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fs = try await self.fileSystem()
                let namePrefix: String? = switch target {
                case .base: nil
                case .prefix(let query): query
                }
                let page = try await fs.listPage(currentPath, cursor: cursor, namePrefix: namePrefix)
                try Task.checkCancellation()
                guard self.endpoint == endpoint,
                      self.path.utf8.elementsEqual(currentPath.utf8),
                      self.loadGeneration == generation else { return }
                switch target {
                case .base:
                    if let next = page.nextCursor {
                        guard self.seenBaseCursors.insert(Array(next.utf8)).inserted else {
                            throw S3KeyLogic.PaginationError.stalled
                        }
                        self.nextCursor = next
                    } else {
                        self.nextCursor = nil
                    }
                    self.entries = S3KeyLogic.mergePage(self.entries, with: page.entries) { $0.rowID }
                    if self.nextCursor == nil {
                        // The entire base listing is now in memory; discard any cached prefix
                        // results instead of merging them so deleted or modified keys stay accurate.
                        self.cancelPrefixSearch(clearResults: true)
                    }
                case .prefix(let query):
                    guard self.prefixSearchGeneration == prefixGeneration,
                          self.trimmedFilterQuery.utf8.elementsEqual(query.utf8) else { return }
                    if let next = page.nextCursor {
                        guard self.seenPrefixCursors.insert(Array(next.utf8)).inserted else {
                            throw S3KeyLogic.PaginationError.stalled
                        }
                        self.prefixNextCursor = next
                    } else {
                        self.prefixNextCursor = nil
                    }
                    self.prefixEntries = S3KeyLogic.mergePage(self.prefixEntries, with: page.entries) { $0.rowID }
                }
                self.isLoadingMore = false
                self.loadingMoreTarget = nil
                self.loadMoreTask = nil
                self.applyFilter()
            } catch is CancellationError {
                return
            } catch {
                guard self.endpoint == endpoint,
                      self.path.utf8.elementsEqual(currentPath.utf8),
                      self.loadGeneration == generation,
                      !Task.isCancelled else { return }
                if case .prefix = target, self.prefixSearchGeneration != prefixGeneration { return }
                Self.logger.error("Load more failed: \(error.localizedDescription, privacy: .public)")
                self.isLoadingMore = false
                self.loadingMoreTarget = nil
                self.loadMoreTask = nil
                self.loadMoreError = error.localizedDescription
            }
        }
    }

    /// Runs a pending or failed S3 prefix search immediately without waiting for debounce.
    func searchPrefixNow() {
        guard status == .idle, isTruncatedServerListing, isPrefixQueryValid else { return }
        if isSearchingPrefix || prefixSearchError != nil {
            schedulePrefixSearch(for: trimmedFilterQuery, immediate: true)
        }
    }

    func retryPrefixSearch() {
        guard status == .idle, isTruncatedServerListing, isPrefixQueryValid else { return }
        schedulePrefixSearch(for: trimmedFilterQuery, immediate: true)
    }

    private func handleFilterChange() {
        let query = trimmedFilterQuery
        let queryBytes = Array(query.utf8)
        guard queryBytes != lastEffectiveFilterBytes else { return }
        lastEffectiveFilterBytes = queryBytes

        let action = S3KeyLogic.prefixSearchAction(
            query: query,
            isListingReady: status == .idle,
            supportsPrefixSearch: supportsServerPrefixSearch,
            baseHasMore: nextCursor != nil,
            activePrefix: activePrefixQuery,
            prefixHasMore: prefixNextCursor != nil
        )
        switch action {
        case .clear:
            cancelPrefixSearch(clearResults: true)
            applyFilter()
        case .keepCurrent:
            cancelPrefixSearch(clearResults: false)
            applyFilter()
        case .fetch(let targetQuery, let keepExistingWhileLoading):
            if !keepExistingWhileLoading {
                prefixEntries = []
                prefixNextCursor = nil
                activePrefixQuery = nil
                seenPrefixCursors = []
            }
            if case .prefix = loadingMoreTarget { cancelLoadMore() }
            applyFilter()
            schedulePrefixSearch(for: targetQuery, immediate: false)
        }
    }

    private func schedulePrefixSearch(for query: String, immediate: Bool) {
        if case .prefix = loadingMoreTarget { cancelLoadMore() }
        prefixSearchTask?.cancel()
        prefixSearchGeneration &+= 1
        let prefixGeneration = prefixSearchGeneration
        let generation = loadGeneration
        let endpoint = endpoint
        let currentPath = path

        isSearchingPrefix = true
        prefixSearchError = nil
        loadMoreError = nil

        prefixSearchTask = Task { [weak self] in
            guard let self else { return }
            do {
                if !immediate {
                    try await Task.sleep(for: Self.prefixSearchDebounce)
                }
                try Task.checkCancellation()
                guard self.endpoint == endpoint,
                      self.path.utf8.elementsEqual(currentPath.utf8),
                      self.loadGeneration == generation,
                      self.prefixSearchGeneration == prefixGeneration else { return }
                let fs = try await self.fileSystem()
                let page = try await fs.listPage(currentPath, cursor: nil, namePrefix: query)
                try Task.checkCancellation()
                guard self.endpoint == endpoint,
                      self.path.utf8.elementsEqual(currentPath.utf8),
                      self.loadGeneration == generation,
                      self.prefixSearchGeneration == prefixGeneration,
                      self.trimmedFilterQuery.utf8.elementsEqual(query.utf8) else { return }
                self.prefixEntries = page.entries
                self.prefixNextCursor = page.nextCursor
                self.seenPrefixCursors = page.nextCursor.map { [Array($0.utf8)] } ?? []
                self.activePrefixQuery = query
                self.isSearchingPrefix = false
                self.prefixSearchError = nil
                self.prefixSearchTask = nil
                self.applyFilter()
            } catch is CancellationError {
                return
            } catch {
                guard self.endpoint == endpoint,
                      self.path.utf8.elementsEqual(currentPath.utf8),
                      self.loadGeneration == generation,
                      self.prefixSearchGeneration == prefixGeneration,
                      !Task.isCancelled else { return }
                Self.logger.error("Prefix search failed: \(error.localizedDescription, privacy: .public)")
                self.isSearchingPrefix = false
                self.prefixSearchTask = nil
                self.prefixSearchError = error.localizedDescription
            }
        }
    }

    private func cancelLoadMore() {
        loadMoreTask?.cancel()
        loadMoreTask = nil
        loadingMoreTarget = nil
        isLoadingMore = false
        loadMoreError = nil
    }

    private func cancelPrefixSearch(clearResults: Bool) {
        if case .prefix = loadingMoreTarget { cancelLoadMore() }
        prefixSearchTask?.cancel()
        prefixSearchTask = nil
        prefixSearchGeneration &+= 1
        isSearchingPrefix = false
        prefixSearchError = nil
        if clearResults {
            prefixEntries = []
            prefixNextCursor = nil
            activePrefixQuery = nil
            seenPrefixCursors = []
        }
    }

    private func resetPaginationState() {
        cancelLoadMore()
        cancelPrefixSearch(clearResults: true)
        nextCursor = nil
        seenBaseCursors = []
        supportsServerPrefixSearch = false
    }

    /// `keepingPosition` holds the cursor's place when its row is gone. Typing in the
    /// filter leaves it off: the first match is the one Return should open.
    private func applyFilter(keepingPosition: Bool = false) {
        let previousRowIDs = keepingPosition ? visibleRowIDs : []
        let query = trimmedFilterQuery
        let matchesEntry: (RFEntry) -> Bool = { entry in
            (self.showHidden || !entry.isHidden || (!query.isEmpty && query.hasPrefix("."))
                || entry.rowID == self.revealedHiddenID)
                && (query.isEmpty
                    || entry.name.localizedCaseInsensitiveContains(query)
                    || entry.name.utf8.starts(with: query.utf8))
        }
        var shown = entries.filter(matchesEntry)
        if !query.isEmpty && !prefixEntries.isEmpty {
            let matchingPrefix = prefixEntries.filter(matchesEntry)
            shown = S3KeyLogic.mergePage(shown, with: matchingPrefix) { $0.rowID }
        }
        visibleEntries = RFEntry.sorted(shown, by: sortOrder)
        let rowIDs = visibleRowIDs
        if let pendingCursor, rowIDs.contains(pendingCursor) {
            // Setting the same row again would drop the anchor of a ⇧ selection.
            if selection.cursor != pendingCursor { selection.setCursor(pendingCursor) }
            self.pendingCursor = nil
        }
        selection.reconcile(with: rowIDs, previous: previousRowIDs)
        if selection.cursor == nil { selection.setCursor(rowIDs.first) }
    }

    // MARK: - Restore

    @ObservationIgnored private var pendingRestore: (endpoint: FileEndpoint, path: String)?

    /// Still on the default endpoint with nothing loaded or waiting to connect.
    var isUnopened: Bool { retainedEndpoint == nil && pendingRestore == nil }

    /// Shows a remembered remote location without connecting yet.
    func restorePending(endpoint: FileEndpoint, path: String) {
        pendingRestore = (endpoint, path)
        self.endpoint = endpoint
    }

    func activatePendingRestore() {
        guard let pendingRestore else { return }
        self.pendingRestore = nil
        connect(to: pendingRestore.endpoint, path: pendingRestore.path.isEmpty ? nil : pendingRestore.path)
    }

    /// Releases the pane's hold on its connection.
    func detach() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        cancelLoadMore()
        cancelPrefixSearch(clearResults: false)
        if let retainedEndpoint { FileConnectionPool.shared.release(retainedEndpoint) }
        retainedEndpoint = nil
    }
}
