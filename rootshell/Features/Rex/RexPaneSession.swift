//
//  RexPaneSession.swift
//  rootshell
//
//  The TerminalSession a Rex block's surface is bound to. It owns no
//  transport: the RexController streams the block's output into `output`,
//  and typed input, replies and size go back through the controller.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
final class RexPaneSession: TerminalSession {
    let pty = TerminalPTY()
    private(set) var isRunning = false

    var sessionID: String
    let blockID: String
    private(set) weak var controller: RexController?

    /// Fed off-main by the block's stream reader.
    let output = RexPaneOutput()
    /// The block's stream has delivered its snapshot: what the surface shows
    /// is the program's screen.
    var isStreamLive = false
    var isUnavailable = false
    var resizes = RexResizeQueue()
    /// Keep the native cells too, so reconnecting while fitted never
    /// advertises the smaller font's pixel dimensions.
    var ownSize: RexTerminalMethod.Resize?
    var ownGrid: RexGridPolicy.Grid? { ownSize.map { ($0.columns, $0.rows) } }
    var lastSentTheme: HerdrHostTheme?
    var lastSentFocus: Bool?

    var onOutput: (@Sendable (String) -> Void)? {
        didSet { output.sink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onOutputData: (@Sendable (Data) -> Void)? {
        didSet { output.sink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onBell: (() -> Void)?
    var onSessionEnd: (() -> Void)?
    var onReady: (() -> Void)?
    var onError: ((Error) -> Void)?
    var onDisconnect: ((ReconnectionManager.DisconnectReason) -> Void)?

    var connectionInfo: ConnectionInfo? {
        controller?.connectionInfo(sessionID: sessionID, blockID: blockID)
    }

    init(controller: RexController, sessionID: String, blockID: String) {
        self.controller = controller
        self.sessionID = sessionID
        self.blockID = blockID
    }

    func start() async throws {
        isRunning = true
        controller?.paneSessionDidStart(self)
        onReady?()
    }

    /// Closing the surface detaches; the block keeps running on the server.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        isStreamLive = false
        controller?.paneSessionDidStop(self)
    }

    /// Bytes the app typed for the user, outside the terminal's key encoder.
    func sendInput(_ data: Data) {
        controller?.sendTyped(data, from: self)
    }

    /// Bytes Ghostty wrote on its own. Keys never come this way (the surface
    /// does not write them), so what is left after the terminal's automatic
    /// replies are taken out is a paste or a mouse report.
    func sendResponse(_ rest: Data) {
        guard !rest.isEmpty || !responseCarry.isEmpty else { return }
        responseCarryFlush?.cancel()
        responseCarryFlush = nil
        var pending = responseCarry + rest
        responseCarry = Data()
        // A reply split across pipe reads is judged whole; a tail left alone
        // for 50 ms was never going to be finished.
        if let start = HerdrReplyFilter.incompleteTailStart([UInt8](pending)),
           pending.count - start <= Self.maxResponseCarryBytes {
            responseCarry = pending.subdata(in: start..<pending.count)
            pending = pending.subdata(in: 0..<start)
            responseCarryFlush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled, !self.responseCarry.isEmpty else { return }
                let held = self.responseCarry
                self.responseCarry = Data()
                self.forward(held)
            }
        }
        forward(pending)
    }

    private func forward(_ data: Data) {
        let input = HerdrReplyFilter.strippingAutomaticReplies(data)
        guard !input.isEmpty else { return }
        controller?.sendWrite(input, from: self)
    }

    private var responseCarry = Data()
    private var responseCarryFlush: Task<Void, Never>?
    private static let maxResponseCarryBytes = 64 * 1024

    func setSize(_ size: TerminalPTY.TerminalSize) throws {
        // The framebuffer can include padding and partial cells. Use the
        // same measured cell pixels as attach and pinned layouts.
        guard let controller, let surface = controller.paneViews[blockID]?.surfaceSize else { return }
        controller.reportOwnGrid(
            for: self, cols: Int(size.cols), rows: Int(size.rows),
            cellWidthPx: Int(surface.cell_width_px), cellHeightPx: Int(surface.cell_height_px))
    }

    /// The block is gone from the server, or the controller stopped.
    func endedRemotely() {
        guard isRunning else { return }
        isRunning = false
        isStreamLive = false
        onSessionEnd?()
    }
}
