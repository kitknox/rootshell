//
//  IPAddressClass.swift
//  rootshell
//
//  A parsed IP literal and the ranges rootshell routes by. Shared by in-app
//  Tailscale routing and the browser's private-network policy.
//

import Foundation

nonisolated enum IPAddressClass {
    enum Parsed: Equatable {
        case v4(UInt8, UInt8, UInt8, UInt8)
        case v6([UInt8])
    }

    /// Brackets and a zone suffix are dropped; ::ffff:a.b.c.d unmaps to v4.
    static func parse(_ host: String) -> Parsed? {
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let stripped = unbracketed.split(separator: "%", maxSplits: 1).first.map(String.init) ?? unbracketed
        var addr4 = in_addr()
        if inet_pton(AF_INET, stripped, &addr4) == 1 {
            return withUnsafeBytes(of: &addr4) { raw in
                .v4(raw[0], raw[1], raw[2], raw[3])
            }
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, stripped, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xff, bytes[11] == 0xff {
                return .v4(bytes[12], bytes[13], bytes[14], bytes[15])
            }
            return .v6(bytes)
        }
        return nil
    }

    static func isTailscaleV6(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16
            && bytes[0] == 0xfd && bytes[1] == 0x7a
            && bytes[2] == 0x11 && bytes[3] == 0x5c
            && bytes[4] == 0xa1 && bytes[5] == 0xe0
    }

    static func isTailscale(_ ip: Parsed) -> Bool {
        switch ip {
        case .v4(let b0, let b1, _, _): return b0 == 100 && (64...127).contains(b1)
        case .v6(let bytes): return isTailscaleV6(bytes)
        }
    }

    /// Loopback, unspecified, link-local and multicast always; RFC 1918 and
    /// ULA (minus Tailscale's) when `allowLAN`. Matches Go's `routes(ip)`.
    static func isLocal(_ ip: Parsed, allowLAN: Bool) -> Bool {
        switch ip {
        case .v4(let b0, let b1, let b2, let b3):
            if b0 == 127
                || (b0 == 0 && b1 == 0 && b2 == 0 && b3 == 0)
                || (b0 == 169 && b1 == 254)
                || (b0 & 0xf0) == 224 {
                return true
            }
            guard allowLAN else { return false }
            return b0 == 10 || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168)
        case .v6(let bytes):
            guard bytes.count == 16 else { return false }
            let zeroPrefix = bytes[0..<15].allSatisfy { $0 == 0 }
            if zeroPrefix && (bytes[15] == 0 || bytes[15] == 1) { return true }
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
            if bytes[0] == 0xff { return true }
            guard allowLAN else { return false }
            return (bytes[0] & 0xfe) == 0xfc && !isTailscaleV6(bytes)
        }
    }

    /// Not on the public internet: local, LAN, ULA, CGNAT (tailnets) or Tailscale's v6.
    static func isPrivate(_ ip: Parsed) -> Bool {
        if isLocal(ip, allowLAN: true) || isTailscale(ip) { return true }
        if case .v6(let bytes) = ip { return (bytes[0] & 0xfe) == 0xfc }
        return false
    }
}
