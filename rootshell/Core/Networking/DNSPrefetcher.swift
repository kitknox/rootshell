//
//  DNSPrefetcher.swift
//  rootshell
//
//  Warms the OS DNS cache for hostnames the user is likely to connect to,
//  so the connect-time lookups (the IPv4 CGNAT check and NWConnection's
//  A/AAAA resolution) hit the cache and return immediately.
//

import dnssd
import Foundation
import SwiftUI

/// Deduplicates, rate-limits and bounds speculative DNS lookups. Only plain
/// hostnames reach the resolver, and never one the in-app Tailscale tunnel
/// would answer: an OS lookup would send that name outside the tunnel.
actor DNSPrefetcher {
    static let shared = DNSPrefetcher()

    /// Floor for answers with tiny TTLs, so settling a scroll doesn't re-query them.
    private static let minimumTTL: TimeInterval = 5
    /// A network change flushes the system cache without telling us, so long TTLs are capped.
    private static let maximumTTL: TimeInterval = 600
    /// dnssd reports no TTL with a failure.
    private static let negativeTTL: TimeInterval = 15
    /// Recheck bound for cache answers, whose TTL may have mostly run out.
    private static let cachedAnswerRecheck: TimeInterval = 30
    private static let maxConcurrent = 4

    private var inflight: Set<String> = []
    private var pending: [String] = []
    /// Host to when its answer's TTL runs out.
    private var expiries: [String: Date] = [:]

    private init() {}

    /// Replaces the queue with the hosts not resolved within their TTL and not
    /// in flight; an empty batch clears it. Fire-and-forget.
    func prefetch(hostnames: [String]) {
        let now = Date()
        expiries = expiries.filter { $0.value > now }

        var queue: [String] = []
        var seen: Set<String> = []
        for raw in hostnames {
            guard let host = Self.prefetchableHostname(raw), seen.insert(host).inserted else { continue }
            guard !inflight.contains(host), !isFresh(host, now: now), Self.routingAllows(host) else { continue }
            queue.append(host)
        }
        pending = queue
        startPending()
    }

    private func isFresh(_ host: String, now: Date) -> Bool {
        guard let expiry = expiries[host] else { return false }
        return now < expiry
    }

    private func startPending() {
        while inflight.count < Self.maxConcurrent, !pending.isEmpty {
            let host = pending.removeFirst()
            inflight.insert(host)
            Task.detached(priority: .utility) {
                // Re-decided here: routing, the network or the screen may have changed while queued.
                guard await Self.stillWanted(host) else {
                    await self.finish(host, outcome: .skipped)
                    return
                }
                let outcome = await AddressTTLQuery.run(host) { Self.routingAllows(host) }
                await self.finish(host, outcome: outcome)
            }
        }
    }

    private func finish(_ host: String, outcome: AddressTTLQuery.Outcome) {
        inflight.remove(host)
        let lifetime: TimeInterval
        switch outcome {
        case .answered(let ttl, let fromCache):
            // A cached answer reports its original TTL, not the time left on it.
            let usable = fromCache ? min(TimeInterval(ttl), Self.cachedAnswerRecheck) : TimeInterval(ttl)
            lifetime = min(max(usable, Self.minimumTTL), Self.maximumTTL)
        case .noAnswer:
            lifetime = Self.negativeTTL
        case .skipped:
            startPending()
            return
        }
        expiries[host] = Date().addingTimeInterval(lifetime)
        startPending()
    }

    private nonisolated static func stillWanted(_ host: String) async -> Bool {
        guard routingAllows(host) else { return false }
        return await MainActor.run {
            let monitor = NetworkReachabilityMonitor.shared
            return monitor.isConnected && !monitor.isConstrained
                && VisibleHostPrefetcher.shared.isVisible(host)
        }
    }

    private nonisolated static func routingAllows(_ host: String) -> Bool {
        #if !CHINA_BUILD
        return TailnetDialer.allowsSpeculativeOSLookup(host)
        #else
        return true
        #endif
    }

    /// The lowercased name to prefetch, or nil for IP literals (including
    /// numeric forms like `10.1`), localhost, and anything that isn't a plain
    /// DNS name. A trailing dot is kept: `build.` is absolute, `build` may
    /// take a search domain.
    nonisolated static func prefetchableHostname(_ raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !name.isEmpty, name.utf8.count <= 253, !name.contains("..") else { return nil }
        guard name.unicodeScalars.allSatisfy({ hostnameScalars.contains($0) }) else { return nil }
        guard name != "localhost", !name.hasSuffix(".localhost") else { return nil }
        var numeric = in_addr()
        guard inet_aton(name, &numeric) == 0 else { return nil }
        return host
    }

    private nonisolated static let hostnameScalars = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-._")
}

