import XCTest

@MainActor
final class QuickConnectTests: XCTestCase {
    func testPasteSSHCommandWithJumpHost() throws {
        let parsed = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -p 2222 -J ops@bastion deploy@app.example"))
        XCTAssertEqual(parsed.destination, ProxyJumpSpec(host: "app.example", port: 2222, username: "deploy"))
        XCTAssertEqual(parsed.hops, [ProxyJumpSpec(host: "bastion", port: nil, username: "ops")])
        XCTAssertFalse(parsed.forwardAgent)
        XCTAssertTrue(parsed.forwards.isEmpty)
    }

    func testAttachedOptionsQuotedIdentityAndJumpChain() throws {
        let command = #"ssh -Ap2200 -l deploy -i "~/.ssh/work key" -Jops@gw:2201,dev@[fd00::1]:2202 [fd00::2]"#
        let parsed = try XCTUnwrap(QuickConnectSSHCommand.parse(command))
        XCTAssertEqual(parsed.destination, ProxyJumpSpec(host: "fd00::2", port: 2200, username: "deploy"))
        XCTAssertEqual(parsed.hops, [
            ProxyJumpSpec(host: "gw", port: 2201, username: "ops"),
            ProxyJumpSpec(host: "fd00::1", port: 2202, username: "dev")
        ])
        XCTAssertEqual(parsed.identityFile, "~/.ssh/work key")
        XCTAssertTrue(parsed.forwardAgent)
    }

    func testOptionNamesAndForwards() throws {
        let command = "ssh -oPoRT=2222 -o User=ops -o ProxyJump=gw -oIdentityFile=work -L8080:app:80 -R 9000:db:90 -D1080 host"
        let parsed = try XCTUnwrap(QuickConnectSSHCommand.parse(command))
        XCTAssertEqual(parsed.destination, ProxyJumpSpec(host: "host", port: 2222, username: "ops"))
        XCTAssertEqual(parsed.hops.first?.host, "gw")
        XCTAssertEqual(parsed.identityFile, "work")
        XCTAssertEqual(parsed.forwards.map(\.direction), [.local, .remote, .dynamic])
        XCTAssertEqual(parsed.forwards.map(\.specString), ["8080:app:80", "9000:db:90", "1080"])
    }

