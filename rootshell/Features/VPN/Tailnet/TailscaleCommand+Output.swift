//
//  TailscaleCommand+Output.swift
//  rootshell
//
//  What the local shell's `tailscale` command prints.
//

#if !CHINA_BUILD

import Foundation

nonisolated extension TailscaleCommand {
    // MARK: - Status

    /// One line per device: address, name, owner, OS, state.
    static func statusText(_ status: TailnetStatus, options: StatusOptions = StatusOptions(), now: Date = Date()) -> String {
        var rows: [[String]] = []
        if options.header { rows.append(["IP", "HOSTNAME", "OWNER", "OS", "STATUS"]) }
        if options.showsSelf, let node = status.selfNode {
            rows.append([address(node), node.displayName, owner(node), node.os ?? "-", "-"])
        }
        guard options.showsPeers else { return table(rows) }
        var hidden = false
        for peer in status.peers ?? [] where !options.activeOnly || isActive(peer, now: now) {
            let isExit = isExitNode(peer, in: status)
            guard !peer.isLocationExitNode || isExit else {
                hidden = true
                continue
            }
            rows.append([address(peer), peer.displayName, owner(peer), peer.os ?? "-", state(of: peer, isExit: isExit, now: now)])
        }
        var text = table(rows)
        let unlisted = (status.peersTotal ?? 0) - (status.peers?.count ?? 0)
        if unlisted > 0, !options.activeOnly { text += "\n# \(unlisted) more devices aren't listed.\n" }
        if hidden { text += "\n# To see location-based exit nodes, run 'tailscale exit-node list'\n" }
        return text
    }

    /// The fields rootshell reads, not the ones Tailscale's own command prints.
    static func statusJSON(_ status: TailnetStatus, options: StatusOptions, now: Date = Date()) -> String {
        var status = status
        if !options.showsSelf { status.selfNode = nil }
        if !options.showsPeers { status.peers = nil }
        if options.activeOnly { status.peers?.removeAll { !isActive($0, now: now) } }
        return jsonText((try? JSONEncoder().encode(status)) ?? Data())
    }

    static func exitNodeText(_ status: TailnetStatus, country: String?) throws(UsageError) -> String {
        let nodes = TailnetExitNodes(peers: status.peers ?? [])
        guard !nodes.isEmpty else { throw UsageError(message: "no exit nodes found") }
        var listed = nodes.devices + nodes.countries.flatMap(\.nodes)
        if let country {
            listed = listed.filter { $0.country?.localizedCaseInsensitiveContains(country) == true }
            guard !listed.isEmpty else { throw UsageError(message: "no exit nodes found for \(country)") }
        }
        let rows = listed.map { peer in
            let isExit = isExitNode(peer, in: status)
            let state = isExit ? (peer.online ? "selected" : "selected but offline") : (peer.online ? "-" : "offline")
            return [address(peer), peer.dnsName ?? peer.name, peer.country ?? "-", peer.city ?? "-", state]
        }
        return table([["IP", "HOSTNAME", "COUNTRY", "CITY", "STATUS"]] + rows)
            + "\n# To use one, run 'tailscale set --exit-node=HOSTNAME'\n"
    }

    static func suggestionText(_ suggestion: TailnetQuery.Suggestion) -> String {
        guard suggestion.id?.isEmpty == false, let name = suggestion.name else { return "No exit node suggestion is available.\n" }
        let place = [suggestion.city, suggestion.country].compactMap { $0 }.joined(separator: ", ")
        return "Suggested exit node: \(safe(name))\(place.isEmpty ? "" : " (\(safe(place)))")\n"
            + "To use it, run 'tailscale set --exit-node=\(safe(name))'\n"
    }

    // MARK: - Devices

    static func addressText(_ node: TailnetStatus.Peer, filter: AddressFilter) throws(UsageError) -> String {
        var addresses = node.ips ?? []
        switch filter {
        case .all: break
        case .first: addresses = Array(addresses.prefix(1))
        case .ipv4: addresses.removeAll { $0.contains(":") }
        case .ipv6: addresses.removeAll { !$0.contains(":") }
        }
        guard !addresses.isEmpty else { throw UsageError(message: "no matching address for \(node.displayName)") }
        return addresses.map { safe($0) + "\n" }.joined()
    }

    /// Any device, by address, full DNS name or name.
    static func device(_ query: String, in status: TailnetStatus) -> TailnetStatus.Peer? {
        let key = query.lowercased()
        return ([status.selfNode].compactMap { $0 } + (status.peers ?? [])).first {
            $0.ips?.contains(key) == true || $0.dnsName?.lowercased() == key
                || $0.displayName.lowercased() == key || $0.name.lowercased() == key
        }
    }

    /// `tailnet` adds the network this device is on, for `whoami`.
    static func whoisText(_ who: TailnetQuery.Whois, tailnet: TailnetStatus? = nil) -> String {
        var rows = [["Machine:"], ["  Name:", who.name], ["  ID:", who.id], ["  Addresses:", (who.addresses ?? []).joined(separator: ", ")]]
        if let routes = who.routes, !routes.isEmpty { rows.append(["  Routes:", routes.joined(separator: ", ")]) }
        if let tags = who.tags, !tags.isEmpty { rows.append(["  Tags:", tags.joined(separator: ", ")]) }
        if let user = who.user {
            rows += [["User:"], ["  Name:", user.loginName], ["  ID:", String(user.id)]]
        }
        if let tailnet {
            rows += [["Tailnet:"], ["  Name:", tailnet.tailnet ?? "-"], ["  MagicDNS Suffix:", tailnet.magicDNSSuffix ?? "-"]]
        }
        let capabilities = (who.capabilities ?? [:]).keys.sorted()
        if !capabilities.isEmpty { rows += [["Capabilities:"]] + capabilities.map { ["  - \($0)"] } }
        return table(rows, alignsLoneCells: false)
    }

    /// Nil when nothing came back in time.
    static func pingText(_ reply: TailnetQuery.Ping, kind: TailnetQuery.PingKind) -> String {
        let time = latency(reply.latencyMs ?? 0)
        let node = "\(reply.nodeName ?? "?") (\(reply.nodeIP ?? "?"))"
        if kind == .peerAPI { return safe("hit peerapi of \(node) at \(reply.peerAPIURL ?? "?") in \(time)") + "\n" }
        let via = if let relay = reply.peerRelay, !relay.isEmpty {
            "peer-relay(\(relay))"
        } else {
            reply.endpoint ?? reply.derp.map { "DERP(\($0))" } ?? kind.rawValue
        }
        return safe("pong from \(node) via \(via) in \(time)") + "\n"
    }

    // MARK: - Network

    static func dnsStatusText(_ dns: TailnetQuery.DNSStatus) -> String {
        var text = dns.acceptDNS
            ? "Tailscale DNS: on. Run 'tailscale set --accept-dns=false' to use only your own DNS.\n"
            : "Tailscale DNS: off. Run 'tailscale set --accept-dns' to use the settings below.\n"
        text += dns.magicDNS ? "MagicDNS: on for this tailnet (suffix \(safe(dns.suffix ?? "")))\n" : "MagicDNS: off for this tailnet\n"
        if let name = dns.selfName, dns.magicDNS { text += "This device: \(safe(name))\n" }
        func section(_ title: String, _ lines: [String], empty: String? = nil) {
            guard !lines.isEmpty || empty != nil else { return }
            text += "\n\(title):\n" + (lines.isEmpty ? [empty ?? ""] : lines).map { "  \(safe($0))\n" }.joined()
        }
        section("Resolvers", dns.resolvers.map(resolver), empty: "(none, so other names use your own DNS)")
        section("Split DNS", dns.routes.keys.sorted().map { suffix in
            let servers = dns.routes[suffix] ?? []
            return "\(suffix) -> \(servers.isEmpty ? "Tailscale" : servers.map(resolver).joined(separator: ", "))"
        }, empty: "(none)")
        section("Fallback Resolvers", dns.fallback.map(resolver))
        section("Search Domains", dns.searchDomains, empty: "(none)")
        section("Certificate Domains", dns.certDomains)
        section("Extra Records", dns.records.map { "\($0.name) \(($0.type ?? "").isEmpty ? "A/AAAA" : $0.type ?? "") \($0.value)" })
        return text
    }

    static func dnsAnswerText(_ reply: TailnetQuery.DNSAnswers) -> String {
        let servers = reply.resolvers.isEmpty ? "Tailscale" : reply.resolvers.map(resolver).joined(separator: ", ")
        var text = "\(safe(reply.name)) (\(safe(reply.type))), answered by \(safe(servers)): \(safe(reply.responseCode))\n"
        if reply.answers.isEmpty { return text + "No answers were returned.\n" }
        text += "\n" + table([["NAME", "TTL", "CLASS", "TYPE", "VALUE"]]
            + reply.answers.map { [$0.name, String($0.ttl), $0.class, $0.type, $0.body] })
        return text
    }

    static func netcheckText(_ report: TailnetQuery.Netcheck) -> String {
        func family(_ address: String?, works: Bool) -> String {
            address.map { "yes, \($0)" } ?? (works ? "yes, but no public address found" : "no")
        }
        let nearest = report.relays.first { $0.code == report.nearest }
        var rows = [
            ["UDP:", report.udp ? "yes" : "no, so connections are relayed"],
            ["IPv4:", family(report.ipv4, works: false)],
            ["IPv6:", !report.hasIPv6 && report.osHasIPv6 ? "no, but this device supports it" : family(report.ipv6, works: report.hasIPv6)],
            ["Hard NAT:", report.mappingVariesByDestIP.flatMap { $0.isEmpty ? nil : $0 }.map { $0 == "true" ? "yes, direct connections are less likely" : "no" } ?? "unknown"],
            ["Nearest relay:", nearest?.name ?? report.nearest ?? "unknown"],
        ]
        if !report.relays.isEmpty { rows.append(["Relay latency:"]) }
        rows += report.relays.map { ["  \($0.code):", "\(latency($0.ms)) (\($0.name))"] }
        return table(rows, alignsLoneCells: false)
    }

    static func lockText(_ lock: TailnetQuery.LockStatus) -> String {
        var text = lock.enabled ? "Tailnet Lock is on.\n" : "Tailnet Lock is off.\n"
        if lock.enabled {
            if lock.signed {
                text += "This device is signed.\n"
            } else {
                text += "This device is locked out. To let it in, run this on a device with a trusted key:\n"
                text += "  tailscale lock sign \(safe(lock.nodeKey ?? "")) \(safe(lock.lockKey ?? ""))\n"
            }
        }
        if let key = lock.lockKey { text += "This device's key: \(safe(key))\n" }
        if !lock.trustedKeys.isEmpty {
            text += "\n" + table([["TRUSTED KEY", "VOTES", ""]] + lock.trustedKeys.map {
                [$0.key, String($0.votes), $0.isSelf == true ? "this device" : $0.purpose ?? ""]
            })
        }
        if !lock.lockedOut.isEmpty {
            text += "\nLocked out:\n" + table(lock.lockedOut.map { ["  \($0.name)", ($0.ips ?? []).joined(separator: ", "), $0.nodeKey] })
        }
        return text
    }

    private static func resolver(_ resolver: TailnetQuery.Resolver) -> String {
        guard let bootstrap = resolver.bootstrap, !bootstrap.isEmpty else { return resolver.addr }
        return "\(resolver.addr) (\(bootstrap.joined(separator: ", ")))"
    }

    private static func latency(_ ms: Double) -> String {
        ms < 10 ? String(format: "%.1fms", ms) : "\(Int(ms.rounded()))ms"
    }

    // MARK: - Settings

    static func settingsText(_ values: [(name: String, value: String)]) -> String {
        table([["NAME", "VALUE"]] + values.map { [$0.name, $0.value] })
    }

    // MARK: - Shared

    static func isExitNode(_ peer: TailnetStatus.Peer, in status: TailnetStatus) -> Bool {
        peer.nodeID != nil && peer.nodeID == status.exitNodeID
    }

    /// WireGuard drops a session's keys this long after its handshake.
    private static func isActive(_ peer: TailnetStatus.Peer, now: Date) -> Bool {
        peer.lastHandshake.map { now.timeIntervalSince1970 - $0 < 180 } ?? false
    }

    private static func state(of peer: TailnetStatus.Peer, isExit: Bool, now: Date) -> String {
        let active = isActive(peer, now: now)
        var parts: [String] = []
        if active || isExit { parts.append(active ? "active" : "idle") }
        if isExit { parts.append("exit node") }
        if !isExit, peer.exitNodeOption == true {
            if parts.isEmpty { parts.append("idle") }
            parts.append("offers exit node")
        }
        if active {
            switch peer.path {
            case "direct": parts.append("direct")
            case "peerRelay": parts.append("peer-relay")
            case "derp": parts.append("relay \"\(peer.relay ?? "")\"")
            default: break
            }
        }
        if !peer.online { parts.append("offline") }
        return parts.isEmpty ? "-" : parts.joined(separator: "; ")
    }

    private static func address(_ peer: TailnetStatus.Peer) -> String { peer.ips?.first ?? "-" }

    /// Like Tailscale's: the login name up to and including its @.
    private static func owner(_ peer: TailnetStatus.Peer) -> String {
        if peer.tags?.isEmpty == false { return "tagged-devices" }
        guard let user = peer.user, !user.isEmpty else { return "-" }
        return user.firstIndex(of: "@").map { String(user[...$0]) } ?? user
    }

    /// `alignsLoneCells` false keeps one-cell rows, like headings, from widening
    /// the first column.
    private static func table(_ rows: [[String]], alignsLoneCells: Bool = true) -> String {
        let rows = rows.map { $0.map(safe) }
        var widths: [Int] = []
        for row in rows where alignsLoneCells || row.count > 1 {
            for (column, cell) in row.enumerated() {
                if column == widths.count { widths.append(0) }
                widths[column] = max(widths[column], cell.count)
            }
        }
        return rows.map { row in
            row.enumerated().map { column, cell in
                column == row.count - 1 ? cell : cell + String(repeating: " ", count: widths[column] - cell.count + 2)
            }.joined() + "\n"
        }.joined()
    }

    /// Names come from the coordination server; none may drive the terminal.
    static func safe(_ text: String) -> String { SSHBanner.terminalSafeIdentifier(text) }

    /// Indented, with what could drive a terminal escaped: JSON itself only
    /// requires that below U+0020.
    static func jsonText(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return "{}\n" }
        var text = ""
        for scalar in String(decoding: pretty, as: UTF8.self).unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n", .format, .lineSeparator, .paragraphSeparator:
                for unit in String(scalar).utf16 { text += "\\u" + String(format: "%04x", unit) }
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text + "\n"
    }

    /// Two rows to a line in fixed black on white, so it fits a phone and scans
    /// on any theme. `code` has two characters for each square, blank for white.
    static func compactQRCode(_ code: String) -> String {
        let margin = 3 // on top of the code's own
        var rows = code.components(separatedBy: "\r\n").map { line in
            stride(from: 0, to: line.count, by: 2).map { Array(line)[$0] != " " }
        }
        guard let width = rows.map(\.count).max(), width > 0 else { return "" }
        let blank = Array(repeating: false, count: width)
        rows = Array(repeating: blank, count: margin) + rows + Array(repeating: blank, count: margin)
        if rows.count % 2 == 1 { rows.append(blank) }
        let side = String(repeating: " ", count: margin)
        return stride(from: 0, to: rows.count, by: 2).map { y in
            let squares = (0..<width).map { x -> Character in
                switch (rows[y].indices.contains(x) && rows[y][x], rows[y + 1].indices.contains(x) && rows[y + 1][x]) {
                case (true, true): "█"
                case (true, false): "▀"
                case (false, true): "▄"
                case (false, false): " "
                }
            }
            return "\u{1B}[38;2;0;0;0;48;2;255;255;255m" + side + String(squares) + side + "\u{1B}[0m\n"
        }.joined()
    }

    static let completionText = """
    Tab completion for tailscale is built into rootshell's local shell. There is
    nothing to install.

    """

    static let helpText = """
    usage: tailscale <command> [flags]

    Control rootshell's Tailscale. It acts on the mode chosen in Settings > VPN >
    Tailscale: this device's VPN, or connections made inside rootshell only.

    Connect
      up                 Connect, signing in if needed
      down               Disconnect
      login, logout      Sign this device in or out
      wait               Wait until connected; --timeout=30s limits that

    Settings
      set                Change settings without connecting
      get [SETTING]      Show settings; --json
      exit-node list     List exit nodes; --filter=COUNTRY narrows it
      exit-node suggest  Suggest the best exit node, if your tailnet offers that

    Devices
      status             List the devices on your tailnet
                         [--active] [--self=false] [--peers=false] [--header] [--json]
      ip [-1|-4|-6] [DEVICE]
                         Show addresses; --assert=ADDRESS checks for one
      whois DEVICE       Show a device and its owner; --json
      whoami             Show this device and its owner; --json
      ping DEVICE        See how a device is reached
                         [-c COUNT] [--timeout=5s] [--size=BYTES] [--until-direct=false]
                         [--tsmp|--icmp|--peerapi]
      nc DEVICE PORT     Connect standard input and output to a port

    Diagnose
      netcheck           Check this network and the nearest relays; --json
      dns status         Show your tailnet's DNS settings; --json
      dns query NAME [TYPE]
                         Look a name up the way Tailscale does; --json
      lock status        Show whether Tailnet Lock is on; --json
      version, licenses  Show the Tailscale version or its licenses

    Flags for up and set
      --exit-node=NAME   Send other traffic through a device, by name or address.
                         An empty value stops using one.
      --exit-node-allow-lan-access[=false]
                         Keep the local network reachable while using one
      --accept-routes[=false]
                         Use subnet routes other devices advertise
      --accept-dns[=false]
                         Use your tailnet's DNS settings
      --shields-up[=false]
                         Block connections from other devices
      --hostname=NAME    This device's name on the tailnet

    Flags for up and login
      --login-server=URL Use Headscale or another server; empty for Tailscale
      --auth-key=KEY     Sign in without the login page; file:PATH reads it
      --qr               Show the sign-in link as a QR code
      --timeout=30s      Stop waiting after this long

    """
}

#endif
