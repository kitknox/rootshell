//
//  AgentInFront.swift
//  rootshell
//
//  Whether a coding agent is what the user would be typing to right now.
//

import Foundation

/// What a pane knows about its foreground, strongest first. The inbox may keep showing an agent
/// that quit; input has to stop treating the pane as one the moment the shell is back.
nonisolated struct AgentInFront: Equatable, Sendable {
    enum Program: Equatable, Sendable {
        /// The shell is at a prompt. `isInstant` sources report the change as it happens; the
        /// others are polled, so an agent that has just started can be ahead of them.
        case shell(isInstant: Bool)
        case agent(String)
        /// Something else, such as `node`, `ssh` or an editor.
        case other
    }

    /// The pane's own foreground program, where anything reports it.
    var program: Program?
    /// A tmux, herdr or Rex pane. Its server reports the program, and its modes may not reach us.
    var isProjected = false
    /// An agent with a live OSC 7501 record.
    var reported: String?
    /// The agent herdr or Rex says the pane runs.
    var external: String?
    /// The agent the title or screen points to. Both can outlive it: Claude Code leaves its title
    /// behind, and its last screen stays above the prompt.
    var seen: String?
    /// That agent turns on focus reporting while it runs, and off as it exits.
    var seenReportsFocus = false
    var focusReporting = false
    /// A full-screen program, often a multiplexer, whose modes are its own rather than the agent's.
    var alternateScreen = false

    var name: String? {
        if program == .shell(isInstant: true) { return nil }
        // Holds for a report as well: an agent that was killed never clears its record.
        let hasExited = !isProjected && !alternateScreen && !focusReporting
        if let reported, !(hasExited && reported == seen && seenReportsFocus) { return reported }
        if case .agent(let name) = program { return name }
        if case .shell = program { return nil }
        if let external { return external }
        return hasExited && seenReportsFocus ? nil : seen
    }

    /// Agents measured to turn focus reporting on at launch and off on exit.
    static let focusReportingAgents: Set<String> = ["claude", "codex", "grok"]
}
