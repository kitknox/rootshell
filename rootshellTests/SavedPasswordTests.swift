import LocalAuthentication
import Security
import XCTest

@MainActor
final class SavedPasswordTests: XCTestCase {
    func testSelectionIsIndependentOfAppendOrderAndModificationDate() {
        let local = SSHSavedPassword(host: "target", username: "ops", storageLevel: .deviceOnly)
        var synced = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync)
        synced.lastModifiedDate = local.lastModifiedDate.addingTimeInterval(60)
        let key = local.connectionKey
        for entries in [[local, synced], [synced, local]] {
            XCTAssertEqual(entries.passwordIndex(for: key).map { entries[$0].id }, local.id)
            XCTAssertEqual(entries.passwordIndex(for: key, storageLevel: .iCloudSync).map { entries[$0].id }, synced.id)
            XCTAssertEqual(entries.passwordIndex(for: key, storageLevel: .backupOnly).map { entries[$0].id }, local.id)
        }
        XCTAssertEqual([synced].passwordIndex(for: key), 0)
        XCTAssertNil([synced].passwordIndex(for: key, storageLevel: .deviceOnly))
        XCTAssertNil([local].passwordIndex(for: key, storageLevel: .iCloudSync))
        XCTAssertNil([local, synced].passwordIndex(for: "other:22:ops"))
    }

    func testVPNPrefersLocalCredentialWithoutPrompting() {
        let key = "target:22:ops"
        var reads = 0
        let result = SSHPasswordKeychain.backgroundPassword(connectionKey: key, accessGroup: "test") { query in
            reads += 1
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, key)
            XCTAssertEqual(query[kSecAttrService as String] as? String, SSHPasswordKeychain.service)
            XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, "test")
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
            let context = query[kSecUseAuthenticationContext as String] as? LAContext
            XCTAssertEqual(context?.interactionNotAllowed, true)
            return (errSecSuccess, Data("local".utf8))
        }
        XCTAssertEqual(result, "local")
        XCTAssertEqual(reads, 1)
    }

    func testVPNUsesSyncedPasswordOnlyWhenLocalIsMissing() {
        var domains: [Bool] = []
        let result = SSHPasswordKeychain.backgroundPassword(connectionKey: "target:22:ops", accessGroup: "test") { query in
            guard let synced = query[kSecAttrSynchronizable as String] as? Bool else {
                XCTFail("Missing explicit storage domain")
                return (errSecParam, nil)
            }
            domains.append(synced)
            if synced { return (errSecSuccess, Data("synced".utf8)) }
            return (errSecItemNotFound, nil)
        }
        XCTAssertEqual(domains, [false, true])
        XCTAssertEqual(result, "synced")
    }

    func testSyncedPasswordTheAppMustAskForIsKeptFromOtherReaders() throws {
        for level in KeyStorageLevel.allCases {
            for requirement in KeyAuthRequirement.allCases {
                let entry = SSHSavedPassword(host: "target", username: "ops", storageLevel: level, authRequirement: requirement)
                let isProtected = level == .iCloudSync && requirement != .none
                let item = entry.keychainItem
                XCTAssertEqual(item.isProtected, isProtected)
                XCTAssertEqual(item.service == SSHPasswordKeychain.service, !isProtected)
                XCTAssertEqual(item.metadataService == SSHPasswordKeychain.metadataService, !isProtected)

                // The VPN, and versions that know only the original services, can't find it.
                let found = SSHPasswordKeychain.backgroundPassword(connectionKey: entry.connectionKey, accessGroup: "test") { query in
                    guard query[kSecAttrService as String] as? String == item.service,
                          query[kSecAttrSynchronizable as String] as? Bool == item.synchronized else {
                        return (errSecItemNotFound, nil)
                    }
                    return (errSecSuccess, Data("secret".utf8))
                }
                XCTAssertEqual(found, isProtected ? nil : "secret")

                // The app still lists it.
                XCTAssertEqual(SSHPasswordKeychain.Item(attributes: item.query(service: item.metadataService, accessGroup: "test")), item)
                XCTAssertTrue(try SSHPasswordKeychain.existsWithoutInteraction(item, accessGroup: "test") { query in
                    query[kSecAttrService as String] as? String == item.service ? errSecSuccess : errSecItemNotFound
                })
            }
        }
    }

    /// An older version can save and delete its own synced copy of the account.
    func testProtectedAndUnprotectedSyncedCopiesAreIndependent() throws {
        let protected = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync, authRequirement: .perUse)
        let plain = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync)
        let store = PasswordStore()
        try store.createSSHPassword("protected", entry: protected)
        try store.createSSHPassword("plain", entry: plain)
        XCTAssertEqual(store.metadata, [protected.keychainItem: protected, plain.keychainItem: plain])

        for entries in [[protected, plain], [plain, protected]] {
            for level in [nil, KeyStorageLevel.iCloudSync] {
                XCTAssertEqual(entries.passwordIndex(for: plain.connectionKey, storageLevel: level).map { entries[$0].id }, protected.id)
            }
        }

        // A backup holding both restores each to its own copy.
        for entry in [protected, plain] {
            let other = entry.id == plain.id ? protected : plain
            XCTAssertNil([other].passwordIndex(for: entry.connectionKey, storageLevel: .iCloudSync, authRequirement: entry.authRequirement))
            XCTAssertEqual([other, entry].passwordIndex(for: entry.connectionKey, storageLevel: .iCloudSync, authRequirement: entry.authRequirement), 1)
        }

        try store.deleteSSHPassword(plain.keychainItem)
        try store.deleteSSHPasswordMetadata(plain.keychainItem)
        XCTAssertEqual(store.metadata, [protected.keychainItem: protected])
        XCTAssertEqual(Set(store.credentials.keys), [protected.keychainItem])
    }

    func testVPNDoesNotBypassLockedOrInvalidLocalPassword() {
        let failures: [(OSStatus, Data?)] = [
            (errSecInteractionNotAllowed, nil), (errSecAuthFailed, nil),
            (errSecNotAvailable, nil), (errSecSuccess, Data()), (errSecSuccess, Data([0xff]))
        ]
        for failure in failures {
            var reads = 0
            let result = SSHPasswordKeychain.backgroundPassword(connectionKey: "target:22:ops", accessGroup: "test") { _ in
                reads += 1
                return failure
            }
            XCTAssertNil(result)
            XCTAssertEqual(reads, 1)
        }
    }

    func testPartialLoadPreservesLegacyUsageForLaterMigration() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let available = SSHSavedPassword(host: "available", username: "ops")
        let delayed = SSHSavedPassword(host: "delayed", username: "ops")
        let date = delayed.createdDate.addingTimeInterval(60)
        let legacy = [available.connectionKey: date, delayed.connectionKey: date.addingTimeInterval(30)]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "sshPasswordLastUsedDates")

        var entries = [available]
        SSHPasswordLastUsedDates(defaults: defaults).apply(to: &entries)
        XCTAssertEqual(entries.first?.lastUsedDate, date)
        entries = [available, delayed]
        SSHPasswordLastUsedDates(defaults: defaults).apply(to: &entries)
        XCTAssertEqual(entries.map(\.lastUsedDate), [date, date.addingTimeInterval(30)])
        let data = try XCTUnwrap(defaults.data(forKey: "sshPasswordLastUsedDates"))
        let migrated = try JSONDecoder().decode([String: Date].self, from: data)
        XCTAssertEqual(Set(migrated.keys), [available.id.uuidString, delayed.id.uuidString])
    }

    func testRestoreIdentityDistinguishesSyncedAndLocalCopies() {
        let local = SSHSavedPassword(host: "target", username: "ops", storageLevel: .deviceOnly)
        let backup = SSHSavedPassword(host: "target", username: "ops", storageLevel: .backupOnly)
        let synced = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync)
        var existing = Set([synced.keychainItem])
        XCTAssertTrue(existing.insert(local.keychainItem).inserted)
        XCTAssertFalse(existing.insert(backup.keychainItem).inserted)
        XCTAssertFalse(existing.insert(synced.keychainItem).inserted)
        XCTAssertEqual(existing.count, 2)
    }

    func testLastUsedSurvivesReloadAndDeletionOfTheOtherDomain() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = SSHSavedPassword(host: "target", username: "ops", storageLevel: .deviceOnly)
        let synced = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync)
        let usage = SSHPasswordLastUsedDates(defaults: defaults)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        usage.set(date, for: local.id)
        var entries = [synced, local]
        usage.apply(to: &entries)
        XCTAssertNil(entries[0].lastUsedDate)
        XCTAssertEqual(entries[1].lastUsedDate, date)

        usage.set(date.addingTimeInterval(10), for: synced.id)
        usage.set(nil, for: local.id)
        let reloaded = SSHPasswordLastUsedDates(defaults: defaults)
        reloaded.apply(to: &entries)
        XCTAssertEqual(entries[0].lastUsedDate, date.addingTimeInterval(10))
        XCTAssertNil(entries[1].lastUsedDate)
    }

    func testLegacyUsageOnlyMigratesUnambiguousDates() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = SSHSavedPassword(host: "target", username: "ops", storageLevel: .deviceOnly)
        let synced = SSHSavedPassword(host: "target", username: "ops", storageLevel: .iCloudSync)
        let single = SSHSavedPassword(host: "other", username: "ops")
        let date = single.createdDate.addingTimeInterval(60)
        let legacy = [local.connectionKey: date, single.connectionKey: date]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "sshPasswordLastUsedDates")
        let usage = SSHPasswordLastUsedDates(defaults: defaults)
        var entries = [local, synced, single]
        usage.apply(to: &entries)
        XCTAssertEqual(entries.map(\.lastUsedDate), [nil, nil, date])
        entries = [local, single]
        usage.apply(to: &entries)
        XCTAssertEqual(entries.map(\.lastUsedDate), [nil, date])
    }

    func testDeletedOrReplacedPrefillCannotBeSavedBack() {
        let entry = SSHSavedPassword(host: "target", username: "ops")
        let draft = SSHPasswordDraft(prefilling: "old", entry: entry)
        XCTAssertFalse(draft.isStale(current: entry))
        XCTAssertTrue(draft.isStale(current: nil))
        XCTAssertTrue(draft.isStale(current: SSHSavedPassword(host: "target", username: "ops")))
        XCTAssertNil(draft.valueToSave(requested: true))
    }

    func testInPlaceUpdateInvalidatesPrefillButUsingThePasswordDoesNot() {
        var entry = SSHSavedPassword(host: "target", username: "ops")
        let draft = SSHPasswordDraft(prefilling: "old", entry: entry)
        entry.lastUsedDate = Date()
        XCTAssertFalse(draft.isStale(current: entry))
        entry.lastModifiedDate.addTimeInterval(1)
        XCTAssertTrue(draft.isStale(current: entry))
        XCTAssertNil(draft.valueToSave(requested: true))
    }

    func testEditingPrefillAllowsAnExplicitSave() {
        let entry = SSHSavedPassword(host: "target", username: "ops")
        var draft = SSHPasswordDraft(prefilling: "old", entry: entry)
        draft.text = "new"
        XCTAssertFalse(draft.isStale(current: nil))
        XCTAssertNil(draft.valueToSave(requested: false))
        XCTAssertEqual(draft.valueToSave(requested: true), "new")
        draft.text = ""
        XCTAssertNil(draft.valueToSave(requested: true))
    }

    func testLegacyProfileCannotRestoreDeletedPassword() throws {
        let data = Data(#"{"password":{"_0":"old"}}"#.utf8)
        let auth = try JSONDecoder().decode(SSHConfig.AuthMethod.self, from: data)
        XCTAssertEqual(auth, .password("old"))
        XCTAssertEqual(auth.forProfile(hasSavedPassword: false), .password(""))
        XCTAssertEqual(auth.forProfile(hasSavedPassword: true), .savedPassword)
        let encoded = try JSONEncoder().encode(auth)
        XCTAssertEqual(try JSONDecoder().decode(SSHConfig.AuthMethod.self, from: encoded), .password(""))
    }

    func testProfilePreservesPromptAndOtherAuthenticationMethods() {
        for auth in [SSHConfig.AuthMethod.password(""), .savedPassword, .key(UUID()), .keyboardInteractive] {
            XCTAssertEqual(auth.forProfile(hasSavedPassword: true), auth)
        }
    }

    func testDiscoveryReadsMetadataPayloadsOneAtATime() {
        let list = SSHPasswordKeychain.metadataQuery(accessGroup: "test")
        XCTAssertEqual(list[kSecAttrService as String] as? String, SSHPasswordKeychain.metadataService)
        XCTAssertEqual(list[kSecMatchLimit as String] as? String, kSecMatchLimitAll as String)
        XCTAssertEqual(list[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertNil(list[kSecReturnData as String])
        XCTAssertEqual(list[kSecAttrSynchronizable as String] as? String, kSecAttrSynchronizableAny as String)
        XCTAssertEqual((list[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed, true)

        for item in SSHPasswordKeychain.Item.inPreferenceOrder(for: "target:22:ops") {
            let read = SSHPasswordKeychain.metadataQuery(accessGroup: "test", item: item)
            XCTAssertEqual(read[kSecAttrService as String] as? String, item.metadataService)
            XCTAssertEqual(read[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
            XCTAssertEqual(read[kSecReturnData as String] as? Bool, true)
            XCTAssertEqual(read[kSecAttrAccount as String] as? String, item.connectionKey)
            XCTAssertEqual(read[kSecAttrSynchronizable as String] as? Bool, item.synchronized)
            XCTAssertEqual((read[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed, true)
        }
    }

    func testDiscoveryChecksEachDomainWithoutPromptingOrReadingSecrets() throws {
        for item in SSHPasswordKeychain.Item.inPreferenceOrder(for: "target:22:ops") {
            let exists = try SSHPasswordKeychain.existsWithoutInteraction(item, accessGroup: "test") { query in
                XCTAssertEqual(query[kSecAttrService as String] as? String, item.service)
                XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, "test")
                XCTAssertEqual(query[kSecAttrAccount as String] as? String, item.connectionKey)
                XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, item.synchronized)
                XCTAssertNil(query[kSecReturnData as String])
                let context = query[kSecUseAuthenticationContext as String] as? LAContext
                XCTAssertEqual(context?.interactionNotAllowed, true)
                return errSecSuccess
            }
            XCTAssertTrue(exists)
        }
    }

    func testDiscoveryKeepsLockedPasswordsAndRejectsOrphanedMetadata() throws {
        let item = SSHPasswordKeychain.Item(connectionKey: "target:22:ops", synchronized: false)
        XCTAssertTrue(try SSHPasswordKeychain.existsWithoutInteraction(item, accessGroup: "test") { _ in
            errSecInteractionNotAllowed
        })
        XCTAssertFalse(try SSHPasswordKeychain.existsWithoutInteraction(item, accessGroup: "test") { _ in
            errSecItemNotFound
        })
        XCTAssertThrowsError(try SSHPasswordKeychain.existsWithoutInteraction(item, accessGroup: "test") { _ in
            errSecNotAvailable
        })
    }

    func testQueriesTargetOnlyTheSelectedDomain() throws {
        for level in KeyStorageLevel.allCases {
            let entry = SSHSavedPassword(host: "target", username: "ops", storageLevel: level)
            let query = entry.keychainItem.query(service: "test", accessGroup: "group")
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, entry.connectionKey)
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, level == .iCloudSync)
            XCTAssertEqual(try XCTUnwrap(SSHPasswordKeychain.Item(attributes: query)), entry.keychainItem)
        }
    }

    func testReplacementOnlyReplacesMetadataInItsOwnDomain() throws {
        for old in KeyStorageLevel.allCases {
            for new in KeyStorageLevel.allCases {
                let store = PasswordStore()
                let orphan = SSHSavedPassword(host: "target", username: "ops", storageLevel: old)
                store.metadata[orphan.keychainItem] = orphan
                let entry = SSHSavedPassword(host: "target", username: "ops", storageLevel: new)
                try store.createSSHPassword("new", entry: entry)
                XCTAssertEqual(store.credentials[entry.keychainItem], new)
                XCTAssertEqual(store.metadata[entry.keychainItem]?.storageLevel, new)
                XCTAssertEqual(store.metadata[entry.keychainItem]?.id, entry.id)
                if (old == .iCloudSync) != (new == .iCloudSync) {
                    XCTAssertEqual(store.metadata[orphan.keychainItem], orphan)
                }
            }
        }
    }

    func testOtherDomainSurvivesCreationAndRollback() throws {
        for level in KeyStorageLevel.allCases {
            let other: KeyStorageLevel = level == .iCloudSync ? .deviceOnly : .iCloudSync
            let existing = SSHSavedPassword(host: "target", username: "ops", storageLevel: other)
            let entry = SSHSavedPassword(host: "target", username: "ops", storageLevel: level)
            let store = PasswordStore()
            try store.createSSHPassword("existing", entry: existing)

            store.failMetadataAdd = true
            XCTAssertThrowsError(try store.createSSHPassword("new", entry: entry))
            XCTAssertEqual(store.credentials, [existing.keychainItem: other])
            XCTAssertEqual(store.metadata, [existing.keychainItem: existing])

            store.failMetadataAdd = false
            try store.createSSHPassword("new", entry: entry)
            XCTAssertEqual(store.credentials.count, 2)
            XCTAssertEqual(store.metadata.count, 2)
            XCTAssertEqual(store.metadata[existing.keychainItem], existing)
            XCTAssertEqual(store.metadata[entry.keychainItem], entry)
        }
    }

    func testFailedCredentialAddPreservesExistingMetadata() throws {
        let store = PasswordStore()
        let existing = SSHSavedPassword(host: "target", username: "ops", storageLevel: .deviceOnly)
        try store.createSSHPassword("existing", entry: existing)
        let entry = SSHSavedPassword(host: "target", username: "ops", storageLevel: .backupOnly)
        XCTAssertThrowsError(try store.createSSHPassword("new", entry: entry))
        XCTAssertEqual(store.metadata[existing.keychainItem], existing)
        XCTAssertEqual(store.credentials[existing.keychainItem], .deviceOnly)
    }
}

@MainActor
private final class PasswordStore: SSHPasswordStorage {
    enum Failure: Error { case duplicate, write }
    var credentials: [SSHPasswordKeychain.Item: KeyStorageLevel] = [:]
    var metadata: [SSHPasswordKeychain.Item: SSHSavedPassword] = [:]
    var failMetadataAdd = false

    func saveSSHPassword(_ password: String, connectionKey: String, storageLevel: KeyStorageLevel,
                         authRequirement: KeyAuthRequirement) throws {
        let item = SSHPasswordKeychain.Item(
            connectionKey: connectionKey, storageLevel: storageLevel, authRequirement: authRequirement
        )
        guard credentials[item] == nil else { throw Failure.duplicate }
        credentials[item] = storageLevel
    }

    func deleteSSHPassword(_ item: SSHPasswordKeychain.Item) throws {
        credentials[item] = nil
    }

    func saveSSHPasswordMetadata(_ data: Data, item: SSHPasswordKeychain.Item, storageLevel: KeyStorageLevel) throws {
        guard metadata[item] == nil else { throw Failure.duplicate }
        if failMetadataAdd { throw Failure.write }
        metadata[item] = try JSONDecoder().decode(SSHSavedPassword.self, from: data)
    }

    func deleteSSHPasswordMetadata(_ item: SSHPasswordKeychain.Item) throws {
        metadata[item] = nil
    }
}
