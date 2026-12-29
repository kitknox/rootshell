#if canImport(FluidAudio) && !CHINA_BUILD
//
//  DictationCleanupService.swift
//  rootshell
//
//  Sends one transcript to the chosen AI model and returns the edited text.
//

import Foundation
import os

enum DictationCleanupError: LocalizedError {
    case unavailable, timedOut, rejected

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "The cleanup model is not set up")
        case .timedOut: String(localized: "Cleanup took too long")
        case .rejected: String(localized: "The edit changed too much")
        }
    }
}

@MainActor
enum DictationCleanupService {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "DictationCleanup")

    /// The chosen model, if a provider on this device still offers it. For display and quick
    /// checks; `clean` looks it up again before sending anything.
    static var model: AIProviderModel? {
        let id = SettingsStore.shared.get(Settings.Dictation.cleanupModel)
        guard !id.isEmpty else { return nil }
        if let resolved, resolved.id == id, isStillListed(resolved) { return resolved }
        _ = credentialsObserver
        resolved = offeredModel
        return resolved
    }

    /// Reads the credentials, so never stale: a model removed from a local server must not fall
    /// through to a cloud provider in `createProvider`.
    private static var offeredModel: AIProviderModel? {
        let id = SettingsStore.shared.get(Settings.Dictation.cleanupModel)
        return id.isEmpty ? nil : AICredentialsManager.shared.allAvailableModels.first { $0.id == id }
    }

    /// Lists users edit without a credentials notice.
    private static func isStillListed(_ model: AIProviderModel) -> Bool {
        let credentials = AICredentialsManager.shared
        switch model.source {
        case .customEndpoint, .manual: return credentials.customProvider(for: model.id)?.isEnabled == true
        case .openRouter: return credentials.isOpenRouterFavorite(model.id)
        default: return true
        }
    }

    /// Listing models reads the keychain, and the dictation views redraw with the mic level.
    private static var resolved: AIProviderModel?
    private static let credentialsObserver = NotificationCenter.default.addObserver(
        forName: .aiCredentialsChanged, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { resolved = nil }
    }

    /// Whether phrases of this style are sent. Hands-Free runs what it types, so a shell command
    /// a model edited would run before anyone saw it.
    static func applies(to style: DictationFormatter.Style, mode: DictationCommitMode) -> Bool {
        let settings = SettingsStore.shared
        guard settings.get(Settings.Dictation.cleanupEnabled) else { return false }
        if style == .command {
            guard mode != .handsFree, settings.get(Settings.Dictation.cleanupCommands) else { return false }
        }
        return model != nil
    }

    /// A low-cost model to start with: from the AI Agent's provider when it has one.
    static var suggestedModelID: String? {
        let credentials = AICredentialsManager.shared
        let models = credentials.allAvailableModels
        let agent = models.first { $0.id == credentials.globalSelectedModelID }
        return (models.first { $0.tier == .budget && $0.source == agent?.source }
            ?? models.first { $0.tier == .budget }
            ?? agent ?? models.first)?.id
    }

    static func clean(_ job: DictationDelivery.CleanupJob) async throws -> String {
        let settings = SettingsStore.shared
        let target = job.target
        var request = DictationCleanupRequest(transcript: job.raw, style: job.style)
        request.level = settings.get(Settings.Dictation.cleanupLevel)
        request.agentName = target?.dictationAgentName
        request.vocabulary = settings.get(Settings.Dictation.vocabulary)
            .compactMap { DictationVocabulary.parse($0)?.term }
        request.preceding = String(job.preceding.suffix(600))
        request.instructions = settings.get(Settings.Dictation.cleanupInstructions)
        if settings.get(Settings.Dictation.cleanupTerminalOutput), let output = target?.dictationRecentOutput {
            request.terminalOutput = await redacted(output, extra: RedactionManager.shared.needleStrings)
        }

        // Checked after the last wait before the request: the user can cancel, switch cleanup or
        // its context off, or remove the model at any time.
        try Task.checkCancellation()
        if !settings.get(Settings.Dictation.cleanupTerminalOutput) { request.terminalOutput = nil }
        resolved = offeredModel
        guard applies(to: job.style, mode: job.mode), let model = resolved,
              let provider = AICredentialsManager.shared.createProvider(forModelID: model.id) else {
            throw DictationCleanupError.unavailable
        }
        let effort = model.reasoning(forStored: settings.get(Settings.Dictation.cleanupReasoning))
        provider.reasoningEffort = effort

        let started = ContinuousClock.now
        // Reasoning above low needs longer than a quick edit.
        let patience = (effort ?? .low) > .low ? 2 : 1
        let reply = try await send(request, provider: provider, timeout: .seconds((job.mode == .preview ? 15 : 6) * patience))
        guard let text = request.accepted(ThinkingParser.parse(reply).text) else {
            logger.error("Cleanup reply rejected")
            throw DictationCleanupError.rejected
        }
        logger.debug("Cleanup finished in \(ContinuousClock.now - started, privacy: .public)")
        return text
    }

    /// Returns at the deadline even if the provider is slow to notice it was cancelled.
    private static func send(
        _ request: DictationCleanupRequest, provider: any AIProvider, timeout: Duration
    ) async throws -> String {
        let (results, continuation) = AsyncStream.makeStream(of: Result<String, any Error>.self)
        let work = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let response = try await provider.sendMessage(
                    messages: [.user(request.userMessage)], systemPrompt: request.systemPrompt, tools: [])
                switch response.content {
                case .text(let text), .textAndToolCalls(let text, _):
                    // A cut-off edit would silently drop the end of what was said.
                    let whole = response.finishReason != .length
                    continuation.yield(whole ? .success(text) : .failure(DictationCleanupError.rejected))
                case .toolCalls:
                    continuation.yield(.failure(DictationCleanupError.rejected))
                }
            } catch {
                continuation.yield(.failure(error))
            }
        }
        let deadline = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            continuation.yield(.failure(DictationCleanupError.timedOut))
        }
        defer {
            deadline.cancel()
            work.cancel()
            provider.cancel()
        }
        for await result in results { return try result.get() }
        throw CancellationError()
    }

    @concurrent
    private nonisolated static func redacted(_ output: String, extra: [String]) async -> String {
        let clean = TerminalSecretRedactor.redact(output, extra: extra)
        var lines: [Substring] = []
        for line in clean.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.prefix(upTo: line.lastIndex { !$0.isWhitespace }.map(line.index(after:)) ?? line.startIndex)
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed)
        }
        // Whole lines from the end; the newest output matters most.
        var size = 0
        let recent = lines.reversed().prefix { line in
            size += line.count + 1
            return size <= 8_000
        }
        return recent.reversed().joined(separator: "\n")
    }
}
#endif
