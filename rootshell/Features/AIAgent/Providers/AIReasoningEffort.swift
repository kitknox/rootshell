//
//  AIReasoningEffort.swift
//  rootshell
//
//  Reasoning levels shared by every AI provider, and the ladder each model accepts.
//

import Foundation

/// Raw values are the wire vocabulary for OpenAI's `reasoning.effort`; other providers map from it.
nonisolated enum AIReasoningEffort: String, Codable, CaseIterable, Sendable, Comparable {
    /// No reasoning, where the model allows turning it off.
    case off = "none"
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .minimal: return "Minimal"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "X-High"
        case .max: return "Max"
        }
    }

    /// Canonical ordering = declaration order.
    private var ordinal: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    static func < (lhs: AIReasoningEffort, rhs: AIReasoningEffort) -> Bool {
        lhs.ordinal < rhs.ordinal
    }

    /// Snaps a requested effort down to the nearest level the ladder supports;
    /// floor is the lowest supported level.
    static func clampDown(_ requested: AIReasoningEffort, to ladder: [AIReasoningEffort]) -> AIReasoningEffort {
        let sorted = ladder.sorted()
        guard let lowest = sorted.first else { return requested }
        return sorted.last { $0 <= requested } ?? lowest
    }

    // MARK: - Ladders

    /// Claude models. Only Haiku accepts `thinking: disabled`; the others return a 400.
    static func anthropicLadder(for modelID: String) -> [AIReasoningEffort] {
        let levels: [AIReasoningEffort] = [.low, .medium, .high, .xhigh, .max]
        return modelID.hasPrefix("claude-haiku-5-5") ? [.off] + levels : levels
    }

    /// OpenAI API models. GPT-6.2 rejects `none`, and documents no levels above high.
    static func openAILadder(for modelID: String) -> [AIReasoningEffort] {
        modelID.hasPrefix("gpt-6-luna") ? [.off, .low, .medium, .high, .xhigh, .max] : [.low, .medium, .high]
    }

    static func geminiLadder(for modelID: String) -> [AIReasoningEffort] {
        if modelID.hasPrefix("gemini-2.5-flash") { return [.off, .low, .medium, .high] }
        if modelID.hasPrefix("gemini-2.5") || modelID.contains("-pro") { return [.low, .medium, .high] }
        return [.minimal, .low, .medium, .high]
    }

    /// Gemini 2.5 takes a token budget instead of a level; the values match Google's own mapping.
    var geminiThinkingBudget: Int {
        switch self {
        case .off: return 0
        case .minimal, .low: return 1_024
        case .medium: return 8_192
        case .high, .xhigh, .max: return 24_576
        }
    }
}
