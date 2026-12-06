//
//  RexPairingExchange.swift
//  rootshell
//
//  How a device that holds a pairing link asks a server to pair, over the
//  tunnel the link's address opens. The server shows the same six-digit code
//  to its owner, who allows or refuses the device there. Until it is allowed
//  the device may only talk to `/pair`: anything else gets it disconnected.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexPairingError: Error, LocalizedError, Equatable {
    /// The link is used up, expired or replaced by a newer one.
    case linkStopped
    /// Another device is waiting for the owner's answer.
    case busy
    case refused
    /// The owner did not answer before the pairing window closed.
    case timedOut
    /// This device holds no pairing for the server, or the server's owner
    /// removed it there.
    case notPaired
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .linkStopped:
            return String(localized: "This pairing link has stopped working. Show a new one on the server.",
                          comment: "Rex pairing error")
        case .busy:
            return String(localized: "Another device is waiting to pair with this server. Try again in a moment.",
                          comment: "Rex pairing error")
        case .refused:
            return String(localized: "The server turned this device away.", comment: "Rex pairing error")
        case .timedOut:
            return String(localized: "The server did not answer in time. Show a new pairing link and try again.",
                          comment: "Rex pairing error")
        case .notPaired:
            return String(localized: "This device is not paired with the server. Pair it again to connect.",
                          comment: "Rex pairing error")
        case .failed(let message):
            return message
        }
    }
}

/// One request over a connection the server closes after answering.
nonisolated enum RexHTTP {
    struct Response: Sendable {
        let status: Int
        let body: Data
    }

    static func send(
        _ method: String,
        path: String,
        json: Data? = nil,
        over pipe: any AsyncBytePipe
    ) async throws -> Response {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: rex\r\nConnection: close\r\n"
        if let json { head += "Content-Type: application/json\r\nContent-Length: \(json.count)\r\n" }
        try await pipe.write(Data((head + "\r\n").utf8) + (json ?? Data()))
        var received = Data()
        while received.count <= 256 * 1024, let chunk = try await pipe.read(maxBytes: 64 * 1024) {
            received.append(chunk)
        }
        await pipe.close()
        return try parse(received)
    }

    static func parse(_ data: Data) throws -> Response {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else {
            throw RexError.malformed("HTTP response")
        }
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let status = Int(parts[1]) else { throw RexError.malformed("HTTP status") }
        var body = Data(data[split.upperBound...])
        let chunked = lines.dropFirst().contains { line in
            let lower = line.lowercased()
            return lower.hasPrefix("transfer-encoding:") && lower.contains("chunked")
        }
        if chunked { body = dechunk(body) }
        return Response(status: status, body: body)
    }

    private static func dechunk(_ data: Data) -> Data {
        var out = Data()
        var rest = data[...]
        let newline = Data("\r\n".utf8)
        while let line = rest.range(of: newline) {
            let field = String(decoding: rest[..<line.lowerBound], as: UTF8.self)
            guard let size = Int(field.split(separator: ";").first.map(String.init) ?? "", radix: 16), size > 0,
                  rest.distance(from: line.upperBound, to: rest.endIndex) >= size else { break }
            let start = line.upperBound
            let end = rest.index(start, offsetBy: size)
            out.append(rest[start..<end])
            rest = rest[end...]
            if rest.starts(with: newline) { rest = rest.dropFirst(2) }
        }
        return out
    }
}

nonisolated enum RexPairingExchange {
    private struct Request: Encodable {
        let token: String
        let name: String
    }

    private struct Reply: Decodable {
        let state: String?
        let code: String?
        let reason: String?
        let error: String?
    }

    /// A fresh connection to the server's port inside the tunnel.
    typealias Dial = @Sendable () async throws -> any AsyncBytePipe

    private static let path = "/pair"

    /// Asks to pair and returns the code to show the person, who checks it
    /// against the one the server shows before allowing the device.
    static func ask(token: String, deviceName: String, dial: Dial) async throws -> String {
        let body = try JSONEncoder().encode(Request(token: token, name: String(deviceName.prefix(64))))
        let reply = try await exchange("POST", json: body, dial: dial)
        switch reply.state {
        case "waiting":
            guard let code = reply.code, !code.isEmpty else { throw RexError.malformed("pairing code") }
            return code
        case "allowed":
            return ""
        default:
            throw failure(reply)
        }
    }

    /// Returns once the owner has allowed the device; throws if not.
    static func waitUntilAllowed(dial: Dial) async throws {
        while true {
            try Task.checkCancellation()
            let reply = try await exchange("GET", json: nil, dial: dial)
            switch reply.state {
            case "allowed": return
            // The server holds the request while it waits; an early answer
            // that still says waiting is asked again.
            case "waiting": try await Task.sleep(for: .milliseconds(300))
            default: throw failure(reply)
            }
        }
    }

    /// Tells the server this device gave up waiting.
    static func withdraw(dial: Dial) async {
        _ = try? await exchange("DELETE", json: nil, dial: dial)
    }

    private static func exchange(_ method: String, json: Data?, dial: Dial) async throws -> Reply {
        let response = try await RexHTTP.send(method, path: path, json: json, over: try await dial())
        let reply = (try? JSONDecoder().decode(Reply.self, from: response.body))
            ?? Reply(state: nil, code: nil, reason: nil, error: nil)
        guard response.status == 200 else { throw failure(reply, status: response.status) }
        return reply
    }

    private static func failure(_ reply: Reply, status: Int = 200) -> RexPairingError {
        switch reply.reason ?? reply.state {
        case "not_pairing", "none": return .linkStopped
        case "busy": return .busy
        case "refused": return .refused
        case "timeout": return .timedOut
        default:
            return .failed(reply.error ?? String(
                localized: "The server answered \(status) to the pairing request.", comment: "Rex pairing error"))
        }
    }
}
