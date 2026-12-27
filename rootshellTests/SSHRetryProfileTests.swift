import XCTest

@MainActor
final class SSHRetryProfileTests: XCTestCase {
    private enum Failure: Error { case keychain, write }

    private final class Store {
        var profiles: SyncableFileStore<ConnectionProfile>
        let overrides: DeviceKeyOverrideManager
        let overrideURL: URL
        var writes = 0
        var failWrite = false
        var savedProfileConfig: SSHConfig?

        init(directory: URL) {
            profiles = SyncableFileStore(storeName: "test", directoryURL: directory.appendingPathComponent("profiles"))
            overrideURL = directory.appendingPathComponent("overrides.json")
            overrides = DeviceKeyOverrideManager(fileURL: overrideURL)
        }

        func retry(_ profile: ConnectionProfile, failed: SSHConfig? = nil,
                   didEditAutoStart: Bool = false) -> SSHRetryProfileUpdate? {
            SSHRetryProfileUpdate(profileID: profile.id, original: failed ?? profile.sshConfig,
                                  didEditAutoStart: didEditAutoStart, lookup: { self.profiles.record(for: $0) }) { edited in
                if self.failWrite { throw Failure.write }
                try self.profiles.save(edited)
                self.writes += 1
            } didSave: { saved, edits in
                self.savedProfileConfig = saved
                self.overrides.reconcile(edits, forProfile: profile.id)
            }
        }

        func reloadedOverride(_ id: UUID) -> DeviceKeyOverride? {
            DeviceKeyOverrideManager(fileURL: overrideURL).override(forProfile: id)
        }

        func reload(_ id: UUID) throws -> ConnectionProfile {
            profiles.reload()
            return try XCTUnwrap(profiles.record(for: id))
        }
    }

    private func makeStore() -> Store {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return Store(directory: directory)
    }

