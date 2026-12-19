#!/usr/bin/env python3
"""Run the profile manager's delete path against a disposable sync store."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
manager = (root / "rootshell/Features/Profiles/ConnectionProfileManager.swift").read_text()
start = manager.index("    func deleteProfile(id: UUID) throws {")
end = manager.index("\n    }", start) + len("\n    }")

# The app singleton opens real profiles, Keychain and CloudKit. Compile its
# delete method with the production file store and record the cleanup calls.
source = r"""
import Foundation
import os.log

enum ProtocolKind: String, Codable, CaseIterable {
    case ssh, mosh, trzsz, local, vnc, kvm, browser
}
struct Profile: SyncableRecord {
    var id = UUID()
    let connectionProtocol: ProtocolKind
    var isDeleted = false
    var modifiedAt = Date()
}

@MainActor enum BrowserSessions {
    static var removals: [UUID] = []
    static func removeData(forProfile id: UUID) { removals.append(id) }
}
@MainActor final class KeybindManager {
    static let shared = KeybindManager()
    var cleared: [UUID] = []
    func clearProfileShortcut(profileID: UUID) { cleared.append(profileID) }
}
@MainActor final class Manager {
    static let logger = Logger(subsystem: "ProfileDeletionTest", category: "profiles")
    var store: SyncableFileStore<Profile>
    var passwords: [UUID] = []
    var prunes = 0, refreshes = 0

    init(_ directory: URL) {
        store = SyncableFileStore(storeName: "test", directoryURL: directory)
    }

    func deleteKVMHostPassword(profileID: UUID) { passwords.append(profileID) }
    func pruneRemoteScreenSnapshots() { prunes += 1 }
    func updateProfilesFromStore() { refreshes += 1 }
""" + manager[start:end] + r"""
}

@main enum Check {
    static func require(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL: \(message)"); exit(1) }
    }

    @MainActor static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let manager = Manager(directory)
        let keep = Profile(connectionProtocol: .browser)
        try manager.store.save(keep)
        var deleted: [UUID] = []
        var browser: [UUID] = []
        var kvm: [UUID] = []
        for kind in ProtocolKind.allCases {
            let profile = Profile(connectionProtocol: kind)
            try manager.store.save(profile)
            try manager.deleteProfile(id: profile.id)
            deleted.append(profile.id)
            if kind == .browser { browser.append(profile.id) }
            if kind == .kvm { kvm.append(profile.id) }
            require(BrowserSessions.removals == browser, "\(kind) deletion requested unexpected browser cleanup")
            try manager.deleteProfile(id: profile.id)
            try manager.deleteProfile(id: UUID())
            require(BrowserSessions.removals == browser, "repeated or missing deletion touched browser data")
            require(manager.passwords == kvm, "incorrect KVM cleanup")
            require(KeybindManager.shared.cleared == deleted, "incorrect shortcut cleanup")
            require(manager.prunes == deleted.count && manager.refreshes == deleted.count, "incorrect refresh count")
            manager.store.reload()
            require(manager.store.record(for: profile.id)?.isDeleted == true, "missing sync tombstone")
            require(manager.store.activeRecords.map(\.id) == [keep.id], "unrelated profile changed")
        }
        print("PASS: seven profile types, browser and KVM cleanup, repeated deletion and reload")

        try FileManager.default.removeItem(at: directory)
        do {
            try manager.deleteProfile(id: keep.id)
            require(false, "expected a write failure")
        } catch {
            require(manager.store.record(for: keep.id)?.isDeleted == false, "failed delete changed the record")
            require(KeybindManager.shared.cleared == deleted, "failed delete cleared a shortcut")
            require(BrowserSessions.removals == browser, "failed delete cleared website data")
        }
        print("PASS: a failed write preserved the profile and shortcut")
    }
}
"""

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    test = folder / "ProfileDeletion.swift"
    test.write_text(source)
    sync = root / "rootshell/Core/Sync"
    program = folder / "test"
    subprocess.run(["swiftc", "-parse-as-library", sync / "SyncableRecord.swift",
                    sync / "SyncableFileStore.swift", test, "-o", program], check=True)
    raise SystemExit(subprocess.run([program, folder / "store"]).returncode)