/// One A+AAAA dnssd lookup (the path getaddrinfo and NWConnection take), which
/// unlike getaddrinfo reports each answer's TTL. All state is confined to `queue`.
nonisolated private final class AddressTTLQuery: @unchecked Sendable {
    enum Outcome: Sendable {
        /// The shortest TTL among the answers; `fromCache` when any came from the cache.
        case answered(ttl: UInt32, fromCache: Bool)
        case noAnswer
        /// Never sent: routing changed or dnssd setup failed.
        case skipped
    }

    private static let queue = DispatchQueue(label: "com.rootshell.dns-prefetch", qos: .utility)
    private static let timeout: TimeInterval = 5
    /// mDNS never answers "no record", so stop waiting for the other family after this.
    private static let otherFamilyGrace: TimeInterval = 1

    private var continuation: CheckedContinuation<Outcome, Never>?
    private var ref: DNSServiceRef?
    private var answeredFamilies: Set<sa_family_t> = []
    private var negativeAnswers = 0
    private var shortestTTL: UInt32?
    private var answeredFromCache = false
    private var graceScheduled = false

    /// `mayStart` runs on the DNS queue right before the request is sent.
    static func run(_ host: String, mayStart: @escaping @Sendable () -> Bool) async -> Outcome {
        let query = AddressTTLQuery()
        return await withCheckedContinuation { continuation in
            queue.async { query.start(host, mayStart: mayStart, continuation: continuation) }
        }
    }

    private func start(
        _ host: String, mayStart: () -> Bool, continuation: CheckedContinuation<Outcome, Never>
    ) {
        self.continuation = continuation
        guard mayStart() else {
            finish(.skipped)
            return
        }
        // ReturnIntermediates delivers "no AAAA" so a v4-only host finishes without the grace wait.
        let flags = DNSServiceFlags(kDNSServiceFlagsReturnIntermediates)
        let protocols = DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6)
        let context = Unmanaged.passRetained(self).toOpaque()
        var ref: DNSServiceRef?
        let error = DNSServiceGetAddrInfo(
            &ref, flags, 0, protocols, host,
            { _, flags, _, error, _, address, ttl, context in
                guard let context else { return }
                let query = Unmanaged<AddressTTLQuery>.fromOpaque(context).takeUnretainedValue()
                query.handle(flags: flags, error: error, address: address, ttl: ttl)
            },
            context)
        guard error == kDNSServiceErr_NoError, let ref else {
            Unmanaged<AddressTTLQuery>.fromOpaque(context).release()
            finish(.skipped)
            return
        }
        guard DNSServiceSetDispatchQueue(ref, Self.queue) == kDNSServiceErr_NoError else {
            DNSServiceRefDeallocate(ref)
            Unmanaged<AddressTTLQuery>.fromOpaque(context).release()
            finish(.skipped)
            return
        }
        self.ref = ref
        Self.queue.asyncAfter(deadline: .now() + Self.timeout) { [self] in
            finish()
        }
    }

    /// Every other parameter is undefined when `error` is set, so only success reads them.
    private func handle(
        flags: DNSServiceFlags, error: DNSServiceErrorType, address: UnsafePointer<sockaddr>?, ttl: UInt32
    ) {
        guard continuation != nil else { return }
        switch Int(error) {
        case kDNSServiceErr_NoError:
            guard flags & kDNSServiceFlagsAdd != 0, let address else { return }
            answeredFamilies.insert(address.pointee.sa_family)
            shortestTTL = min(shortestTTL ?? ttl, ttl)
            if flags & kDNSServiceFlagAnsweredFromCache != 0 { answeredFromCache = true }
            guard flags & kDNSServiceFlagsMoreComing == 0 else { return }
        case kDNSServiceErr_NoSuchRecord:
            // One family has no records; the reply doesn't say which, so count it.
            negativeAnswers += 1
        default:
            finish()
            return
        }

        if answeredFamilies.count + negativeAnswers >= 2 {
            finish()
        } else if shortestTTL != nil, !graceScheduled {
            graceScheduled = true
            Self.queue.asyncAfter(deadline: .now() + Self.otherFamilyGrace) { [self] in
                finish()
            }
        }
    }

    /// Without `outcome`, reports what the answers so far add up to.
    private func finish(_ outcome: Outcome? = nil) {
        guard let continuation else { return }
        self.continuation = nil
        if let ref {
            DNSServiceRefDeallocate(ref)
            self.ref = nil
            Unmanaged.passUnretained(self).release()
        }
        let result = outcome
            ?? shortestTTL.map { .answered(ttl: $0, fromCache: answeredFromCache) }
            ?? .noAnswer
        continuation.resume(returning: result)
    }
}