    func testRepeatedOptionsResolveLikeOpenSSH() throws {
        let ports = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -p 2222 -p 2200 -o Port=2201 deploy@app.example"))
        XCTAssertEqual(ports.destination.port, 2222)

        let users = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -l bob -o User=carol -p 2222 ssh://alice@app.example:2200"))
        XCTAssertEqual(users.destination, ProxyJumpSpec(host: "app.example", port: 2222, username: "bob"))

        let jump = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -J ops@first -o ProxyJump=ops@second host"))
        XCTAssertEqual(jump.hops.map(\.host), ["first"])
        let direct = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -o ProxyJump=none -o ProxyJump=ops@second host"))
        XCTAssertTrue(direct.hops.isEmpty)

        XCTAssertEqual(try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -i work -o IdentityFile=work host")).identityFile, "work")
        for input in ["ssh -J ops@first -J ops@second host", "ssh -o ProxyJump=ops@first -J ops@second host",
                      "ssh -i work -i home host"] {
            XCTAssertThrowsError(try QuickConnectSSHCommand.parse(input), input)
        }
    }

    func testOtherQuickConnectSyntaxStaysWithOriginalParser() throws {
        for input in ["!work", "ssh !work", "ssh user@host via ops@jump", "user@host:2222",
                      "ssh://user@host", "vnc://desktop", "tssh user@host", "mosh user@host"] {
            XCTAssertNil(try QuickConnectSSHCommand.parse(input), input)
        }
    }

    func testRejectsBadCommandsInsteadOfTreatingOptionsAsHostnames() {
        for input in ["ssh -p", "ssh -p 0 host", "ssh -p65536 host", "ssh -J gw, host",
                      "ssh -i 'unfinished host", "ssh -o ProxyCommand=foo host", "ssh -D0 host",
                      "ssh -z host", "ssh user@", "ssh host uptime", "ssh host echo via foo", "ssh host\nssh other"] {
            XCTAssertThrowsError(try QuickConnectSSHCommand.parse(input), input)
        }
    }

    func testAttachedValuesAreNotReadAsSwitchBundles() throws {
        let parsed = try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -oUser=kit -i scratch -p2222 -lother 127.0.0.1"))
        XCTAssertFalse(parsed.forwardAgent)
        XCTAssertEqual(parsed.destination.port, 2222)
        XCTAssertEqual(parsed.destination.username, "kit")
        XCTAssertTrue(try XCTUnwrap(QuickConnectSSHCommand.parse("ssh -Ap2222 host")).forwardAgent)
        XCTAssertNil(SSHCommandLine.shortOptions("-HostKey"))
        XCTAssertEqual(SSHCommandLine.splitOptions(["ssh", "-oForwardAgent=no", "-vF", "cfg", "-Z", "host"]).tokens,
                       ["ssh", "-o", "ForwardAgent=no", "-v", "-F", "cfg", "-Z", "host"])
        XCTAssertThrowsError(try QuickConnectSSHCommand.parse("ssh -n host"))
    }

    func testShellKeepsRemoteArgumentsAndSourceRanges() throws {
        let raw = #"ssh -nTp2222 host echo "hello world" -p123"#
        let tokens = SSHCommandLine.tokenize(raw).tokens
        let result = SSHCommandLine.splitOptions(tokens.map(\.text))
        XCTAssertTrue(result.nullStdin)
        XCTAssertEqual(result.tokens, ["ssh", "-T", "-p", "2222", "host", "echo", "hello world", "-p123"])
        XCTAssertEqual(String(raw[tokens[3].range.lowerBound...]), #"echo "hello world" -p123"#)
    }

    private nonisolated struct Suggestion: QuickConnectSuggestion {
        let id = UUID()
        let displayString: String
        let completionString: String
        let sortPriority: Int
        let sourceType: SuggestionSourceType
        func matches(_ searchText: String, mode: MatchingMode) -> Bool { true }
    }

    func testSameAddressProfilesRemainSelectableButShellCompletesOnce() {
        let address = "deploy@app.example"
        let direct = Suggestion(displayString: "Direct", completionString: address, sortPriority: -1, sourceType: .profile)
        let jump = Suggestion(displayString: "Via gateway", completionString: address, sortPriority: -2, sourceType: .profile)
        let history = Suggestion(displayString: address, completionString: address, sortPriority: -3, sourceType: .history)
        let all = [history, direct, jump, jump]
        XCTAssertEqual(QuickConnectResults.ranked(all, query: address, context: .connectionLauncher, limit: 15), [jump, direct])
        XCTAssertEqual(QuickConnectResults.ranked(all, query: "", context: .connectionLauncher, limit: 2), [jump, direct])
        XCTAssertEqual(QuickConnectResults.ranked(all, query: "direct", context: .connectionLauncher, limit: 1), [direct])
        XCTAssertEqual(QuickConnectResults.ranked(all, query: address, context: .formCompletion(), limit: 15), [jump, direct])
        XCTAssertEqual(QuickConnectResults.ranked(all, query: address, context: .sshDestination, limit: 15), [jump])
    }

    func testTabOnlyAllowsScreenSharingWhenExplicitlyHighlighted() {
        let desktop = UUID()
        let tab = QuickConnectResults.Context.formCompletion()
        XCTAssertFalse(tab.allowsProfile(id: desktop, isSSHBased: false))
        XCTAssertTrue(tab.allowsProfile(id: UUID(), isSSHBased: true))
        let selected = QuickConnectResults.Context.formCompletion(highlightedProfileID: desktop)
        XCTAssertTrue(selected.allowsProfile(id: desktop, isSSHBased: false))
        XCTAssertFalse(selected.allowsProfile(id: UUID(), isSSHBased: false))
        XCTAssertTrue(QuickConnectResults.Context.connectionLauncher.allowsProfile(id: desktop, isSSHBased: false))
    }

    func testKeyboardWrapsAndToleratesProfileRemoval() {
        let first = UUID(), last = UUID()
        let ids = [first, last]
        XCTAssertEqual(QuickConnectResults.moving(nil, by: 1, in: ids), first)
        XCTAssertEqual(QuickConnectResults.moving(nil, by: -1, in: ids), last)
        XCTAssertEqual(QuickConnectResults.moving(last, by: 1, in: ids), first)
        XCTAssertEqual(QuickConnectResults.moving(first, by: -1, in: ids), last)
        XCTAssertEqual(QuickConnectResults.moving(first, by: 1, in: [last]), last)
        XCTAssertNil(QuickConnectResults.moving(last, by: -1, in: []))
    }
}
