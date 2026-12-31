//
//  TailnetExitNodes.swift
//  rootshell
//
//  Groups and looks up a tailnet's exit nodes, for Settings and the
//  `tailscale` command.
//

#if !CHINA_BUILD

import Foundation

nonisolated struct TailnetExitNodes: Equatable, Sendable {
    typealias Peer = TailnetStatus.Peer

    struct Country: Equatable, Sendable, Identifiable {
        var name: String
        var nodes: [Peer]
        var id: String { name }
    }

    /// The user's own devices.
    var devices: [Peer] = []
    /// A VPN provider's servers, such as Mullvad's.
    var countries: [Country] = []

    var isEmpty: Bool { devices.isEmpty && countries.isEmpty }

    init() {}

    /// `search` matches names, countries and cities.
    init(peers: [Peer], search: String = "") {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        let nodes = Self.candidates(in: peers).filter { peer in
            let fields = [peer.displayName, peer.dnsName, peer.country, peer.city].compactMap { $0 }
            return words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
        }
        devices = nodes.filter { !$0.isLocationExitNode }
        countries = Dictionary(grouping: nodes.filter(\.isLocationExitNode)) { $0.country ?? "" }
            .map { name, nodes in
                Country(name: name, nodes: nodes.sorted { ($0.city ?? "", $0.displayName) < ($1.city ?? "", $1.displayName) })
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func candidates(in peers: [Peer]) -> [Peer] {
        peers.filter { $0.exitNodeOption == true && $0.nodeID?.isEmpty == false }
    }

    enum LookupError: Error, Equatable {
        case notFound(String)
        case notExitNode(String)
        case ambiguous(String, [String])

        var message: String {
            switch self {
            case .notFound(let query): "no device on this tailnet is named \(query)"
            case .notExitNode(let name): "\(name) is not offering to be an exit node"
            case .ambiguous(let query, let names): "\(query) matches several exit nodes: \(names.joined(separator: ", "))"
            }
        }
    }

    /// The exit node an address, full DNS name or device name picks.
    static func find(_ query: String, in peers: [Peer]) throws(LookupError) -> Peer {
        let key = normalized(query)
        let tests: [(Peer) -> Bool] = [
            { $0.ips?.contains { $0.lowercased() == key } == true },
            { $0.dnsName.map(normalized) == key },
            { $0.displayName.lowercased() == key || $0.name.lowercased() == key },
        ]
        let candidates = candidates(in: peers)
        for test in tests {
            let matches = candidates.filter(test)
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { throw .ambiguous(query, matches.map { $0.dnsName ?? $0.name }) }
        }
        if let peer = peers.first(where: { peer in tests.contains { $0(peer) } }) { throw .notExitNode(peer.displayName) }
        throw .notFound(query)
    }

    private static func normalized(_ name: String) -> String {
        let name = name.lowercased()
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }
}

#endif
