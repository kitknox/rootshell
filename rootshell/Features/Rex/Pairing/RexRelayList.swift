//
//  RexRelayList.swift
//  rootshell
//
//  The bundled list of relays a paired server can wait at. A server's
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
    enum CodingKeys: String, CodingKey {
        case id, name, host, port
        case stunPort = "stun_port"
    }
}

nonisolated enum RexRelayList {
    // A pairing ID identifies a particular DERP node. Keep 1001 in sync
    // with rootplex. Do not substitute another node in the same region.
    private static let relays = [
        RexRelay(id: 1001, name: "New York City", host: "derp1f.tailscale.com"),
        RexRelay(id: 1002, name: "San Francisco", host: "derp2d.tailscale.com"),
        RexRelay(id: 1003, name: "Singapore", host: "derp3e.tailscale.com"),
        RexRelay(id: 1004, name: "Frankfurt", host: "derp4f.tailscale.com"),
        RexRelay(id: 1005, name: "Sydney", host: "derp5e.tailscale.com"),
        RexRelay(id: 1006, name: "Mumbai", host: "derp6b.tailscale.com"),
        RexRelay(id: 1007, name: "Tokyo", host: "derp7e.tailscale.com"),
        RexRelay(id: 1008, name: "London", host: "derp8e.tailscale.com"),
        RexRelay(id: 1009, name: "Dallas", host: "derp9d.tailscale.com"),
        RexRelay(id: 1010, name: "Seattle", host: "derp10b.tailscale.com"),
        RexRelay(id: 1011, name: "São Paulo", host: "derp11e.tailscale.com"),
        RexRelay(id: 1012, name: "Chicago", host: "derp12d.tailscale.com"),
        RexRelay(id: 1013, name: "Denver", host: "derp13b.tailscale.com"),
        RexRelay(id: 1014, name: "Amsterdam", host: "derp14b.tailscale.com"),
        RexRelay(id: 1015, name: "Johannesburg", host: "derp15b.tailscale.com"),
        RexRelay(id: 1016, name: "Miami", host: "derp16b.tailscale.com"),
        RexRelay(id: 1017, name: "Los Angeles", host: "derp17b.tailscale.com"),
        RexRelay(id: 1018, name: "Paris", host: "derp18b.tailscale.com"),
        RexRelay(id: 1019, name: "Madrid", host: "derp19b.tailscale.com"),
        RexRelay(id: 1020, name: "Hong Kong", host: "derp20b.tailscale.com"),
        RexRelay(id: 1021, name: "Toronto", host: "derp21b.tailscale.com"),
        RexRelay(id: 1022, name: "Warsaw", host: "derp22b.tailscale.com"),
        RexRelay(id: 1023, name: "Dubai", host: "derp23b.tailscale.com"),
        RexRelay(id: 1025, name: "Nairobi", host: "derp25b.tailscale.com"),
        RexRelay(id: 1026, name: "Nuremberg", host: "derp26b.tailscale.com"),
        RexRelay(id: 1027, name: "Ashburn", host: "derp27b.tailscale.com"),
        RexRelay(id: 1028, name: "Helsinki", host: "derp28b.tailscale.com"),
    ]

    // Legacy addresses pin the original nodes. Prefer active nodes when
    // present and never advertise the retiring IDs for new pairings.
    private static let legacy = [
        RexRelay(id: 901, name: "US East", host: "derp27c.tailscale.com"),
        RexRelay(id: 902, name: "Paris", host: "derp18c.tailscale.com")
    ]

    static func resolve(_ numbers: [Int]) throws -> [RexRelay] {
        UserDefaults.standard.removeObject(forKey: "rexRelayList")
        let found = [relays, legacy].flatMap { list in
            numbers.compactMap { id in list.first { $0.id == id } }
        }
        guard !found.isEmpty else {
            throw RexPairingError.failed(String(
                localized: "This server uses an unknown pairing relay. Check for an app update.", comment: "Rex pairing error"))
        }
        return found
    }
}
