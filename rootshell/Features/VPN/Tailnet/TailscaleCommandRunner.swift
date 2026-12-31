//
//  TailscaleCommandRunner.swift
//  rootshell
//
//  Runs the local shell's `tailscale` command. ios_system calls it, so it works
//  in pipes, redirections, $(...) and scripts.
//

#if !CHINA_BUILD && !targetEnvironment(macCatalyst)

import Foundation
import NetworkExtension

@MainActor
struct TailscaleCommandRunner {
    let output: @Sendable (String) -> Void
    /// Progress, sign-in links and errors, which must not end up in a pipe.
    let errorOutput: @Sendable (String) -> Void
    /// The mode the command was given for. Sign-in can take minutes, and what
    /// was meant for rootshell's connections must not reach the whole device.
    private let mode = TailnetController.mode

    private struct Failure: Error { var message: String }

    /// The exit status: 0, 1 on failure, 130 when interrupted.
    func run(_ command: TailscaleCommand) async -> Int32 {
        do {
            try await perform(command)
            return 0
        } catch {
            if Task.isCancelled || error is CancellationError { return 130 }
            let message = switch error {
            case let error as Failure: error.message
            case let error as TailscaleCommand.UsageError: error.message
            case let error as TailnetExitNodes.LookupError: error.message
            case let error as TailnetQuery.Failure: error.message
            default: error.localizedDescription
            }
            note("tailscale: \(message)")
            return 1
        }
    }

    private func checkMode() throws {
        guard TailnetController.mode == mode else { throw Failure(message: TailnetController.modeChangedMessage) }
    }

    private func note(_ message: String) { errorOutput(SSHBanner.terminalSafe(message) + "\n") }

    private func perform(_ command: TailscaleCommand) async throws {
        if mode == .wholeDevice { await VPNManager.shared.refreshStatusFromSystem() }
        try checkMode()
        switch command {
        case .help:
            output(TailscaleCommand.helpText)
        case .up(let changes, let signIn):
            try await up(changes, signIn: signIn)
        case .down:
            try await down()
        case .login(let signIn):
            if signIn.server == nil, TailnetController.isActive, await TailnetController.status()?.isRunning == true {
                return note("Already signed in.")
            }
            try await up(TailscaleCommand.Changes(), signIn: signIn)
        case .logout:
            guard TailnetController.isActive else { throw Failure(message: "Tailscale is stopped. Run 'tailscale up' first.") }
            TailnetLoginCoordinator.shared.cancel()
            if let error = await TailnetController.logout() { throw Failure(message: error) }
        case .wait(let timeout):
            try await wait(timeout: timeout)
        case .set(let changes):
            try await set(changes)
        case .get(let setting, let json):
            output(settingsText(setting, json: json))
        case .status(let options):
            let status = try await runningStatus()
            output(options.json ? TailscaleCommand.statusJSON(status, options: options) : TailscaleCommand.statusText(status, options: options))
            await warnAboutExitNode()
        case .ip(let filter, let peer, let address):
            let node = try await device(peer)
            guard let address else { return output(try TailscaleCommand.addressText(node, filter: filter)) }
            guard node.ips?.contains(address.lowercased()) == true else {
                throw Failure(message: "\(node.displayName) doesn't have the address \(address)")
            }
        case .whois(let target, let proto, let json):
            try await whois(target, proto: proto, json: json)
        case .whoami(let json):
            let status = try await runningStatus()
            guard let address = status.selfNode?.ips?.first else { throw Failure(message: "this device has no address yet") }
            try await show(TailnetQuery(op: .whois, ip: address), json: json) { (who: TailnetQuery.Whois) in
                TailscaleCommand.whoisText(who, tailnet: status)
            }
        case .ping(let options):
            try await ping(options)
        case .netcat:
            break // `tailscale_main` runs it on the command's own thread.
        case .netcheck(let json):
            _ = try await runningStatus()
            if !json { note("Checking the network…") }
            try await show(TailnetQuery(op: .netcheck), json: json, format: TailscaleCommand.netcheckText)
        case .dnsStatus(let json):
            _ = try await runningStatus()
            try await show(TailnetQuery(op: .dnsStatus), json: json, format: TailscaleCommand.dnsStatusText)
        case .dnsQuery(let name, let type, let json):
            _ = try await runningStatus()
            try await show(TailnetQuery(op: .dnsQuery, name: name, type: type), json: json, format: TailscaleCommand.dnsAnswerText)
        case .exitNodeList(let country):
            output(try TailscaleCommand.exitNodeText(try await runningStatus(), country: country))
        case .exitNodeSuggest:
            _ = try await runningStatus()
            try await show(TailnetQuery(op: .suggestExitNode), json: false, format: TailscaleCommand.suggestionText)
        case .lockStatus(let json):
            _ = try await runningStatus()
            try await show(TailnetQuery(op: .lockStatus), json: json, format: TailscaleCommand.lockText)
        case .licenses:
            output(LicenseAcknowledgementsView.tailscaleText)
        case .completion:
            output(TailscaleCommand.completionText)
        case .version:
            guard TailnetController.isActive, let version = await TailnetController.status()?.version else {
                throw Failure(message: "the version is only known while Tailscale is running")
            }
            output(version + "\n")
        }
    }

