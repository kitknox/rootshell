//
//  NetworkAddressUtils.swift
//  rootshell
//
//  Utilities for network address detection and resolution
//

import Foundation

/// Network address utilities for SSH connections
enum NetworkAddressUtils {

    /// Default timeout for DNS resolution (5 seconds)
    private static let dnsTimeout: TimeInterval = 5.0

    // MARK: - Address Classification

    /// Checks if an IPv4 address is in the CGNAT range (100.64.0.0/10, RFC 6598)
    /// These addresses are used by VPNs/proxies (Tailscale, ISPs) that often lack IPv6 support
    nonisolated static func isCGNATAddress(_ ipString: String) -> Bool {
        let octets = ipString.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }

        // 100.64.0.0/10 means first octet is 100, second octet is 64-127
        // In binary: 100.01xxxxxx.x.x (first 10 bits fixed)
        return octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127
    }

    /// Checks if an IPv4 address is routable (not link-local or loopback)
    /// Private ranges (10.x, 172.16-31.x, 192.168.x) ARE considered routable since
    /// they're reachable within the network/VPN
    nonisolated static func isRoutableIPv4(_ ipString: String) -> Bool {
        let octets = ipString.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }

        // Exclude loopback (127.x.x.x)
        if octets[0] == 127 { return false }

        // Exclude link-local (169.254.x.x)
        if octets[0] == 169 && octets[1] == 254 { return false }

        // Accept all other addresses including private ranges
        return true
    }

    // MARK: - DNS Resolution (Non-Blocking)

    /// Resolves hostname and returns IPv4 if it's in CGNAT range (100.64.0.0/10)
    /// Returns nil if not a CGNAT address (use normal connection)
    /// This is used to force IPv4-only connections for VPNs that lack IPv6 support
    ///
    /// Runs DNS resolution on a background thread with a 5-second timeout to avoid
    /// blocking the main thread.
    static func resolveToCGNATIPv4(hostname: String) async -> String? {
        // Skip if already an IPv6 address
        if hostname.contains(":") { return nil }

        // Check if it's already an IPv4 address
        let octets = hostname.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            // Already an IP - check directly
            return isCGNATAddress(hostname) ? hostname : nil
        }

        #if !CHINA_BUILD
        if let ip = await tailnetIPv4(hostname) { return ip }
        #endif

        // Resolve with timeout
        return await withTimeoutResolution(hostname: hostname) { ipString in
            isCGNATAddress(ipString)
        }
    }

    /// Resolves a hostname and returns a routable IPv4 address (excluding link-local, loopback)
    /// Returns nil if no routable address is found
    ///
    /// Runs DNS resolution on a background thread with a 5-second timeout to avoid
    /// blocking the main thread. This is especially important for .local hostnames
    /// which use mDNS/Bonjour and can be slow on VPNs.
    static func resolveToRoutableIPv4(hostname: String) async -> String? {
        // Skip if already an IPv6 address
        if hostname.contains(":") { return nil }

        // Check if it's already an IPv4 address
        let octets = hostname.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            // Already an IP - check directly
            return isRoutableIPv4(hostname) ? hostname : nil
        }

        #if !CHINA_BUILD
        if let ip = await tailnetIPv4(hostname) { return ip }
        #endif

        // Resolve with timeout
        return await withTimeoutResolution(hostname: hostname) { ipString in
            isRoutableIPv4(ipString)
        }
    }

    #if !CHINA_BUILD
    /// The in-app Tailscale address for a tailnet name (MagicDNS isn't in the OS
    /// resolver without the VPN).
    private static func tailnetIPv4(_ hostname: String) async -> String? {
        guard let ip = await TailnetDialer.route(hostname), !ip.contains(":") else { return nil }
        return ip
    }
    #endif

    /// Only a numeric dial address changes. Host key validation still uses the
    /// original name. Never silently fall back to a different address family.
    static func requestedAddress(hostname: String, family: String?) async throws -> String? {
        guard let family, family != "any" else { return nil }
        #if !CHINA_BUILD
        if family == "inet", let ip = await tailnetIPv4(hostname) { return ip }
        #endif
        let af = family == "inet" ? AF_INET : AF_INET6
        guard let address = await withTimeoutResolution(hostname: hostname, family: af, filter: { _ in true }) else {
            throw SSHError.invalidConfiguration("Could not resolve \(hostname) for AddressFamily \(family)")
        }
        return address
    }

    // MARK: - Private Implementation

    /// Performs DNS resolution on a background thread with a timeout.
    /// Returns the first address that matches the provided filter, or nil on timeout/failure.
    private static func withTimeoutResolution(
        hostname: String,
        family: Int32 = AF_INET,
        filter: @escaping @Sendable (String) -> Bool
    ) async -> String? {
        await resolveWithDeadline(.seconds(dnsTimeout)) {
            performDNSResolution(hostname: hostname, family: family, filter: filter)
        }
    }

    /// getaddrinfo cannot be cancelled. Finish the caller's wait on timeout
    /// or cancellation without joining the worker. A late yield is discarded.
    nonisolated static func resolveWithDeadline(
        _ timeout: Duration, lookup: @escaping @Sendable () -> String?
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        let (addresses, result) = AsyncStream<String>.makeStream()
        let deadline = Task {
            try await Task.sleep(for: timeout)
            result.finish()
        }
        defer { deadline.cancel() }
        DispatchQueue.global(qos: .userInitiated).async {
            if let address = lookup() { result.yield(address) }
            result.finish()
        }
        var iterator = addresses.makeAsyncIterator()
        return await iterator.next()
    }

    private nonisolated static func performDNSResolution(
        hostname: String, family: Int32, filter: (String) -> Bool
    ) -> String? {
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(hostname, nil, &hints, &result)

        guard status == 0, let addrInfo = result else {
            return nil
        }

        defer { freeaddrinfo(result) }

        var current = addrInfo
        while true {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ipString = String(cString: buffer)
                if filter(ipString) {
                    return ipString
                }
            }

            guard let next = current.pointee.ai_next else { break }
            current = next
        }
        return nil
    }
}
