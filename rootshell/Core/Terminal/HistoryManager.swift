import Foundation
import os

/// All local tabs share one ordered history and one serial writer.
@MainActor
final class ShellHistoryStore {
    static let shared: ShellHistoryStore = {
        // Store history in .ghostty directory
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let ghosttyDir = documentsPath.appendingPathComponent(".ghostty", isDirectory: true)
        try? FileManager.default.createDirectory(at: ghosttyDir, withIntermediateDirectories: true)
        let historyFilePath = ghosttyDir.appendingPathComponent("shell_history.txt")

        // Migrate from old location if needed
        let oldPath = documentsPath.appendingPathComponent("shell_history.txt")
        if FileManager.default.fileExists(atPath: oldPath.path) &&
           !FileManager.default.fileExists(atPath: historyFilePath.path) {
            try? FileManager.default.moveItem(at: oldPath, to: historyFilePath)
        }

        return ShellHistoryStore(file: historyFilePath)
    }()

    private let file: URL
    private let ioQueue = DispatchQueue(label: "com.rootshell.history.io", qos: .utility)
    private let maxHistorySize = 5000
    private var loading: Task<Void, Never>?
    private enum LoadState { case needsRead, ready, corrupt }
    private var state = LoadState.needsRead
    private var scheduledRetry: Task<Void, Never>?
    private(set) var commands: [String] = []
    private(set) var clearGeneration = 0

    init(file: URL) {
        self.file = file
        loadIfNeeded()
    }

    fileprivate func loadIfNeeded(retryDelay: Int = 1) {
        guard state == .needsRead, loading == nil else { return }
        scheduledRetry?.cancel()
        scheduledRetry = nil
        let file = file
        let read = Task.detached(priority: .utility) { try Self.read(file) }
        loading = Task {
            defer { loading = nil }
            do {
                let loaded = try await read.value
                guard !Task.isCancelled else { return }
                state = .ready

                // Until the read completes, commands contains only new submissions.
                // Repeated commands must move to the end, even during startup.
                let pending = commands
                let recent = Set(pending)
                commands = loaded.filter { !recent.contains($0) } + pending
                trim()
                if !pending.isEmpty { save() }
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("Failed to load history: \(error)")
                if error is DecodingError || (error as? CocoaError)?.code == .fileReadInapplicableStringEncoding {
                    state = .corrupt
                } else {
                    scheduleRetry(after: retryDelay)
                }
            }
        }
    }

    // Retry pending writes after 1, 4, and 16 seconds even if the tab goes
    // idle. New activity can trigger a read sooner.
    private func scheduleRetry(after delay: Int) {
        guard !commands.isEmpty, delay <= 16 else { return }
        scheduledRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.scheduledRetry = nil
            self?.loadIfNeeded(retryDelay: delay * 4)
        }
    }

    func add(_ command: String) {
        loadIfNeeded()
        guard commands.last != command else { return }
        commands.removeAll { $0 == command }
        commands.append(command)
        trim()
        save()
    }

    private func trim() {
        if commands.count > maxHistorySize {
            commands.removeFirst(commands.count - maxHistorySize)
        }
    }

    func clear() {
        loading?.cancel()
        loading = nil
        scheduledRetry?.cancel()
        scheduledRetry = nil
        state = .ready
        clearGeneration += 1
        commands.removeAll()
        save()
    }

    // A NUL-prefixed version tag distinguishes the JSON array from legacy
    // commands that happen to be valid JSON.
    private nonisolated static let header = Data("\0rootshell-history-v1\n".utf8)
    private nonisolated static let logger = Logger(subsystem: "com.kk2.rootshell", category: "history")

    private nonisolated static func read(_ file: URL) throws -> [String] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        if data.starts(with: header) {
            return try JSONDecoder().decode([String].self, from: data.dropFirst(header.count))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func save() {
        guard state == .ready else { return }
        ioQueue.async { [commands, file] in
            do {
                let data = try Self.header + JSONEncoder().encode(commands)
                try data.write(to: file, options: .atomic)
            } catch {
                Self.logger.error("Failed to save history: \(error)")
            }
        }
    }

    func flush() async {
        await loading?.value
        await withCheckedContinuation { continuation in
            ioQueue.async { continuation.resume() }
        }
    }
}

/// Navigation belongs to the tab. Keep a stable view while other tabs add
/// or reorder commands, and invalidate it when any tab clears history.
@MainActor
final class HistoryManager {
    private let store: ShellHistoryStore
    private var commands: [String] { store.commands }
    private var snapshot: [String] = []
    private var navigationGeneration = 0
    private var navigationIndex = 0
    private var editBuffer = ""

    convenience init() {
        self.init(store: .shared)
    }

    init(store: ShellHistoryStore) {
        self.store = store
        store.loadIfNeeded()
    }

    func addCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.add(trimmed)
        stopNavigation()
    }

    func clearHistory() {
        store.clear()
        stopNavigation()
    }

    // MARK: - History Navigation

    func startNavigation(currentBuffer: String) {
        stopNavigation()
        editBuffer = currentBuffer
    }

    func navigatePrevious() -> String? {
        if !isNavigating {
            snapshot = commands
            navigationGeneration = store.clearGeneration
            navigationIndex = snapshot.count
        }
        guard navigationIndex > 0 else { return nil }
        navigationIndex -= 1
        return snapshot[navigationIndex]
    }

    func navigateNext() -> String? {
        guard isNavigating else { return nil }
        navigationIndex += 1
        if navigationIndex == snapshot.count {
            snapshot = []
            return editBuffer
        }
        return snapshot[navigationIndex]
    }

    func stopNavigation() {
        snapshot = []
        editBuffer = ""
    }

    var isNavigating: Bool {
        !snapshot.isEmpty && navigationGeneration == store.clearGeneration
    }

    // MARK: - Search

    /// Search history for commands containing the search term
    func search(term: String) -> [String] {
        guard !term.isEmpty else { return [] }

        return commands.reversed().filter { $0.contains(term) }
    }

    /// Get all commands (most recent first)
    var allCommands: [String] {
        Array(commands.reversed())
    }

    /// Get recent commands (most recent first, limited count)
    func recentCommands(limit: Int = 20) -> [String] {
        let start = max(0, commands.count - limit)
        return Array(commands[start...].reversed())
    }

    // MARK: - Statistics

    /// Total number of commands in history
    var count: Int {
        commands.count
    }

    /// Check if history is empty
    var isEmpty: Bool {
        commands.isEmpty
    }
}
