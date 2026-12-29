//
//  DictationTarget.swift
//  rootshell
//

import Foundation

/// How recognized speech reaches the terminal.
nonisolated enum DictationCommitMode: String, CaseIterable, Sendable {
    /// Held in the pane until Insert; nothing reaches the shell on its own.
    case preview
    /// Each phrase is inserted when you pause.
    case live
    /// Each phrase is inserted and submitted with Return when you pause.
    case handsFree
}

/// Where dictated text goes. The terminal pane that had focus when listening began.
@MainActor
protocol DictationTarget: AnyObject {
    var dictationCanReceive: Bool { get }
    /// Name of a coding agent running in the pane, for automatic prompt formatting.
    var dictationAgentName: String? { get }
    /// Recent visible text, used to boost identifiers the speaker is likely to say.
    var dictationScreenText: String? { get }
    /// Recent terminal output with scrollback, unredacted. nil where there is no terminal.
    var dictationRecentOutput: String? { get }
    /// Changes whenever input reaches the target, dictation's own included.
    var dictationInputGeneration: UInt64 { get }
    /// Changes only for input that is not dictation's own, even input dictation sends late.
    var dictationExternalGeneration: UInt64 { get }
    /// What unsent text belongs to, so it waits there while another target is in use.
    /// nil lets it go with the target.
    var dictationDraftOwner: AnyObject? { get }
    func dictationInsert(_ text: String)
    func dictationSubmit()
    func dictationSend(_ key: DictationKey)
    func dictationDeleteBackward(_ count: Int)
    /// A text field's own formatting under Auto; nil keeps Auto's terminal choice.
    var dictationPreferredStyle: DictationFormatter.Style? { get }
    /// False where Return submits a form, so hands-free only types.
    var dictationAllowsAutoSubmit: Bool { get }
}

extension DictationTarget {
    var dictationPreferredStyle: DictationFormatter.Style? { nil }
    var dictationAllowsAutoSubmit: Bool { true }
    var dictationRecentOutput: String? { nil }
    var dictationExternalGeneration: UInt64 { dictationInputGeneration }
    var dictationDraftOwner: AnyObject? { nil }
}
