//
//  TailnetQuery.swift
//  rootshell
//
//  Questions the `tailscale` command asks the running engine, and its answers
//  (vpntunnel/tsengine/query.go). Both modes take the same JSON.
//

#if !CHINA_BUILD

import Foundation

nonisolated struct TailnetQuery: Encodable, Equatable, Sendable {
    enum Operation: String, Encodable, Sendable {
        case ping, whois, dnsStatus, dnsQuery, netcheck, suggestExitNode, lockStatus
    }

    var op: Operation
    /// How long the engine may take.
    var timeoutMs = 10_000
    var ip: String?
    var kind: PingKind?
    var size: Int?
    var proto: String?
    var name: String?
    var type: String?

    enum PingKind: String, Encodable, Sendable { case disco, tsmp = "TSMP", icmp = "ICMP", peerAPI = "peerapi" }

    var json: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    struct Failure: Error, Equatable { var message: String }
    private struct Problem: Decodable { var error: String? }

    /// The reply, or the error the engine put in its place.
    static func decode<Reply: Decodable>(_ type: Reply.Type, from data: Data) throws(Failure) -> Reply {
        if let message = (try? JSONDecoder().decode(Problem.self, from: data))?.error { throw Failure(message: message) }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw Failure(message: "Tailscale sent a reply rootshell can't read")
        }
    }

    // MARK: - Replies

    struct Ping: Decodable, Equatable, Sendable {
        var nodeName: String?
        var nodeIP: String?
        var latencyMs: Double?
        /// Set for a direct path.
        var endpoint: String?
        var peerRelay: String?
        var derp: String?
        var peerAPIURL: String?
        var isSelf: Bool?
        var timedOut: Bool?
    }

    struct Whois: Decodable, Equatable, Sendable {
        struct User: Decodable, Equatable, Sendable {
            var id: Int64
            var loginName: String
            var displayName: String?
        }

        var name: String
        var id: String
        var addresses: [String]?
        var routes: [String]?
        var tags: [String]?
        /// Nil for a tagged device.
        var user: User?
        var capabilities: [String: Ignored]?
    }

    /// A value only `--json` shows.
    struct Ignored: Decodable, Equatable, Sendable {
        init(from decoder: any Decoder) {}
    }

    struct Resolver: Decodable, Equatable, Sendable {
        var addr: String
        var bootstrap: [String]?
    }

    struct DNSStatus: Decodable, Equatable, Sendable {
        struct Record: Decodable, Equatable, Sendable {
            var name: String
            var type: String?
            var value: String
        }

        var acceptDNS: Bool
        var magicDNS: Bool
        var suffix: String?
        var selfName: String?
        var resolvers: [Resolver]
        /// By suffix; one without resolvers is answered by Tailscale itself.
        var routes: [String: [Resolver]]
        var fallback: [Resolver]
        var searchDomains: [String]
        var certDomains: [String]
        var records: [Record]
    }

    struct DNSAnswers: Decodable, Equatable, Sendable {
        struct Answer: Decodable, Equatable, Sendable {
            var name: String
            var ttl: Int
            var `class`: String
            var type: String
            var body: String
        }

        var name: String
        var type: String
        var resolvers: [Resolver]
        var responseCode: String
        var answers: [Answer]
    }

    struct Netcheck: Decodable, Equatable, Sendable {
        struct Relay: Decodable, Equatable, Sendable {
            var code: String
            var name: String
            var ms: Double
        }

        var udp: Bool
        /// Public addresses with ports.
        var ipv4: String?
        var ipv6: String?
        var hasIPv6: Bool
        var osHasIPv6: Bool
        /// "true" or "false"; nil when it couldn't tell.
        var mappingVariesByDestIP: String?
        var nearest: String?
        /// Nearest first.
        var relays: [Relay]
    }

    struct Suggestion: Decodable, Equatable, Sendable {
        /// Nil when there is nothing to suggest.
        var id: String?
        var name: String?
        var country: String?
        var city: String?
    }

    struct LockStatus: Decodable, Equatable, Sendable {
        struct Key: Decodable, Equatable, Sendable {
            var key: String
            var votes: Int
            var isSelf: Bool?
            var purpose: String?
        }

        struct Peer: Decodable, Equatable, Sendable {
            var name: String
            var id: String
            var ips: [String]?
            var nodeKey: String
        }

        var enabled: Bool
        /// This device may connect.
        var signed: Bool
        var nodeKey: String?
        var lockKey: String?
        var trustedKeys: [Key]
        var lockedOut: [Peer]
    }
}

#endif
