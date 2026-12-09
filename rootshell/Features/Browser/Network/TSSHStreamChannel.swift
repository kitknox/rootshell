//
//  TSSHStreamChannel.swift
//  rootshell
//
//  A TCP stream dialed through a tssh transport, presented as an ordinary
//  NIO channel: one end of a socketpair is the channel, the other is pumped
//  to and from the tsshd stream-local channel. Lets a SOCKS proxy treat a
//  tssh route like any socket.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import NIOCore
import NIOPosix
import os

nonisolated enum TSSHStreamChannel {
    private static let logger = Logger(subsystem: "com.rootshell", category: "TSSHStreamChannel")
    private static let chunkSize = 64 * 1024

    /// A proxy dial that opens host:port from the tsshd server's side.
    static func dial(on ref: TSSHTransportRef) -> SOCKS5ProxyServer.Dial {
        { host, port, bridge in
            let channelRef = try await TSSHCallGate.shared.dialTCP(on: ref, host: host, port: port)
            do {
                return try await open(ref: ref, channelRef: channelRef, bridge: bridge)
            } catch {
                try? await TSSHCallGate.shared.streamLocalClose(on: ref, channelRef: channelRef)
                throw error
            }
        }
    }

    private static func open(ref: TSSHTransportRef, channelRef: Int64, bridge: ChannelBridge) async throws -> Channel {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw SOCKS5DialError(status: SOCKS5Handler.replyGeneralFailure, message: "socketpair failed (\(errno))")
        }
        let group = MultiThreadedEventLoopGroup.singleton
        let outer: Channel
        do {
            outer = try await NIOPipeBootstrap(group: group)
                .channelInitializer { $0.pipeline.addHandler(bridge) }
                .takingOwnershipOfDescriptor(inputOutput: fds[0])
                .get()
        } catch {
            close(fds[0])
            close(fds[1])
            throw error
        }
        let pump = Pump(ref: ref, channelRef: channelRef)
        do {
            _ = try await NIOPipeBootstrap(group: group)
                .channelOption(ChannelOptions.autoRead, value: false)
                // One buffer per read, so each read waits for the last write.
                .channelOption(ChannelOptions.maxMessagesPerRead, value: 1)
                .channelInitializer { $0.pipeline.addHandler(pump) }
                .takingOwnershipOfDescriptor(inputOutput: fds[1])
                .get()
        } catch {
            close(fds[1])
            try? await outer.close()
            throw error
        }
        return outer
    }

    /// Moves bytes between the socketpair's inner end and the tsshd channel.
    /// Reads from the socket only after the previous write to tsshd finished,
    /// so a slow tunnel pushes back on the page.
    private final class Pump: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private let ref: TSSHTransportRef
        private let channelRef: Int64
        private let closed = OSAllocatedUnfairLock(initialState: false)
        /// socket → tsshd, written by one task in arrival order.
        private let outgoing: AsyncStream<Data>
        private let outgoingContinuation: AsyncStream<Data>.Continuation

        init(ref: TSSHTransportRef, channelRef: Int64) {
            self.ref = ref
            self.channelRef = channelRef
            (outgoing, outgoingContinuation) = AsyncStream<Data>.makeStream()
        }

        func channelActive(context: ChannelHandlerContext) {
            let channel = context.channel
            let ref = ref, channelRef = channelRef
            let outgoing = outgoing
            // socket → tsshd.
            Task { [weak self] in
                for await bytes in outgoing {
                    var remaining = bytes
                    while !remaining.isEmpty {
                        guard let written = try? await TSSHCallGate.shared.streamLocalWrite(on: ref, channelRef: channelRef, data: remaining),
                              written > 0 else {
                            self?.finish(channel)
                            return
                        }
                        remaining = remaining.subdata(in: written..<remaining.count)
                    }
                    channel.read()
                }
            }
            // tsshd → socket.
            Task { [weak self] in
                while true {
                    let data: Data?
                    do {
                        data = try await TSSHCallGate.shared.streamLocalRead(on: ref, channelRef: channelRef, maxBytes: TSSHStreamChannel.chunkSize)
                    } catch {
                        break
                    }
                    guard let data, !data.isEmpty else { break }
                    var buffer = channel.allocator.buffer(capacity: data.count)
                    buffer.writeBytes(data)
                    do {
                        try await channel.writeAndFlush(buffer)
                    } catch {
                        break
                    }
                }
                self?.finish(channel)
            }
            context.read()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            outgoingContinuation.yield(Data(buffer.readableBytesView))
        }

        func channelInactive(context: ChannelHandlerContext) {
            finish(context.channel)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            finish(context.channel)
        }

        private func finish(_ channel: Channel) {
            let first = closed.withLock { done in
                defer { done = true }
                return !done
            }
            guard first else { return }
            let ref = ref, channelRef = channelRef
            outgoingContinuation.finish()
            channel.close(promise: nil)
            Task { try? await TSSHCallGate.shared.streamLocalClose(on: ref, channelRef: channelRef) }
        }
    }
}