// MARK: - Visible rows

extension ConnectionProfile {
    /// The host this device resolves when connecting: the endpoint of a direct
    /// connection, else the first hop, since a jump host resolves the target itself.
    var dnsPrefetchHost: String? {
        switch connectionProtocol {
        case .local:
            return nil
        case .ssh, .mosh, .trzsz:
            return sshConfig.jumpChain.first?.host ?? sshConfig.host
        case .vnc:
            return vncConfig.flatMap { Self.firstHop(host: $0.host, jump: $0.effectiveJump) }
        case .kvm:
            return kvmConfig.flatMap { Self.firstHop(host: $0.host, jump: $0.jump) }
        case .browser:
            return browserConfig?.homepageURL?.host()
        }
    }

    /// Mirrors `RemoteScreenTransportFactory.providers`.
    private static func firstHop(host: String, jump: VNCConnectionConfig.Jump) -> String? {
        switch jump {
        case .none:
            return host
        case .sshConfig(let config):
            return config.jumpChain.first?.host ?? config.host
        case .sshProfile(let id), .tsshProfile(let id):
            guard let profile = ConnectionProfileManager.shared.profile(for: id) else { return nil }
            return profile.sshConfig.jumpChain.first?.host ?? profile.sshConfig.host
        }
    }
}

/// Tracks the hosts of profile rows on screen and prefetches the ones still
/// visible once scrolling settles, so a fast flick resolves nothing. A host
/// that scrolls away while queued is dropped when its turn comes.
@MainActor
final class VisibleHostPrefetcher {
    static let shared = VisibleHostPrefetcher()

    private static let settleDelay: Duration = .milliseconds(300)

    /// Prefetchable host to the number of rows showing it.
    private var visible: [String: Int] = [:]
    private var settleTask: Task<Void, Never>?

    private init() {}

    func isVisible(_ host: String) -> Bool {
        visible[host] != nil
    }

    func rowAppeared(host: String) {
        visible[host, default: 0] += 1
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            await DNSPrefetcher.shared.prefetch(hostnames: Array(visible.keys))
        }
    }

    func rowDisappeared(host: String) {
        guard let count = visible[host] else { return }
        visible[host] = count > 1 ? count - 1 : nil
        guard visible.isEmpty else { return }
        settleTask?.cancel()
        settleTask = Task {
            await DNSPrefetcher.shared.prefetch(hostnames: [])
        }
    }
}

private struct DNSPrefetchRowModifier: ViewModifier {
    let host: String?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if let host { VisibleHostPrefetcher.shared.rowAppeared(host: host) }
            }
            .onDisappear {
                if let host { VisibleHostPrefetcher.shared.rowDisappeared(host: host) }
            }
            .onChange(of: host) { old, new in
                if let old { VisibleHostPrefetcher.shared.rowDisappeared(host: old) }
                if let new { VisibleHostPrefetcher.shared.rowAppeared(host: new) }
            }
    }
}

extension View {
    /// Warms DNS for the profile's first-hop host while this row is on screen.
    func prefetchesDNS(for profile: ConnectionProfile) -> some View {
        modifier(DNSPrefetchRowModifier(
            host: profile.dnsPrefetchHost.flatMap(DNSPrefetcher.prefetchableHostname)))
    }
}
