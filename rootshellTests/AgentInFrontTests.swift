import XCTest

final class AgentInFrontTests: XCTestCase {
    /// Plain SSH: no shell integration, nothing reports the foreground program.
    private func plain(focus: Bool, reported: String? = nil) -> AgentInFront {
        AgentInFront(reported: reported, seen: "Claude Code", seenReportsFocus: true, focusReporting: focus)
    }

    func testAgentRunning() {
        XCTAssertEqual(plain(focus: true).name, "Claude Code")
        XCTAssertEqual(plain(focus: true, reported: "Claude Code").name, "Claude Code")
        XCTAssertEqual(AgentInFront(reported: "Codex").name, "Codex", "a report needs nothing else")
    }

    func testBarePromptAfterTheAgentQuit() {
        // A starship prompt: the old title and screen still say Claude Code.
        XCTAssertNil(plain(focus: false).name)
        XCTAssertNil(plain(focus: false, reported: "Claude Code").name, "killed without clearing its record")
    }

    func testPromptOverSSHFromALocalShell() {
        // The local shell reports ssh, whatever runs on the far side.
        var front = plain(focus: false)
        front.program = .other
        XCTAssertNil(front.name)
        front.focusReporting = true
        XCTAssertEqual(front.name, "Claude Code")
    }

    func testShellReportsWin() {
        var front = plain(focus: true, reported: "Claude Code")
        front.program = .shell(isInstant: true)
        XCTAssertNil(front.name)
        front.external = "Claude Code"
        XCTAssertNil(front.name)
    }

    func testPolledShellGivesWayToAReport() {
        XCTAssertEqual(AgentInFront(program: .shell(isInstant: false), reported: "Codex").name, "Codex")
        XCTAssertNil(AgentInFront(program: .shell(isInstant: false), external: "Codex", seen: "Codex").name)
    }

    func testProgramNameAndMultiplexers() {
        XCTAssertEqual(AgentInFront(program: .agent("Codex")).name, "Codex")
        XCTAssertEqual(AgentInFront(program: .other, external: "Codex").name, "Codex")
        // tmux inside the pane keeps the agent's modes to itself.
        var front = plain(focus: false)
        front.alternateScreen = true
        XCTAssertEqual(front.name, "Claude Code")
        XCTAssertNil(AgentInFront(program: .other).name)
        front = plain(focus: false)
        front.isProjected = true
        XCTAssertEqual(front.name, "Claude Code")
    }

    func testAgentsThatNeverReportFocusAreKept() {
        XCTAssertEqual(AgentInFront(seen: "Pi", seenReportsFocus: false, focusReporting: false).name, "Pi")
    }
}
