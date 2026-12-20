// Compiled alongside ClipboardHistoryManager in the same file to control
// pending capture dates and pause the store without touching app data.
enum UIApplication {
    static let willEnterForegroundNotification = Notification.Name("foreground")
    static let didEnterBackgroundNotification = Notification.Name("background")
}

@MainActor
enum ProtectedDataGuard {
    static let isAvailable = true
    static func whenAvailable(_ action: () -> Void) { action() }
}

@MainActor
struct SettingsStore {
    static let shared = SettingsStore()
    struct Key<T> { let name: String; let value: T }
    func get<T>(_ key: Key<T>) -> T { key.value }
    func set<T>(_ key: Key<T>, _ value: T) {}
}

enum Settings {
    @MainActor enum Clipboard {
        static let managerEnabled = SettingsStore.Key(name: "enabled", value: true)
        static let requireBiometric = SettingsStore.Key(name: "lock", value: false)
        static let retention = SettingsStore.Key(name: "age", value: ClipboardHistoryManager.Retention.day)
    }
}

struct SettingsRefreshHub {
    static let shared = SettingsRefreshHub()
    func register(keys: Set<String>, _ callback: (Set<String>) -> Void) {}
}

@MainActor
final class ClipboardHistoryStore {
    var pending: CheckedContinuation<[ClipboardEntry], Error>?
    var wiped = false
    func load() async throws -> [ClipboardEntry] {
        try await withCheckedThrowingContinuation { pending = $0 }
    }
    func write(_ entries: [ClipboardEntry]) {}
    func wipe() { wiped = true }
}

@main
extension ClipboardHistoryManager {
    @MainActor static func main() async {
        let manager = ClipboardHistoryManager()
        let now = Date()
        manager.pendingRecords = [
            ("expired", .explicitCopy, now.addingTimeInterval(-90000)),
            ("abc", .selectionCopy, now.addingTimeInterval(-30)),
            ("abcd", .selectionCopy, now.addingTimeInterval(-9)),
            ("abcde", .selectionCopy, now.addingTimeInterval(-8)),
        ]
        while manager.store.pending == nil { await Task.yield() }
        manager.store.pending?.resume(returning: [])
        while manager.isLoading { await Task.yield() }
        precondition(manager.entries.map(\.text) == ["abcde", "abc"])
        precondition(manager.entries[0].createdAt == now.addingTimeInterval(-9))
        precondition(manager.entries[0].lastUsedAt == now.addingTimeInterval(-8))

        let retry = ClipboardHistoryManager()
        while retry.store.pending == nil { await Task.yield() }
        retry.store.pending?.resume(throwing: CocoaError(.fileReadNoPermission))
        while retry.isLoading { await Task.yield() }
        precondition(!retry.isLoaded && !retry.store.wiped)
        retry.store.pending = nil
        retry.record("pending", source: .explicitCopy)
        while retry.store.pending == nil { await Task.yield() }
        retry.store.pending?.resume(returning: [ClipboardEntry(text: "saved", source: .paste)])
        while retry.isLoading { await Task.yield() }
        precondition(retry.entries.map(\.text) == ["pending", "saved"])

        let clearing = ClipboardHistoryManager()
        while clearing.store.pending == nil { await Task.yield() }
        clearing.record("queued", source: .explicitCopy)
        clearing.clearAll()
        precondition(clearing.store.wiped && clearing.pendingRecords.isEmpty)
        clearing.record("new", source: .explicitCopy)
        clearing.store.pending?.resume(returning: [ClipboardEntry(text: "old", source: .paste)])
        while clearing.isLoading { await Task.yield() }
        precondition(clearing.entries.map(\.text) == ["new"])
    }
}
