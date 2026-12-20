import Crypto
import Foundation
import Security

// Stand-ins for app dependencies. Only a temporary file is used.
struct ClipboardEntry: Codable {}

@MainActor
final class KeychainManager {
    enum KeychainError: Error, Equatable {
        case itemNotFound
        case unexpectedStatus(OSStatus)
        case duplicateItem
    }

    static let shared = KeychainManager()
    var read: Result<Data, KeychainError> = .failure(.unexpectedStatus(errSecInteractionNotAllowed))
    var saveError: KeychainError?
    var writes: [Data] = []

    func loadClipboardEncryptionKey() throws -> Data { try read.get() }
    func loadScrollbackEncryptionKey() throws -> Data { try read.get() }
    func saveClipboardEncryptionKey(_ key: Data) throws { try save(key) }
    func saveScrollbackEncryptionKey(_ key: Data) throws { try save(key) }
    func deleteClipboardEncryptionKey() throws { fatalError("Unexpected deletion") }

    private func save(_ key: Data) throws {
        writes.append(key)
        if let saveError { throw saveError }
    }
}

@main
@MainActor
struct HistoryKeyTests {
    static func main() throws {
        try testClipboardReadFailure()
        let store = KeychainManager.shared
        let clipboard = ClipboardEncryptionManager()
        let scrollback = ScrollbackEncryptionManager.shared
        let readers = [clipboard.getKey, scrollback.getKey]

        let original = Data(repeating: 42, count: 32)
        let plaintext = Data("saved scrollback".utf8)
        let encrypted = try ScrollbackEncryptionManager.encrypt(plaintext, using: SymmetricKey(data: original))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try encrypted.write(to: file)
        do {
            _ = try scrollback.readEncryptedFile(at: file)
            fatalError("Expected a deferred restore")
        } catch KeychainManager.KeychainError.unexpectedStatus(errSecInteractionNotAllowed) {}
        precondition(FileManager.default.fileExists(atPath: file.path))

        for read in readers {
            do {
                _ = try read()
                fatalError("Expected locked Keychain error")
            } catch KeychainManager.KeychainError.unexpectedStatus(errSecInteractionNotAllowed) {}
        }
        precondition(store.writes.isEmpty)

        store.read = .failure(.itemNotFound)
        store.saveError = .duplicateItem
        for read in readers {
            do {
                _ = try read()
                fatalError("Expected concurrent key creation error")
            } catch KeychainManager.KeychainError.duplicateItem {}
        }
        precondition(store.writes.count == 2)

        // A retry must use the existing key, never the rejected candidate.
        store.read = .success(original)
        let restored = try scrollback.readEncryptedFile(at: file)
        precondition(restored == plaintext)
        try Data([0]).write(to: file)
        let corrupt = try scrollback.readEncryptedFile(at: file)
        precondition(corrupt == nil)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        let missing = try scrollback.readEncryptedFile(at: file)
        precondition(missing == nil)
        for read in readers {
            let recovered = try read()
            precondition(recovered.withUnsafeBytes { Data($0) } == original)
        }
        precondition(store.writes.count == 2)

        store.read = .failure(.itemNotFound)
        store.saveError = nil
        let fresh = ClipboardEncryptionManager()
        let created = try fresh.getKey()
        let cached = try fresh.getKey()
        precondition(created.bitCount == 256 && created == cached)
        precondition(store.writes.count == 3 && store.writes.last == created.withUnsafeBytes { Data($0) })
    }

    static func testClipboardReadFailure() throws {
        let key = SymmetricKey(size: .bits256)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let missing = try ClipboardHistoryStore.readHistory(at: file, using: key)
        precondition(missing.isEmpty)

        // A directory causes a real non-ENOENT read error even under elevated
        // privileges. The corruption handler would recursively delete it.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let saved = file.appendingPathComponent("history")
        let json = Data(#"{"version":1,"entries":[{}]}"#.utf8)
        let encrypted = try ClipboardEncryptionManager.encrypt(json, using: key)
        try encrypted.write(to: saved)
        do {
            _ = try ClipboardHistoryStore.readHistory(at: file, using: key)
            fatalError("An I/O failure must defer the load")
        } catch let error as CocoaError {
            precondition(error.code != .fileReadNoSuchFile)
        }
        let recovered = try ClipboardHistoryStore.readHistory(at: saved, using: key)
        precondition(recovered.count == 1)
        try Data([0]).write(to: saved)
        let corrupt = try ClipboardHistoryStore.readHistory(at: saved, using: key)
        precondition(corrupt.isEmpty && !FileManager.default.fileExists(atPath: saved.path))
    }
}
