#if !CHINA_BUILD
//
//  AIProviderModel+Reasoning.swift
//  rootshell
//

import Foundation

extension AIProviderModel {
    private var customProvider: CustomProviderConfig? {
        AICredentialsManager.shared.customProvider(for: id).flatMap { $0.isEnabled ? $0 : nil }
    }

    /// Reasoning levels to offer for this model, lowest first.
    var reasoningLadder: [AIReasoningEffort] {
        // Custom endpoints win over built-in ids, as in `createProvider`.
        if let customProvider {
            return customProvider.apiFormat == .anthropicMessages
                ? [.low, .medium, .high] : [.off, .minimal, .low, .medium, .high]
        }
        switch source {
        case .openAI: return AIReasoningEffort.openAILadder(for: id)
        case .chatGPT: return ChatGPTReasoningSettings.ladder(for: id).sorted()
        case .anthropic: return AIReasoningEffort.anthropicLadder(for: id)
        case .bedrock:
            return AIReasoningEffort.anthropicLadder(for: BedrockModelMapping.anthropicFamilyID(internalID: id) ?? id)
        case .google: return AIReasoningEffort.geminiLadder(for: id)
        case .openRouter: return [.off, .minimal, .low, .medium, .high, .xhigh]
        case .customEndpoint, .manual: return [.off, .minimal, .low, .medium, .high]
        }
    }

    /// The lowest level the model is known to accept. nil for OpenRouter and custom endpoints,
    /// where any level could be rejected or turn reasoning on in a model that skips it.
    var fastestReasoning: AIReasoningEffort? {
        switch source {
        case _ where customProvider != nil: return nil
        case .openRouter, .customEndpoint, .manual: return nil
        default: return reasoningLadder.first
        }
    }

    /// Resolves a stored choice, empty meaning the fastest, against this model's ladder.
    func reasoning(forStored value: String) -> AIReasoningEffort? {
        guard let effort = AIReasoningEffort(rawValue: value) else { return fastestReasoning }
        return AIReasoningEffort.clampDown(effort, to: reasoningLadder)
    }
}
#endif
