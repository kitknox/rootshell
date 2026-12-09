//
//  SOCKS5Handler.swift
//  rootshell
//
//  Reusable SOCKS5 protocol handler.
//  Handles method negotiation, optional RFC 1929 username/password auth and
//  CONNECT request parsing, buffering until each message is complete.
//  Delegates actual connection creation to an onConnect closure.
//
//  Shared between the main app (SOCKS5ProxyServer) and VPN extension (VPNSOCKS5Proxy).
//

import Foundation
import NIOCore

/// Reusable SOCKS5 protocol handler.
/// Handles SOCKS5 method negotiation and CONNECT request parsing.
/// Delegates actual connection creation to the `onConnect` closure.
nonisolated final class SOCKS5Handler: ChannelDuplexHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    /// Called when a CONNECT request is parsed. The handler should:
    /// 1. Create the remote connection
    /// 2. Call `sendReply(context:status:)` with 0x00 on success or error code on failure
    /// 3. Install bridge handlers on the channel
    /// 4. Call `transitionToForwarding()` on success
    typealias ConnectHandler = @Sendable (
        _ host: String, _ port: Int, _ context: ChannelHandlerContext, _ handler: SOCKS5Handler
    ) -> Void

    /// Optional delegate for metrics/logging.
    /// VPN extension provides one wrapping VPNSOCKS5DebugMetrics; main app passes nil.
    protocol Delegate: Sendable {
        func didReadChannel()
        func didNegotiateMethod(success: Bool)
        func didReceiveConnect(host: String, port: Int)
        func didActivateForwarding(host: String, port: Int)
        func didError(_ message: String)
    }

    /// RFC 1929 credentials a client must present; nil accepts no-auth.
    struct Credentials: Sendable, Equatable {
        let username: String
        let password: String
    }

    // REP codes (RFC 1928 §6).
    static let replySucceeded: UInt8 = 0x00
    static let replyGeneralFailure: UInt8 = 0x01
    static let replyNotAllowed: UInt8 = 0x02
    static let replyNetworkUnreachable: UInt8 = 0x03
    static let replyHostUnreachable: UInt8 = 0x04
    static let replyConnectionRefused: UInt8 = 0x05

    private let onConnect: ConnectHandler
    private let delegate: (any Delegate)?
    private let credentials: Credentials?
    private var state: State = .waitingMethodNegotiation
    private var pending: ByteBuffer?
    /// A read held back while the dial is in flight.
    private var readDeferred = false
    /// Handshake messages are tiny; early data is one read's worth.
    private static let maxPendingBytes = 256 * 1024

    private enum State {
        case waitingMethodNegotiation
        case waitingAuthentication
        case waitingConnectRequest
        case connecting
        case forwarding
        case failed
    }

    private enum Parse {
        case done
        case needMore
    }

    init(onConnect: @escaping ConnectHandler, delegate: (any Delegate)? = nil, credentials: Credentials? = nil) {
        self.onConnect = onConnect
        self.delegate = delegate
        self.credentials = credentials
    }

    // MARK: - ChannelInboundHandler

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        delegate?.didReadChannel()
        switch state {
        case .forwarding:
            // Bridge may already be in the pipeline while this handler is being removed.
            // Forward rather than drop bytes during that transition window.
            context.fireChannelRead(data)
            return
        case .failed:
            return
        case .connecting:
            // Early data after CONNECT: keep it for the bridge. Reads are
            // held until then, so this is bounded by what was in flight.
            var incoming = unwrapInboundIn(data)
            if !appendPending(&incoming) { fail(context) }
            return
        case .waitingMethodNegotiation, .waitingAuthentication, .waitingConnectRequest:
            break
        }
        var incoming = unwrapInboundIn(data)
        guard appendPending(&incoming) else {
            fail(context)
            return
        }
        while var buffer = pending, buffer.readableBytes > 0 {
            let start = buffer.readerIndex
            let result: Parse
            switch state {
            case .waitingMethodNegotiation:
                result = handleMethodNegotiation(context: context, buffer: &buffer)
            case .waitingAuthentication:
                result = handleAuthentication(context: context, buffer: &buffer)
            case .waitingConnectRequest:
                result = handleConnectRequest(context: context, buffer: &buffer)
            default:
                return
            }
            if case .needMore = result {
                buffer.moveReaderIndex(to: start)
                pending = buffer
                return
            }
            pending = buffer.readableBytes > 0 ? buffer : nil
            if state == .connecting || state == .failed { return }
        }
    }

    /// False once the buffer would pass its cap.
    private func appendPending(_ incoming: inout ByteBuffer) -> Bool {
        guard (pending?.readableBytes ?? 0) + incoming.readableBytes <= Self.maxPendingBytes else { return false }
        if pending == nil {
            pending = incoming
        } else {
            pending!.writeBuffer(&incoming)
        }
        return true
    }

    // Backpressure: nothing more is read from the client until the dial ends.
    func read(context: ChannelHandlerContext) {
        if state == .connecting {
            readDeferred = true
        } else {
            context.read()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        delegate?.didError(error.localizedDescription)
        context.close(promise: nil)
    }

    // MARK: - Public API for ConnectHandler

    /// Send a SOCKS5 reply. Status 0x00 = success, non-zero = error (closes channel).
    func sendReply(context: ChannelHandlerContext, status: UInt8) {
        var reply = context.channel.allocator.buffer(capacity: 10)
        reply.writeInteger(UInt8(0x05))     // VER
        reply.writeInteger(status)           // REP
        reply.writeInteger(UInt8(0x00))     // RSV
        reply.writeInteger(UInt8(0x01))     // ATYP = IPv4
        reply.writeBytes([0, 0, 0, 0])     // BND.ADDR
        reply.writeInteger(UInt16(0))       // BND.PORT
        context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
        if status != 0x00 {
            state = .failed
            context.close(promise: nil)
        }
    }

    /// Transition to forwarding state. Call after successful connection + bridge installation.
    /// Bytes the client sent early are passed on to the bridge.
    func transitionToForwarding(context: ChannelHandlerContext? = nil) {
        state = .forwarding
        if let context, let early = pending, early.readableBytes > 0 {
            pending = nil
            context.fireChannelRead(wrapInboundOut(early))
            // The bridge flushes on read-complete; the original one is long past.
            context.fireChannelReadComplete()
        }
        if readDeferred, let context {
            readDeferred = false
            context.read()
        }
    }

    // MARK: - SOCKS5 Handshake

    private func handleMethodNegotiation(context: ChannelHandlerContext, buffer: inout ByteBuffer) -> Parse {
        guard buffer.readableBytes >= 2 else { return .needMore }
        guard let ver = buffer.readInteger(as: UInt8.self), ver == 0x05,
              let nmethods = buffer.readInteger(as: UInt8.self) else {
            fail(context)
            return .done
        }
        guard let methods = buffer.readBytes(length: Int(nmethods)) else { return .needMore }

        let wanted: UInt8 = credentials == nil ? 0x00 : 0x02
        var reply = context.channel.allocator.buffer(capacity: 2)
        reply.writeInteger(UInt8(0x05))  // VER
        guard credentials == nil || methods.contains(wanted) else {
            reply.writeInteger(UInt8(0xFF))  // no acceptable method
            context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
            fail(context)
            return .done
        }
        reply.writeInteger(wanted)
        context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
        delegate?.didNegotiateMethod(success: true)
        state = credentials == nil ? .waitingConnectRequest : .waitingAuthentication
        return .done
    }

    /// RFC 1929: VER(1) ULEN UNAME PLEN PASSWD.
    private func handleAuthentication(context: ChannelHandlerContext, buffer: inout ByteBuffer) -> Parse {
        guard let ver = buffer.readInteger(as: UInt8.self),
              let ulen = buffer.readInteger(as: UInt8.self),
              let user = buffer.readBytes(length: Int(ulen)),
              let plen = buffer.readInteger(as: UInt8.self),
              let pass = buffer.readBytes(length: Int(plen)) else { return .needMore }
        let ok = ver == 0x01
            && credentials?.username == String(decoding: user, as: UTF8.self)
            && credentials?.password == String(decoding: pass, as: UTF8.self)
        var reply = context.channel.allocator.buffer(capacity: 2)
        reply.writeInteger(UInt8(0x01))
        reply.writeInteger(UInt8(ok ? 0x00 : 0x01))
        context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
        guard ok else {
            fail(context)
            return .done
        }
        state = .waitingConnectRequest
        return .done
    }

    private func handleConnectRequest(context: ChannelHandlerContext, buffer: inout ByteBuffer) -> Parse {
        guard buffer.readableBytes >= 5 else { return .needMore }
        guard let ver = buffer.readInteger(as: UInt8.self), ver == 0x05,
              let cmd = buffer.readInteger(as: UInt8.self), cmd == 0x01,
              let _ = buffer.readInteger(as: UInt8.self), // reserved
              let atyp = buffer.readInteger(as: UInt8.self) else {
            sendReply(context: context, status: Self.replyGeneralFailure)
            return .done
        }

        let host: String
        switch atyp {
        case 0x01: // IPv4
            guard let ip = buffer.readBytes(length: 4) else { return .needMore }
            host = ip.map { String($0) }.joined(separator: ".")

        case 0x03: // Domain
            guard let len = buffer.readInteger(as: UInt8.self),
                  let domain = buffer.readBytes(length: Int(len)) else { return .needMore }
            host = String(bytes: domain, encoding: .utf8) ?? ""

        case 0x04: // IPv6
            guard let ip = buffer.readBytes(length: 16) else { return .needMore }
            var parts: [String] = []
            for i in stride(from: 0, to: 16, by: 2) {
                parts.append(String(UInt16(ip[i]) << 8 | UInt16(ip[i + 1]), radix: 16))
            }
            host = parts.joined(separator: ":")

        default:
            sendReply(context: context, status: 0x08) // address type not supported
            return .done
        }

        guard let portHi = buffer.readInteger(as: UInt8.self),
              let portLo = buffer.readInteger(as: UInt8.self) else { return .needMore }
        let port = Int(portHi) << 8 | Int(portLo)

        state = .connecting
        delegate?.didReceiveConnect(host: host, port: port)
        onConnect(host, port, context, self)
        return .done
    }

    private func fail(_ context: ChannelHandlerContext) {
        delegate?.didNegotiateMethod(success: false)
        state = .failed
        context.close(promise: nil)
    }
}
