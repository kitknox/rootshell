import XCTest

final class DictationCleanupTests: XCTestCase {
    private func accept(_ reply: String, for transcript: String,
                        style: DictationFormatter.Style = .agent) -> String? {
        DictationCleanupRequest(transcript: transcript, style: style).accepted(reply)
    }

    // MARK: - Replies

    func testAcceptsCorrections() {
        XCTAssertEqual(accept("kubectl get pods -n kube-system",
                              for: "cube control get pods dash n cube system", style: .command),
                       "kubectl get pods -n kube-system")
        XCTAssertEqual(accept("Fix the login bug at three.",
                              for: "um fix the log in bug at two no wait three"),
                       "Fix the login bug at three.")
    }

    func testAcceptsShortPhrasesCorrectedFromScrollback() {
        XCTAssertEqual(accept("feature/login-fix", for: "feature log in fix", style: .command), "feature/login-fix")
        XCTAssertEqual(accept("nginx", for: "engine x", style: .command), "nginx")
        XCTAssertEqual(accept("PgBouncer", for: "peg bouncer"), "PgBouncer")
    }

    func testAcceptsDescribedCommands() {
        let command = "git for-each-ref --sort=-committerdate --format='%(committerdate:short) %(refname:short)' refs/heads"
        XCTAssertEqual(accept(command, for: "list branches by date", style: .command), command)
        XCTAssertEqual(accept("find . -size +10M \\\n  | sort", for: "find big files", style: .command),
                       "find . -size +10M | sort")
        XCTAssertNil(accept(command, for: "list branches by date newest first please", style: .agent))
    }

    func testRejectsAnswers() {
        XCTAssertNil(accept("Sure! Here is a plan to repair authentication across your application: first, inspect the handler.",
                            for: "fix the login bug"))
        XCTAssertNil(accept("I can't help with that request because I lack access.",
                            for: "why does the login test fail on main when tests run twice"))
        XCTAssertNil(accept("", for: "fix the login bug"))
    }

    func testRejectsCommandsThatWouldActOnTheirOwn() {
        XCTAssertNil(accept("ls -la\nrm -rf /", for: "LS dash LA", style: .command))
        XCTAssertEqual(accept("ls\r\n", for: "LS", style: .command), "ls")
        XCTAssertNil(accept("fix \u{1B}[2J this", for: "fix this"))
        XCTAssertNil(accept("fix\u{03} this", for: "fix this"))
    }

    func testUnwrapsQuotedReplies() {
        XCTAssertEqual(accept("```bash\ngit status\n```", for: "git status", style: .command), "git status")
        XCTAssertEqual(accept("`git status`", for: "git status", style: .command), "git status")
        XCTAssertEqual(accept("echo `date` `whoami`", for: "echo date whoami", style: .command), "echo `date` `whoami`")
        XCTAssertEqual(accept("<transcript>\nHello there.\n</transcript>", for: "hello there"), "Hello there.")
    }

    func testUnspacedScriptsCountCharacters() {
        XCTAssertEqual(accept("修复登录错误。", for: "修复登陆错误"), "修复登录错误。")
        XCTAssertNil(accept("好的,我会马上开始处理这个问题", for: "修复登陆错误然后运行测试"))
    }

    // MARK: - Prompt

    func testPromptCarriesOnlyWhatWasAllowed() {
        var request = DictationCleanupRequest(transcript: "engine x", style: .command)
        XCTAssertFalse(request.userMessage.contains("<terminal_output>"))
        XCTAssertFalse(request.userMessage.contains("<vocabulary>"))
        request.terminalOutput = "nginx.conf"
        request.vocabulary = ["nginx"]
        XCTAssertTrue(request.userMessage.contains("<terminal_output>\nnginx.conf\n</terminal_output>"))
        XCTAssertTrue(request.userMessage.hasSuffix("<transcript>\nengine x\n</transcript>"))
    }

    // MARK: - Steps

    func testOnlyDictatedTextIsSentForCleanup() {
        let formatter = DictationFormatter(.init(style: .agent, voiceCommands: true, quickReplies: true))
        XCTAssertEqual(formatter.steps(for: "Press enter."), [.init(action: .submit)])
        XCTAssertEqual(formatter.steps(for: "yes"), [.init(action: .text("y"))])
        XCTAssertEqual(formatter.steps(for: "run the tests and press enter"),
                       [.init(action: .text("run the tests"), raw: "run the tests"), .init(action: .submit)])
        XCTAssertEqual(formatter.steps(for: "main"), [.init(action: .text("main"), raw: "main")])
    }

    // MARK: - Reasoning levels