    private func submit(_ config: SSHConfig, to retry: SSHRetryProfileUpdate?,
                        sources: [Int?]? = nil) throws {
        let hops = (sources ?? config.jumpChain.indices.map { $0 }).map {
            SSHProfileSubmission.Hop(originalIndex: $0, savePassword: true)
        }
        let submission = SSHProfileSubmission(config: config, passwordDraft: SSHPasswordDraft(),
                                               savePassword: true, hops: hops)
        var save = retry != nil
        try submission.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
            XCTFail("Unexpected password write")
        }
    }

    func testOptInUpdatesOnlySourceAndPreservesLatestMetadataAndSessionOverrides() throws {
        let store = makeStore()
        let synced = UUID(), replacement = UUID()
        var saved = SSHConfig(host: "server", username: "wrong", keyID: UUID(), cachedIP: "192.0.2.1",
                              hssShorthand: "work", cloudInstanceLabel: "Builder",
                              agentConfig: .withAllKeys(mode: .perRequest), tmuxAutoEnable: true,
                              launchCommand: "profile")
        saved.gpgAgentConfig = .withAllKeys(mode: .perRequest)
        saved.askpassConfig.enabled = true
        saved.terminalType = "xterm"
        saved.multiplexerSessionName = "main"
        saved.jumpChain = [.init(host: "jump", username: "ops", authMethod: .key(synced))]
        saved.keyResolutionHints = [synced.uuidString: .init(keyName: "synced")]
        var profile = ConnectionProfile(name: "Work", sshConfig: saved, folderPath: "Servers",
                                        tags: ["work"], vpnEnabled: true)
        let other = ConnectionProfile(name: "Other", sshConfig: saved)
        try store.profiles.save(profile)
        try store.profiles.save(other)
        var failed = saved
        failed.launchCommand = " temporary override\n"
        failed.tmuxAutoEnable = false
        failed.herdrAutoEnable = true
        failed.multiplexerSessionName = "resume"
        failed.jumpChain[0].authMethod = .key(UUID())
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        XCTAssertEqual(retry.name, "Servers/Work")
        var edited = failed
        edited.launchCommand = "temporary override"
        edited.fallbackKeyIDs = [UUID()]
        try submit(edited, to: retry)
        XCTAssertEqual(store.writes, 0)

        edited.username = "alice"
        edited.port = 2222
        edited.authMethod = .key(replacement)
        edited.keyResolutionHints = [replacement.uuidString: .init(keyName: "new")]
        try submit(edited, to: nil)
        XCTAssertEqual(try store.reload(profile.id).sshConfig, saved)
        profile.notes = "changed while open"
        profile.useCount = 7
        profile.themeName = "Midnight"
        try store.profiles.save(profile)
        try submit(edited, to: retry)
        let updated = try store.reload(profile.id)
        XCTAssertEqual(store.profiles.activeCount, 2)
        XCTAssertEqual(store.writes, 1)
        XCTAssertEqual(try store.reload(other.id).sshConfig, saved)
        XCTAssertEqual(updated.notes, profile.notes)
        XCTAssertEqual(updated.useCount, 7)
        XCTAssertEqual(updated.folderPath, profile.folderPath)
        XCTAssertEqual(updated.themeName, profile.themeName)
        XCTAssertEqual(updated.tags, profile.tags)
        XCTAssertTrue(updated.vpnEnabled)
        saved.username = "alice"
        saved.port = 2222
        saved.authMethod = .key(replacement)
        saved.keyResolutionHints?[replacement.uuidString] = .init(keyName: "new")
        saved.hssShorthand = nil
        XCTAssertEqual(updated.sshConfig, saved)
    }

    func testCommandEditDoesNotRevertConcurrentAuthenticationChanges() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", authMethod: .savedPassword,
                              jumpHost: .init(host: "gateway", username: "ops", authMethod: .savedPassword))
        var profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        var failed = saved
        failed.authMethod = .password("resolved")
        failed.jumpChain[0].authMethod = .password("resolved hop")
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        profile.sshConfig.authMethod = .key(UUID())
        profile.sshConfig.jumpChain[0].authMethod = .key(UUID())
        try store.profiles.save(profile)
        var edited = failed
        edited.launchCommand = "pwd"
        edited.jumpChain[0].authMethod = .savedPassword
        let draft = SSHPasswordDraft(prefilling: "resolved", entry: .init(host: "server", username: "alice"))
        let form = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: true,
                                        hops: [.init(originalIndex: 0, savePassword: true)])
        var save = true
        try form.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
            XCTFail("Rewrote a prefill")
        }
        profile.sshConfig.launchCommand = "pwd"
        XCTAssertEqual(try store.reload(profile.id).sshConfig, profile.sshConfig)
    }

    func testTypedPasswordsSupersedeConcurrentKeysOnTargetAndHop() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", authMethod: .savedPassword,
                              jumpHost: .init(host: "gateway", username: "ops", authMethod: .savedPassword))
        var profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let retry = try XCTUnwrap(store.retry(profile))
        profile.sshConfig.authMethod = .key(UUID())
        profile.sshConfig.jumpChain[0].authMethod = .key(UUID())
        try store.profiles.save(profile)

        var draft = SSHPasswordDraft(prefilling: "old", entry: .init(host: "server", username: "alice"))
        draft.text = "new target"
        var edited = saved
        edited.authMethod = .password(draft.text)
        edited.jumpChain[0].authMethod = .password("new hop")
        let form = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: true,
                                        hops: [.init(originalIndex: 0, savePassword: true)])
        var save = true
        var passwords = [String: String]()
        try form.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { value, host, _, _ in
            passwords[host] = value
        }
        XCTAssertEqual(passwords, ["server": "new target", "gateway": "new hop"])
        XCTAssertEqual(try store.reload(profile.id).sshConfig, saved)
    }

    func testNewCommandUsesDisplayedModeAfterDetachedSessionReset() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", keyID: UUID(),
                              launchCommand: "old", launchCommandMode: .initialCommandWithPTY)
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let target = try XCTUnwrap(MuxSessionTarget(type: .tmux, sessionName: "detached"))
        let failed = saved.resumingMultiplexer(target)
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        var edited = failed
        edited.launchCommand = "pwd"
        try submit(edited, to: retry)
        let updated = try store.reload(profile.id).sshConfig
        XCTAssertEqual(updated.launchCommand, "pwd")
        XCTAssertEqual(updated.launchCommandMode, .afterConnect)
        XCTAssertFalse(updated.tmuxAutoEnable)
    }

    func testNewTargetKeyReplacesFailingOverrideOnlyAfterSuccessfulProfileWrite() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", keyID: UUID())
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let local = UUID()
        store.overrides.save(.init(target: .profile(profile.id), targetKeyID: local, createdAt: Date()))
        var failed = saved
        failed.authMethod = .key(local)
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        var edited = failed
        edited.authMethod = .key(UUID())
        store.failWrite = true
        XCTAssertThrowsError(try submit(edited, to: retry))
        XCTAssertNil(store.savedProfileConfig)
        XCTAssertEqual(store.reloadedOverride(profile.id)?.targetKeyID, local)
        store.failWrite = false
        try submit(edited, to: retry)
        XCTAssertNil(store.reloadedOverride(profile.id))
        XCTAssertEqual(try store.reload(profile.id).sshConfig, edited)
    }

    func testCorrectedKeysClearOnlyAffectedOverridesEvenWhenReturningToSyncedKey() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", keyID: UUID(),
                              jumpHost: .init(host: "gateway", username: "ops", authMethod: .key(UUID())))
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let local = UUID(), localHop = UUID()
        store.overrides.save(.init(target: .profile(profile.id), targetKeyID: local,
                                   jumpHostKeyID: localHop, createdAt: Date()))
        var failed = saved
        failed.authMethod = .key(local)
        failed.jumpChain[0].authMethod = .key(localHop)
        var edited = failed
        edited.authMethod = saved.authMethod
        try submit(edited, to: XCTUnwrap(store.retry(profile, failed: failed)))
        XCTAssertNil(store.reloadedOverride(profile.id)?.targetKeyID)
        XCTAssertEqual(store.reloadedOverride(profile.id)?.jumpHostKeyID, localHop)
        XCTAssertEqual(store.writes, 0)

        failed = edited
        edited.jumpChain[0].authMethod = .key(UUID())
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        store.failWrite = true
        XCTAssertThrowsError(try submit(edited, to: retry))
        XCTAssertEqual(store.reloadedOverride(profile.id)?.jumpHostKeyID, localHop)
        store.failWrite = false
        try submit(edited, to: retry)
        XCTAssertNil(store.reloadedOverride(profile.id))
        XCTAssertEqual(try store.reload(profile.id).sshConfig, edited)
    }

    func testHopPortAndOrderEditsKeepSyncedKeysAndRemapDeviceKeys() throws {
        let store = makeStore()
        let first = UUID(), second = UUID(), local = UUID()
        var saved = SSHConfig(host: "server", username: "alice", keyID: UUID(), cachedIP: "192.0.2.1")
        saved.jumpChain = [.init(host: "one", username: "ops", authMethod: .key(first),
                                 keyResolutionHints: [first.uuidString: .init(keyName: "one")]),
                           .init(host: "two", username: "ops", authMethod: .key(second))]
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        store.overrides.save(.init(target: .profile(profile.id), jumpHostKeyID: local, createdAt: Date()))
        var failed = saved
        failed.jumpChain[0].authMethod = .key(local)
        let retry = try XCTUnwrap(store.retry(profile, failed: failed))
        var edited = failed
        edited.jumpChain[0].port = 2222
        edited.jumpChain[0].keyResolutionHints = nil
        try submit(edited, to: retry)
        saved.jumpChain[0].port = 2222
        saved.cachedIP = nil
        let updated = try store.reload(profile.id)
        XCTAssertEqual(updated.sshConfig, saved)
        XCTAssertEqual(store.reloadedOverride(profile.id)?.jumpHostKeyID, local)

        let next = try XCTUnwrap(store.retry(updated, failed: edited))
        edited.jumpChain.reverse()
        try submit(edited, to: next, sources: [1, 0])
        XCTAssertEqual(try store.reload(profile.id).sshConfig.jumpChain, Array(saved.jumpChain.reversed()))
        XCTAssertNil(store.reloadedOverride(profile.id)?.jumpHostKeyID)
        XCTAssertEqual(store.reloadedOverride(profile.id)?.extraJumpHostKeyIDs, ["1": local])
    }

    func testOnlyProfileSavesRequireSuccessfulPasswordStorage() throws {
        let config = SSHConfig(host: "server", username: "alice", password: "new")
        var draft = SSHPasswordDraft()
        draft.text = "new"
        let submission = SSHProfileSubmission(config: config, passwordDraft: draft, savePassword: true, hops: [])
        XCTAssertEqual(submission.config.authMethod, .savedPassword)
        var save = false
        XCTAssertNoThrow(try submission.save(to: nil, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
            throw Failure.keychain
        })
        XCTAssertThrowsError(try submission.save(to: nil, saveToRetryProfile: &save, creatingProfile: true) { _, _, _, _ in
            throw Failure.keychain
        })
    }

    func testPasswordsAndAdvancedEditsSurviveFailedSaveAndRetry() throws {
        let store = makeStore()
        let key = UUID()
        var saved = SSHConfig(host: "server", username: "alice", keyID: key, tmuxAutoEnable: true)
        saved.keyResolutionHints = [key.uuidString: .init(keyName: "old")]
        saved.jumpChain = [.init(host: "one", username: "ops", authMethod: .key(key)),
                           .init(host: "two", username: "ops", authMethod: .savedPassword)]
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let retry = try XCTUnwrap(store.retry(profile))
        var edited = saved
        edited.authMethod = .password("once")
        edited.jumpChain[0].authMethod = .password("also once")
        edited.jumpChain[1].authMethod = .password("save hop")
        edited.tmuxAutoEnable = false
        edited.zmxAutoEnable = true
        edited.portForwardConfig = PortForwardConfig(forwards: [
            .init(direction: .local, bindPort: 8080, targetHost: "localhost", targetPort: 80)
        ])
        var draft = SSHPasswordDraft()
        draft.text = "once"
        let submission = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: false,
                                              hops: [.init(originalIndex: 0, savePassword: false),
                                                     .init(originalIndex: 1, savePassword: true)])
        var save = true
        XCTAssertEqual(submission.config.authMethod, .password(""))
        XCTAssertEqual(submission.config.jumpChain.map(\.authMethod), [.password(""), .savedPassword])
        XCTAssertThrowsError(try submission.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
            throw Failure.keychain
        })
        XCTAssertEqual(store.writes, 0)
        store.failWrite = true
        XCTAssertThrowsError(try submission.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in })
        XCTAssertEqual(try store.reload(profile.id).sshConfig, saved)
        store.failWrite = false
        var writes = [String: String]()
        try submission.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { value, host, port, user in
            writes["\(user)@\(host):\(port)"] = value
        }
        XCTAssertEqual(writes, ["ops@two:22": "save hop"])
        let updated = try store.reload(profile.id)
        var expected = submission.config
        expected.keyResolutionHints = nil
        XCTAssertEqual(updated.sshConfig, expected)
        XCTAssertEqual(edited.authMethod, .password("once"))

        let next = try XCTUnwrap(store.retry(updated, failed: edited))
        let saving = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: true,
                                          hops: [.init(originalIndex: 0, savePassword: true),
                                                 .init(originalIndex: 1, savePassword: false)])
        try saving.save(to: next, saveToRetryProfile: &save, creatingProfile: false) { value, host, _, _ in writes[host] = value }
        XCTAssertEqual(writes["server"], "once")
        XCTAssertEqual(writes["one"], "also once")
        let reloaded = try store.reload(profile.id).sshConfig
        XCTAssertEqual(reloaded.authMethod, .savedPassword)
        XCTAssertEqual(reloaded.jumpChain.map(\.authMethod), [.savedPassword, .password("")])
    }

    func testUnavailableProfileStopsBeforeWritingPasswords() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", authMethod: .savedPassword)
        var profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let retry = try XCTUnwrap(store.retry(profile))
        var draft = SSHPasswordDraft()
        draft.text = "new"
        var edited = saved
        edited.authMethod = .password(draft.text)
        let submission = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: true, hops: [])
        func checkUnavailable(_ destination: SSHRetryProfileUpdate?) {
            var save = true
            XCTAssertNil(store.retry(profile, failed: saved))
            XCTAssertThrowsError(try submission.save(to: destination, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
                XCTFail("Stale request wrote a password")
            }) { XCTAssertTrue($0 is SSHRetryProfileUpdate.Unavailable) }
            XCTAssertFalse(save)
            var passwords = [String]()
            XCTAssertNoThrow(try submission.save(to: destination, saveToRetryProfile: &save, creatingProfile: false) { value, _, _, _ in
                passwords.append(value)
            })
            XCTAssertEqual(passwords, ["new"])
            XCTAssertEqual(store.writes, 0)
        }
        profile.sshConfig.port = 2222
        try store.profiles.save(profile)
        checkUnavailable(retry)
        checkUnavailable(nil)
        profile.sshConfig = saved
        profile.connectionProtocol = .mosh
        try store.profiles.save(profile)
        checkUnavailable(retry)
        profile.connectionProtocol = .ssh
        try store.profiles.save(profile)
        try store.profiles.softDelete(id: profile.id)
        checkUnavailable(retry)
        try store.profiles.hardDelete(id: profile.id)
        checkUnavailable(retry)
    }

    func testPortCorrectionUsesSavedStartupSettingsAndLiveCredentials() throws {
        let target = try XCTUnwrap(MuxSessionTarget(type: .herdr, sessionName: "detached"))
        for detached in [false, true] {
            let store = makeStore()
            var saved = SSHConfig(host: "server", port: 2223, username: "alice",
                                  authMethod: .savedPassword, tmuxAutoEnable: true)
            saved.terminalType = "xterm"
            saved.multiplexerSessionName = "work"
            let profile = ConnectionProfile(name: "Work", sshConfig: saved)
            try store.profiles.save(profile)
            var failed = detached ? saved.resumingMultiplexer(target) : saved
            failed.initialDirectory = "/old"
            var request = SSHRetryRequest(terminalID: UUID(), sourceProfileID: profile.id,
                                          config: failed, failure: .refused)
            var edited = failed
            edited.port = 2222
            edited.terminalType = nil
            edited.multiplexerSessionName = nil
            edited.muxResumeTarget = nil
            edited.authMethod = .password("live")
            let once = request.replacement(for: edited)
            XCTAssertNil(once.config.terminalType)
            XCTAssertNil(once.config.multiplexerSessionName)
            XCTAssertNil(once.sourceProfileID)

            let retry = try XCTUnwrap(store.retry(profile, failed: failed))
            var draft = SSHPasswordDraft()
            draft.text = "live"
            var save = true
            let form = SSHProfileSubmission(config: edited, passwordDraft: draft, savePassword: false, hops: [])
            try form.save(to: retry, saveToRetryProfile: &save, creatingProfile: false) { _, _, _, _ in
                XCTFail("Wrote a one-time password")
            }
            let updated = try store.reload(profile.id).sshConfig
            request.savedProfileConfig = try XCTUnwrap(store.savedProfileConfig)
            let live = request.replacement(for: edited)
            XCTAssertEqual(live.sourceProfileID, profile.id)
            XCTAssertEqual(updated.authMethod, .password(""))
            XCTAssertEqual(updated.port, 2222)
            XCTAssertEqual(updated.terminalType, "xterm")
            XCTAssertEqual(updated.multiplexerSessionName, "work")
            XCTAssertTrue(updated.tmuxAutoEnable)
            var expected = updated
            expected.authMethod = .password("live")
            XCTAssertEqual(live.config, expected)
        }
    }

    func testSavedRouteRestoresCommandOnlyWhenDetachedSessionClearedIt() throws {
        let target = try XCTUnwrap(MuxSessionTarget(type: .tmux, sessionName: "detached"))
        for detached in [false, true] {
            let store = makeStore()
            let saved = SSHConfig(host: "server", username: "alice", keyID: UUID(),
                                  launchCommand: "profile", launchCommandMode: .initialCommandWithPTY)
            let profile = ConnectionProfile(name: "Work", sshConfig: saved)
            try store.profiles.save(profile)
            var failed = saved
            failed.launchCommand = "once"
            failed.launchCommandMode = .afterConnect
            if detached { failed = failed.resumingMultiplexer(target) }
            var request = SSHRetryRequest(terminalID: UUID(), sourceProfileID: profile.id,
                                          config: failed, failure: .refused)
            var edited = failed
            edited.port = 2222
            edited.muxResumeTarget = nil
            edited.multiplexerSessionName = nil
            let retry = try XCTUnwrap(store.retry(profile, failed: failed))
            try submit(edited, to: retry)
            request.savedProfileConfig = try XCTUnwrap(store.savedProfileConfig)
            let live = request.replacement(for: edited).config
            XCTAssertEqual(live.launchCommand, detached ? "profile" : "once")
            XCTAssertEqual(live.launchCommandMode, detached ? .initialCommandWithPTY : .afterConnect)
            let updated = try store.reload(profile.id).sshConfig
            XCTAssertEqual(updated.launchCommand, "profile")
            XCTAssertEqual(updated.launchCommandMode, .initialCommandWithPTY)
        }
    }

    func testSameRoutePickerRestoresProfileSessionAndCommandEvenWithoutAWrite() throws {
        let target = try XCTUnwrap(MuxSessionTarget(type: .herdr, sessionName: "detached"))
        for alreadyUsesTmux in [true, false] {
            let store = makeStore()
            var saved = SSHConfig(host: "server", username: "alice", keyID: UUID(),
                                  tmuxAutoEnable: alreadyUsesTmux, launchCommand: "profile",
                                  launchCommandMode: .initialCommandWithPTY)
            saved.multiplexerSessionName = "work"
            let profile = ConnectionProfile(name: "Work", sshConfig: saved)
            try store.profiles.save(profile)
            let failed = saved.resumingMultiplexer(target)
            var request = SSHRetryRequest(terminalID: UUID(), sourceProfileID: profile.id,
                                          config: failed, failure: .refused, didEditAutoStart: true)
            var edited = failed
            edited.herdrAutoEnable = false
            edited.tmuxAutoEnable = true
            edited.multiplexerSessionName = nil
            edited.muxResumeTarget = nil
            let once = request.replacement(for: edited).config
            XCTAssertNil(once.multiplexerSessionName)
            XCTAssertNil(once.launchCommand)
            XCTAssertEqual(once.launchCommandMode, .afterConnect)

            let retry = try XCTUnwrap(store.retry(profile, failed: failed, didEditAutoStart: true))
            try submit(edited, to: retry)
            XCTAssertEqual(store.writes, alreadyUsesTmux ? 0 : 1)
            request.savedProfileConfig = try XCTUnwrap(store.savedProfileConfig)
            let live = request.replacement(for: edited).config
            XCTAssertEqual(live.multiplexerSessionName, "work")
            XCTAssertEqual(live.launchCommand, "profile")
            XCTAssertEqual(live.launchCommandMode, .initialCommandWithPTY)
            XCTAssertTrue(live.tmuxAutoEnable)
            XCTAssertNil(live.muxResumeTarget)
            XCTAssertEqual(request.restorationConfig(for: edited), live)
        }
    }

    func testReselectingDetachedAutoStartOverridesStoredPickerOnSave() throws {
        let store = makeStore()
        let saved = SSHConfig(host: "server", username: "alice", keyID: UUID())
        let profile = ConnectionProfile(name: "Work", sshConfig: saved)
        try store.profiles.save(profile)
        let target = try XCTUnwrap(MuxSessionTarget(type: .tmux, sessionName: "detached"))
        let failed = saved.resumingMultiplexer(target)
        let retry = try XCTUnwrap(store.retry(profile, failed: failed, didEditAutoStart: true))
        var edited = failed
        edited.port = 2222
        edited.multiplexerSessionName = nil
        edited.muxResumeTarget = nil
        try submit(edited, to: retry)
        let updated = try store.reload(profile.id).sshConfig
        XCTAssertTrue(updated.tmuxAutoEnable)
        XCTAssertNil(updated.multiplexerSessionName)
        XCTAssertNil(updated.muxResumeTarget)
    }

    func testRouteChangeStartsFreshAndKeepsIdentityOnlyOnSave() throws {
        let target = try XCTUnwrap(MuxSessionTarget(type: .tmux, sessionName: "old"))
        var config = SSHConfig(host: "server", username: "alice", keyID: UUID()).resumingMultiplexer(target)
        config.initialDirectory = "/work"
        config.jumpChain = [.init(host: "one", username: "ops", authMethod: .none),
                            .init(host: "two", username: "ops", authMethod: .none)]
        let id = UUID()
        let edits: [(inout SSHConfig) -> Void] = [
            { $0.host = "other" }, { $0.port = 2222 }, { $0.username = "bob" },
            { $0.jumpChain = [] }, { $0.jumpChain.removeLast() }, { $0.jumpChain.reverse() },
            { $0.jumpChain[0].host = "other" }, { $0.jumpChain[1].port = 2222 },
            { $0.jumpChain[0].username = "other" },
            { $0.jumpChain.append(.init(host: "three", username: "ops", authMethod: .none)) }
        ]
        for edit in edits {
            var edited = config
            edit(&edited)
            var request = SSHRetryRequest(terminalID: UUID(), sourceProfileID: id, config: config, failure: .refused)
            let fresh = request.replacement(for: edited)
            XCTAssertNil(fresh.sourceProfileID)
            XCTAssertNil(fresh.config.initialDirectory)
            XCTAssertNil(fresh.config.muxResumeTarget)
            XCTAssertNil(fresh.config.multiplexerSessionName)
            XCTAssertFalse(fresh.config.tmuxAutoEnable)
            var profile = edited
            profile.terminalType = "xterm"
            profile.multiplexerSessionName = "work"
            profile.tmuxAutoMode = .control
            request.savedProfileConfig = profile
            let saved = request.replacement(for: edited)
            XCTAssertEqual(saved.sourceProfileID, id)
            XCTAssertEqual(saved.config.terminalType, "xterm")
            XCTAssertEqual(saved.config.multiplexerSessionName, "work")
            XCTAssertTrue(saved.config.tmuxAutoEnable)
            XCTAssertEqual(saved.config.tmuxAutoMode, .control)
            XCTAssertNil(saved.config.initialDirectory)
            XCTAssertNil(saved.config.muxResumeTarget)
            XCTAssertNil(request.restorationConfig(for: edited))
        }
    }
}
