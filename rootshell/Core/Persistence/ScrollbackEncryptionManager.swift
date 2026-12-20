import Crypto
import Foundation
import os

@MainActor
final class ScrollbackEncryptionManager {
    static let shared = ScrollbackEncryptionManager()

    private static let logger = Logger(subsystem: "com.rootshell", category: "ScrollbackEncryption")

    private var cachedKey: SymmetricKey?

    private init() {}

    // MARK: - Errors

    enum ScrollbackEncryptionError: LocalizedError {
        case encryptionFailed(Error)
        case decryptionFailed(Error)

        var errorDescription: String? {
            switch self {
            case .encryptionFailed(let error):
                return "Scrollback encryption failed: \(error.localizedDescription)"
            case .decryptionFailed(let error):
                return "Scrollback decryption failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Key Management

    private func getOrCreateKey() throws -> SymmetricKey {
        if let cached = cachedKey {
            return cached
        }

        let key: SymmetricKey
        do {
            key = SymmetricKey(data: try KeychainManager.shared.loadScrollbackEncryptionKey())
        } catch KeychainManager.KeychainError.itemNotFound {
            key = SymmetricKey(size: .bits256)
            try KeychainManager.shared.saveScrollbackEncryptionKey(key.withUnsafeBytes { Data($0) })
        }

        cachedKey = key
        return key
    }

    // MARK: - Key Access

    /// Pre-fetch the encryption key on MainActor so it can be passed to background work.
    func getKey() throws -> SymmetricKey {
        return try getOrCreateKey()
    }

    // MARK: - Encrypt / Decrypt

    /// Encrypt data using a pre-fetched key. Can be called from any thread.
    nonisolated static func encrypt(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        do {
            let sealedBox = try AES.GCM.seal(plaintext, using: key)
            guard let combined = sealedBox.combined else {
                throw ScrollbackEncryptionError.encryptionFailed(
                    NSError(domain: "ScrollbackEncryption", code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Failed to produce combined sealed box"])
                )
            }
            return combined
        } catch let error as ScrollbackEncryptionError {
            throw error
        } catch {
            throw ScrollbackEncryptionError.encryptionFailed(error)
        }
    }

    /// Missing and corrupt files have no replay. Other failures must defer saves.
    func readEncryptedFile(at url: URL) throws -> Data? {
        let combined: Data
        do {
            combined = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard !combined.isEmpty else { return nil }
        do {
            return try decrypt(combined)
        } catch ScrollbackEncryptionError.decryptionFailed(let error) {
            Self.logger.warning("Deleting corrupted scrollback file: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: url)
        }
        return nil
    }

    func decrypt(_ combined: Data) throws -> Data {
        let key = try getOrCreateKey()
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw ScrollbackEncryptionError.decryptionFailed(error)
        }
    }
}