    func testReasoningLadders() {
        XCTAssertEqual(AIReasoningEffort.anthropicLadder(for: "claude-haiku-5-5").first, .off)
        XCTAssertEqual(AIReasoningEffort.anthropicLadder(for: "claude-opus-5-6").first, .low)
        XCTAssertEqual(AIReasoningEffort.openAILadder(for: "gpt-6-luna").first, .off)
        XCTAssertEqual(AIReasoningEffort.openAILadder(for: "gpt-6.2-sol").first, .low)
        XCTAssertEqual(AIReasoningEffort.geminiLadder(for: "gemini-3-flash-preview").first, .minimal)
        XCTAssertEqual(AIReasoningEffort.geminiLadder(for: "gemini-3.1-pro-preview").first, .low)
        XCTAssertEqual(AIReasoningEffort.clampDown(.max, to: [.low, .medium, .high]), .high)
        XCTAssertEqual(AIReasoningEffort.clampDown(.off, to: [.low, .medium]), .low)
    }
}

final class TerminalSecretRedactorTests: XCTestCase {
    private func assertRemoved(_ secret: String, from line: String, file: StaticString = #filePath, line number: UInt = #line) {
        let result = TerminalSecretRedactor.redact(line)
        XCTAssertFalse(result.contains(secret), result, file: file, line: number)
        XCTAssertTrue(result.contains(TerminalSecretRedactor.mark), result, file: file, line: number)
    }

    func testRemovesKnownTokens() {
        // Assembled so secret scanners don't flag this file.
        let body = "Ab3dE5gH7jK9mN1pQ3sT5vW7"
        for prefix in ["sk-" + "ant-api03-", "gh" + "p_", "github" + "_pat_", "glpat" + "-", "xox" + "b-", "npm" + "_", "tskey" + "-auth-"] {
            assertRemoved(prefix + body, from: "using \(prefix + body) now")
        }
        assertRemoved("AKIA" + "IOSFODNN7EXAMPLE", from: "id AKIA" + "IOSFODNN7EXAMPLE")
        assertRemoved("eyJhbGciOi" + "JIUzI1NiJ9", from: "jwt eyJhbGciOi" + "JIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl")
    }

    func testRemovesNamedValues() {
        assertRemoved("hunter2", from: "export DB_PASSWORD=hunter2")
        assertRemoved("hunter2 two", from: #"{"password": "hunter2 two", "user": "kit"}"#)
        assertRemoved("hunter2", from: "api_key: hunter2")
        assertRemoved("hunter2", from: "[sudo] password for kit: hunter2")
        assertRemoved("482913", from: "Verification code: 482913")
        assertRemoved("hunter2", from: "deploy --db-password hunter2 --force")
        assertRemoved("hunter2", from: "sshpass -p hunter2 ssh host")
        assertRemoved("hunter2", from: "mysql -u root -phunter2 app")
        assertRemoved("hunter2", from: "curl -u kit:hunter2 https://host")
        assertRemoved("hunter2", from: "git clone https://kit:hunter2@host/repo.git")
        assertRemoved("abcdefghij", from: "Authorization: Bearer abcdefghij")
        assertRemoved("sid=abc", from: "Set-Cookie: sid=abc; Path=/")
    }

    func testRemovesPrivateKeysCutByScrollback() {
        let begin = "-----BEGIN OPENSSH " + "PRIVATE KEY-----", end = "-----END OPENSSH " + "PRIVATE KEY-----"
        let body = "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ"
        assertRemoved(body, from: "\(begin)\n\(body)\n\(end)\n$ ls")
        assertRemoved(body, from: "\(begin)\n\(body)\n")
        assertRemoved(body, from: "\(body)\n\(end)\n$ ls")
        XCTAssertTrue(TerminalSecretRedactor.redact("\(begin)\n\(body)\n\(end)\n$ ls").hasSuffix("$ ls"))
    }

    func testRemovesRandomStrings() {
        assertRemoved("wJ9lrXUt7FEMIK7MDzQ4kbPxRfiCY", from: "x wJ9lrXUt7FEMIK7MDzQ4kbPxRfiCY")
        assertRemoved("d41d8cd98f00b204e9800998ecf8427e", from: "md5 d41d8cd98f00b204e9800998ecf8427e")
    }

    func testKeepsOrdinaryOutput() {
        let output = """
        ~/Development/rootshell main $ git checkout feature/dictation-cleanup-2026
        Switched to branch 'feature/dictation-cleanup-2026'
        rootshell/Features/Dictation/Core/DictationFormatter.swift:120:5: error: cannot find 'x'
        PWD=/Users/kit/Development OLDPWD=/tmp
        kubectl get pods -n kube-system
        coredns-5d78c9869d-abcde   1/1   Running
        testAcceptsShortPhrasesCorrectedFromScrollback passed (0.002 seconds)
        10.0.0.12 deploy@build-01.example.internal 393f3adb
        """
        XCTAssertEqual(TerminalSecretRedactor.redact(output), output)
    }

    func testRemovesExtraStrings() {
        XCTAssertEqual(TerminalSecretRedactor.redact("Hi Alice", extra: ["alice"]), "Hi " + TerminalSecretRedactor.mark)
    }
}
