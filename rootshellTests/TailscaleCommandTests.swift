import XCTest

final class TailscaleCommandTests: XCTestCase {
    private func parse(_ line: String) -> Result<TailscaleCommand, TailscaleCommand.UsageError> {
        do { return .success(try TailscaleCommand.parse(line.split(separator: " ").map(String.init))) } catch { return .failure(error) }
    }

    private func assertFails(_ line: String, file: StaticString = #filePath, at sourceLine: UInt = #line) {
        if case .success(let command) = parse(line) { XCTFail("\(line) parsed as \(command)", file: file, line: sourceLine) }
    }

    func testParsesTheRequestedCommands() {
        XCTAssertEqual(parse("up"), .success(.up(.init(), .init())))
        XCTAssertEqual(parse("down"), .success(.down))
        XCTAssertEqual(parse("status"), .success(.status(.init())))
        XCTAssertEqual(parse("set --exit-node=some-exit-node"), .success(.set(.init(exitNode: "some-exit-node"))))
        XCTAssertEqual(parse(""), .success(.help))
        XCTAssertEqual(parse("set --help"), .success(.help))
    }

    func testFlagForms() {
        XCTAssertEqual(parse("set -exit-node box --exit-node-allow-lan-access"), .success(.set(.init(exitNode: "box", allowLAN: true))))
        XCTAssertEqual(parse("set --exit-node="), .success(.set(.init(exitNode: ""))))
        XCTAssertEqual(parse("up --accept-routes=false --hostname=pad --timeout=1m"),
                       .success(.up(.init(acceptRoutes: false, hostname: "pad"), .init(timeout: 60))))
        XCTAssertEqual(parse("up --timeout 500ms"), .success(.up(.init(), .init(timeout: 0.5))))
        XCTAssertEqual(parse("up --timeout=0s"), .success(.up(.init(), .init())))
        XCTAssertEqual(parse("ip -4 box"), .success(.ip(.ipv4, peer: "box", assert: nil)))
        XCTAssertEqual(parse("exit-node list --filter=Sweden"), .success(.exitNodeList(country: "Sweden")))
    }

    func testDiagnosticForms() {
        XCTAssertEqual(parse("status --json --active --peers=false"), .success(.status(.init(json: true, activeOnly: true, showsPeers: false))))
        XCTAssertEqual(parse("ping box"), .success(.ping(.init(target: "box"))))
        // Flags count wherever they are.
        XCTAssertEqual(parse("ping box -c 3 --until-direct=false --timeout 2s"),
                       .success(.ping(.init(target: "box", count: 3, timeout: 2, untilDirect: false))))
        XCTAssertEqual(parse("ping --icmp -- -box"), .success(.ping(.init(target: "-box", kind: .icmp))))
        XCTAssertEqual(parse("nc box 22"), .success(.netcat(host: "box", port: 22)))
        XCTAssertEqual(parse("whois --json 100.64.0.1:22"), .success(.whois("100.64.0.1:22", proto: nil, json: true)))
        XCTAssertEqual(parse("dns query example.org mx"), .success(.dnsQuery(name: "example.org", type: "mx", json: false)))
        XCTAssertEqual(parse("lock"), .success(.lockStatus(json: false)))
        XCTAssertEqual(parse("lock --json"), .success(.lockStatus(json: true)))
        XCTAssertEqual(parse("netcheck --format=json"), .success(.netcheck(json: true)))
        XCTAssertEqual(parse("get all"), .success(.get(nil, json: false)))
        XCTAssertEqual(parse("get shields-up"), .success(.get("shields-up", json: false)))
        XCTAssertEqual(parse("set --accept-dns=false --shields-up"), .success(.set(.init(acceptDNS: false, shieldsUp: true))))
        XCTAssertEqual(parse("login --login-server=https://hs.example.com --auth-key=k --qr"),
                       .success(.login(.init(server: "https://hs.example.com", authKey: "k", showsQR: true))))
    }

