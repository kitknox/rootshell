import LocalAuthentication
import Security
import os
import XCTest

nonisolated final class RemoteAskpassSavedPasswordTests: XCTestCase {
    private let sudo = RemoteAskpassSavedPassword(
        host: "Studio.local", port: 22, user: "ops", prompt: "[sudo] password for ops:"
    )

    func testAccountRoundTrips() {
        let parsed = RemoteAskpassSavedPassword(attributes: [kSecAttrAccount as String: sudo.account])
        XCTAssertEqual(parsed, sudo)
        XCTAssertEqual(parsed?.connection, "ops@studio.local:22")
        XCTAssertEqual(parsed?.prompt, "[sudo] password for ops:")
        XCTAssertNil(RemoteAskpassSavedPassword(attributes: [:]))
        XCTAssertNil(RemoteAskpassSavedPassword(attributes: [kSecAttrAccount as String: "no prompt line"]))
    }

    /// A saved password must never be offered to another host, port, user or prompt.
    func testEveryPartOfTheRequestSelectsTheEntry() {
        let same = RemoteAskpassSavedPassword(host: "studio.LOCAL", port: 22, user: "ops", prompt: sudo.prompt)
        XCTAssertEqual(same.account, sudo.account)
        let others = [
            RemoteAskpassSavedPassword(host: "studio2.local", port: 22, user: "ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 2222, user: "ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "Ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "ops", prompt: "GitHub token"),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "ops", prompt: ""),
        ]
        XCTAssertEqual(Set(others.map(\.account) + [sudo.account]).count, others.count + 1)
    }

    func testJumpChainIncludesOrderedEndpointsAndRoundTrips() throws {
        typealias Hop = RemoteAskpassSavedPassword.Hop
        func entry(_ hops: [Hop]) -> RemoteAskpassSavedPassword {
            .init(host: "10.0.0.5", port: 22, user: "ops", prompt: sudo.prompt, jumpChain: hops)
        }
        let a = Hop(host: "A", port: 22, user: "me")
        let b = Hop(host: "b", port: 2222, user: "ops@example.com")
        let viaBoth = entry([a, b])
        XCTAssertEqual(viaBoth.connection, "ops@10.0.0.5:22 via me@a:22 → ops@example.com@b:2222")
        XCTAssertEqual(RemoteAskpassSavedPassword(attributes: [kSecAttrAccount as String: viaBoth.account]), viaBoth)
        XCTAssertEqual(entry([a]), entry([Hop(host: "a", port: 22, user: "me")]))
        let routes = [
            entry([]), entry([a]), entry([b]), viaBoth, entry([b, a]),
            entry([Hop(host: "a", port: 23, user: "me")]),
            entry([Hop(host: "a", port: 22, user: "Me")]),
            entry([Hop(host: "b", port: 22, user: "me")]),
            entry([Hop(host: "b", port: 2222, user: "me@a:22 → ops@example.com")])
        ]
        XCTAssertEqual(Set(routes.map(\.account)).count, routes.count)
    }

    func testPasswordStaysOnDeviceBehindUserPresence() throws {
        let query = try sudo.passwordAttributes("secret", accessGroup: "test")
        XCTAssertEqual(query[kSecValueData as String] as? Data, Data("secret".utf8))
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertNotNil(query[kSecAttrAccessControl as String])
        // Accessibility belongs to the access control; the Keychain rejects both.
        XCTAssertNil(query[kSecAttrAccessible as String])
    }

    /// Listing and checking for an entry read only this item, so they never prompt.
    func testIndexEntryHoldsNoSecret() {
        let query = sudo.indexAttributes(accessGroup: "test")
        XCTAssertNil(query[kSecValueData as String])
        XCTAssertNil(query[kSecAttrAccessControl as String])
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(
            query[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String
        )
        XCTAssertNotEqual(
            query[kSecAttrService as String] as? String,
            sudo.passwordQuery(accessGroup: "test")[kSecAttrService as String] as? String
        )
    }

    func testReplacementUpdatesOnlyValueAndNeverDeletesOnFailure() async throws {
        let context = LAContext()
        let updates = OSAllocatedUnfairLock(initialState: 0)
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            add: { _ in XCTFail("Replacement must not add a new item"); return errSecParam },
            update: { [sudo] query, changes in
                XCTAssertFalse(Thread.isMainThread)
                var expected = sudo.passwordQuery(accessGroup: "test")
                expected[kSecUseAuthenticationContext as String] = context
                XCTAssertEqual(query as NSDictionary, expected as NSDictionary)
                XCTAssertTrue(context.interactionNotAllowed)
                XCTAssertEqual(changes as NSDictionary, [kSecValueData as String: Data("new".utf8)] as NSDictionary)
                updates.withLock { $0 += 1 }
                return errSecNotAvailable
            },
            delete: { _ in XCTFail("Replacement must preserve the old item and index"); return errSecParam }
        ))
        do {
            try await store.replace("new", for: sudo, context: context)
            XCTFail("Expected a failed update")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecNotAvailable))
        }
        XCTAssertEqual(updates.withLock { $0 }, 1)
    }

    func testFailedIndexCreationNeverWritesPassword() async throws {
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            add: { [sudo] attributes in
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(attributes as NSDictionary, sudo.indexAttributes(accessGroup: "test") as NSDictionary)
                return errSecNotAvailable
            },
            delete: { _ in XCTFail("Nothing was added"); return errSecParam }
        ))
        do {
            try await store.create("new", for: sudo)
            XCTFail("Expected a failed index write")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecNotAvailable))
        }
    }

    func testFailedPasswordWriteRollsBackOnlyTheNewIndex() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            add: { attributes in
                let index = (attributes as NSDictionary)[kSecValueData] == nil
                calls.withLock { $0.append(index ? "index" : "password") }
                return index ? errSecSuccess : errSecNotAvailable
            },
            delete: { [sudo] query in
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(query as NSDictionary, sudo.indexQuery(accessGroup: "test") as NSDictionary)
                calls.withLock { $0.append("rollback") }
                return errSecSuccess
            }
        ))
        do {
            try await store.create("new", for: sudo)
            XCTFail("Expected a failed password write")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecNotAvailable))
        }
        XCTAssertEqual(calls.withLock { $0 }, ["index", "password", "rollback"])
    }

    func testOrphanedPasswordKeepsRepairedIndex() async throws {
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            add: { attributes in
                (attributes as NSDictionary)[kSecValueData] == nil ? errSecSuccess : errSecDuplicateItem
            },
            delete: { _ in XCTFail("Keep the repaired index"); return errSecParam }
        ))
        do {
            try await store.create("new", for: sudo)
            XCTFail("Expected a duplicate")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecDuplicateItem))
        }
    }

    func testCancelledReplacementDoesNotWrite() async throws {
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            update: { _, _ in XCTFail("Cancelled request wrote to Keychain"); return errSecParam }
        ))
        let task = Task { [sudo] in
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.replace("new", for: sudo, context: LAContext())
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testConcurrentFirstSaveDoesNotReplaceOrRemoveAnExistingPassword() async throws {
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            add: { _ in errSecDuplicateItem },
            update: { _, _ in XCTFail("Unexpected replacement"); return errSecParam },
            delete: { _ in XCTFail("Unexpected deletion"); return errSecParam }
        ))
        do {
            try await store.create("new", for: sudo)
            XCTFail("Expected a duplicate")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecDuplicateItem))
        }
    }

    @MainActor
    func testSettingsTotalTracksSavesReplacementsAndDeletions() async throws {
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            read: { _, _ in errSecItemNotFound },
            add: { _ in errSecSuccess },
            update: { _, _ in errSecSuccess },
            delete: { _ in errSecSuccess }
        ))
        let list = RemoteAskpassPasswordList(store: store)
        XCTAssertNil(list.totalCount(sshCount: 0))
        await list.refresh()
        XCTAssertEqual(list.totalCount(sshCount: 0), 0)
        try await list.create("first", for: sudo)
        XCTAssertEqual(list.totalCount(sshCount: 0), 1)
        try await store.replace("second", for: sudo, context: LAContext())
        XCTAssertEqual(list.totalCount(sshCount: 2), 3)
        try await list.delete(sudo)
        XCTAssertEqual(list.totalCount(sshCount: 2), 2)
    }

    @MainActor
    func testFailedReadKeepsSnapshotUntilSuccessfulRefresh() async throws {
        let status = OSAllocatedUnfairLock(initialState: errSecSuccess)
        let store = RemoteAskpassPasswordStore(accessGroup: "test", keychain: .init(
            read: { [sudo] _, result in
                XCTAssertFalse(Thread.isMainThread)
                let current = status.withLock { $0 }
                if current == errSecSuccess {
                    result?.pointee = [[kSecAttrAccount as String: sudo.account]] as CFArray
                }
                return current
            }
        ))
        let list = RemoteAskpassPasswordList(store: store)
        await list.refresh()
        XCTAssertEqual(list.entries, [sudo])
        let exists = try await store.exists(sudo)
        XCTAssertTrue(exists)

        status.withLock { $0 = errSecInteractionNotAllowed }
        await list.refresh()
        XCTAssertEqual(list.entries, [sudo])
        XCTAssertNotNil(list.readError)
        do {
            _ = try await store.exists(sudo)
            XCTFail("A failed lookup must not look like a missing entry")
        } catch {
            XCTAssertEqual((error as NSError).code, Int(errSecInteractionNotAllowed))
        }

        status.withLock { $0 = errSecItemNotFound }
        await list.refresh()
        XCTAssertEqual(list.entries, [])
        XCTAssertNil(list.readError)
        let missing = try await store.exists(sudo)
        XCTAssertFalse(missing)
    }
}
