//
//  PaneImageHost.swift
//  rootshell
//
//  Runs the image lookup on the machine a pane's agent runs on, over what the
//  pane already has: an exec channel for ssh, tssh and mosh, and the helper on
//  a Mac. Never opens a connection and never types into the pane.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
struct PaneImageHost {
    let usesNetwork: Bool
    /// Tells one machine from another; an ssh typed in the pane's shell changes
    /// it. A private address behind another jump host is another machine.
    let identity: String
    private let needles: [String]
    private let title: String
    private let open: @Sendable (String) async throws -> any AsyncBytePipe

    /// More than any reply holds. `CitadelExecBytePipe` drops its channel past
    /// 8 MB of unread bytes.
    private nonisolated static let maxReply = 8 * 1024 * 1024

    /// Nil when the pane's machine can't be asked, or not just now.
    init?(for terminal: Ghostty.TerminalView) {
        guard !terminal.isHerdrCoreMachinePane, let owner = TerminalConnectionOwner.resolve(for: terminal) else { return nil }
        if let rex = terminal.rexPaneBinding {
            guard let context = terminal.rexFileContext,
                  let block = context.controller.block(sessionID: context.sessionID, blockID: context.blockID), block.host == nil,
                  // Carried by a terminal's connection, or on this Mac.
                  owner !== terminal || (try? context.controller.fileTransfer())?.isLocalSocket == true else { return nil }
            needles = ["ROOTPLEX_BLOCK_ID=\(rex.blockID)", "REX_BLOCK_ID=\(rex.blockID)"]
        } else if let tmux = terminal.tmuxPaneBinding {
            // Every server numbers its panes from zero. Its identity is `host:socket,pid,start`.
            let server = owner.tmuxController?.pushRouteServerIdentity.flatMap { identity in
                identity.split(separator: ":", maxSplits: 1).last.map { $0.split(separator: ",").dropLast().joined(separator: ",") }
            }
            let pane = "TMUX_PANE=%\(tmux.paneId)"
            needles = [server.map { "TMUX=\($0),\n\(pane)" } ?? pane]
        } else if let herdr = terminal.herdrPaneBinding {
            needles = ["HERDR_PANE_ID=\(herdr.paneId)"]
        } else {
            needles = ["\(TerminalIdentity.paneTokenVariable)=\(terminal.uuid.uuidString)"]
        }
        title = terminal.sessionProvidedTitle ?? ""

        let ssh = owner.connectionConfig.underlyingSSHConfig
        identity = ((ssh?.jumpChain ?? []).map { "\($0.username)@\($0.host.lowercased()):\($0.port)" }
            + [TerminalConnectionOwner.targetKey(for: owner)]).joined(separator: " > ")

        // Not before an ssh the iOS shell started has given the pane its config.
        if let trzsz = TmuxController.gatewayTrzszSession(for: owner.session) {
            guard ssh != nil else { return nil }
            usesNetwork = true
            open = { try await trzsz.openExecChannel($0) }
        } else if let client = RemoteExecProbe.liveClient(for: owner.session) {
            guard ssh != nil else { return nil }
            usesNetwork = true
            open = { try await CitadelExecBytePipe.open(client: client, command: $0) }
        } else {
            #if targetEnvironment(macCatalyst)
            guard ssh == nil else { return nil }
            usesNetwork = false
            open = { try await HerdrChannelFactory.open(command: $0, on: owner) }
            #else
            return nil
            #endif
        }
    }

    /// What was added to the agent's log since `offset`; the whole log if it is
    /// another one. Nil when the host didn't answer.
    func list(after log: String, offset: Int64, screen: [String]) async -> AgentImageLog.Reply? {
        let nonce = Self.nonce()
        guard let data = await run(AgentImageLog.listCommand(
            needles: needles, title: title, screen: AgentImageLog.phrases(in: screen), log: log, from: offset, nonce: nonce)) else { return nil }
        return AgentImageLog.parseListing(data, nonce: nonce)
    }

    /// What one command may carry back: several small pictures or part of one.
    static let batchBytes: Int64 = 3 * 1024 * 1024

    /// The pictures in the same order, nil for those that could not be read.
    /// `goesOn` is asked between the parts of a large one.
    func read(_ images: [AgentImage], while goesOn: () -> Bool) async -> [Data?] {
        if images.count == 1, images[0].size > Self.batchBytes { return [await readInParts(images[0], while: goesOn)] }
        let nonce = Self.nonce()
        guard let data = await run(AgentImageLog.readCommand(images.map { ($0, 0..<$0.size) }, nonce: nonce)) else {
            return images.map { _ in nil }
        }
        let parts = AgentImageLog.parseParts(data, nonce: nonce)
        return images.enumerated().map { index, image in
            index < parts.count && Int64(parts[index].count) == image.size ? parts[index] : nil
        }
    }

    private func readInParts(_ image: AgentImage, while goesOn: () -> Bool) async -> Data? {
        var result = Data()
        while Int64(result.count) < image.size {
            let start = Int64(result.count), range = start..<min(image.size, start + Self.batchBytes), nonce = Self.nonce()
            guard !Task.isCancelled, goesOn(), let data = await run(AgentImageLog.readCommand([(image, range)], nonce: nonce)),
                  let part = AgentImageLog.parseParts(data, nonce: nonce).first, part.count == range.count else { return nil }
            result += part
        }
        return result
    }

    private static func nonce() -> String { "RSIMG" + UUID().uuidString.replacingOccurrences(of: "-", with: "") }

    /// The command's output, unless the host goes quiet for 20 seconds. Opening
    /// on a dead connection ignores cancellation, so one that finishes late is
    /// closed then.
    private func run(_ command: String) async -> Data? {
        let opening = Task.detached { [open] in try await open(command) }
        guard let pipe = try? await withTimeout(seconds: 15, operation: { try await opening.value }) else {
            Task.detached { if let late = try? await opening.value { await late.close() } }
            return nil
        }
        return await Self.collect(pipe)
    }

    @concurrent private nonisolated static func collect(_ pipe: any AsyncBytePipe) async -> Data? {
        let stderr = (pipe as? TrzszExecPipe).map { exec in Task.detached { await exec.drainStderr() } }
        defer { stderr?.cancel() }
        var output = Data()
        do {
            while !Task.isCancelled, output.count < Self.maxReply,
                  let part = try await withTimeout(seconds: 20, operation: { try await pipe.read(maxBytes: 256 * 1024) }) {
                output += part
            }
        } catch {
            await pipe.close()
            return nil
        }
        await pipe.close()
        return output
    }
}
