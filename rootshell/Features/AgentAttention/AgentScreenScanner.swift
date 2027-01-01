//
//  AgentScreenScanner.swift
//  rootshell
//

import Foundation

/// Only copied terminal text and value state cross the actor boundary.
/// Recheck the context on return. In particular, an OSC command can finish
/// while both the old and new pane identities are nil.
nonisolated struct AgentScanContext: Equatable, Sendable {
    var revision: UInt64 = 0
    var agentID: String?
    var taskID: String?
    var excluded: Set<String> = []
    var external = false
    var checkIdleProgram = false
    var detectAgents = true
    var taskFamilies: Set<TaskFamily> = []
    var includePrompt = false
    var blocked = false
    var inStartupGrace = false
    var rebuilding = false
    var settling = false
    var title = ""
    var progress = ""
}

nonisolated struct AgentScanResult: Sendable {
    enum TaskMatch: Sendable {
        case skip, noMatch, reset
        case observed(id: String, classification: AgentClassification, prompt: String?, progress: String?)
    }

    let lines: [String]
    let hadMultiplexerChrome: Bool
    var agentID: String?
    var classification: AgentClassification?
    var present = false
    var task: TaskMatch = .skip
    var prompt: String?
    var elapsed: TimeInterval?
    var fleet: [AgentFleetRows.Row] = []
    var waitingCount: Int?
}

/// Serial, independent of MainActor. In particular, never pass an Agent
/// (which contains compiled Regex values) or a live surface to this actor.
actor AgentScreenScanner {
    // Compile lazily on this actor, never in the center's initializer.
    private lazy var manifest = AgentDetectionManifest.makeBundled()
    private lazy var elapsedPattern = #/\((?:(\d+)h )?(?:(\d+)m )?(\d+)s(?: [·•]|\))/#

    enum TitleMatch: Sendable {
        case identified(String)
        case classified(AgentClassification)
    }

    func matchTitle(
        _ title: String, progress: String, agentID: String?, excluded: Set<String>
    ) -> TitleMatch? {
        guard !Task.isCancelled else { return nil }
        if let agentID, let held = manifest.agent(withID: agentID) {
            return manifest.classifyTitleOnly(agent: held, title: title, progress: progress)
                .map(TitleMatch.classified)
        }
        return manifest.identifyAgent(fromTitle: title, excluding: excluded).map { .identified($0.id) }
    }

    func scan(text: String, columns: Int, alternate: Bool, context: AgentScanContext) -> AgentScanResult {
        let reported = context.external && context.agentID != nil
        var lines = text.components(separatedBy: "\n")
        if !reported {
            while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        }
        let input = AgentDetectionInput(
            lines: lines, oscTitle: context.title, oscProgress: context.progress, altScreenActive: alternate)
        var result = AgentScanResult(
            lines: reported ? input.lines : lines, hadMultiplexerChrome: input.hadMultiplexerChrome)
        let held = context.agentID.flatMap { manifest.agent(withID: $0) }
        if reported {
            // External reports own state. Only fleet rows and an idle
            // program's continued presence can be inferred from its screen.
            // One that clears its own record is there until another agent
            // titles the pane: killed, it leaves the record behind. Its
            // screen may only be talking about that agent.
            result.present = !context.checkIdleProgram || alternate || held.map {
                $0.clearsProgramStatus
                    ? manifest.identifyAgent(fromTitle: context.title, excluding: context.excluded) == nil
                    : manifest.agentStillPresent($0, in: input)
            } == true
        } else {
            let agent: AgentDetectionManifest.Agent?
            if let held {
                agent = manifest.supersedingAgent(held, in: input, excluding: context.excluded) ?? held
            } else if context.detectAgents && !context.external {
                agent = manifest.identifyAgent(from: input, excluding: context.excluded)
            } else {
                agent = nil
            }
            guard let agent else {
                result.task = matchTask(input, context: context)
                return result
            }
            result.agentID = agent.id
            // A switch starts splash-screen grace. First identification
            // still classifies the very frame that established identity.
            guard !context.inStartupGrace, held == nil || held?.id == agent.id else { return result }

            // Only live, anchored blockers can beat an animating title.
            // Whole-transcript blockers can be long-answered questions.
            let (screen, full) = manifest.classifyScreenAndFull(agent: agent, input: input)
            let live = screen.visibleBlocker && AgentDetectionRegions.isLiveAnchored(screen.matchedRuleRegion)
            // An agent known only by its title has no screen rule to hold or
            // clear a blocker, so its title does both.
            let match = live || (context.blocked && !agent.isTitleOnly) ? screen : full
            result.classification = match

            // OSC titles can outlive the process. Only visible screen rules
            // or a strict identity check establish presence here.
            let osc = match.matchedRuleRegion == "osc_title" || match.matchedRuleRegion == "osc_progress"
            let visible = match.matchedRuleID != nil && !osc
                && (match.visibleIdle || match.visibleBlocker || match.visibleWorking || match.skipStateUpdate)
            result.present = visible || manifest.agentStillPresent(agent, in: input)
            if match.state == .blocked {
                if context.includePrompt {
                    result.prompt = AgentPromptSummary.summarize(lines: input.lines, cols: columns)
                }
            } else {
                result.elapsed = screenElapsed(in: lines)
            }
        }
        result.fleet = AgentFleetRows.rows(in: input.lines)
        result.waitingCount = AgentFleetRows.waitingCount(in: input)
        return result
    }

    private func matchTask(
        _ input: AgentDetectionInput, context: AgentScanContext
    ) -> AgentScanResult.TaskMatch {
        let families = context.taskFamilies
        // Never turn a restore replay or a resize repaint into a fresh prompt.
        guard !families.isEmpty, !context.rebuilding, !context.settling else { return .skip }
        guard !input.altScreenIsAgentOwned else { return .noMatch }

        var cache = AgentDetectionManifest.RegionCache(input: input)
        let held = manifest.tasks.first { $0.id == context.taskID }
        let entry: AgentDetectionManifest.Agent
        let classification: AgentClassification
        if families.contains(.prompts), let overlay = manifest.promptOverlay(input: input, cache: &cache) {
            // A blocked prompt outranks a held build but keeps its identity.
            entry = held ?? overlay.task
            classification = overlay.classification
        } else if let held {
            guard let match = manifest.classifyTask(held, input: input, cache: &cache) else { return .noMatch }
            entry = held
            classification = match
        } else if context.taskID != nil {
            return .reset
        } else if let hit = manifest.identifyTask(from: input, families: families, cache: &cache) {
            entry = hit.task
            classification = hit.classification
        } else {
            return .skip
        }

        let prompt = input.lines.last(where: { !$0.allSatisfy(\.isWhitespace) })?
            .trimmingCharacters(in: .whitespaces)
        let progress = classification.state == .working
            ? manifest.taskProgress(for: entry, input: input, cache: &cache)
            : nil
        return .observed(id: entry.id, classification: classification, prompt: prompt, progress: progress)
    }

    /// The lowest timer belongs to the live status line. Claude uses
    /// "(2m 49s · …" or "(9m 3s)" and Codex uses "(6s • …".
    private func screenElapsed(in lines: [String]) -> TimeInterval? {
        for line in lines.reversed() {
            guard line.utf8.contains(UInt8(ascii: "(")),
                  let match = line.firstMatch(of: elapsedPattern),
                  let elapsed = AgentElapsedFormat.screenTimer(
                      hours: match.output.1, minutes: match.output.2, seconds: match.output.3)
            else { continue }
            return elapsed
        }
        return nil
    }
}
