//
//  BrowserDestinationPolicy.swift
//  rootshell
//
//  Which pages a build may open. App Store builds reach private networks
//  only (tailnets, LANs, loopback, the user's own hosts), so the app is not
//  an unrestricted web browser; the standalone Mac build opens anything.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum BrowserDestinationPolicy: Sendable {
    case unrestricted
    case privateNetworks

    static var current: BrowserDestinationPolicy {
        #if STANDALONE
        return .unrestricted
        #else
        #if DEBUG
        if UserDefaults.standard.bool(forKey: debugUnrestrictedKey) { return .unrestricted }
        #endif
        return .privateNetworks
        #endif
    }

    /// Debug builds only: lets an App Store build open any site, to test both modes.
    static let debugUnrestrictedKey = "browser.debug.unrestricted"

    var allowsSearch: Bool { self == .unrestricted }

    /// Suffixes that never resolve on the public internet.
    static let privateSuffixes = [".local", ".internal", ".lan", ".home.arpa", ".ts.net", ".localhost", ".intranet", ".corp", ".home"]

    /// The verdict from the name alone: true or false when it settles it,
    /// nil when only resolving the name can tell.
    static func staticVerdict(forHost rawHost: String) -> Bool? {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return false }
        if let ip = IPAddressClass.parse(host) { return IPAddressClass.isPrivate(ip) }
        if host == "localhost" || !host.contains(".") { return true }
        if privateSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        return nil
    }

    /// Whether every address `host` resolves to is private. Fail closed.
    static func resolvesOnlyToPrivate(_ host: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
                    continuation.resume(returning: false)
                    return
                }
                defer { freeaddrinfo(result) }
                var ptr: UnsafeMutablePointer<addrinfo>? = first
                var saw = false
                while let info = ptr?.pointee {
                    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if let addr = info.ai_addr,
                       getnameinfo(addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        guard let ip = IPAddressClass.parse(text), IPAddressClass.isPrivate(ip) else {
                            continuation.resume(returning: false)
                            return
                        }
                        saw = true
                    }
                    ptr = info.ai_next
                }
                continuation.resume(returning: saw)
            }
        }
    }
}
