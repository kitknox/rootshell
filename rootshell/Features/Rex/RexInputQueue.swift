//
//  RexInputQueue.swift
//  rootshell
//
//  Sends a connection's typed input in the order it was typed. Key events
//  are methods the server runs in order, so they go out at once, one after
//  another. Raw bytes are not: a write waits until everything before it has
//  been answered, and holds what comes after until it is answered itself.
//  Keys typed while there is no connection wait for the next one; what
//  went out on a connection that was lost is not sent again, and neither
//  are bytes, whose start may be what was lost.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
final class RexInputQueue {
    private struct Entry {
        let sessionID: String
        let blockID: String
        var item: RexInputItem
    }

    private(set) var channel: RexControlChannel?
    /// Told when bytes could not be delivered, with what was left of them
    /// dropped: a paste's tail is not typed without its head.
    var onWriteFailure: ((Error) -> Void)?
    private var queue: [Entry] = []
    private var keysInFlight = 0
    private var writeInFlight = false
    /// Bumped when the connection is replaced, so a late answer is ignored.
    private var epoch = 0
    private static let maxQueued = 4096

    func enqueue(_ items: [RexInputItem], sessionID: String, blockID: String) {
        for item in items {
            // Bytes waiting behind the same block's bytes travel together.
            if case .write(let data) = item, let last = queue.last, last.blockID == blockID,
               case .write(let waiting) = last.item {
                queue[queue.count - 1].item = .write(waiting + data)
                continue
            }
            guard queue.count < Self.maxQueued else { break }
            queue.append(Entry(sessionID: sessionID, blockID: blockID, item: item))
        }
        pump()
    }

    /// Let the server encode a single paste against its current keyboard
    /// modes. Large pastes still use the surface's streaming encoder.
    func paste(_ text: String, sessionID: String, blockID: String) -> Bool {
        guard let channel, channel.revision >= 35, queue.count < Self.maxQueued,
              text.utf8.count <= (channel.welcome.limits.maxMessageBytes - 1024) / 6 else { return false }
        enqueue([.paste(text)], sessionID: sessionID, blockID: blockID)
        return true
    }

    /// Sends what waited for a connection, then whatever is typed next.
    func attach(_ channel: RexControlChannel) {
        self.channel = channel
        pump()
    }

    /// What was sent and not yet answered is dropped: the server may have
    /// run it. So are waiting bytes: a paste comes in many reads, and its
    /// tail must not be typed without its head. Keys wait for `attach`.
    func channelClosed() {
        channel = nil
        epoch += 1
        keysInFlight = 0
        writeInFlight = false
        queue.removeAll {
            switch $0.item {
            case .write, .paste: true
            case .key, .sequenceKey: false
            }
        }
    }

    func discardPending(for blockID: String) {
        queue.removeAll { $0.blockID == blockID }
    }

    func reset() {
        epoch += 1
        queue.removeAll()
        keysInFlight = 0
        writeInFlight = false
    }

    private func dropWaitingWrites(for blockID: String) {
        while let waiting = queue.first, waiting.blockID == blockID, case .write = waiting.item {
            queue.removeFirst()
        }
    }

    private func pump() {
        guard let channel else { return }
        while let next = queue.first, !writeInFlight {
            let epoch = self.epoch
            switch next.item {
            case .key(let key), .sequenceKey(let key, _):
                var request = RexClientKey(sessionId: next.sessionID, blockId: next.blockID, key: key)
                if case .sequenceKey(_, let prefix) = next.item { request.prefix = prefix }
                // A channel that closed keeps what it refused for `attach`.
                guard let response = channel.sendIfOpen("client.key", request) else { return }
                queue.removeFirst()
                keysInFlight += 1
                Task { [weak self] in
                    do {
                        _ = try await response.value()
                    } catch RexError.closed {
                        // A lost connection is `channelClosed`'s to handle.
                        return
                    } catch {}
                    guard let self, self.epoch == epoch else { return }
                    self.keysInFlight -= 1
                    self.pump()
                }
            case .paste, .write:
                guard keysInFlight == 0 else { return }
                let response: RexPendingResponse
                if case .paste(let text) = next.item {
                    guard let pending = channel.rendererCall("input", RexBlockCall(
                        sessionId: next.sessionID, blockId: next.blockID,
                        args: RexTerminalMethod.Input(parts: [.init(paste: text)]))) else { return }
                    response = pending
                    queue.removeFirst()
                } else if case .write(let data) = next.item {
                    // One request holds what the server's message limit allows;
                    // the rest stays at the front for the next.
                    var chunk = Self.chunk(of: data, messageLimit: channel.welcome.limits.maxMessageBytes)
                    if chunk.count == data.count, queue.count == 1 {
                        // The bytes arrive in reads that can end inside a
                        // character. Its start waits for the rest, which joins
                        // it here, unless something else was typed after it.
                        let whole = Self.wholeCharacterCount(of: chunk)
                        if whole == 0 { return }
                        chunk = chunk.prefix(whole)
                    }
                    let text = String(decoding: chunk, as: UTF8.self)
                    guard let pending = channel.rendererCall("write", RexBlockCall(
                        sessionId: next.sessionID, blockId: next.blockID, args: RexTerminalMethod.Write(data: text)
                    )) else { return }
                    response = pending
                    if chunk.count < data.count {
                        queue[0].item = .write(Data(data.dropFirst(chunk.count)))
                    } else {
                        queue.removeFirst()
                    }
                } else { return }
                writeInFlight = true
                let blockID = next.blockID
                Task { [weak self] in
                    var failure: Error?
                    do {
                        _ = try await response.value()
                    } catch {
                        failure = error
                    }
                    if let failure, case RexError.closed = failure { return }
                    guard let self, self.epoch == epoch else { return }
                    self.writeInFlight = false
                    if let failure {
                        // An atomic paste has no unsent tail. Any pending
                        // bytes belong to a separate input operation.
                        if case .write = next.item { self.dropWaitingWrites(for: blockID) }
                        self.onWriteFailure?(failure)
                    }
                    self.pump()
                }
            }
        }
    }

    /// The leading part of `data` that fits one request. A byte can take six
    /// characters once it is escaped in JSON, and the request carries its
    /// method and ids beside the text. Never cuts inside a character.
    nonisolated static func chunk(of data: Data, messageLimit: Int) -> Data {
        let budget = max(64, (messageLimit - 1024) / 6)
        guard data.count > budget else { return data }
        var end = data.startIndex + budget
        // Back off a UTF-8 character's continuation bytes.
        while end > data.startIndex, data[end] & 0xC0 == 0x80 { end -= 1 }
        if end == data.startIndex { end = data.startIndex + budget }
        return data[data.startIndex..<end]
    }

    /// How many leading bytes of `data` end on a whole character. Only a
    /// character left unfinished at the very end is counted out; bytes
    /// that are not text are all counted in.
    nonisolated static func wholeCharacterCount(of data: Data) -> Int {
        var trailing = 0
        var index = data.endIndex
        while index > data.startIndex, trailing < 3, data[index - 1] & 0xC0 == 0x80 {
            index -= 1
            trailing += 1
        }
        guard index > data.startIndex else { return data.count }
        let lead = data[index - 1]
        let needed: Int
        switch lead {
        case 0xC0...0xDF: needed = 1
        case 0xE0...0xEF: needed = 2
        case 0xF0...0xF7: needed = 3
        default: return data.count
        }
        return trailing < needed ? data.count - trailing - 1 : data.count
    }
}
