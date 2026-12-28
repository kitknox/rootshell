#if !targetEnvironment(macCatalyst)

import Foundation

/// On-device conformance suite for the shell interpreter, runnable via the
/// `shelltest` command. Mirrors the `wasm test` self-test pattern.
///
/// Two tiers:
/// - **Pure** cases run against a fresh `ShellEnvironment` + `ShellInterpreter`
///   with external execution stubbed out (exit 127), so they exercise only the
///   tokenizer/parser/interpreter/builtins and are fully deterministic.
/// - **External** cases (opt-in via `shelltest external`) run with the
///   session's real ios_system hooks wired in.
///
/// Cases marked `xfail` document known bugs: they report `[xfail]` while the
/// bug exists and `[XPASS]` once fixed (at which point the marker should be
/// removed). Only unexpected failures count against the suite's exit code.
nonisolated enum ShellConformanceTest {

    // MARK: - Case model

    enum Expectation {
        /// Output must match exactly (after CRLF→LF normalization).
        case exact(String)
        /// Output must contain the substring.
        case contains(String)
        /// Output must NOT contain the substring.
        case notContains(String)
    }

    enum Tier {
        case pure
        case external
    }

    struct Case {
        let id: String
        let script: String
        var stdin: [String] = []
        var expect: Expectation
        var expectedExit: Int32? = nil
        var xfail: Bool = false
        /// Non-nil = never run (e.g. would hang until a later phase lands).
        var skip: String? = nil
        var tier: Tier = .pure
        /// Echo the rendered pipeline instead of running external commands.
        var pipelineTerminal: Bool? = nil
        /// Capture the actual command reconstructed for the native dispatcher.
        var renderExternal = false
    }

    /// Real ios_system hooks for the external tier.
    struct ExternalHooks {
        let executeExternal: @Sendable (String) -> Int32
        let captureExternal: ShellInterpreter.CaptureExternal
    }

    struct Summary {
        var passed = 0
        var failed = 0
        var xfailed = 0
        var xpassed = 0
        var skipped = 0
        var aborted = false
    }

    // MARK: - Runner

    /// Per-case watchdog: a hung case is cancelled rather than wedging the suite.
    private static let caseTimeout: TimeInterval = 10

    /// Shared session identity for all pure-tier environments.
    private static let suiteSessionID = UUID()

    /// Run the suite. `emit` receives human-readable progress lines (LF endings;
    /// the caller converts for the terminal). `isCancelled` is polled between
    /// cases and inside each case so Ctrl-C aborts the suite.
    static func run(filter: String? = nil,
                    hooks: ExternalHooks? = nil,
                    isCancelled: (@Sendable () -> Bool)? = nil,
                    emit: (String) -> Void) -> Summary {
        var summary = Summary()
        let selected = cases.filter { c in
            guard filter == nil || c.id.hasPrefix(filter!) else { return false }
            return c.tier == .pure || hooks != nil
        }
        emit("shelltest: running \(selected.count) case(s)\n")

        for c in selected {
            if isCancelled?() == true {
                summary.aborted = true
                emit("shelltest: aborted\n")
                break
            }
            if let reason = c.skip {
                summary.skipped += 1
                emit("  [skip] \(c.id) — \(reason)\n")
                continue
            }

            let (passed, detail) = runCase(c, hooks: hooks, isCancelled: isCancelled)
            switch (passed, c.xfail) {
            case (true, false):
                summary.passed += 1
                emit("  [ok]   \(c.id)\n")
            case (false, true):
                summary.xfailed += 1
                emit("  [xfail] \(c.id) — known bug\n")
            case (true, true):
                summary.xpassed += 1
                emit("  [XPASS] \(c.id) — fixed! remove the xfail marker\n")
            case (false, false):
                summary.failed += 1
                emit("  [FAIL] \(c.id) — \(detail)\n")
            }
        }

        emit("\nshelltest: \(summary.passed) passed, \(summary.failed) failed, " +
             "\(summary.xfailed) xfail, \(summary.xpassed) xpass, \(summary.skipped) skipped\n")
        return summary
    }

    private static func runCase(_ c: Case,
                                hooks: ExternalHooks?,
                                isCancelled: (@Sendable () -> Bool)?) -> (Bool, String) {
        // Parse
        let tokenizer = ShellTokenizer(source: c.script)
        let parser = ShellParser(tokenizer: tokenizer)
        let ast: ShellCommand
        do {
            ast = try parser.parse()
        } catch {
            return check(c, output: "sh: \(error.localizedDescription)\n", exit: 2)
        }

        // Fresh, process-isolated environment per case. One shared session UUID
        // for the whole suite: env *reads* fall through to ios_getenv, which
        // creates an ios_system session on demand per unique key — a random
        // UUID per case would accumulate one throwaway session each.
        let environment = ShellEnvironment(sessionID: Self.suiteSessionID, allowProcessEnvWrites: false)
        environment.setPositionalParams([], scriptName: "shelltest")

        // Real commands enforce the shell's allowed roots. Keep their fixtures
        // in Documents, since the app's temporary directory is outside it.
        let base = c.tier == .external ? URL.documentsDirectory : URL.temporaryDirectory
        let scratch = base.appending(path: ".shelltest-\(UUID())").path
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        environment.setVariable("SHELLTEST_TMP", value: scratch)

        let token = CancellationToken()
        let outputLock = UnfairLock()
        // outputLock is what serializes access; the compiler can't see that.
        nonisolated(unsafe) var captured = Data()
        nonisolated(unsafe) var stdinLines = c.stdin

        var renderPipeline: ShellInterpreter.StreamExternal?
        if c.pipelineTerminal != nil {
            environment.setVariable("NO_COLOR", value: "")
            renderPipeline = { command, input, _, sink in
                while input?.readChunk() != nil {}
                return sink(Data(command.utf8)) ? 0 : 1
            }
        }

        let executeExternal: @Sendable (String) -> Int32
        if c.renderExternal {
            executeExternal = { command in
                outputLock.withLock { captured.append(Data(command.utf8)) }
                return 0
            }
        } else {
            executeExternal = hooks?.executeExternal ?? { @Sendable _ in 127 }
        }

        let interpreter = ShellInterpreter(
            environment: environment,
            cancellationToken: token,
            executeExternal: executeExternal,
            captureExternal: hooks?.captureExternal ?? { @Sendable _, _ in 127 },
            streamExternal: renderPipeline,
            stdoutIsTerminal: c.pipelineTerminal == true,
            isLocallyCancelled: { isCancelled?() ?? false },
            writeOutput: { data in
                outputLock.withLock { captured.append(data) }
            },
            readLine: { _, _ in
                outputLock.withLock {
                    stdinLines.isEmpty ? nil : stdinLines.removeFirst()
                }
            }
        )

        // Watchdog so a hung case can't wedge the suite
        DispatchQueue.global().asyncAfter(deadline: .now() + caseTimeout) { token.cancel() }

        var exitCode: Int32
        do {
            exitCode = try interpreter.execute(ast)
        } catch ShellError.exitSignal(let code) {
            exitCode = code
        } catch ShellError.cancelled {
            exitCode = 130
        } catch {
            outputLock.withLock { captured.append(Data("sh: \(error.localizedDescription)\n".utf8)) }
            exitCode = 1
        }

        let raw = outputLock.withLock { String(data: captured, encoding: .utf8) ?? "" }
        return check(c, output: raw.replacingOccurrences(of: "\r\n", with: "\n"), exit: exitCode)
    }

    private static func check(_ c: Case, output: String, exit: Int32) -> (Bool, String) {
        if let want = c.expectedExit, exit != want {
            return (false, "exit \(exit), expected \(want); output: \(preview(output))")
        }
        switch c.expect {
        case .exact(let want):
            guard output == want else {
                return (false, "output \(preview(output)), expected \(preview(want))")
            }
        case .contains(let want):
            guard output.contains(want) else {
                return (false, "output \(preview(output)) missing \(preview(want))")
            }
        case .notContains(let unwanted):
            guard !output.contains(unwanted) else {
                return (false, "output \(preview(output)) contains forbidden \(preview(unwanted))")
            }
        }
        return (true, "")
    }

    private static func preview(_ s: String) -> String {
        let visible = s
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(visible.count > 80 ? visible.prefix(77) + "..." : visible)\""
    }

    // MARK: - Case table

    /// IDs are grouped: `base.*` should always pass; `p0.*`/`p1.*`/`p2.*`
    /// carry an xfail marker per known finding and flip as fixes land.
    static let cases: [Case] = [
        // --- Baseline: quoting, expansion, control flow, builtins ---
        Case(id: "base.echo",
             script: "echo hello",
             expect: .exact("hello\n"), expectedExit: 0),
        Case(id: "base.var-expansion",
             script: "x=world; echo \"hi $x\"",
             expect: .exact("hi world\n"), expectedExit: 0),
        Case(id: "base.single-quote-literal",
             script: "echo '$x literal'",
             expect: .exact("$x literal\n"), expectedExit: 0),
        Case(id: "base.double-quote-embedded-single",
             script: "echo \"a'b\"",
             expect: .exact("a'b\n"), expectedExit: 0),
        Case(id: "base.if-else",
             script: "if true; then echo yes; else echo no; fi",
             expect: .exact("yes\n"), expectedExit: 0),
        Case(id: "base.for-loop",
             script: "for i in 1 2 3; do echo $i; done",
             expect: .exact("1\n2\n3\n"), expectedExit: 0),
        Case(id: "base.while-arith",
             script: "i=0; while [ $i -lt 3 ]; do echo $i; i=$((i+1)); done",
             expect: .exact("0\n1\n2\n"), expectedExit: 0),
        Case(id: "base.until-loop",
             script: "i=0; until [ $i -ge 2 ]; do echo $i; i=$((i+1)); done",
             expect: .exact("0\n1\n"), expectedExit: 0),
        Case(id: "base.case-glob",
             script: "case abc in a*) echo match;; *) echo no;; esac",
             expect: .exact("match\n"), expectedExit: 0),
        Case(id: "base.function-args",
             script: "f() { echo \"arg:$1\"; }; f hello",
             expect: .exact("arg:hello\n"), expectedExit: 0),
        Case(id: "base.exit-status-var",
             script: "false; echo $?",
             expect: .exact("1\n"), expectedExit: 0),
        Case(id: "base.and-or",
             script: "true && echo a || echo b",
             expect: .exact("a\n"), expectedExit: 0),
        Case(id: "base.test-numeric",
             script: "[ 2 -lt 10 ] && echo ok",
             expect: .exact("ok\n"), expectedExit: 0),
        Case(id: "base.test-string",
             script: "[ \"abc\" = \"abc\" ] && echo eq",
             expect: .exact("eq\n"), expectedExit: 0),
        Case(id: "base.arithmetic-precedence",
             script: "echo $((2 + 3 * 4))",
             expect: .exact("14\n"), expectedExit: 0),
        Case(id: "base.param-default-colon",
             script: "echo ${UNSET_SHELLTEST_XYZ:-fallback}",
             expect: .exact("fallback\n"), expectedExit: 0),
        Case(id: "base.param-length",
             script: "v=hello; echo ${#v}",
             expect: .exact("5\n"), expectedExit: 0),
        Case(id: "base.brace-range-for",
             script: "for i in {1..3}; do echo $i; done",
             expect: .exact("1\n2\n3\n"), expectedExit: 0),
        Case(id: "base.continue",
             script: "for i in 1 2 3; do if [ $i = 2 ]; then continue; fi; echo $i; done",
             expect: .exact("1\n3\n"), expectedExit: 0),
        Case(id: "base.break",
             script: "for i in 1 2 3; do if [ $i = 2 ]; then break; fi; echo $i; done",
             expect: .exact("1\n"), expectedExit: 0),
        Case(id: "base.local-scoping",
             script: "x=global; f() { local x=inner; echo $x; }; f; echo $x",
             expect: .exact("inner\nglobal\n"), expectedExit: 0),
        Case(id: "base.set-positional-shift",
             script: "set -- a b c; shift; echo $1",
             expect: .exact("b\n"), expectedExit: 0),
        Case(id: "base.printf-s",
             script: "printf '%s-%s' one two",
             expect: .exact("one-two"), expectedExit: 0),
        Case(id: "base.subshell-exit",
             script: "(exit 7) || echo recovered:$?; echo done",
             expect: .exact("recovered:7\ndone\n"), expectedExit: 0),
        Case(id: "base.subshell-exit-errexit",
             script: "set -e; (exit 7); echo wrong",
             expect: .exact(""), expectedExit: 7),
        Case(id: "base.subshell-exit-local-errexit",
             script: "(set -e; false; echo wrong); echo status:$?",
             expect: .exact("status:1\n"), expectedExit: 0),
        Case(id: "base.empty-script",
             script: "", expect: .exact(""), expectedExit: 0),
        Case(id: "base.comment-only",
             script: " # comment\n\n# second\n", expect: .exact(""), expectedExit: 0),
        Case(id: "base.subshell-isolation",
             script: "x=1; (x=2); echo $x",
             expect: .exact("1\n"), expectedExit: 0),
        Case(id: "base.exit-code",
             script: "exit 3",
             expect: .exact(""), expectedExit: 3),
        Case(id: "base.ifs-split-unquoted",
             script: "x=\"a b\"; for w in $x; do echo $w; done",
             expect: .exact("a\nb\n"), expectedExit: 0),
        Case(id: "base.quoted-no-split",
             script: "x=\"a b\"; for w in \"$x\"; do echo $w; done",
             expect: .exact("a b\n"), expectedExit: 0),
        Case(id: "base.brace-group",
             script: "{ echo a; echo b; }",
             expect: .exact("a\nb\n"), expectedExit: 0),
        Case(id: "base.eval",
             script: "eval \"echo evaled\"",
             expect: .exact("evaled\n"), expectedExit: 0),
        Case(id: "base.function-recursion-limit",
             script: "f(){ f; }; f; echo unreachable",
             expect: .contains("f: maximum function nesting level exceeded"), expectedExit: 1),
        Case(id: "base.eval-recursion-limit",
             script: "x='eval \"$x\"'; eval \"$x\"",
             expect: .contains("eval: maximum eval nesting level exceeded"), expectedExit: 1),
        // The stage error goes to stderr, which this runner drops; a hang
        // would hit the watchdog and exit 130.
        Case(id: "base.pipeline-recursion-limit",
             script: "x='true | eval \"$x\"'; eval \"$x\"",
             expect: .exact(""), expectedExit: 1),
        // 32,768 parens, `-o`s or `!`s, built by doubling.
        Case(id: "base.parse-nesting-limit",
             script: "o='(('; i=0; while [ $i -lt 14 ]; do o=\"$o$o\"; i=$((i+1)); done; eval \"${o}true\"",
             expect: .contains("command nested too deeply"), expectedExit: 1),
        Case(id: "base.arithmetic-nesting-limit",
             script: "o='(('; i=0; while [ $i -lt 14 ]; do o=\"$o$o\"; i=$((i+1)); done; let \"${o}1\"",
             expect: .contains("arithmetic expression nested too deeply"), expectedExit: 1),
        Case(id: "base.test-nesting-limit",
             script: "o='x -o x -o '; i=0; while [ $i -lt 14 ]; do o=\"$o$o\"; i=$((i+1)); done; test $o x",
             expect: .contains("test expression nested too deeply"), expectedExit: 1),
        Case(id: "base.and-or-chain",
             script: "false && echo no || echo b && echo c; false || false && echo no; echo $?",
             expect: .exact("b\nc\n1\n"), expectedExit: 0),
        Case(id: "base.and-or-errexit-steering",
             script: "set -e; false && echo no; false || false || true; echo after",
             expect: .exact("after\n"), expectedExit: 0),
        Case(id: "base.and-or-errexit-last",
             script: "set -e; true && false; echo unreachable",
             expect: .notContains("unreachable"), expectedExit: 1),
        Case(id: "base.and-or-long-chain",
             script: "o='true && '; i=0; while [ $i -lt 14 ]; do o=\"$o$o\"; i=$((i+1)); done; eval \"${o}echo done\"",
             expect: .exact("done\n"), expectedExit: 0),
        Case(id: "base.double-bracket-long-chain",
             script: "o='a && ! ! a || '; i=0; while [ $i -lt 13 ]; do o=\"$o$o\"; i=$((i+1)); done; eval \"[[ ${o}a ]]\" && echo ok",
             expect: .exact("ok\n"), expectedExit: 0),
        Case(id: "base.expansion-nesting-limit",
             script: "o='${a:-'; c='}'; i=0; while [ $i -lt 15 ]; do o=\"$o$o\"; c=\"$c$c\"; i=$((i+1)); done; eval \"echo ${o}x${c}\"",
             expect: .notContains("x\n"), expectedExit: 1),
        Case(id: "base.test-long-negation",
             script: "o='! ! '; i=0; while [ $i -lt 14 ]; do o=\"$o$o\"; i=$((i+1)); done; test $o x",
             expect: .exact(""), expectedExit: 0),
        Case(id: "base.function-recursion-depth",
             script: "f(){ if [ $1 -lt 50 ]; then f $(( $1 + 1 )); else echo $1; fi; }; f 0",
             expect: .exact("50\n"), expectedExit: 0),
        Case(id: "base.read-builtin",
             script: "read x; echo \"got:$x\"",
             stdin: ["line1"],
             expect: .exact("got:line1\n"), expectedExit: 0),
        Case(id: "base.strip-suffix-simple",
             script: "v=file.txt; echo ${v%.txt}",
             expect: .exact("file\n"), expectedExit: 0),
        Case(id: "base.strip-prefix-simple",
             script: "v=/a/b/c; echo ${v##*/}",
             expect: .exact("c\n"), expectedExit: 0),

        // --- P1 known bugs (xfail until Phase 2) ---
        Case(id: "p1.double-bracket-basic",
             script: "[[ -n hello ]] && echo yes",
             expect: .exact("yes\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-pattern",
             script: "x=hello.txt; [[ $x == *.txt ]] && echo match",
             expect: .exact("match\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-quoted-literal",
             script: "x=hello.txt; [[ $x == \"*.txt\" ]] || echo literal",
             expect: .exact("literal\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-mixed-quote-pattern",
             script: "x=a.txt; [[ $x == *\".txt\" ]] && echo mixed",
             expect: .exact("mixed\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-compound",
             script: "[[ -n a && ( -z \"\" || -n \"\" ) ]] && echo logic",
             expect: .exact("logic\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-numeric",
             script: "[[ 2 -lt 10 ]] && echo num",
             expect: .exact("num\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-regex",
             script: "[[ hello123 =~ ^[a-z]+[0-9]+$ ]] && echo re",
             expect: .exact("re\n"), expectedExit: 0),
        Case(id: "p1.double-bracket-negate",
             script: "[[ ! -e /definitely/not/here ]] && echo notthere",
             expect: .exact("notthere\n"), expectedExit: 0),
        Case(id: "p1.dollar-at-fields",
             script: "set -- \"a b\" c; for a in \"$@\"; do echo \"[$a]\"; done",
             expect: .exact("[a b]\n[c]\n"), expectedExit: 0),
        Case(id: "p1.dollar-at-empty",
             script: "set --; for a in \"$@\"; do echo \"[$a]\"; done; echo end",
             expect: .exact("end\n"), expectedExit: 0),
        Case(id: "p1.dollar-at-forwarding",
             script: "g() { echo \"1:[$1] 2:[$2]\"; }; f() { g \"$@\"; }; f \"a b\" c",
             expect: .exact("1:[a b] 2:[c]\n"), expectedExit: 0),
        Case(id: "p1.dollar-at-adjacent",
             script: "set -- x y; for a in \"pre$@post\"; do echo \"[$a]\"; done",
             expect: .exact("[prex]\n[ypost]\n"), expectedExit: 0),
        Case(id: "p1.dollar-at-scalar-scrub",
             script: "set -- a b; x=$@; echo \"[$x]\"",
             expect: .exact("[a b]\n"), expectedExit: 0),
        Case(id: "p1.dollar-star-quoted",
             script: "set -- a b; echo \"[$*]\"",
             expect: .exact("[a b]\n"), expectedExit: 0),
        Case(id: "p1.param-noncolon-default",
             script: "u=\"\"; echo \"x${u-fb}x\"",
             expect: .exact("xx\n"), expectedExit: 0),
        Case(id: "p1.param-substring",
             script: "v=hello; echo ${v:1:3}",
             expect: .exact("ell\n"), expectedExit: 0),
        Case(id: "p1.param-replace",
             script: "v=hello; echo ${v/l/L}",
             expect: .exact("heLlo\n"), expectedExit: 0),
        Case(id: "p1.param-replace-all",
             script: "v=hello; echo ${v//l/L}",
             expect: .exact("heLLo\n"), expectedExit: 0),
        Case(id: "p1.strip-longest-prefix-glob",
             script: "f=archive.tar.gz; echo ${f%%.*}",
             expect: .exact("archive\n"), expectedExit: 0),
        Case(id: "p1.strip-multi-wildcard",
             script: "v=abXcdXef; echo ${v#*X*X}",
             expect: .exact("ef\n"), expectedExit: 0),
        Case(id: "p1.case-literal-dash-class",
             script: "case a- in [a-]*) echo yes;; *) echo no;; esac",
             expect: .exact("yes\n"), expectedExit: 0),
        Case(id: "p1.set-e-errexit",
             script: "set -e\nfalse\necho unreachable",
             expect: .notContains("unreachable"), expectedExit: 1),
        Case(id: "p1.set-e-not-positional",
             script: "set -e; echo \"p1:[$1]\"",
             expect: .exact("p1:[]\n")),
        Case(id: "p1.set-u-nounset",
             script: "set -u; echo $UNDEFINED_SHELLTEST_ZZZ; echo after",
             expect: .notContains("after"), expectedExit: 1),
        Case(id: "p1.pipefail",
             script: "set -o pipefail; false | true; echo $?",
             expect: .exact("1\n"), expectedExit: 0),
        Case(id: "p1.printf-width",
             script: "printf '%5d' 42",
             expect: .exact("   42"), expectedExit: 0),
        Case(id: "p1.printf-float",
             script: "printf '%.2f' 3.14159",
             expect: .exact("3.14"), expectedExit: 0),
        Case(id: "p1.printf-negative-star",
             script: "printf '[%.*s][%*s]' -1 hello -3 a",
             expect: .exact("[hello][a  ]"), expectedExit: 0),
        Case(id: "p1.printf-unicode-digit",
             script: "printf '%²s' a",
             expect: .contains("%²"), expectedExit: 0),
        Case(id: "p1.printf-huge-width",
             script: "x=$(printf '%99999999999999999999s' a); echo ${#x}",
             expect: .exact("1048576\n"), expectedExit: 0),
        Case(id: "p1.shift-negative",
             script: "set -- a b; shift -1; echo \"$? $#\"",
             expect: .contains("1 2\n")),
        Case(id: "p1.arith-overflow-wraps",
             script: "echo $(( 9223372036854775807 + 1 )) $(( 10000000000 * 10000000000 ))",
             expect: .exact("-9223372036854775808 7766279631452241920\n"), expectedExit: 0),
        Case(id: "p1.arith-min-div-neg-one",
             script: "m=$(( -9223372036854775807 - 1 )); echo $(( m / -1 )) $(( m % -1 )) $(( -m ))",
             expect: .exact("-9223372036854775808 0 -9223372036854775808\n"), expectedExit: 0),
        Case(id: "p1.substring-huge-length",
             script: "v=hello; echo ${v:1:9223372036854775807}",
             expect: .exact("ello\n"), expectedExit: 0),

        // --- Background jobs ---
        Case(id: "p2.background-job",
             script: "true & wait; echo done",
             expect: .contains("done")),
        Case(id: "p2.background-parallel",
             script: "sleep 0 & echo now; wait; echo after",
             expect: .contains("after"), expectedExit: 0),
        Case(id: "p2.job-dollar-bang",
             script: "true & p=$!; wait; [ \"$p\" -gt 0 ] && echo pidok",
             expect: .contains("pidok")),
        Case(id: "p2.background-isolation",
             script: "x=1; { x=2; } & wait; echo \"x:$x\"",
             expect: .contains("x:1")),
        Case(id: "p2.background-cd-isolated",
             script: "before=$(pwd); cd / & wait; after=$(pwd); [ \"$before\" = \"$after\" ] && echo cwdsafe",
             expect: .contains("cwdsafe")),
        Case(id: "p2.commandsub-options-no-leak",
             script: "x=$(set -u; echo sub); echo ${UNSET_LEAK_CHECK:-fine}",
             expect: .exact("fine\n"), expectedExit: 0),
        Case(id: "p2.nounset-length",
             script: "set -u; echo ${#MISSING_NOUNSET_XYZ}; echo after",
             expect: .notContains("after"), expectedExit: 1),
        Case(id: "p2.replace-pattern-var",
             script: "p=l; v=hello; echo ${v/$p/L}",
             expect: .exact("heLlo\n"), expectedExit: 0),
        Case(id: "p2.strip-pattern-var",
             script: "p=he; v=hello; echo ${v#$p}",
             expect: .exact("llo\n"), expectedExit: 0),
        Case(id: "p2.double-bracket-var-set",
             script: "zz=1; [[ -v zz ]] && echo isset; [[ -v NOPE_UNSET_ZZ ]] || echo unset",
             expect: .exact("isset\nunset\n"), expectedExit: 0),
        Case(id: "p2.double-bracket-option",
             script: "set -u; [[ -o nounset ]] && echo opt",
             expect: .exact("opt\n"), expectedExit: 0),
        Case(id: "p2.double-bracket-tty",
             script: "[[ -t 1 ]] && echo tty",
             expect: .exact("tty\n"), expectedExit: 0),
        Case(id: "p2.replace-quoted-pattern",
             script: "v=hello; echo ${v/\"l\"/L}",
             expect: .exact("heLlo\n"), expectedExit: 0),
        Case(id: "p2.replace-quoted-var-literal",
             script: "p='*'; v='a*b'; echo ${v/\"$p\"/X}",
             expect: .exact("aXb\n"), expectedExit: 0),
        Case(id: "p2.replace-unquoted-var-glob",
             script: "p='*'; v=abc; echo ${v/$p/X}",
             expect: .exact("X\n"), expectedExit: 0),
        Case(id: "p2.replace-quoted-slash",
             script: "v=xa/by; echo ${v/\"a/b\"/Z}",
             expect: .exact("xZy\n"), expectedExit: 0),

        // --- P2 known gaps (xfail until Phase 3) ---
        Case(id: "p2.arith-command-incr",
             script: "i=1; ((i++)); echo $i",
             expect: .exact("2\n"), expectedExit: 0),
        Case(id: "p2.brace-in-command-words",
             script: "echo {a,b}",
             expect: .exact("a b\n"), expectedExit: 0),
        Case(id: "p2.echo-hex-escape",
             script: "echo -e 'A\\x42C'",
             expect: .exact("ABC\n"), expectedExit: 0),
        Case(id: "p2.echo-octal-escape",
             script: "echo -e 'A\\0102C'",
             expect: .exact("ABC\n"), expectedExit: 0),

        // --- Backslash escapes: one field, never globbed or expanded ---
        Case(id: "escape.space-one-field",
             script: "printf '[%s]\\n' a\\ b c",
             expect: .exact("[a b]\n[c]\n"), expectedExit: 0),
        Case(id: "escape.for-word",
             script: "for w in a\\ b; do echo \"[$w]\"; done",
             expect: .exact("[a b]\n"), expectedExit: 0),
        Case(id: "escape.dollar-literal",
             script: "x=1; echo \\$x",
             expect: .exact("$x\n"), expectedExit: 0),
        Case(id: "escape.glob-literal",
             script: "echo \\*",
             expect: .exact("*\n"), expectedExit: 0),
        Case(id: "escape.assignment",
             script: "v=a\\ b; echo \"[$v]\"",
             expect: .exact("[a b]\n"), expectedExit: 0),
        Case(id: "escape.unquoted-part-globs",
             script: "printf '[%s]\\n' \\/us* \"/\"us* \"/us*\"",
             expect: .exact("[/usr/]\n[/usr/]\n[/us*]\n"), expectedExit: 0),
        Case(id: "escape.expansion-still-splits",
             script: "x='one two'; printf '[%s]\\n' prefix\\-$x \"q\"$x",
             expect: .exact("[prefix-one]\n[two]\n[qone]\n[two]\n"), expectedExit: 0),

        // --- Tilde expansion (bookmark names resolve from the app's map) ---
        Case(id: "tilde.home",
             script: "HOME=/h; echo ~ ~/x a~ '~' \"~\" \\~ ~''",
             expect: .exact("/h /h/x a~ ~ ~ ~ ~\n"), expectedExit: 0),
        Case(id: "tilde.assignment",
             script: "HOME=/h; x=~/b; echo $x",
             expect: .exact("/h/b\n"), expectedExit: 0),
        Case(id: "tilde.unknown-name-literal",
             script: "echo ~no_such_bookmark_shelltest/a",
             expect: .exact("~no_such_bookmark_shelltest/a\n"), expectedExit: 0),
        Case(id: "tilde.expansion-disables",
             script: "HOME=/h; x=1; echo ~$x",
             expect: .exact("~1\n"), expectedExit: 0),
        Case(id: "tilde.path-not-split",
             script: "HOME='/a b'; printf '[%s]\\n' ~/c",
             expect: .exact("[/a b/c]\n"), expectedExit: 0),
        Case(id: "tilde.rest-still-splits",
             script: "HOME=/h; x='c d'; printf '[%s]\\n' ~/$x",
             expect: .exact("[/h/c]\n[d]\n"), expectedExit: 0),
        Case(id: "tilde.braces",
             script: "HOME=/h; echo ~/{a,b}",
             expect: .exact("/h/a /h/b\n"), expectedExit: 0),
        Case(id: "tilde.after-name-equals",
             script: "HOME=/h; export d=~/w; echo \"$d\" a=~/x",
             expect: .exact("/h/w a=/h/x\n"), expectedExit: 0),
        Case(id: "tilde.unresolved-stays-pattern",
             script: "[[ '~draft' == ~* ]] && echo yes; [[ '~draft' == ~'d'* ]] && echo yes; [[ '~d*' == ~'d*' ]] && echo yes",
             expect: .exact("yes\nyes\nyes\n"), expectedExit: 0),

        // Native redirection reconstruction must preserve filenames and the
        // selected descriptor, after tokenization and variable expansion.
        Case(id: "native-redir.render-quoted-target",
             script: "curl https://example.com >& 'download log'",
             expect: .exact("curl https://example.com >&'download log'"),
             renderExternal: true),
        Case(id: "native-redir.render-expanded-target",
             script: "log='download log'; curl https://example.com >& \"$log\"",
             expect: .exact("curl https://example.com >&'download log'"),
             renderExternal: true),
        Case(id: "native-redir.render-metacharacters",
             script: "curl https://example.com >& 'log; echo extra'",
             expect: .exact("curl https://example.com >&'log; echo extra'"),
             renderExternal: true),
        Case(id: "native-redir.render-close-stderr",
             script: "curl https://example.com 2>&-",
             expect: .exact("curl https://example.com 2>&-"),
             renderExternal: true),
        Case(id: "native-redir.quoted-target",
             script: "printf keep > \"$SHELLTEST_TMP/download\"; env echo text >& \"$SHELLTEST_TMP/download log\"; read a < \"$SHELLTEST_TMP/download\"; read b < \"$SHELLTEST_TMP/download log\"; echo \"$a|$b\"",
             expect: .exact("keep|text\n"),
             tier: .external),
        Case(id: "native-redir.close-stderr",
             script: "n=$(env nosuchshelltestcommand 2>&-); echo \"[$n]\"",
             expect: .exact("[]\n"),
             tier: .external),

        Case(id: "native-redir.nested-render-combined",
             script: #"eval 'curl https://example.com >& "download log"' 2>&-"#,
             expect: .exact("2>/dev/null curl https://example.com >&'download log'"),
             renderExternal: true),
        Case(id: "native-redir.nested-eval-combined",
             script: #"eval 'env nosuchshelltestcommand >& "$SHELLTEST_TMP/download log"' 2>&-; read line < "$SHELLTEST_TMP/download log"; [[ "$line" == *'command not found'* ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-function-combined",
             script: #"log="$SHELLTEST_TMP/inner log"; f() { env nosuchshelltestcommand >& "$log"; }; f 2> "$SHELLTEST_TMP/outer"; read line < "$log"; [[ "$line" == *'command not found'* ]] && [[ ! -s "$SHELLTEST_TMP/outer" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-duplicate-stderr",
             script: #"n=$(eval 'env echo hidden >&2' 2>&-); echo "[$n]""#,
             expect: .exact("[]\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-explicit-close",
             script: #"n=$(eval 'env nosuchshelltestcommand 2>&-' 2>&1); echo "[$n]""#,
             expect: .exact("[]\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-stderr-before-stdout",
             script: #"eval 'env nosuchshelltestcommand > "$SHELLTEST_TMP/inner"' > "$SHELLTEST_TMP/outer" 2>&1; read line < "$SHELLTEST_TMP/outer"; [[ "$line" == *'command not found'* ]] && [[ ! -s "$SHELLTEST_TMP/inner" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-assignment",
             script: #"eval 'NATIVE_REDIRECT_VALUE=present env printenv NATIVE_REDIRECT_VALUE >& "$SHELLTEST_TMP/log"' 2>&-; read line < "$SHELLTEST_TMP/log"; echo "$line""#,
             expect: .exact("present\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-expand-once",
             script: #"target() { echo marker >> "$SHELLTEST_TMP/count"; printf '%s' "$SHELLTEST_TMP/download log"; }; eval 'env nosuchshelltestcommand >& "$(target)"' 2>&-; n=$(cat "$SHELLTEST_TMP/count"); [[ "$n" == marker ]] && echo once"#,
             expect: .exact("once\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-open-failure",
             script: #"n=$(eval 'env echo hidden > /definitely/not/here/out' 2>&-); echo "[$n]""#,
             expect: .exact("[]\n"), expectedExit: 0, tier: .external),

        Case(id: "native-redir.nested-copy-before-stdout",
             script: #"eval 'cat "$SHELLTEST_TMP/missing-file" 2>&1 > "$SHELLTEST_TMP/inner"' > "$SHELLTEST_TMP/outer"; read line < "$SHELLTEST_TMP/outer"; [[ "$line" == *missing-file* ]] && [[ ! -s "$SHELLTEST_TMP/inner" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-function-copy-before-stdout",
             script: #"f() { cat "$SHELLTEST_TMP/missing-file" 2>&1 > "$SHELLTEST_TMP/inner"; }; f > "$SHELLTEST_TMP/outer"; read line < "$SHELLTEST_TMP/outer"; [[ "$line" == *missing-file* ]] && [[ ! -s "$SHELLTEST_TMP/inner" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-copy-after-stdout",
             script: #"eval 'cat "$SHELLTEST_TMP/missing-file" > "$SHELLTEST_TMP/inner" 2>&1' > "$SHELLTEST_TMP/outer"; read line < "$SHELLTEST_TMP/inner"; [[ "$line" == *missing-file* ]] && [[ ! -s "$SHELLTEST_TMP/outer" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-explicit-stdout-file",
             script: #"eval 'env echo child > "$SHELLTEST_TMP/inner"' > "$SHELLTEST_TMP/outer"; read line < "$SHELLTEST_TMP/inner"; [[ "$line" == child ]] && [[ ! -s "$SHELLTEST_TMP/outer" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-stdout-self-copy",
             script: #"eval 'env echo child >&1' > "$SHELLTEST_TMP/outer"; read line < "$SHELLTEST_TMP/outer"; [[ "$line" == child ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),
        Case(id: "native-redir.nested-copy-before-stdout-separate-stderr",
             script: #"eval 'cat "$SHELLTEST_TMP/missing-file" 2>&1 > "$SHELLTEST_TMP/inner"' > "$SHELLTEST_TMP/outer" 2> "$SHELLTEST_TMP/error"; read line < "$SHELLTEST_TMP/outer"; [[ "$line" == *missing-file* ]] && [[ ! -s "$SHELLTEST_TMP/inner" ]] && [[ ! -s "$SHELLTEST_TMP/error" ]] && echo routed"#,
             expect: .exact("routed\n"), expectedExit: 0, tier: .external),

        Case(id: "native-redir.nested-unmerged-stderr",
             script: #"eval 'cat "$SHELLTEST_TMP/missing-file" > "$SHELLTEST_TMP/inner"' > "$SHELLTEST_TMP/outer"; [[ ! -s "$SHELLTEST_TMP/outer" ]] && [[ ! -s "$SHELLTEST_TMP/inner" ]] && echo separated"#,
             expect: .exact("separated\n"), expectedExit: 0, tier: .external),

        // --- Builtin redirections ($SHELLTEST_TMP is a per-case scratch dir) ---
        Case(id: "redir.builtin-out",
             script: "X=1; echo $X > \"$SHELLTEST_TMP/out1.txt\"; read y < \"$SHELLTEST_TMP/out1.txt\"; echo \"got:$y\"",
             expect: .exact("got:1\n"), expectedExit: 0),
        Case(id: "redir.builtin-append",
             script: "echo 'echo a' > \"$SHELLTEST_TMP/s\"; echo 'echo b' >> \"$SHELLTEST_TMP/s\"; . \"$SHELLTEST_TMP/s\"",
             expect: .exact("a\nb\n"), expectedExit: 0),
        Case(id: "redir.builtin-merge-stderr",
             script: "cd /definitely/not/here > \"$SHELLTEST_TMP/e\" 2>&1; echo \"rc:$?\"; read l < \"$SHELLTEST_TMP/e\"; echo \"[$l]\"",
             expect: .exact("rc:1\n[cd: /definitely/not/here: No such file or directory]\n"), expectedExit: 0),
        Case(id: "redir.builtin-merge-order",
             script: "cd /definitely/not/here 2>&1 > \"$SHELLTEST_TMP/o\"",
             expect: .exact("cd: /definitely/not/here: No such file or directory\n"), expectedExit: 1),
        Case(id: "redir.builtin-stderr-file",
             script: "cd /definitely/not/here 2> \"$SHELLTEST_TMP/e\"; read l < \"$SHELLTEST_TMP/e\"; echo \"[$l]\"",
             expect: .exact("[cd: /definitely/not/here: No such file or directory]\n"), expectedExit: 0),
        Case(id: "redir.builtin-stderr-devnull",
             script: "cd /definitely/not/here 2>/dev/null; echo \"rc:$?\"",
             expect: .exact("rc:1\n"), expectedExit: 0),
        Case(id: "redir.builtin-open-failure",
             script: "echo hi > /definitely/not/here/x; echo \"rc:$?\"",
             expect: .exact("sh: /definitely/not/here/x: No such file or directory\nrc:1\n"), expectedExit: 0),
        Case(id: "redir.builtin-heredoc-read",
             script: "read x <<EOF\nhello\nEOF\necho \"got:$x\"",
             expect: .exact("got:hello\n"), expectedExit: 0),
        Case(id: "redir.quoted-tilde-literal",
             script: "HOME=/nonexistent_shelltest; PWD=$SHELLTEST_TMP; printf x > '~/r'",
             expect: .contains("/~/r: No such file or directory"), expectedExit: 1),
        Case(id: "redir.unset-target-fails",
             script: "PWD=$SHELLTEST_TMP; set -u; printf x > $missing_shelltest",
             expect: .contains("missing_shelltest"), expectedExit: 1),
        Case(id: "redir.fd-number-not-file",
             script: "PWD=$SHELLTEST_TMP; echo keep > 3; printf x >&3; echo \"rc:$?\"; read y < 3; echo \"got:$y\"",
             expect: .exact("sh: 3: bad file descriptor\nrc:1\ngot:keep\n"), expectedExit: 0),
        Case(id: "redir.fd-from-variable",
             script: "PWD=$SHELLTEST_TMP; echo keep > 3; fd=3; printf x >&$fd; echo \"rc:$?\"; read y < 3; echo \"got:$y\"",
             expect: .exact("sh: 3: bad file descriptor\nrc:1\ngot:keep\n"), expectedExit: 0),
        Case(id: "redir.ampersand-gt-names-file",
             script: "PWD=$SHELLTEST_TMP; echo hi &>3; read y < 3; echo \"got:$y\"",
             expect: .exact("got:hi\n"), expectedExit: 0),
        Case(id: "redir.pipeline-input",
             script: #"eval 'echo pipe | read x' < /dev/null; echo "$x""#,
             expect: .exact("pipe\n"), expectedExit: 0),
        Case(id: "redir.function-pipeline",
             script: #"f() { echo pipe | { read x; echo "$x"; }; }; f < /dev/null"#,
             expect: .exact("pipe\n"), expectedExit: 0),
        Case(id: "redir.function-out",
             script: "f() { echo inner; }; f > \"$SHELLTEST_TMP/f\"; read y < \"$SHELLTEST_TMP/f\"; echo \"got:$y\"",
             expect: .exact("got:inner\n"), expectedExit: 0),

        Case(id: "pipeline.jq-terminal",
             script: "curl example | jq .", expect: .exact("curl example | jq -C ."), pipelineTerminal: true),
        Case(id: "pipeline.jq-noninteractive",
             script: "echo true | jq .", expect: .exact("jq ."), pipelineTerminal: false),
        Case(id: "pipeline.jq-redirect",
             script: "echo true | jq . > out", expect: .exact("jq . > out"), pipelineTerminal: true),
        Case(id: "pipeline.jq-intermediate",
             script: "echo true | jq . | cat", expect: .exact("jq . | cat"), pipelineTerminal: true),
        Case(id: "pipeline.jq-no-color",
             script: "echo true | NO_COLOR=1 jq .", expect: .exact("NO_COLOR=1 jq ."), pipelineTerminal: true),

        Case(id: "isolation.relative-operations",
             script: #"PWD=$SHELLTEST_TMP; echo ok > 'a b'; test -f 'a b' && [[ -s 'a b' ]] && echo a*"#,
             expect: .exact("a b\n"), expectedExit: 0),
        Case(id: "isolation.filename-loop",
             script: #"PWD=$SHELLTEST_TMP; echo ok > "a\\'b;echo WRONG;c"; for f in *; do result=$(cat "$PWD/$f"); echo "$result"; done"#,
             expect: .exact("ok\n"), expectedExit: 0, tier: .external),

        // --- External tier (needs ios_system; `shelltest external`) ---
        // Known limits of externals inside `eval`/`source` with redirections.
        // This harness has no streaming executor, so these can't XPASS here
        // until it gets one; check a fix in the app itself.
        Case(id: "ext.eval-read-then-external",
             script: "printf 'a\\nb\\n' > \"$SHELLTEST_TMP/i\"; eval 'read h; cat' < \"$SHELLTEST_TMP/i\" > \"$SHELLTEST_TMP/o\"; read l < \"$SHELLTEST_TMP/o\"; echo \"[$l]\"",
             expect: .exact("[b]\n"), xfail: true, tier: .external),
        Case(id: "ext.eval-pipeline-stdin",
             script: "printf 'abc' > \"$SHELLTEST_TMP/i\"; eval 'cat | wc -c' < \"$SHELLTEST_TMP/i\" > \"$SHELLTEST_TMP/o\"; read n < \"$SHELLTEST_TMP/o\"; echo \"[$n]\"",
             expect: .exact("[3]\n"), xfail: true, tier: .external),
        Case(id: "ext.capture-basic",
             script: "x=$(ls /); echo \"len:${#x}\"",
             expect: .contains("len:"), expectedExit: 0, tier: .external),
        Case(id: "ext.script-exit-code",
             script: "ls /definitely_not_here_shelltest_12345; echo \"rc:$?\"",
             expect: .contains("rc:"), tier: .external),
        Case(id: "ext.capture-large",
             script: "x=$(awk 'BEGIN{for(i=0;i<9000;i++)print \"0123456789\"}'); echo ${#x}",
             expect: .contains("9899"),
             expectedExit: 0,
             tier: .external),
        Case(id: "isolation.prefix-function",
             script: #"x=base; f() { echo "$x"; }; x=inner f; echo "$x""#,
             expect: .exact("inner\nbase\n"), expectedExit: 0),
        Case(id: "isolation.prefix-external",
             script: #"FOO_TMP=base; result=$(FOO_TMP='one two' BAR_TMP=$FOO_TMP printenv BAR_TMP); echo "[$result][$FOO_TMP][$BAR_TMP]""#,
             expect: .exact("[one two][base][]\n"), expectedExit: 0, tier: .external),
        Case(id: "ext.background-assignment-env",
             script: "FOO_BGTEST=xyz123 env & wait",
             expect: .contains("xyz123"),
             tier: .external),
        Case(id: "git-checkout.deleted-file-from-index",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             mkdir "$d/src/sub"
             echo root >"$d/src/file"
             echo staged >"$d/src/sub/file"
             git -C "$d/src" add file sub/file
             echo local >"$d/src/file"
             rm "$d/src/sub/file"
             git -C "$d/src/sub" checkout file >/dev/null
             rc=$?
             cat "$d/src/sub/file" "$d/src/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("staged\nlocal\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-checkout.retains-cached-removal",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             git -C "$d/src" config user.name shelltest
             git -C "$d/src" config user.email shelltest@example.invalid
             echo kept >"$d/src/keep"
             echo tracked >"$d/src/file"
             git -C "$d/src" add keep file
             git -C "$d/src" commit -m initial >/dev/null
             git -C "$d/src" rm --cached keep >/dev/null
             rm "$d/src/file"
             git -C "$d/src" checkout -- . >/dev/null
             rc=$?
             cat "$d/src/keep" "$d/src/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("kept\ntracked\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-checkout.literal-working-directory",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             mkdir "$d/src/a*" "$d/src/abc"
             echo staged >"$d/src/a*/file"
             echo sibling >"$d/src/abc/file"
             git -C "$d/src" add "a*/file" abc/file
             echo edited >"$d/src/abc/file"
             rm "$d/src/a*/file"
             git -C "$d/src/a*" checkout 'f*' >/dev/null
             rc=$?
             cat "$d/src/a*/file" "$d/src/abc/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("staged\nedited\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-checkout.missing-hash-path",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             echo original >"$d/src/file"
             echo tracked >"$d/src/#tracked"
             git -C "$d/src" add file '#tracked'
             echo edited >"$d/src/file"
             rm "$d/src/#tracked"
             git -C "$d/src" checkout -- file '#missing' >/dev/null 2>&1
             rc=$?
             cat "$d/src/file"
             git -C "$d/src" checkout -- '#tracked' >/dev/null
             cat "$d/src/#tracked" "$d/src/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("edited\ntracked\nedited\n"),
             expectedExit: 1,
             tier: .external),
        Case(id: "git-checkout.directory-under-literal-wildcard",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             mkdir -p "$d/src/a*/sub/deep" "$d/src/abc/sub"
             echo staged >"$d/src/a*/sub/deep/file"
             echo sibling >"$d/src/abc/sub/file"
             git -C "$d/src" add "a*/sub/deep/file" abc/sub/file
             echo edited >"$d/src/abc/sub/file"
             rm -rf "$d/src/a*/sub"
             git -C "$d/src/a*" checkout -- sub >/dev/null
             rc=$?
             cat "$d/src/a*/sub/deep/file" "$d/src/abc/sub/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("staged\nedited\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-checkout.missing-whitespace-path",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             echo original >"$d/src/file"
             git -C "$d/src" add file
             echo edited >"$d/src/file"
             git -C "$d/src" checkout -- file ' ' >/dev/null 2>&1
             rc=$?
             cat "$d/src/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("edited\n"),
             expectedExit: 1,
             tier: .external),
        Case(id: "git-checkout.revision-overlay",
             script: #"""
             d=$(mktemp -d)
             git init "$d/src" >/dev/null
             git -C "$d/src" config user.name shelltest
             git -C "$d/src" config user.email shelltest@example.invalid
             echo older >"$d/src/file"
             git -C "$d/src" add file
             git -C "$d/src" commit -m initial >/dev/null
             echo newer >"$d/src/file"
             echo introduced >"$d/src/extra"
             git -C "$d/src" add file extra
             git -C "$d/src" commit -m second >/dev/null
             echo staged >"$d/src/extra"
             git -C "$d/src" add extra
             echo local >"$d/src/extra"
             git -C "$d/src" checkout HEAD~1 -- . >/dev/null
             rc=$?
             cat "$d/src/file" "$d/src/extra"
             rm "$d/src/file" "$d/src/extra"
             git -C "$d/src" checkout -- file extra >/dev/null
             cat "$d/src/file" "$d/src/extra"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("older\nlocal\nolder\nstaged\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-checkout.protects-unmerged-paths",
             script: #"""
             d=$(mktemp -d)
             git init -b main "$d/src" >/dev/null
             git -C "$d/src" config user.name shelltest
             git -C "$d/src" config user.email shelltest@example.invalid
             echo base >"$d/src/conflict"
             echo tracked >"$d/src/file"
             git -C "$d/src" add conflict file
             git -C "$d/src" commit -m initial >/dev/null
             git -C "$d/src" checkout -b other >/dev/null 2>&1
             echo other >"$d/src/conflict"
             git -C "$d/src" add conflict
             git -C "$d/src" commit -m other >/dev/null
             git -C "$d/src" checkout main >/dev/null 2>&1
             echo main >"$d/src/conflict"
             git -C "$d/src" add conflict
             git -C "$d/src" commit -m main >/dev/null
             git -C "$d/src" merge other >/dev/null 2>&1
             echo resolved >"$d/src/conflict"
             echo edited >"$d/src/file"
             git -C "$d/src" checkout -- . >/dev/null 2>&1
             rc=$?
             cat "$d/src/conflict" "$d/src/file"
             rm -rf "$d"
             (exit "$rc")
             """#,
             expect: .exact("resolved\nedited\n"),
             expectedExit: 1,
             tier: .external),
        Case(id: "git-quoting.eval-safe",
             script: #"""
             d=$(mktemp -d)
             git init -b main "$d/src" >/dev/null
             git -C "$d/src" config user.name shelltest
             git -C "$d/src" config user.email shelltest@example.invalid
             f="it's \$(echo ran)"
             echo seed >"$d/src/$f"
             git -C "$d/src" add .
             git -C "$d/src" commit -m "$f" >/dev/null
             eval "$(git -C "$d/src" for-each-ref --shell --format='s=%(subject)')"
             echo "$s"
             eval "set -- $(git -C "$d/src" rev-parse --sq -- "$f")"
             echo "$2"
             eval "set -- $(git -C "$d" rev-parse --sq-quote "$f" -h)"
             echo "$1" "$2"
             git -C "$d/src" rev-parse --sq --symbolic --not HEAD
             echo
             rm -rf "$d"
             """#,
             expect: .exact("it's $(echo ran)\nit's $(echo ran)\nit's $(echo ran) -h\n^'HEAD' \n"),
             expectedExit: 0,
             tier: .external),
        // The commands run in the pane's own directory, so every path is absolute.
        Case(id: "git-symlink.deletes-stay-inside",
             script: #"""
             r="$SHELLTEST_TMP/src"
             out="$SHELLTEST_TMP/out"
             mkdir "$out"
             git init -b main "$r" >/dev/null
             git -C "$r" config user.name shelltest
             git -C "$r" config user.email shelltest@example.invalid
             ln -s ../out "$r/dir"
             echo 1 >"$r/x"
             git -C "$r" add .
             git -C "$r" commit -m base >/dev/null
             git -C "$r" switch -c side >/dev/null 2>&1
             rm "$r/dir"
             mkdir "$r/dir"
             echo new >"$r/dir/f"
             echo 2 >"$r/x"
             git -C "$r" add -A
             git -C "$r" commit -m side >/dev/null
             git -C "$r" switch main >/dev/null 2>&1
             echo 3 >"$r/x"
             git -C "$r" commit -a -m main >/dev/null
             echo keep >"$out/f"
             for how in --abort --skip; do
               git -C "$r" cherry-pick side >/dev/null 2>&1
               picked=$?
               git -C "$r" cherry-pick "$how" >/dev/null 2>&1
               echo "$how $picked $? $(cat "$out/f" 2>&1)"
             done
             git -C "$r" switch side >/dev/null 2>&1
             rm "$r/dir/f"
             rmdir "$r/dir"
             ln -s ../out "$r/dir"
             git -C "$r" rm -f dir/f >/dev/null 2>&1
             echo "rm $? $(cat "$out/f" 2>&1) [$(git -C "$r" ls-files dir)]"
             git -C "$r" reset >/dev/null 2>&1
             git -C "$r" switch --orphan fresh >/dev/null 2>&1
             echo "orphan $? $(cat "$out/f" 2>&1) [$(git -C "$r" ls-files)]"
             """#,
             expect: .exact("--abort 1 0 keep\n--skip 1 0 keep\nrm 0 keep []\norphan 0 keep []\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-pipeline.clone-stdout-clean",
             script: "d=$(mktemp -d); git init \"$d/src\" >/dev/null; git -C \"$d/src\" config user.name shelltest; git -C \"$d/src\" config user.email shelltest@example.invalid; echo seed >\"$d/src/seed\"; git -C \"$d/src\" add seed; git -C \"$d/src\" commit -m seed >/dev/null; n=$(git clone --progress \"$d/src\" \"$d/dst\" | wc -c); rm -rf \"$d\"; echo \"$n\"",
             expect: .exact("0\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-pipeline.quiet-stderr-clean",
             script: "d=$(mktemp -d); git init \"$d/src\" >/dev/null; git clone -q \"$d/src\" \"$d/dst\" 2>\"$d/status\"; n=$(wc -c <\"$d/status\"); rm -rf \"$d\"; echo \"$n\"",
             expect: .exact("0\n"),
             expectedExit: 0,
             tier: .external),
        Case(id: "git-pipeline.auth-error-stderr",
             script: "git --password clone /definitely/not/a/repository | wc -c",
             expect: .exact("0\n"),
             expectedExit: 0,
             tier: .external),
    ]
}

#endif