    func testReadsAuthKeyFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try " tskey-1\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try parse("up --auth-key=file:\(file.path)").get().readingAuthKeyFile(home: "/"), .up(.init(), .init(authKey: "tskey-1")))
        XCTAssertThrowsError(try parse("up --auth-key=").get().readingAuthKeyFile(home: "/"))
        XCTAssertThrowsError(try parse("up --auth-key=file:/nope").get().readingAuthKeyFile(home: "/"))
        XCTAssertEqual(try parse("up --auth-key=plain").get().readingAuthKeyFile(home: "/"), .up(.init(), .init(authKey: "plain")))
    }

    /// Anything not carried out must fail rather than look done.
    func testRefusesWhatItCannotDo() {
        for line in ["set", "set box", "set --exit-node", "set --exit-node-allow-lan-access=maybe", "set --timeout=5s",
                     "set --ssh", "up now", "up --timeout=soon", "up --timeout=1e308h", "up --timeout=1e30", "up --timeout=inf", "up --timeout=nan", "up --timeout=-1s", "down --force", "status --web", "ip -1 -4", "ping", "ping box --tsmp --icmp", "ping box --timeout=2m", "ping box -c -1", "nc box", "nc box http", "nc box 70000", "whois", "whois box --proto=icmp", "netcheck --format=xml", "dns", "dns query", "lock sign x", "get nope", "wait box", "ssh box",
                     "exit-node", "exit-node suggest x", "--socket=x status", "set ---exit-node=x"] {
            assertFails(line)
        }
    }

    // MARK: - Exit nodes

    private func peer(_ name: String, ip: String, exit: Bool = true, country: String? = nil, city: String? = nil, online: Bool = true) -> TailnetStatus.Peer {
        TailnetStatus.Peer(name: name, dnsName: "\(name).\(country == nil ? "tail1234" : "mullvad").ts.net", os: "linux", ips: [ip],
                           online: online, nodeID: "id-\(name)", exitNodeOption: exit, country: country, city: city)
    }

    private lazy var peers = [
        peer("home", ip: "100.64.0.1"), peer("laptop", ip: "100.64.0.2", exit: false),
        peer("se-sto-wg-001", ip: "100.64.1.1", country: "Sweden", city: "Stockholm"),
        peer("se-got-wg-001", ip: "100.64.1.2", country: "Sweden", city: "Gothenburg"),
        peer("al-tia-wg-001", ip: "100.64.1.3", country: "Albania", city: "Tirana"),
    ]

    func testFindsAnExitNode() throws {
        for query in ["home", "HOME", "home.tail1234.ts.net", "home.tail1234.ts.net.", "100.64.0.1"] {
            XCTAssertEqual(try TailnetExitNodes.find(query, in: peers).nodeID, "id-home", query)
        }
        XCTAssertEqual(try TailnetExitNodes.find("se-sto-wg-001", in: peers).country, "Sweden")
        XCTAssertThrowsError(try TailnetExitNodes.find("hom", in: peers)) { XCTAssertEqual($0 as? TailnetExitNodes.LookupError, .notFound("hom")) }
        XCTAssertThrowsError(try TailnetExitNodes.find("laptop", in: peers)) { XCTAssertEqual($0 as? TailnetExitNodes.LookupError, .notExitNode("laptop")) }
        var twin = peer("home", ip: "100.64.0.9")
        twin.dnsName = "home.other.ts.net"
        XCTAssertThrowsError(try TailnetExitNodes.find("home", in: peers + [twin])) {
            guard case .ambiguous = $0 as? TailnetExitNodes.LookupError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try TailnetExitNodes.find("home.other.ts.net", in: peers + [twin]).ips, ["100.64.0.9"])
    }

    func testGroupsAndSearchesExitNodes() {
        let all = TailnetExitNodes(peers: peers)
        XCTAssertEqual(all.devices.map(\.name), ["home"])
        XCTAssertEqual(all.countries.map(\.name), ["Albania", "Sweden"])
        XCTAssertEqual(all.countries[1].nodes.map(\.city), ["Gothenburg", "Stockholm"])
        let found = TailnetExitNodes(peers: peers, search: "swe stock")
        XCTAssertTrue(found.devices.isEmpty)
        XCTAssertEqual(found.countries.flatMap(\.nodes).map(\.name), ["se-sto-wg-001"])
        var cut = status()
        XCTAssertEqual(cut.devicesTotal, 2)
        cut.peersTotal = peers.count + 7
        XCTAssertEqual(cut.devicesTotal, 9)
    }

    // MARK: - Output

    private func status(exitNodeID: String? = nil) -> TailnetStatus {
        var status = TailnetStatus(state: "Running")
        status.selfNode = TailnetStatus.Peer(name: "pad", dnsName: "pad.tail1234.ts.net", os: "iOS", ips: ["100.64.0.7", "fd7a::7"], online: true)
        status.peers = peers
        status.peersTotal = peers.count
        status.exitNodeID = exitNodeID
        return status
    }

    func testStatusHasOneLinePerDevice() {
        let text = TailscaleCommand.statusText(status())
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines[0].split(separator: " ").map(String.init), ["100.64.0.7", "pad", "-", "iOS", "-"])
        XCTAssertTrue(lines.contains { $0.contains("home") && $0.hasSuffix("idle; offers exit node") })
        XCTAssertFalse(text.contains("se-sto-wg-001"))
        XCTAssertTrue(text.contains("exit-node list"))
        // The one in use is listed, whoever runs it.
        let using = TailscaleCommand.statusText(status(exitNodeID: "id-se-sto-wg-001"))
        XCTAssertTrue(using.split(separator: "\n").contains { $0.contains("se-sto-wg-001") && $0.hasSuffix("idle; exit node") })
    }

    func testStatusOptionsAndOwners() throws {
        var status = status()
        status.selfNode?.user = "ana@example.com"
        status.peers?[0].tags = ["tag:server"]
        let now = Date()
        status.peers?[0].lastHandshake = now.timeIntervalSince1970 - 5
        let text = TailscaleCommand.statusText(status, options: .init(activeOnly: true, header: true), now: now)
        let lines = text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        XCTAssertEqual(lines[0].first, "IP")
        XCTAssertEqual(lines[1][2], "ana@")
        XCTAssertEqual(lines[2][2], "tagged-devices")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(TailscaleCommand.statusText(status, options: .init(showsPeers: false)).split(separator: "\n").count, 1)
        let json = TailscaleCommand.statusJSON(status, options: .init(activeOnly: true), now: now)
        let decoded = try JSONDecoder().decode(TailnetStatus.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.peers?.count, 1)
        XCTAssertEqual(decoded.selfNode, status.selfNode)
    }

    func testJSONCannotDriveTheTerminal() throws {
        let hostile = "a\u{9B}31m\u{202E}\u{1B}]0;x\u{07}\u{E0001}é"
        let text = TailscaleCommand.jsonText(try JSONSerialization.data(withJSONObject: ["name": hostile]))
        XCTAssertFalse(text.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) && $0 != "\n" })
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(text.utf8)), ["name": hostile])
    }

    func testQueryReplies() throws {
        XCTAssertThrowsError(try TailnetQuery.decode(TailnetQuery.Ping.self, from: Data(#"{"error":"no matching peer"}"#.utf8))) {
            XCTAssertEqual($0 as? TailnetQuery.Failure, TailnetQuery.Failure(message: "no matching peer"))
        }
        XCTAssertThrowsError(try TailnetQuery.decode(TailnetQuery.Netcheck.self, from: Data()))
        let ping = try TailnetQuery.decode(TailnetQuery.Ping.self, from: Data(#"{"nodeName":"home","nodeIP":"100.64.0.2","latencyMs":12.4,"derp":"nyc"}"#.utf8))
        XCTAssertEqual(TailscaleCommand.pingText(ping, kind: .disco), "pong from home (100.64.0.2) via DERP(nyc) in 12ms\n")
        let who = try TailnetQuery.decode(TailnetQuery.Whois.self, from: Data(
            #"{"name":"home.ts.net","id":"n1","addresses":["100.64.0.2/32"],"user":{"id":7,"loginName":"ana@example.com"},"capabilities":{"cap/x":[{"a":1}],"cap/y":null}}"#.utf8))
        let text = TailscaleCommand.whoisText(who)
        for want in ["  Name:       home.ts.net", "  Name:       ana@example.com", "  - cap/x", "  - cap/y"] {
            XCTAssertTrue(text.contains(want + "\n"), text)
        }
    }

    func testQRCodeIsHalfHeight() {
        // A 2x2 code: top left and bottom right.
        let text = TailscaleCommand.compactQRCode("██  \r\n  ██")
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 4) // 3 rows of margin on each side, 2 of code
        XCTAssertTrue(lines[1].contains("   ▄    "))
        XCTAssertTrue(lines[2].contains("    ▀   "))
        XCTAssertTrue(TailscaleCommand.compactQRCode("").isEmpty)
    }

    func testExitNodeProblems() {
        var status = status(exitNodeID: "id-home")
        status.exitNodeOnline = true
        XCTAssertNil(status.exitNodeProblem(for: "id-home"))
        XCTAssertNil(status.exitNodeProblem(for: nil))
        XCTAssertEqual(status.exitNodeProblem(for: "id-gone"), .missing)
        // An online device that withdrew its routes still counts as the exit node.
        var withdrawn = status
        withdrawn.exitNodeID = "id-laptop"
        XCTAssertEqual(withdrawn.exitNodeProblem(for: "id-laptop"), .notOffered)
        withdrawn.exitNodeOnline = nil
        XCTAssertEqual(withdrawn.exitNodeProblem(for: "id-laptop"), .offline)
        status.settingsError = "refused"
        XCTAssertEqual(status.exitNodeProblem(for: "id-home"), .notApplied)
        status.state = "NeedsLogin"
        XCTAssertNil(status.exitNodeProblem(for: "id-home"))
    }

    func testStatusCannotDriveTheTerminal() {
        var hostile = status()
        hostile.peers = [TailnetStatus.Peer(name: "evil\u{1B}]0;x\u{07}\nname", os: "a\u{9B}31m", ips: ["100.64.0.3"], online: true)]
        hostile.peersTotal = 1
        let text = TailscaleCommand.statusText(hostile)
        XCTAssertFalse(text.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" })
        XCTAssertEqual(text.split(separator: "\n").count, 2)
    }

    func testExitNodeListAndAddresses() throws {
        let text = try TailscaleCommand.exitNodeText(status(exitNodeID: "id-home"), country: nil)
        XCTAssertTrue(text.split(separator: "\n").contains { $0.contains("home.tail1234.ts.net") && $0.hasSuffix("selected") })
        XCTAssertEqual(try TailscaleCommand.exitNodeText(status(), country: "sweden").components(separatedBy: "mullvad").count, 3)
        XCTAssertThrowsError(try TailscaleCommand.exitNodeText(status(), country: "Narnia"))
        let node = try XCTUnwrap(status().selfNode)
        XCTAssertEqual(try TailscaleCommand.addressText(node, filter: .ipv6), "fd7a::7\n")
        XCTAssertEqual(try TailscaleCommand.addressText(node, filter: .first), "100.64.0.7\n")
        XCTAssertEqual(TailscaleCommand.device("LAPTOP", in: status())?.nodeID, "id-laptop")
    }
}
