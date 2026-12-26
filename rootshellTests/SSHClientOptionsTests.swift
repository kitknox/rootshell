import XCTest

final class SSHClientOptionsTests: XCTestCase {
    private func parse(_ string: String) throws -> SSHClientOptions {
        let input = SSHCommandLine.tokenize(string)
        XCTAssertFalse(input.unterminatedQuote)
        return try SSHClientOptions.parse(input.tokens.map(\.text))
    }

    func testInformationDoesNotNeedDestination() throws {
        XCTAssertEqual(try parse("ssh -V").action, .version)
        XCTAssertEqual(try parse("ssh -vV ignored").action, .version)
        XCTAssertEqual(try parse("ssh host -V").action, .version)
        XCTAssertEqual(try parse("ssh -Qprotocol-version").action, .query("protocol-version"))
        XCTAssertEqual(try parse("ssh -Q help").action, .query("help"))
        XCTAssertEqual(try parse("ssh -i -V example").connection.identity, "-V")
        XCTAssertThrowsError(try parse("ssh -Q"))
        XCTAssertThrowsError(try parse("ssh -G"))
    }

    func testDumpAndFirstValueWins() throws {
        let options = try parse(#"ssh -G -o "uSeR ops" -o "Port = 2201" -Jgw alice@alias:2200 -p2222 -oHostName=host.test"#)
        XCTAssertEqual(options.action, .dump)
        let lines = options.configuration(defaultUser: "default").components(separatedBy: "\n")
        for line in ["host alias", "user ops", "hostname host.test", "port 2201", "proxyjump gw"] {
            XCTAssertTrue(lines.contains(line), line)
        }
    }

    func testOptionPassesRespectCommandBoundaryAndEscaping() throws {
        let command = try parse(#"ssh -nT host -vp2222 -o 'User bob' 'echo "$HOME"' -V -- -p23"#)
        XCTAssertEqual(command.command, #"echo "$HOME" -V -- -p23"#)
        XCTAssertEqual(command.connection.port, 2222)
        XCTAssertEqual(command.connection.user, "bob")
        XCTAssertEqual(command.nullStdin, true)
        XCTAssertEqual(command.tty, "no")
        XCTAssertEqual(try parse("ssh host -- -v -p22").command, "-v -p22")
        XCTAssertEqual(try parse("ssh -- -host -p22").command, "-p22")
        XCTAssertEqual(try parse(#"ssh -i my\ key host "echo \"x\"""#).connection.identity, "my key")
        XCTAssertTrue(SSHCommandLine.tokenize("ssh 'host").unterminatedQuote)
    }

    func testForwardsAndAgentPrecedence() throws {
        let options = try parse("ssh -AA -a -ND1080 -o 'LocalForward 9000 db:5432' -R2222:localhost:22 host")
        XCTAssertEqual(options.forwardAgent, false)
        XCTAssertFalse(options.autoApprove)
        XCTAssertTrue(options.noSession)
        XCTAssertEqual(options.forwards.map(\.direction), [.dynamic, .local, .remote])
        XCTAssertEqual(try parse("ssh -aA host").forwardAgent, true)
        XCTAssertFalse(try parse("ssh -vAA host").autoApprove)
        XCTAssertEqual(try parse("ssh -oForwardAgent=yes host").forwardAgent, true)
        XCTAssertEqual(try parse("ssh -o 'RemoteCommand=echo k=v' host").command, "echo k=v")
    }

    func testDuplicateListenersCannotReplaceForwardTasks() throws {
        XCTAssertThrowsError(try parse("ssh -NL8080:h:80 -D8080 host"))
        XCTAssertThrowsError(try parse("ssh -R9999:h:22 -o 'RemoteForward 9999 db:22' host"))
        XCTAssertEqual(try parse("ssh -L8080:h:80 -R8080:h:80 host").forwards.count, 2)
    }

    func testSharedConnectionOptions() throws {
        let options = try parse("ssh -Fnone -Cvvv -o 'BatchMode yes' -oStrictHostKeyChecking=yes -oStdinNull=yes host")
        XCTAssertEqual(options.verbosity, 3)
        XCTAssertEqual(options.connection.compression, true)
        XCTAssertEqual(options.connection.batchMode, true)
        XCTAssertTrue(options.connection.strictHostKeyChecking)
        XCTAssertEqual(options.nullStdin, true)
        XCTAssertTrue(try parse("ssh -oLogLevel=QUIET host").quiet)
        XCTAssertThrowsError(try parse("ssh -oStrictHostKeyChecking=no host"))
    }

    func testAddressFamilyAndBracketedForwards() throws {
        let options = try parse("ssh -46G -L[::1]:8080:[fd00::1]:80 -D[::1]:1080 host")
        XCTAssertEqual(options.connection.addressFamily, "inet6")
        XCTAssertEqual(options.forwards.map(\.specString), ["[::1]:8080:[fd00::1]:80", "[::1]:1080"])
        XCTAssertEqual(options.forwards.first?.targetHost, "fd00::1")
        XCTAssertThrowsError(try parse("ssh -L[::1:8080:host:80 host"))
    }

    func testDestinationsAndURIs() throws {
        let options = try parse("ssh ssh://me%40org@[2001:db8::22]:2200/")
        XCTAssertEqual(options.host, "2001:db8::22")
        XCTAssertEqual(options.connection.user, "me@org")
        XCTAssertEqual(options.connection.port, 2200)
        XCTAssertEqual(try parse("ssh ::1").host, "::1")
        XCTAssertNil(try parse("ssh fd00::1234").connection.port)
        for dest in ["host:0", "host:bogus", "host:22:33", "a@", "@host", "[::1]junk", "[::1]:99999", "ssh://", "ssh://host/path"] {
            XCTAssertThrowsError(try parse("ssh " + dest), dest)
        }
    }

    func testMalformedAndUnsupportedOptionsDoNotConnect() {
        for command in ["ssh -1 host", "ssh -Az host", "ssh --bogus host", "ssh -p", "ssh -o User= host",
                        "ssh -o 'Port x' host", "ssh -o BadOption=yes host", "ssh -Jgw -Jgw2 host",
                        "ssh host -D0", "ssh -N host ls", "ssh -o RemoteCommand=whoami host id"] {
            XCTAssertThrowsError(try parse(command), command)
        }
    }

    func testCopyFileSpecifications() throws {
        let v6 = try SSHCommandLine.scpOperand("ops@org@[2001:db8::1]:dir/a:b")
        XCTAssertEqual(v6.target, ProxyJumpSpec(host: "2001:db8::1", username: "ops@org"))
        XCTAssertEqual(v6.path, "dir/a:b")
        let uri = try SSHCommandLine.scpOperand("scp://me@host:2222//tmp/a%20b")
        XCTAssertEqual(uri.target, ProxyJumpSpec(host: "host", port: 2222, username: "me"))
        XCTAssertEqual(uri.path, "/tmp/a b")
        XCTAssertEqual(try SSHCommandLine.scpOperand("scp://host/relative").path, "relative")
        XCTAssertEqual(try SSHCommandLine.scpOperand("h:").path, ".")
        for path in ["./host:file", "/tmp/a:b", "dir/name:part", ":local"] {
            XCTAssertNil(try SSHCommandLine.scpOperand(path).target, path)
        }
        for path in ["scp://host:0/path", "scp://host/%XX", "scp://host/%00", "user@[::1:path"] {
            XCTAssertThrowsError(try SSHCommandLine.scpOperand(path), path)
        }
    }
}
