//
//  RexInputQueue.swift
//  rootshell
//
//  Sends a connection's typed input in the order it was typed. Key events
//  are methods the server runs in order, so they go out at once, one after
//  another. Raw bytes are not: a write waits until everything before it has
//  been answered, and holds what comes after until it is answered itself.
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

    var channel: RexControlChannel?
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

    /// Nothing typed before a lost connection is replayed into the next one.
    func channelClosed() {
        channel = nil
        reset()
    }

    func reset() {
        epoch += 1
        queue.removeAll()
        keysInFlight = 0
        writeInFlight = false
    }

    private func pump() {
        guard let channel else {
            queue.removeAll()
            return
        }
        while let next = queue.first, !writeInFlight {
            let epoch = self.epoch
            switch next.item {
            case .key(let key):
                queue.removeFirst()
                keysInFlight += 1
                let response = channel.send(
                    "client.key", RexClientKey(sessionId: next.sessionID, blockId: next.blockID, key: key))
                Task { [weak self] in
                    _ = try? await response.value()
                    guard let self, self.epoch == epoch else { return }
                    self.keysInFlight -= 1
                    self.pump()
                }
            case .write(let data):
                guard keysInFlight == 0 else { return }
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
                if chunk.count < data.count {
                    queue[0].item = .write(Data(data.dropFirst(chunk.count)))
                } else {
                    queue.removeFirst()
                }
                writeInFlight = true
                let response = channel.send(RexTerminalMethod.write, RexBlockCall(
                    sessionId: next.sessionID,
                    blockId: next.blockID,
                    args: RexTerminalMethod.Write(data: String(decoding: chunk, as: UTF8.self))
                ))
                let blockID = next.blockID
                Task { [weak self] in
                    var failure: Error?
                    do {
                        _ = try await response.value()
                    } catch {
                        failure = error
                    }
                    guard let self, self.epoch == epoch else { return }
                    self.writeInFlight = false
                    if let failure {
                        while let waiting = self.queue.first, waiting.blockID == blockID, case .write = waiting.item {
                            self.queue.removeFirst()
                        }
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