    // MARK: - Up and down

    private func up(_ changes: TailscaleCommand.Changes, signIn: TailscaleCommand.SignIn) async throws {
        let changedServer = try storeServer(signIn.server)
        let hasNewKey = try await storeAuthKey(signIn.authKey, changedServer: changedServer)
        if storeDeviceSettings(changes), TailnetController.isActive, mode == .rootshellOnly,
           let error = await TailnetInAppEngine.shared.applyPrefs() {
            throw Failure(message: error)
        }
        let previousError = VPNManager.shared.lastExtensionError
        // Clearing never needs the tunnel, and an unreachable exit node may be
        // what keeps it from working.
        if changes.exitNode?.isEmpty == true { try await applyExitNode(changes) }

        try checkMode()
        // The engine reads the server and the key only when it starts.
        let restart = TailnetController.isActive && (changedServer || hasNewKey || mode == .wholeDevice
            && VPNTailnetProfile.appliedSettings().map { $0 != VPNTailnetProfile.settings() } ?? false)
        if restart || !TailnetController.isActive {
            try await TailnetController.connect(restart: restart, showsLogin: !signIn.showsQR)
        } else if await TailnetController.status()?.needsLogin == true {
            let error = signIn.showsQR ? await TailnetController.login() : await TailnetLoginCoordinator.shared.signIn()
            if let error { throw Failure(message: error) }
        }
        try Task.checkCancellation()
        try await waitUntilRunning(signIn, previousError: previousError)
        if changes.exitNode?.isEmpty != true { try await applyExitNode(changes) }
        try await waitForRoutes()
        await warnAboutExitNode()
    }

    /// Tailscale is running before the system has its routes. This waits for
    /// them, so the next command can't go around the exit node.
    private func waitForRoutes() async throws {
        try checkMode()
        guard mode == .wholeDevice, TailnetController.exitNode.isOn else { return }
        if let error = await VPNManager.shared.setTailnetExitNode(TailnetController.exitNode) { throw Failure(message: error) }
    }

    /// Whether the server changed.
    private func storeServer(_ server: String?) throws -> Bool {
        guard let server else { return false }
        var settings = VPNTailnetProfile.settings()
        let old = settings.serverID
        settings.controlURL = server
        guard settings.normalizedControlURL != nil else {
            throw Failure(message: "--login-server is an https URL, like https://headscale.example.com")
        }
        guard settings.serverID != old else { return false }
        store(settings)
        return true
    }

    /// Whether there is a new key to sign in with.
    private func storeAuthKey(_ key: String?, changedServer: Bool) async throws -> Bool {
        guard let key else { return false }
        if !changedServer, TailnetController.isActive, await TailnetController.status()?.registered == true {
            note("This device is already signed in, so the auth key isn't needed.")
            return false
        }
        TailnetAuthKey.store(key)
        return true
    }

    private func showSignIn(_ url: String, asQR: Bool) {
        errorOutput("\nTo sign in, visit:\n\n\t\(TailscaleCommand.safe(url))\n\n")
        if asQR, let code = CrocPresentation.renderQRCode(for: url) {
            errorOutput(TailscaleCommand.compactQRCode(code) + "\n")
        }
    }

