//
//  HerdrCorePaneSession.swift
//  rootshell
//
//  The TerminalSession an opened herdr-core terminal's surface is bound to.
//  It owns no transport: the gateway's HerdrCoreController attaches it to a
//  framed stream, whose bytes reach Ghostty through `outputSink`, and its
//  keystrokes, replies and size go back as frames on that stream.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
final class HerdrCorePaneSession: TerminalSession {
    let pty = TerminalPTY()
    private(set) var isRunning = false

    let address: String
    private(set) weak var controller: HerdrCoreController?

    /// The attach stream once `terminal.attach` succeeded.
    var streamChannel: UInt32?
    /// Both the core and this attach accepted AUTOMATIC_INPUT frames.
    var automaticInput = false
    /// A later attach is a resume: the surface is repainted in place.
    var hasAttached = false
    /// The attach in flight; replaced when the program is lost so a late
    /// success from the old attempt is discarded.
    var attemptID = UUID()
    /// An attach was tried and failed: keys are no longer held for a later one.
    var attachFailed = false
    var lastSentGrid: (cols: Int, rows: Int)?
    var lastSentFocus: Bool?
    var lastSentDisplay: HerdrCore.Display?

    /// Keys typed before the stream exists. Never held across a lost
    /// connection: replaying those later would surprise the program.
    private var pendingInput = Data()
    private static let maxPendingInput = 64 * 1024

    func holdPendingInput(_ data: Data) {
        guard pendingInput.count + data.count <= Self.maxPendingInput else { return }
        pendingInput.append(data)
    }

    func takePendingInput() -> Data {
        defer { pendingInput = Data() }
        return pendingInput
    }

    /// Delivered off-main by the channel's reader.
    let outputSink = OutputSink()

    var onOutput: (@Sendable (String) -> Void)? {
        didSet { outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onOutputData: (@Sendable (Data) -> Void)? {
        didSet { outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onBell: (() -> Void)?
    var onSessionEnd: (() -> Void)?
    var onReady: (() -> Void)?
    var onError: ((Error) -> Void)?
    var onDisconnect: ((ReconnectionManager.DisconnectReason) -> Void)?

    var connectionInfo: ConnectionInfo? {
        controller?.gatewayConnectionInfo
    }

    init(controller: HerdrCoreController, address: String) {
        self.controller = controller
        self.address = address
    }

    func start() async throws {
        isRunning = true
        controller?.paneSessionDidStart(self)
        onReady?()
    }

    /// Closing the surface detaches; the terminal keeps running in the core.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        controller?.paneSessionDidStop(self)
    }

    func sendInput(_ data: Data) {
        controller?.send(data, from: self, automatic: false)
    }

    /// Bytes Ghostty wrote on its own. Query replies are tagged so they never
    /// count as the user typing (which would take over the terminal's size);
    /// pastes and anything unrecognized go as ordinary input.
    func sendResponse(_ data: Data) {
        defer { settleForwarding() }
        // A reply split across pipe reads is reassembled before it is
        // classified, as for herdr panes; a tail left alone for 50 ms is
        // input (a bare ESC key), never a reply.
        responseCarryFlush?.cancel()
        responseCarryFlush = nil
        var pending = responseCarry + data
        responseCarry = Data()
        if let start = HerdrReplyFilter.incompleteTailStart([UInt8](pending)),
           pending.count - start <= Self.maxResponseCarryBytes {
            responseCarry = pending.subdata(in: start..<pending.count)
            pending = pending.subdata(in: 0..<start)
            responseCarryFlush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled, !self.responseCarry.isEmpty else { return }
                let held = self.responseCarry
                self.responseCarry = Data()
                self.controller?.send(held, from: self, automatic: false)
                self.settleForwarding()
            }
        }
        guard !pending.isEmpty else { return }
        controller?.send(pending, from: self, automatic: HerdrReplyFilter.isAutomaticReply(pending))
    }

    private var responseCarry = Data()
    private var responseCarryFlush: Task<Void, Never>?
    private static let maxResponseCarryBytes = 64 * 1024

    /// Waiting for input held in `responseCarry` to be sent on.
    private var forwardingWaiters: [@MainActor () -> Void] = []

    /// Calls back once all this session was given so far is with the
    /// controller, held input included.
    func whenInputIsForwarded(_ done: @escaping @MainActor () -> Void) {
        forwardingWaiters.append(done)
        settleForwarding()
    }

    private func settleForwarding() {
        guard responseCarry.isEmpty, !forwardingWaiters.isEmpty else { return }
        let waiters = forwardingWaiters
        forwardingWaiters = []
        for waiter in waiters { waiter() }
    }

    func setSize(_ size: TerminalPTY.TerminalSize) throws {
        controller?.paneGridDidChange(self, cols: Int(size.cols), rows: Int(size.rows))
    }

    /// The terminal is gone from the core, or the controller stopped.
    func endedRemotely() {
        guard isRunning else { return }
        isRunning = false
        streamChannel = nil
        controller?.paneSessionDidEnd(self)
        onSessionEnd?()
    }
}
