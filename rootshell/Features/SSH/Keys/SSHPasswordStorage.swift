import Foundation

extension SSHPasswordKeychain.Item {
    nonisolated init(connectionKey: String, storageLevel: KeyStorageLevel) {
        self.init(connectionKey: connectionKey, synchronized: storageLevel == .iCloudSync)
    }
}

extension SSHSavedPassword {
    nonisolated var keychainItem: SSHPasswordKeychain.Item {
        .init(connectionKey: connectionKey, storageLevel: storageLevel)
    }
}

@MainActor
protocol SSHPasswordStorage {
    func saveSSHPassword(_ password: String, connectionKey: String, storageLevel: KeyStorageLevel,
                         authRequirement: KeyAuthRequirement) throws
    func deleteSSHPassword(_ item: SSHPasswordKeychain.Item) throws
    func saveSSHPasswordMetadata(_ metadata: Data, connectionKey: String, storageLevel: KeyStorageLevel) throws
    func deleteSSHPasswordMetadata(_ item: SSHPasswordKeychain.Item) throws
}

extension SSHPasswordStorage {
    func createSSHPassword(_ password: String, entry: SSHSavedPassword) throws {
        let data = try JSONEncoder().encode(entry)
        let key = entry.connectionKey
        // Add first. A duplicate credential must leave its metadata untouched.
        try saveSSHPassword(password, connectionKey: key, storageLevel: entry.storageLevel,
                            authRequirement: entry.authRequirement)
        do {
            // The successful add proves there was no credential in this domain.
            // Only that domain's leftover metadata is safe to replace.
            try deleteSSHPasswordMetadata(entry.keychainItem)
            try saveSSHPasswordMetadata(data, connectionKey: key, storageLevel: entry.storageLevel)
        } catch {
            // A credential without metadata would be invisible and block retries.
            try deleteSSHPassword(entry.keychainItem)
            throw error
        }
    }
}