    private func waitUntilRunning(_ signIn: TailscaleCommand.SignIn, previousError: String?) async throws {
        let start = ContinuousClock.now
        var shownURL: String?
        var toldApproval = false
        var downSince: ContinuousClock.Instant?
        var errorSince: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            try checkMode()
            let now = ContinuousClock.now
            let status = TailnetController.isActive ? await TailnetController.status() : nil
            if status?.isRunning == true {
                if shownURL != nil || toldApproval { note("Success.") }
                return
            }
            // A refused key stays; a network still coming up clears by itself.
            if let error = status?.error, !error.isEmpty {
                errorSince = errorSince ?? now
                if let errorSince, now - errorSince > .seconds(10) { throw Failure(message: error) }
            } else {
                errorSince = nil
            }
            if status?.state == "NeedsMachineAuth" {
                if !toldApproval { note("Waiting for a tailnet admin to approve this device.") }
                toldApproval = true
            } else if status?.needsLogin == true, let url = status?.authURL, url != shownURL {
                shownURL = url
                showSignIn(url, asQR: signIn.showsQR)
            }

            // The tunnel takes a moment to leave its disconnected state.
            if TailnetController.isOn {
                downSince = nil
            } else if now - (downSince ?? now) > .seconds(3) {
                let error = VPNManager.shared.lastExtensionError
                throw Failure(message: (error == previousError ? nil : error) ?? "Tailscale stopped while connecting")
            } else {
                downSince = downSince ?? now
            }
            if let timeout = signIn.timeout, now - start > .seconds(timeout) {
                throw Failure(message: "timed out waiting for Tailscale to connect")
            }
            // Signing in takes as long as it takes; connecting shouldn't.
            if shownURL == nil, !toldApproval, now - start > .seconds(60) {
                throw Failure(message: "Tailscale is still connecting. Check 'tailscale status'.")
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func wait(timeout: TimeInterval?) async throws {
        let start = ContinuousClock.now
        var toldIdle = false
        while true {
            try Task.checkCancellation()
            try checkMode()
            guard TailnetController.isOn else { throw Failure(message: "Tailscale is stopped. Run 'tailscale up' to connect.") }
            if TailnetController.isActive {
                if await TailnetController.status()?.isRunning == true { return try await waitForRoutes() }
            } else if mode == .rootshellOnly, !toldIdle, ContinuousClock.now - start > .seconds(2) {
                toldIdle = true
                note("Tailscale starts when a connection needs it. Run 'tailscale up' to start it now.")
            }
            if let timeout, ContinuousClock.now - start > .seconds(timeout) {
                throw Failure(message: "timed out waiting for Tailscale to connect")
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func down() async throws {
        guard !TailnetController.isStopped else { return note("Tailscale was already stopped.") }
        TailnetLoginCoordinator.shared.cancel()
        await TailnetController.disconnect()
        if !TailnetController.isStopped { throw Failure(message: "Tailscale is still disconnecting") }
    }

    // MARK: - Settings

    private func set(_ changes: TailscaleCommand.Changes) async throws {
        try await applyExitNode(changes)
        guard storeDeviceSettings(changes), TailnetController.isActive else { return }
        switch mode {
        case .wholeDevice:
            note("Saved. Run 'tailscale up' to reconnect with the new settings.")
        case .rootshellOnly:
            if let error = await TailnetInAppEngine.shared.applyPrefs() { throw Failure(message: error) }
        }
    }

    /// Whether anything changed.
    private func storeDeviceSettings(_ changes: TailscaleCommand.Changes) -> Bool {
        let old = VPNTailnetProfile.settings()
        var settings = old
        if let hostname = changes.hostname {
            settings.hostname = hostname.isEmpty ? TailnetInAppEngine.defaultHostname : hostname
        }
        if let acceptRoutes = changes.acceptRoutes { settings.acceptRoutes = acceptRoutes }
        if let acceptDNS = changes.acceptDNS { settings.acceptDNS = acceptDNS }
        if let shieldsUp = changes.shieldsUp { settings.shieldsUp = shieldsUp }
        guard settings != old else { return false }
        store(settings)
        return true
    }

    private func store(_ settings: VPNTailnetSettings) {
        VPNTailnetProfile.store(settings)
        NotificationCenter.default.post(name: TailnetController.settingsDidChange, object: nil)
    }

    /// `setting` nil shows them all.
    private func settingsText(_ setting: String?, json: Bool) -> String {
        let settings = VPNTailnetProfile.settings()
        let exitNode = TailnetController.exitNode
        let values: [String: any Sendable] = [
            "accept-dns": settings.acceptDNS,
            "accept-routes": settings.acceptRoutes,
            "exit-node": exitNode.displayName ?? "",
            "exit-node-allow-lan-access": exitNode.allowLAN,
            "hostname": settings.hostname.isEmpty ? TailnetInAppEngine.defaultHostname : settings.hostname,
            "shields-up": settings.shieldsUp,
        ]
        let shown = TailscaleCommand.settingNames.filter { setting == nil || $0 == setting }
        if json {
            let object = values.filter { shown.contains($0.key) }
            return TailscaleCommand.jsonText((try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }
        let texts = shown.map { (name: $0, value: values[$0].map { "\($0)" } ?? "") }
        return setting == nil ? TailscaleCommand.settingsText(texts) : TailscaleCommand.safe(texts.first?.value ?? "") + "\n"
    }

    private func applyExitNode(_ changes: TailscaleCommand.Changes) async throws {
        guard changes.exitNode != nil || changes.allowLAN != nil else { return }
        var peer: TailnetStatus.Peer?
        if let name = changes.exitNode, !name.isEmpty {
            let found = try TailnetExitNodes.find(name, in: try await runningStatus().peers ?? [])
            guard found.online else { throw Failure(message: "\(found.displayName) is offline") }
            peer = found
        }
        try checkMode()
        let old = TailnetController.exitNode
        var choice = old
        if let allowLAN = changes.allowLAN { choice.allowLAN = allowLAN }
        if changes.exitNode != nil {
            choice.id = peer?.nodeID
            choice.name = peer?.displayName
        }
        // The same choice again still retries routes the system refused.
        guard choice != old || TailnetController.isActive else { return }
        if let error = await TailnetController.setExitNode(choice, for: mode) { throw Failure(message: error) }
        if choice.id != old.id, let name = choice.displayName, mode == .rootshellOnly {
            note("rootshell's connections now go through \(name). Other apps aren't affected.")
        }
    }

    private func warnAboutExitNode() async {
        let status = await TailnetController.status()
        let choice = TailnetController.exitNode
        guard let name = choice.displayName, let problem = status?.exitNodeProblem(for: choice.id) else { return }
        let text = switch problem {
        case .notApplied: "is not in use, so traffic may be going around it. Run 'tailscale down', then 'tailscale up'."
        case .missing: "is not available, so traffic that needs it is stopped."
        case .offline: "is offline, so traffic that needs it is stopped."
        case .notOffered: "no longer offers to be one, so traffic that needs it is stopped."
        }
        note("# Exit node \(name) \(text)")
    }

    // MARK: - Devices

    /// Nil is this device.
    private func device(_ name: String?) async throws -> TailnetStatus.Peer {
        let status = try await runningStatus()
        guard let node = name.map({ TailscaleCommand.device($0, in: status) }) ?? status.selfNode else {
            throw Failure(message: "no device on this tailnet is named \(name ?? "")")
        }
        return node
    }

    /// `target` as an address, looking a device up by name.
    private func address(of target: String) async throws -> String {
        if TailnetRouting.isIPAddress(target) {
            _ = try await runningStatus()
            return target
        }
        let node = try await device(target)
        guard let address = node.ips?.first else { throw Failure(message: "\(node.displayName) has no address") }
        return address
    }

    private func whois(_ target: String, proto: String?, json: Bool) async throws {
        // An address can carry the port of a connection, like 100.64.0.1:50022.
        let hasPort = target.hasPrefix("[") || target.split(separator: ":", omittingEmptySubsequences: false).count == 2
        let address = hasPort ? target : try await address(of: target)
        if hasPort { _ = try await runningStatus() }
        try await show(TailnetQuery(op: .whois, ip: address, proto: proto), json: json) { (who: TailnetQuery.Whois) in
            TailscaleCommand.whoisText(who)
        }
    }

    private func ping(_ options: TailscaleCommand.PingOptions) async throws {
        let address = try await address(of: options.target)
        let query = TailnetQuery(op: .ping, timeoutMs: Int(options.timeout * 1000), ip: address, kind: options.kind, size: options.size)
        var sent = 0
        var answered = false
        while true {
            sent += 1
            let reply = try TailnetQuery.decode(TailnetQuery.Ping.self, from: try await ask(query))
            if reply.isSelf == true { return output("\(TailscaleCommand.safe(address)) is this device\n") }
            if reply.timedOut == true {
                output("ping \(TailscaleCommand.safe(address)) timed out\n")
            } else {
                answered = true
                output(TailscaleCommand.pingText(reply, kind: options.kind))
                // As Tailscale's own: only the default kind says which path it took.
                if options.kind != .disco || options.untilDirect && reply.endpoint?.isEmpty == false { return }
            }
            if sent == options.count {
                guard answered else { throw Failure(message: "no reply") }
                if options.untilDirect { throw Failure(message: "direct connection not established") }
                return
            }
            if reply.timedOut != true { try await Task.sleep(for: .seconds(1)) }
        }
    }

    // MARK: - Queries

    private func show<Reply: Decodable>(_ query: TailnetQuery, json: Bool, format: (Reply) -> String) async throws {
        let data = try await ask(query)
        let reply = try TailnetQuery.decode(Reply.self, from: data)
        output(json ? TailscaleCommand.jsonText(data) : format(reply))
    }

    /// The engine's answer. Ctrl-C ends the wait at once; the engine then
    /// finishes, or times out, on its own.
    private func ask(_ query: TailnetQuery) async throws -> Data {
        try checkMode()
        let (answers, continuation) = AsyncStream<Data?>.makeStream()
        Task {
            continuation.yield(await TailnetController.query(query))
            continuation.finish()
        }
        for await answer in answers {
            guard let answer else { throw Failure(message: "Tailscale isn't responding") }
            if (try? JSONDecoder().decode([String: String].self, from: answer))?["error"] == "unknown message" {
                throw Failure(message: "update the rootshell VPN system extension to use this command")
            }
            return answer
        }
        throw CancellationError()
    }

    // MARK: - Status

    private func runningStatus() async throws -> TailnetStatus {
        guard TailnetController.isActive else {
            throw Failure(message: TailnetController.isOn && TailnetController.mode == .rootshellOnly
                ? "Tailscale starts when a connection needs it. Run 'tailscale up' to start it now."
                : TailnetController.isOn ? "Tailscale is still connecting." : "Tailscale is stopped. Run 'tailscale up' to connect.")
        }
        guard let status = await TailnetController.status() else { throw Failure(message: "Tailscale isn't responding") }
        if status.isRunning { return status }
        if let error = status.error, !error.isEmpty { throw Failure(message: error) }
        switch status.state {
        case "NeedsLogin": throw Failure(message: "signed out. Run 'tailscale up' to sign in.")
        case "NeedsMachineAuth": throw Failure(message: "waiting for a tailnet admin to approve this device")
        default: throw Failure(message: "Tailscale is still connecting.")
        }
    }
}

// MARK: - ios_system entry point

/// ios_system has already split, unquoted and expanded the words.
@_cdecl("tailscale_main")
func tailscale_main(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    let command: TailscaleCommand
    do {
        // Here, where relative paths start from the shell's directory.
        command = try TailscaleCommand.parse(IOSSystemBridge.arguments(argc: argc, argv: argv)).readingAuthKeyFile(home: ShellTilde.defaultHome)
    } catch {
        IOSSystemBridge.writeError("tailscale: \(TailscaleCommand.safe(error.message))\n")
        return 1
    }
    guard !ios_sessionCancelRequested() else { return 130 }
    let cancelFD = ios_sessionCancelFD()
    if case .netcat(let host, let port) = command { return TailscaleNetcat.run(host: host, port: port, cancelFD: cancelFD) }
    // Off the main actor: a full stderr pipe blocks.
    let errorQueue = DispatchQueue(label: "com.rootshell.tailscale.stderr")
    nonisolated(unsafe) let errorStream = IOSSystemBridge.errorStream()
    return IOSSystemBridge.pump(name: "tailscale") { writer in
        let cancelSource = cancelFD >= 0 ? DispatchSource.makeReadSource(fileDescriptor: cancelFD, queue: .global()) : nil
        let task = Task { @MainActor in
            let runner = TailscaleCommandRunner(output: { writer.write($0) }, errorOutput: { text in
                errorQueue.async {
                    guard let errorStream else { return }
                    fputs(text, errorStream)
                    fflush(errorStream)
                }
            })
            let status = await runner.run(command)
            cancelSource?.cancel()
            // The stream belongs to this command, which ends with the writer.
            errorQueue.async { writer.finish(exitStatus: status) }
        }
        cancelSource?.setEventHandler {
            task.cancel()
            cancelSource?.cancel()
        }
        cancelSource?.resume()
    }
}

#endif
