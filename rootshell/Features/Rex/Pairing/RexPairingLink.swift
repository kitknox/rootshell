//
//  RexPairingLink.swift
//  rootshell
//
//  What a scanned or pasted code can be: a pairing link a server shows for
//  one new device, or the address of a server on a tailnet.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// `rex://pair?a=<address>&n=<name>&t=<token>`. The address and the token
/// are secrets: neither is logged or synced.
nonisolated struct RexPairingLink: Equatable, Sendable {
    /// Where the server waits: its keys and relays, as `rx…`.
    let address: String
    /// What the server calls itself; the device saves it under this name.
    let serverName: String
    /// Lets one device ask to pair, for a few minutes.
    let token: String
}

nonisolated enum RexScannedCode: Equatable, Sendable {
    case pairing(RexPairingLink)
    /// A server's HTTPS address on a tailnet this device must be on.
    case tailnet(URL)

    /// Nil when the text is neither.
    static func parse(_ text: String) -> RexScannedCode? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "rex":
            guard components.host?.lowercased() == "pair" else { return nil }
            func single(_ name: String) -> String? {
                let values = (components.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
                return values.count == 1 ? values[0] : nil
            }
            guard let address = single("a"), address.hasPrefix("rx"), isBase64URL(address),
                  let token = single("t"), !token.isEmpty, isBase64URL(token) else { return nil }
            let name = (single("n") ?? "").filter { !$0.isNewline }
            return .pairing(RexPairingLink(address: address, serverName: String(name.prefix(64)), token: token))
        case "https":
            // A server's code holds its address and nothing else. A link
            // with a path or a query is some other page, such as a store's.
            guard let host = components.host, host.contains("."), components.user == nil,
                  components.path.isEmpty || components.path == "/",
                  components.query == nil, components.fragment == nil,
                  let url = URL(string: "https://" + host.lowercased() + (components.port.map { ":\($0)" } ?? ""))
            else { return nil }
            return .tailnet(url)
        default:
            return nil
        }
    }

    private static func isBase64URL(_ text: String) -> Bool {
        text.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == 0x2D || byte == 0x5F
        }
    }
}
