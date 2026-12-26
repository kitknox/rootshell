//
//  PortForwardConfig.swift
//  rootshell
//
//  Configuration for SSH port forwarding per connection
//
//  Copyright (c) 2025 Kit Knox / Rootshell LLC
//

import Foundation

/// Configuration for SSH port forwarding on a specific connection
nonisolated struct PortForwardConfig: Codable, Hashable, Sendable {
    /// Individual port forward rule
    nonisolated struct PortForward: Codable, Hashable, Sendable, Identifiable {
        let id: UUID

        /// Direction of the port forward
        nonisolated enum Direction: String, Codable, CaseIterable, Sendable {
            case local = "local"     // -L: listen locally, forward to remote
            case remote = "remote"   // -R: remote listens, forward to local
            case dynamic = "dynamic" // -D: SOCKS5 proxy

            var displayName: String {
                switch self {
                case .local: return String(localized: "Local (-L)", comment: "Port forward direction: local")
                case .remote: return String(localized: "Remote (-R)", comment: "Port forward direction: remote")
                case .dynamic: return String(localized: "Dynamic (-D)", comment: "Port forward direction: dynamic")
                }
            }

            var shortName: String {
                switch self {
                case .local: return "L"
                case .remote: return "R"
                case .dynamic: return "D"
                }
            }

            var description: String {
                switch self {
                case .local:
                    return String(localized: "Local port forwards to remote host through SSH", comment: "Port forward direction description: local")
                case .remote:
                    return String(localized: "Remote port forwards to local service", comment: "Port forward direction description: remote")
                case .dynamic:
                    return String(localized: "SOCKS5 proxy for dynamic port forwarding", comment: "Port forward direction description: dynamic")
                }
            }
        }

        var direction: Direction
        var bindAddress: String  // Local address for -L, remote address for -R
        var bindPort: Int        // Port to listen on
        var targetHost: String   // Host to connect to
        var targetPort: Int      // Port to connect to
        var enabled: Bool = true // Can be disabled without removal

        init(
            id: UUID = UUID(),
            direction: Direction,
            bindAddress: String = "",
            bindPort: Int,
            targetHost: String,
            targetPort: Int,
            enabled: Bool = true
        ) {
            self.id = id
            self.direction = direction
            self.bindAddress = bindAddress
            self.bindPort = bindPort
            self.targetHost = targetHost
            self.targetPort = targetPort
            self.enabled = enabled
        }

        private static func address(_ host: String) -> String {
            host.contains(":") ? "[\(host)]" : host
        }

        var displayString: String {
            let hideBind = bindAddress == "localhost" || bindAddress == "127.0.0.1"
            return "\(direction.shortName) \(specification(includeBind: !hideBind))"
        }

        var specString: String { specification(includeBind: true) }

        private func specification(includeBind: Bool) -> String {
            let bind = includeBind && !bindAddress.isEmpty ? Self.address(bindAddress) + ":" : ""
            let target = direction == .dynamic ? "" : ":\(Self.address(targetHost)):\(targetPort)"
            return "\(bind)\(bindPort)\(target)"
        }

        /// -L/-R [bind_address:]port:host:hostport or -D [bind_address:]port.
        /// A colon inside a bracketed IPv6 address belongs to that field.
        static func parse(_ spec: String, direction: Direction) -> PortForward? {
            var fields: [String] = []
            var rest = spec[...]
            while true {
                if rest.first == "[" {
                    guard let end = rest.firstIndex(of: "]"), end > rest.index(after: rest.startIndex) else { return nil }
                    fields.append(String(rest[rest.index(after: rest.startIndex)..<end]))
                    rest = rest[rest.index(after: end)...]
                } else {
                    let field = rest.prefix(while: { $0 != ":" })
                    guard !field.contains("]"), !field.contains("[") else { return nil }
                    fields.append(String(field))
                    rest = rest.dropFirst(field.count)
                }
                if rest.isEmpty { break }
                guard rest.popFirst() == ":", fields.count < 4 else { return nil }
            }
            let required = direction == .dynamic ? 1 : 3
            let bind = fields.count == required + 1 ? fields.removeFirst() : ""
            guard fields.count == required, let port = Int(fields[0]) else { return nil }
            let forward = PortForward(
                direction: direction, bindAddress: bind, bindPort: port,
                targetHost: direction == .dynamic ? "" : fields[1],
                targetPort: direction == .dynamic ? 0 : Int(fields[2]) ?? 0
            )
            return forward.isValid ? forward : nil
        }

        /// Validate port numbers
        var isValid: Bool {
            guard bindPort > 0, bindPort <= 65535 else { return false }
            if direction == .dynamic {
                return true // Only bind port needed for dynamic
            }
            return targetPort > 0 && targetPort <= 65535 && !targetHost.isEmpty
        }
    }

    /// List of configured port forwards
    var forwards: [PortForward]

    /// Default configuration with no forwards
    static let none = PortForwardConfig(forwards: [])

    /// Whether any forwards are configured and enabled
    var hasActiveForwards: Bool {
        forwards.contains { $0.enabled }
    }

    /// Get only enabled local forwards
    var localForwards: [PortForward] {
        forwards.filter { $0.direction == .local && $0.enabled }
    }

    /// Get only enabled remote forwards
    var remoteForwards: [PortForward] {
        forwards.filter { $0.direction == .remote && $0.enabled }
    }

    /// Get only enabled dynamic forwards
    var dynamicForwards: [PortForward] {
        forwards.filter { $0.direction == .dynamic && $0.enabled }
    }

    /// Summary string for display (e.g., "2 local, 1 remote, 1 dynamic")
    var summaryString: String? {
        let localCount = localForwards.count
        let remoteCount = remoteForwards.count
        let dynamicCount = dynamicForwards.count

        if localCount == 0 && remoteCount == 0 && dynamicCount == 0 {
            return nil
        }

        var parts: [String] = []
        if localCount > 0 {
            parts.append("\(localCount) local")
        }
        if remoteCount > 0 {
            parts.append("\(remoteCount) remote")
        }
        if dynamicCount > 0 {
            parts.append("\(dynamicCount) dynamic")
        }
        return parts.joined(separator: ", ")
    }
}
