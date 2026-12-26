#if !targetEnvironment(macCatalyst) && !CHINA_BUILD

import Foundation
import os

/// On-device integration tests. Exercise the actual Swift shell and C
/// commands, replacing only the network transport. No hosts are contacted.
nonisolated enum LocalShellProcessConformance {
    struct Result: Sendable {
        var output = Data()
        var error = Data()
        var status: Int32 = -1
        var text: String { String(decoding: output, as: UTF8.self) }
    }

    static func run(emit: @Sendable (String) -> Void) async throws -> Bool {
        let fm = FileManager.default
        let root = URL.documentsDirectory.appending(path: "process-test-\(UUID())")
        let subdir = root.appending(path: "quoted ' folder")
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let process = LocalShellProcess(workspace: root.path) { config, command, io in
            guard config.host == "shell.invalid", config.username == "tester", config.port == 2222 else {
                throw ShellError.ioError("unexpected SSH destination")
            }
            if command == "input-check" || command == "echo -n" {
                let text = io.stdin == nil ? "EOF\n" : "stdin\n"
                await io.deliver(Data(text.utf8), to: io.stdout)
                return 0
            }
            if command == "trust-test" {
                throw HeadlessSSHExecutor.ExecError.hostKeyUntrusted(host: config.host, port: config.port)
            }
            if command == "large-output" {
                let block = Data(repeating: 65, count: 65_536)
                for _ in 0..<(ShellCommandCapture.byteLimit / block.count + 8) {
                    if io.isCancelled() {
                        stopped.withLock { $0 = true }
                        return 141
                    }
                    await io.deliver(block, to: io.stdout)
                }
                return 0
            }
            await io.deliver(Data((command + "\n").utf8), to: io.stdout)
            await io.deliver(Data("remote stderr\n".utf8), to: io.stderr)
            return 17
        }
        @Sendable func run(_ source: String, cwd: String? = nil, stdin: Data? = nil, argv: [String]? = nil) async throws -> Result {
            let result = OSAllocatedUnfairLock(initialState: Result())
            let status = try await process.run(
                argv: argv ?? ["bash", "-lc", source], cwd: cwd, stdin: stdin,
                stdout: { chunk in result.withLock { $0.output.append(chunk) } },
                stderr: { chunk in result.withLock { $0.error.append(chunk) } }
            )
            return result.withLock { $0.status = status; return $0 }
        }

        var failedChecks: [String] = []
        var checks = 0
        func check(_ name: String, _ passed: Bool) {
            checks += 1
            if !passed {
                failedChecks.append(name)
            }
            emit("  [\(passed ? "ok" : "FAIL")] \(name)\n")
        }

        let compound = try await run(#"f() { for x in a b; do printf "%s\n" "$x"; done; }; v=$(f | grep b); test "$v" = b && echo "$v"; echo err >&2; exit 9"#)
        check("functions, substitution, pipeline, status", compound.status == 9 && compound.text == "b\n" && compound.error == Data("err\n".utf8))
        let literal = "a ' b; echo wrong | $HOME *"
        let raw = try await run("", argv: ["printf", "<%s>", literal, ""])
        check("literal argv", raw.text == "<\(literal)><>")
        let octal = try await run(#"printf '\342\234\273\n'; echo -e '\0342\0234\0273'; printf '%b\n' '\0342\0234\0273'"#)
        check("octal escapes build UTF-8", octal.text == "✻\n✻\n✻\n")
        let rawByte = try await run(#"printf '\377\0' | cat"#)
        check("raw escape bytes through pipe", rawByte.output == Data([0xFF, 0x00]))
        let params = try await run("", argv: ["/bin/sh", "-c", #"echo "$0:$1""#, "name", "a b"])
        check("shell arguments", params.text == "name:a b\n")
        let data = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0) })
        let binary = try await run("cat | cat", stdin: data)
        check("binary stdin over pipe capacity", binary.status == 0 && binary.output == data)
        let read = try await run("read value; echo \"$value\"; cat", stdin: Data("first\nsecond\n".utf8))
        check("read followed by cat", read.text == "first\nsecond\n")
        let eval = try await run("printf 'a\\nb\\n' > input; eval 'read first; cat | cat' < input > output; cat output")
        check("redirected eval and pipeline", eval.status == 0 && eval.text == "b\n")
        let here = try await run("x=one; cat <<EOF\n$x\nEOF\n")
        check("heredoc", here.text == "one\n")
        let git = try await run("git version")
        check("Swift git bridge", git.status == 0 && git.text.contains("libgit2"))
        // Exercise the binary frameworks, which can accidentally bind libc's
        // process environment even when the shell itself sees each export.
        try Data("LOWER\n".utf8).write(to: root.appending(path: "fixture"))
        try Data("--ignore-case\n".utf8).write(to: root.appending(path: "rg.conf"))
        let jq = try await run(#"LOCAL_TEST=pane jq -Mnr '[env.LOCAL_TEST, $ENV.LOCAL_TEST] | join(":")'"#)
        check("jq runtime and compile-time environment", jq.status == 0 && jq.text == "pane:pane\n")
        let curl = try await run(#"CURL_TEST_PATH="$PWD/fixture" curl -q -sS --variable %CURL_TEST_PATH --expand-url 'file://{{CURL_TEST_PATH}}'"#)
        check("curl session variable expansion", curl.status == 0 && curl.text == "LOWER\n")
        let rg = try await run(#"RIPGREP_CONFIG_PATH="$PWD/rg.conf" rg --color never lower fixture"#)
        check("ripgrep session configuration", rg.status == 0 && rg.text == "LOWER\n")
        let xz = try await run("xz -c fixture > fixture.xz && XZ_OPT=--decompress xz -c fixture.xz")
        check("xz session options", xz.status == 0 && xz.text == "LOWER\n")
        let tar = try await run("tar -cJf fixture.txz fixture && TAPE=fixture.txz tar -xO fixture")
        check("tar session archive and xz filter", tar.status == 0 && tar.text == "LOWER\n")
        async let a = run("echo child > marker; cat marker", cwd: subdir.lastPathComponent)
        async let b = run("echo parent > marker", cwd: root.path)
        let pair = try await (a, b)
        check("parallel relative and absolute cwd", pair.0.text == "child\n" && pair.1.status == 0)
        let missing = try await run("echo wrong", cwd: "missing")
        check("no cwd fallback", missing.status != 0 && missing.output.isEmpty && !missing.error.isEmpty)
        _ = try await run(#"cd "quoted ' folder"; export LOCAL_TEST=changed"#)
        let fresh = try await run(#"echo "clean$LOCAL_TEST"; cat marker"#)
        check("cwd and environment isolation", fresh.text == "clean\nparent\n")
        let ssh = "ssh -T -o PreferredAuthentications=none -p 2222 tester@shell.invalid"
        // Use the terminal interpreter and the actual embedded-session completion
        // path. The normal process mock exercises a separate headless SSH path.
        let terminal = await LocalShellSession(pty: TerminalPTY())
        let status = await MainActor.run {
            terminal.handleSSHSessionEnd(status: 17)
            return terminal.scriptCommandExitCode
        }
        check("interactive SSH preserves exact $?", terminal.sharedShellEnvironment.getLastExitCode() == 17)
        let conditional = ShellInterpreter(
            environment: terminal.sharedShellEnvironment, cancellationToken: CancellationToken(),
            executeExternal: { _ in status ?? 0 }, stdoutIsTerminal: true,
            writeOutput: { _ in }, readLine: { _, _ in nil }
        )
        let ast = try ShellParser(tokenizer: ShellTokenizer(source: "\(ssh) false && echo wrong")).parse()
        let exit = try conditional.execute(ast)
        check("embedded SSH failure short-circuits &&", exit == 17)
        let input = CitadelSSHSession.nonPTYInput(Data("a\rb\r\nc\n\u{4}".utf8))
        check("non-PTY Enter and EOF", input.bytes == Data("a\nb\nc\n".utf8) && input.eof)
        let interrupts = await MainActor.run {
            ["-T", "-N", "-n"].allSatisfy { flag in
                var argv = ["ssh", flag, "-oPreferredAuthentications=none", "shell.invalid"]
                if flag == "-n" { argv.append("id") }
                guard case .success(let config) = SSHCommandParser.parse(argv: argv) else { return false }
                let session = CitadelSSHSession(pty: TerminalPTY(), config: config)
                session.sendResponseInput(Data([13, 3]), receiptSentBefore: nil)
                return session.remoteExitStatus == 130
            }
        }
        check("coalesced Enter and Ctrl-C interrupt -T, -N and -n", interrupts)
        let finishLookup = DispatchSemaphore(value: 0)
        let clock = ContinuousClock()
        let start = clock.now
        let timedOut = await NetworkAddressUtils.resolveWithDeadline(.milliseconds(20)) {
            _ = finishLookup.wait(timeout: .now() + 3)
            return "late"
        }
        finishLookup.signal()
        check("DNS deadline returns before blocking lookup finishes", timedOut == nil && start.duration(to: clock.now) < .seconds(2))
        let resolved = await NetworkAddressUtils.resolveWithDeadline(.seconds(2)) { "::1" }
        check("DNS result before deadline", resolved == "::1")
        let missingStatus = await MainActor.run {
            terminal.handleSSHSessionEnd(status: nil)
            return terminal.scriptCommandExitCode
        }
        check("SSH disconnect without status fails", missingStatus == 255)
        // dispatchClient is blocking and deliberately refuses to run on the
        // main thread. Use the same queue and filesystem context as a real tab.
        let queue = await MainActor.run {
            IOSSystemCommand.configureNoninteractiveSession(terminal.sessionID, workingDirectory: root.path)
            ios_releaseCurrentSession()
            return terminal.commandQueue
        }
        let target = root.appending(path: "query")
        let (queryStatus, versionText, protocolText): (Int32, String, String) = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let key = IOSSystemSessionKey.key(for: terminal.sessionID)
                ios_switchSession(key)
                defer {
                    ios_closeSession(key)
                    IOSSystemSessionKey.release(terminal.sessionID)
                }
                continuation.resume(with: Swift.Result {
                    let script = "f() { ssh -Q protocol-version; }; f > '\(target.path)'"
                    let code = try conditional.execute(ShellParser(tokenizer: ShellTokenizer(source: script)).parse())
                    let routing = terminal.makeTerminalInterpreter(environment: terminal.sharedShellEnvironment)
                    return (code, try routing.executeCommandSubstitution("ssh -V"),
                            try routing.executeCommandSubstitution("ssh -Qprotocol-version"))
                })
            }
        }
        check("SSH inherits function redirection", queryStatus == 0 && (try? Data(contentsOf: target)) == Data("2\n".utf8))
        check("interactive substitution excludes SSH stderr", versionText.isEmpty && protocolText == "2")
        let source = try PipelinedTransfer.LocalFile.openForReading(root.appending(path: "marker").path)
        let destination = try PipelinedTransfer.LocalFile.openForWriting(root.appending(path: "short-copy").path)
        var truncated = false
        do {
            try await PipelinedTransfer.copy(
                from: source, to: destination, size: PipelinedTransfer.pipelineThreshold,
                options: .init(bytesPerSecond: 1024 * 1024)
            ) { _ in }
        } catch is PipelinedTransfer.TruncatedSourceError {
            truncated = true
        }
        try await source.close()
        try await destination.close()
        check("throttled SCP detects early EOF", truncated)
        let remote = try await run(#"\#(ssh) 'echo "$HOME" && id' > remote; echo $?; cat remote"#)
        check("SSH quoting, streams and status", remote.text == "17\necho \"$HOME\" && id\n" && remote.error == Data("remote stderr\n".utf8))
        let trust = try await run("\(ssh) trust-test", cwd: ".")
        check("actionable host-key error", trust.status == 255 && trust.error.contains(Data("shell.invalid".utf8)))
        let captured = try await run(#"x=$(\#(ssh) id); echo "$?:$x""#)
        check("substitution exit status", captured.text == "17:id\n")
        let nested = try await run(#"echo "[$(\#(ssh) echo ok 2>/dev/null | cat)]""#)
        check("SSH substitution and pipeline", nested.text == "[echo ok]\n" && nested.error.isEmpty)
        let invalid = try await run("ssh tester@shell.invalid")
        check("no interactive SSH", invalid.status == 255 && !invalid.error.isEmpty)
        let redirected = try await run("echo 'echo script' > job.sh; sh job.sh")
        check("script files", redirected.status == 0 && redirected.text == "script\n")
        let scoped = try await run("cat < /etc/hosts")
        check("redirection respects local roots", scoped.status != 0 && scoped.output.isEmpty)
        let missingTool = try await run("missing_command_xyz")
        check("unknown command", missingTool.status == 127 && !missingTool.error.isEmpty)
        let strict = try await run("set -euo pipefail; false | cat; echo wrong")
        check("strict shell flags", strict.status == 1 && strict.output.isEmpty)
        let discovery = try await run("command -v ssh scp cat printf; which ping6")
        check("tool discovery", discovery.text == "ssh\nscp\ncat\nprintf\nping6\n")
        for name in ["ssh", "scp"] {
            let version = try await run("\(name) -V")
            check("\(name) version on stderr", version.status == 0 && version.output.isEmpty &&
                  version.error == Data("rootshell \(TerminalIdentity.version)\n".utf8))
        }
        let query = try await run("ssh -Qprotocol-version")
        check("SSH protocol query", query.status == 0 && query.text == "2\n" && query.error.isEmpty)
        let badQuery = try await run("ssh -Q bogus")
        check("SSH unsupported query", badQuery.status == 255 && badQuery.output.isEmpty)
        let dump = try await run("ssh -G ssh://tester@shell.invalid:2222")
        check("SSH dump without authentication", dump.status == 0 && dump.text.contains("port 2222\n"))
        let afterHost = try await run("ssh tester@shell.invalid -p2222 -o 'PreferredAuthentications none' -- echo -V")
        check("SSH second option pass", afterHost.status == 17 && afterHost.text == "echo -V\n")
        let scp = try await run("scp local1 local2")
        check("scp argument error", scp.status != 0 && !scp.error.isEmpty)
        let option = try await run("ssh -oStrictHostKeyChecking=no tester@shell.invalid true")
        check("SSH trust required", option.status == 255 && option.error.contains(Data("strict host key".utf8)))
        let sshFlags = try await run("ssh -oBatchMode=yes -oPreferredAuthentications=none -p2222 tester@shell.invalid echo -p22")
        check("SSH options and remote argv", sshFlags.status == 17 && sshFlags.text == "echo -p22\n")
        let dry = try await run("echo 'echo wrong > touched' > syntax.sh; bash -n syntax.sh; sh -nc 'echo wrong'; test ! -e touched")
        check("noexec file and -c", dry.status == 0 && dry.output.isEmpty && !fm.fileExists(atPath: root.appending(path: "touched").path))
        let invalidSyntax = try await run("", argv: ["sh", "-n", "-c", "if true; then echo no"])
        check("noexec diagnoses syntax", invalidSyntax.status == 2 && !invalidSyntax.error.isEmpty)
        let profile = try await run("", argv: ["bash", "--noprofile", "--norc", "-c", "false; echo ok"])
        check("long shell flags", profile.status == 0 && profile.text == "ok\n")
        let pipefail = try await run("", argv: ["bash", "-o", "pipefail", "-c", "false | true"])
        check("named shell option", pipefail.status == 1)
        let unknown = try await run("", argv: ["bash", "--unknown", "-c", "echo wrong"])
        check("unsupported shell options", unknown.status != 0 && unknown.output.isEmpty)
        let child = try await run(#"LOCAL=private; export PUBLIC=visible; f() { echo wrong; }; trap 'echo cleanup' EXIT; set -eu; sh -c 'false; echo "$PUBLIC:$LOCAL"; command -v f || echo fresh'; echo running"#)
        check("fresh child environment and traps", child.text == "visible:\nfresh\nrunning\ncleanup\n" && child.status == 0)
        let cd = try await run(#"sh -c 'cd "$1" && cat marker' sh "quoted ' folder"; cat marker"#)
        check("nested cd and parent restoration", cd.text == "child\nparent\n" && cd.status == 0)
        let pipedChild = try await run(#"echo ignored | sh -c 'cd "$1" && cat marker' sh "quoted ' folder""#)
        check("child cd with builtin pipeline peer", pipedChild.text == "child\n" && pipedChild.status == 0)
        let nativeChild = try await run("cat | sh -c 'cat'", stdin: data)
        check("child native pipeline over capacity", nativeChild.output == data && nativeChild.status == 0)
        let command = try await run(#"printf() { echo wrong; }; command printf '%s\n' right; command cd "quoted ' folder"; command test "$PWD" = "$(pwd)" && cat marker"#)
        check("command dispatches builtins", command.status == 0 && command.text == "right\nchild\n")
        let assignment = try await run("", argv: ["A=b", "echo", "wrong"])
        let shellPath = try await run("", argv: ["A=/bin/sh", "-c", "echo wrong"])
        check("assignment ending in shell path", shellPath.status == 127 && shellPath.output.isEmpty)
        let expanded = try await run(#"cmd='A=b'; "$cmd" echo wrong"#)
        check("literal assignment executable", assignment.status == 127 && expanded.status == 127 && assignment.output.isEmpty && expanded.output.isEmpty)
        let unread = try await run("ls > /dev/null; cat", stdin: data)
        check("external leaves unread stdin", unread.output == data && unread.status == 0)
        let lines = Data("a\nb\nc\n".utf8)
        let loop = try await run(#"cat | while read f; do ls > /dev/null; echo "$f"; done"#, stdin: lines)
        check("read loop with external", loop.output == lines)
        let sub = try await run(#"x=$(read l; echo "$l"); read y; echo "$x$y"; cat"#, stdin: lines)
        check("shared substitution stdin", sub.text == "ab\nc\n")
        let aliases = try await run("set -e; echo one >/dev/stderr; echo two >/dev/fd/2; echo three >/dev/stdout; echo four >/dev/fd/1")
        check("descriptor aliases", aliases.text == "three\nfour\n" && aliases.error == Data("one\ntwo\n".utf8))
        let merged = try await run(#"f() { echo left >&2 | echo right; }; x=$(f 2>&1); echo "$x""#)
        check("merged concurrent capture", ["left\nright\n", "right\nleft\n"].contains(merged.text))
        let lateError = try await run(#"f() { { sleep 0.05; echo late >&2; } | echo first; }; x=$(f 2>&1); echo "$x""#)
        check("pipe closure preserves redirected stderr", lateError.text == "first\nlate\n")
        let bundled = try await run("ssh -Tq -oPreferredAuthentications=none -p2222 -- tester@shell.invalid echo -T")
        check("SSH flags and delimiter", bundled.status == 17 && bundled.text == "echo -T\n")
        let dashHost = await MainActor.run {
            if case .success(let config) = SSHCommandParser.parse(argv: [
                "ssh", "-oPreferredAuthentications=none", "--", "-shell.invalid", "echo", "-T"
            ], headless: true) {
                return config.host == "-shell.invalid" && config.remoteCommand == "echo -T"
            }
            return false
        }
        check("SSH delimiter ends option parsing", dashHost)
        let bare = try await run("ssh")
        check("SSH usage", bare.status == 255 && bare.error.starts(with: Data("usage: ssh".utf8)) && !bare.error.suffix(2).elementsEqual([10, 10]))
        let scpParsed = await MainActor.run {
            if case .success(let command, _) = SCPCommandParser.parse(argv: [
                "scp", "-rpP2222", "-ikey", "-Jjump.invalid", "-oPreferredAuthentications=none",
                "--", "-file", "tester@shell.invalid:output"
            ]) {
                return command.port == 2222 && command.identityFile == "key" && command.jumpHost == "jump.invalid"
                    && command.recursive && command.preserveTimestamps && command.sources == [.local(path: "-file")]
            }
            return false
        }
        check("SCP attached options and delimiter", scpParsed)
        let scpURI = await MainActor.run {
            guard case .success(let copy, let config) = SCPCommandParser.parse(argv: [
                "scp", "-Bqs", "-o", "user ops", "-opreferredAuthentications=none",
                "-l1024", "-Xbuffer=32K", "-X", "nrequests=4",
                "scp://[::1]:2222//tmp/a%20b", "-V"
            ]), case .error = SCPCommandParser.parse(argv: ["scp", "h:a", "other:b", "."]) else { return false }
            return copy.destination == .local(path: "-V") && copy.sources.first?.path == "/tmp/a b"
                && config.host == "::1" && config.username == "ops" && config.port == 2222
                && config.shellOptions.batch && copy.quiet && copy.transferOptions.requests == 4
                && copy.transferOptions.bufferSize == 32768 && copy.transferOptions.bytesPerSecond == 131072
        }
        check("SCP URI, batch mode and operand boundary", scpURI)
        let headlessBatch = await MainActor.run {
            let auth = "-oPreferredAuthentications=none"
            guard case .success(let ssh) = SSHCommandParser.parse(argv: ["ssh", auth, "host", "id"], headless: true),
                  case .success(_, let scp) = SCPCommandParser.parse(argv: ["scp", auth, "file", "host:"], headless: true),
                  case .error = SSHCommandParser.parse(argv: ["ssh", "-oBatchMode=no", "host", "id"], headless: true),
                  case .error = MoshCommandParser.parse(command: "mosh -oBatchMode=yes \(auth) host"),
                  case .error = TrzszCommandParser.parse(command: "tssh -o 'BatchMode yes' \(auth) host")
            else { return false }
            return ssh.shellOptions.batch && scp.shellOptions.batch
        }
        check("headless SSH and SCP require batch mode, unsupported bootstraps reject it", headlessBatch)
        let gatedIdentities = await MainActor.run {
            var key = SSHKey(name: "shelltest", keyType: .ed25519, fingerprint: "test")
            let manager = SSHKeyManager.shared
            guard !manager.mayRequireInteraction(key) else { return false }
            key.authRequirement = .perUse
            guard manager.mayRequireInteraction(key) else { return false }
            key.authRequirement = .none
            key.keyType = .appleFIDO2
            return manager.mayRequireInteraction(key)
        }
        check("batch mode excludes protected and hardware keys", gatedIdentities)
        let batchFallback = await MainActor.run {
            let password = SSHSavedPassword(host: "shell.invalid", username: "tester", authRequirement: .perUse)
            let keys = [UUID(), UUID()]
            let batch = SSHCommandParser.defaultAuthentication(saved: password, batch: true, keys: keys)
            let interactive = SSHCommandParser.defaultAuthentication(saved: password, batch: false, keys: keys)
            return batch?.method.keyID == keys[0] && batch?.fallbacks == [keys[1]]
                && interactive?.method.isSavedPassword == true
                && SSHCommandParser.defaultAuthentication(saved: password, batch: true, keys: []) == nil
        }
        check("batch skips protected passwords before selecting default keys", batchFallback)
        let scpPaths = await MainActor.run {
            SCPTransfer.expandLocalPath("a.log", relativeTo: "/w/d") == "/w/d/a.log"
                && SCPTransfer.expandLocalPath("/x/a.log", relativeTo: "/w/d") == "/x/a.log"
                && SCPTransfer.expandLocalPath("new/", relativeTo: "/w/d") == "/w/d/new/"
        }
        check("SCP paths use the shell directory", scpPaths)
        let crocPaths = await MainActor.run {
            func folder(_ command: String) -> String? {
                guard case .receive(let options) = CrocCommandParser.parse(command: command, workingDirectory: "/w/d")
                else { return nil }
                return options.outputFolder
            }
            guard case .send(let options, let paths) = CrocCommandParser.parse(
                command: "croc send a.log /x/b.log", workingDirectory: "/w/d") else { return false }
            return paths == ["/w/d/a.log", "/x/b.log"] && options.workingDirectory == "/w/d"
                && folder("croc 1-a-b-c") == "/w/d" && folder("croc --out in 1-a-b-c") == "/w/d/in"
        }
        check("croc paths use the shell directory", crocPaths)
        let homeRouting = await MainActor.run {
            ["scp ~/a h:", "scp h:a ~", "imgcat ~/a.png", "croc send ~/a", "git -C ~/r commit"]
                .allSatisfy(LocalShellSession.commandHasShellExpansion)
                && !["ssh h ls ~/a", "scp '~/a' h:", "scp \"~/a\" h:", "scp a h:~/b", "ls ~/a"]
                .contains(where: LocalShellSession.commandHasShellExpansion)
        }
        check("home expands for native commands with local paths", homeRouting)
        let destinations = await MainActor.run {
            do {
                try SCPTransfer.requireDirectory(sourceCount: 1, isDirectory: false)
                try SCPTransfer.requireDirectory(sourceCount: 2, isDirectory: true)
            } catch { return false }
            do {
                try SCPTransfer.requireDirectory(sourceCount: 2, isDirectory: false)
                return false
            } catch SCPError.invalidPath { return true }
            catch { return false }
        }
        check("multiple SCP sources require a directory", destinations)
        let link = root.appending(path: "dangling")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "missing-target"))
        let refused = try await run("scp -oPreferredAuthentications=none tester@shell.invalid:source dangling")
        check("SCP refuses destination link", refused.status != 0 && refused.error.contains(Data("symbolic link".utf8)))

        let inner = subdir.appending(path: "deep")
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("inner\n".utf8).write(to: inner.appending(path: "marker"))
        let restored = try await run(#"cd "quoted ' folder"; x=$(cd deep; cat marker); echo "$x"; cat marker; (cd deep; cat marker); cat marker"#)
        check("native cwd after substitution and group", restored.text == "inner\nchild\ninner\nchild\n")
        let inherited = try await run(#"before=$HOME; x=$(export HOME=/tmp; echo "$HOME"); test "$before" = "$HOME" && test "$before" = "$(printenv HOME)" && echo "$x:restored""#)
        check("substitution preserves inherited HOME", inherited.status == 0 && inherited.text == "/tmp:restored\n")
        let scopedExports = try await run(#"before=$HOME; (export HOME=outer; (unset HOME; export HOME=inner); echo "$HOME"; unset HOME; exit 7); echo $?; test "$before" = "$HOME" && echo restored"#)
        check("nested exports and exit", scopedExports.text == "outer\n7\nrestored\n")
        let unset = try await run(#"p=$PATH; (unset PATH; export NEW_IN_GROUP=one; export NEW_IN_GROUP=two); test "$PATH" = "$p" && echo "after:$NEW_IN_GROUP""#)
        check("unset restores inherited values and absent names", unset.text == "after:\n")
        let oversized = try await run("x=$(\(ssh) large-output); echo wrong")
        check("bounded substitution stops producer", stopped.withLock { $0 } && oversized.status != 0
              && oversized.output.isEmpty && oversized.error.contains(Data("command substitution exceeded".utf8)))
        let longLine = String(repeating: "abc", count: 10_000)
        let afterNative = try await run("ls >/dev/null; read line; echo \"$line\"; cat",
                                        stdin: Data((longLine + "\nremaining\n").utf8))
        check("long line with native readers", afterNative.text == longLine + "\nremaining\n")
        for quote in ["'", "\""] {
            let malformed = try await run("", argv: ["bash", "-n", "-c", "echo \(quote)unfinished"])
            check("noexec rejects unmatched \(quote)", malformed.status == 2 && !malformed.error.isEmpty)
        }
        let quoted = try await run("", argv: ["sh", "-n", "-c", #"echo "a \" b" 'c " d'"#])
        check("noexec accepts escaped quotes", quoted.status == 0)
        for script in ["", "   # comment\n", #"echo '$(echo |)' "#, #"echo "$(echo "a b")""#,
                       "cat <<'END'\n$(echo |)\nEND\n"] {
            let valid = try await run("", argv: ["sh", "-n", "-c", script])
            check("noexec accepts valid input", valid.status == 0 && valid.output.isEmpty)
        }
        for script in ["x=$(echo |)", #"echo "$(if true; then)""#, "echo `echo &&`", "echo $(echo $(echo |))",
                       "echo > $(echo |)", "cat <<END\n$(echo |)\nEND\n", "[[ $(echo |) ]]"] {
            let invalid = try await run("", argv: ["sh", "-n", "-c", script])
            check("noexec rejects \(script)", invalid.status == 2 && !invalid.error.isEmpty)
        }
        let nestedSyntax = try await run("", argv: ["sh", "-n", "-c", "echo $(echo bad > check-marker)"])
        check("validation never runs substitutions", nestedSyntax.status == 0 && !fm.fileExists(atPath: root.appending(path: "check-marker").path))
        let flagsOnly = try ["-i", "--login", "-s", "-v", "-l", "-iv"].allSatisfy {
            try ShellInvocation(["sh", $0], forTerminal: true) == nil
        }
        check("terminal flags without a script", flagsOnly)
        let diagnosticOnMain = OSAllocatedUnfairLock(initialState: false)
        for argv in [["ssh", "--help"], ["ssh"], ["scp", "--help"], ["scp", "local1", "local2"]] {
            let observe: @Sendable (Data) -> Void = { _ in
                if Thread.isMainThread { diagnosticOnMain.withLock { $0 = true } }
            }
            _ = try await process.run(argv: argv, stdout: observe, stderr: observe)
        }
        check("SSH and SCP diagnostics off main", !diagnosticOnMain.withLock { $0 })
        let outside = URL.temporaryDirectory.appending(path: "scp-test-\(UUID())")
        defer { try? fm.removeItem(at: outside) }
        try Data("outside".utf8).write(to: outside)
        try fm.createSymbolicLink(at: inner.appending(path: "link"), withDestinationURL: outside)
        let blocked = await MainActor.run {
            let sessionID = UUID()
            IOSSystemCommand.configureNoninteractiveSession(sessionID, workingDirectory: root.path)
            defer {
                ios_closeSession(IOSSystemSessionKey.key(for: sessionID))
                IOSSystemSessionKey.release(sessionID)
            }
            do {
                _ = try SCPTransfer.enumerateLocalDirectory(subdir.path) { path in
                    try LocalShellProcess.validateSCPPath(path, sessionID: sessionID, download: false)
                }
                return false
            } catch ShellError.ioError { return true }
            catch { return false }
        }
        check("recursive SCP checks member roots", blocked)
        func boundedPipeline(_ script: String) async throws -> Result? {
            try await withThrowingTaskGroup(of: Result?.self) { group in
                group.addTask { try await run(script) }
                group.addTask {
                    try await Task.sleep(for: .seconds(5))
                    return nil
                }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
        }
        let short = try await boundedPipeline("sh -c 'while true; do echo x; done | cat' | head -n 1")
        check("nested pipeline stops on early close", short?.text == "x\n" && short?.status == 0)
        // Let head own the session root before tail starts. No second write
        // will wake tail after head consumes the only line in marker.
        let follow = try await boundedPipeline("sh -c 'sleep 0.2; tail -f marker' | head -n 1; cat marker")
        check("native follow stops after reader exits", follow?.text == "parent\nparent\n" && follow?.status == 0)

        let sideEffect = try await run("(sleep 0.1; touch executed) | true; test -f executed")
        check("silent producer still runs", sideEffect.status == 0)
        let payload = Data(repeating: 0x61, count: 2 * 1024 * 1024)
        try payload.write(to: root.appending(path: "largefile"))
        let copy = try await boundedPipeline("tail -f marker | head -n 1 | cat - largefile > copy")
        let copied = try? Data(contentsOf: root.appending(path: "copy"))
        check("stopping tail preserves sibling copy", copy?.status == 0 && copied == Data("parent\n".utf8) + payload)
        let chained = try await boundedPipeline("(tail -f marker | head -n 1) | cat")
        check("stopped producer releases enclosing pipe", chained?.text == "parent\n" && chained?.status == 0)

        for flag in ["-n", "-nT", "-Tqn"] {
            let hosts = try await run("while read h; do ssh \(flag) -oPreferredAuthentications=none -p2222 \"$h\" input-check; done",
                                      stdin: Data("tester@shell.invalid\ntester@shell.invalid\n".utf8))
            check("ssh \(flag) preserves loop input", hosts.status == 0 && hosts.text == "EOF\nEOF\n")
        }
        let attached = try await run("ssh -nTp2222 -oPreferredAuthentications=none tester@shell.invalid input-check", stdin: data)
        check("SSH null stdin with attached port", attached.text == "EOF\n")
        let remoteFlag = try await run("\(ssh) echo -n", stdin: data)
        check("remote -n is not a local flag", remoteFlag.text == "stdin\n")
        let rejectedInput = ShellInput(lines)
        do {
            try await rejectedInput.forward { _ in throw CancellationError() }
        } catch is CancellationError {}
        check("rejected SSH write preserves bytes", rejectedInput.readChunk() == lines)
        let (waiting, ready) = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let once = OSAllocatedUnfairLock(initialState: true)
        let delayed = ShellInput {
            guard once.withLock({ value in defer { value = false }; return value }) else { return nil }
            ready.yield(())
            _ = resume.wait(timeout: .now() + 3)
            return Data("next\n".utf8)
        }
        let writer = Task {
            defer { ready.finish() }
            try await delayed.forward { _ in }
        }
        for await _ in waiting { writer.cancel(); break }
        do { try await writer.value } catch is CancellationError {}
        resume.signal()
        check("stopped SSH read leaves next line", delayed.readLine() == "next")
        let removed = try await run(#"unset HOME; sh -c 'echo "first:$HOME"; sh -c "echo next:$HOME"' ; (export HOME=/tmp); sh -c 'echo "last:$HOME"'"#)
        check("unset survives nested shells", removed.text == "first:\nnext:\nlast:\n")
        let reset = try await run(#"unset HOME; HOME=local; sh -c 'echo "hidden:$HOME"'; export HOME; sh -c 'echo "visible:$HOME"'"#)
        check("re-export restores child variable", reset.text == "hidden:\nvisible:local\n")
        let pipedUnset = try await run(#"unset HOME; echo input | sh -c 'echo "piped:$HOME"'"#)
        check("unset survives pipeline shell", pipedUnset.text == "piped:\n")
        for operatorText in [">", "2>", ">>", "<", ">&", "<&", "2>&", "&>", "<<", "2>>", "> ; true", "> # missing"] {
            let syntax = try await run("", argv: ["sh", "-n", "-c", "echo hello \(operatorText)"])
            check("missing redirect \(operatorText)", syntax.status == 2 && !syntax.error.isEmpty)
        }
        let validRedirect = try await run("", argv: ["sh", "-n", "-c", "echo hello > '' 2>&1"])
        check("empty quoted operand is present", validRedirect.status == 0)

        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { signal.finish() }
            return try await process.run(argv: ["sh", "-c", "echo started; sleep 15"],
                                         stdout: { _ in signal.yield(()) }, stderr: { _ in })
        }
        for await _ in started { task.cancel(); break }
        do {
            _ = try await task.value
            check("cancellation", false)
        } catch is CancellationError {
            check("cancellation", true)
        }
        for name in failedChecks { emit("FAIL: \(name)\n") }
        emit("shelltest process: \(checks - failedChecks.count) passed, \(failedChecks.count) failed\n")
        return failedChecks.isEmpty
    }
}

#endif
