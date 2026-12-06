//
//  RexRelayList.swift
//  rootshell
//
//  The public list of relays a paired server can wait at. A server's
//  address names relays by number; this turns the numbers into hosts.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct RexRelay: Codable, Sendable, Equatable {
    let id: Int
    var name: String?
    let host: String
    var port: Int?
    var stunPort: Int?
    /// "active" for a relay in service; absent means the same.
    var state: String?

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, state
        case stunPort = "stun_port"
    }

    var isInService: Bool { state == nil || state == "active" }
}

nonisolated enum RexRelayList {
    static let url = URL(string: "https://relays.superlogical.com/v1/relays.json")!

    private struct File: Decodable {
        var maxAgeSeconds: Double?
        var relays: [RexRelay]

        enum CodingKeys: String, CodingKey {
            case relays
            case maxAgeSeconds = "max_age_seconds"
        }
    }

    private struct Cached: Codable {
        var fetchedAt: Date
        var maxAge: TimeInterval
        var etag: String?
        var relays: [RexRelay]

        var isFresh: Bool { Date().timeIntervalSince(fetchedAt) < maxAge }
    }

    private static let defaultsKey = "rexRelayList"

    /// The relays `numbers` name that are in service, in that order.
    static func resolve(_ numbers: [Int]) async throws -> [RexRelay] {
        let relays = try await current()
        let found = numbers.compactMap { number in relays.first { $0.id == number } }.filter(\.isInService)
        guard !found.isEmpty else {
            throw RexPairingError.failed(String(
                localized: "None of this server's relays are in service right now.", comment: "Rex pairing error"))
        }
        return found
    }

    /// The list, from this device's copy while it is fresh. A copy past its
    /// age still serves when the list cannot be fetched.
    static func current() async throws -> [RexRelay] {
        let cached = loadCached()
        if let cached, cached.isFresh { return cached.relays }
        do {
            return try await fetch(replacing: cached)
        } catch {
            if let cached { return cached.relays }
            throw error
        }
    }

    private static func fetch(replacing cached: Cached?) async throws -> [RexRelay] {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        if let etag = cached?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = response as? HTTPURLResponse
        if http?.statusCode == 304, var cached {
            cached.fetchedAt = Date()
            store(cached)
            return cached.relays
        }
        guard http?.statusCode == 200 else {
            throw RexPairingError.failed(String(
                localized: "The relay list could not be loaded.", comment: "Rex pairing error"))
        }
        let file = try decode(data)
        store(Cached(
            fetchedAt: Date(),
            maxAge: min(max(file.maxAgeSeconds ?? 3600, 60), 86_400),
            etag: http?.value(forHTTPHeaderField: "ETag"),
            relays: file.relays
        ))
        return file.relays
    }

    private static func decode(_ data: Data) throws -> File {
        try JSONDecoder().decode(File.self, from: data)
    }

    /// For tests: the relays in a list document.
    static func relays(in data: Data) throws -> [RexRelay] {
        try decode(data).relays
    }

    private static func loadCached() -> Cached? {
        UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(Cached.self, from: $0) }
    }

    private static func store(_ cached: Cached) {
        UserDefaults.standard.set(try? JSONEncoder().encode(cached), forKey: defaultsKey)
    }
}
