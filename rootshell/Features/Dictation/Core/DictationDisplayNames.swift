#if canImport(FluidAudio) && !CHINA_BUILD
//
//  DictationDisplayNames.swift
//  rootshell
//

import Foundation

extension DictationModel {
    var displayName: String {
        switch self {
        case .parakeetV3: String(localized: "Parakeet v3")
        case .parakeetUltra: String(localized: "Parakeet Ultra")
        case .parakeetRedux: String(localized: "Parakeet Redux")
        case .parakeetV2English: String(localized: "Parakeet v2")
        case .senseVoice: String(localized: "SenseVoice")
        }
    }

    var summary: String {
        switch self {
        case .parakeetV3: String(localized: "25 European languages. The balanced default.")
        case .parakeetUltra: String(localized: "Same languages as v3, most accurate, largest download.")
        case .parakeetRedux: String(localized: "Same languages as v3, smallest download, slightly less accurate.")
        case .parakeetV2English: String(localized: "English only, strongest English recall.")
        case .senseVoice: String(localized: "Chinese, Cantonese, Japanese, Korean and English. No vocabulary boost.")
        }
    }
}

nonisolated extension DictationModel {
    /// ISO 639 codes this model recognizes.
    var languages: [String] {
        switch self {
        case .parakeetV3, .parakeetUltra, .parakeetRedux: DictationLanguages.european
        case .parakeetV2English: ["en"]
        case .senseVoice: DictationLanguages.senseVoice
        }
    }

    /// The model to switch to when `language` is chosen and this one can't recognize it.
    func model(for language: String) -> DictationModel {
        guard !language.isEmpty, !languages.contains(language) else { return self }
        return DictationLanguages.senseVoice.contains(language) ? .senseVoice : .parakeetV3
    }
}

extension DictationCommitMode {
    var displayName: String {
        switch self {
        case .preview: String(localized: "Preview")
        case .live: String(localized: "Live")
        case .handsFree: String(localized: "Hands-Free")
        }
    }

    var summary: String {
        switch self {
        case .preview: String(localized: "Review what you said, then tap Insert or Run. Nothing reaches the terminal on its own.")
        case .live: String(localized: "Each phrase is typed when you pause. Return is never pressed for you.")
        case .handsFree: String(localized: "Each phrase is typed and submitted with Return when you pause. Best for chatting with a coding agent.")
        }
    }
}

extension DictationFormatting {
    var displayName: String {
        switch self {
        case .auto: String(localized: "Automatic")
        case .command: String(localized: "Command")
        case .prose: String(localized: "Prose")
        case .agent: String(localized: "Agent Prompt")
        }
    }

    var summary: String {
        switch self {
        case .auto: String(localized: "Agent Prompt when a coding agent is running in the pane, otherwise Command.")
        case .command: String(localized: "Shell input: spoken symbols like “dash dash help” become --help, lowercase, no trailing period.")
        case .prose: String(localized: "Sentences exactly as recognized, with punctuation.")
        case .agent: String(localized: "Prompts for coding agents: filler words removed, “new line” breaks lines without submitting, and code idioms like “camel case user id”.")
        }
    }
}

extension DictationCleanupLevel {
    var displayName: String {
        switch self {
        case .light: String(localized: "Light", comment: "AI Cleanup level")
        case .standard: String(localized: "Standard", comment: "AI Cleanup level")
        case .concise: String(localized: "Concise", comment: "AI Cleanup level")
        }
    }

    var summary: String {
        switch self {
        case .light: String(localized: "Fixes misheard words, punctuation and fillers. Everything else stays as spoken.")
        case .standard: String(localized: "Also drops false starts, applies “no wait, I meant…”, and formats spoken lists.")
        case .concise: String(localized: "Also tightens rambling sentences.")
        }
    }
}

/// Status text shared by the keyboard page and the HUD.
extension DictationController {
    /// nil when cleanup has nothing to say. Listening shows only what needs the user.
    var cleanupStatus: (text: String, sparkle: Bool)? {
        guard phase == .idle || phase == .listening else { return nil }
        switch delivery.notice {
        case .reviewCommand: return (String(localized: "Check the edited command, then Run"), true)
        case .inputChanged: return (String(localized: "Not sent, because you typed meanwhile"), false)
        case .cleanupFailed(let reason) where phase == .idle && !delivery.isCleaning:
            return (String(localized: "Kept your words: \(reason)"), false)
        default: break
        }
        guard phase == .idle else { return nil }
        if delivery.isCleaning {
            let name = DictationCleanupService.model?.displayName ?? String(localized: "AI")
            return (String(localized: "Cleaning up with \(name)…"), true)
        }
        return delivery.showsCleanedText ? (String(localized: "Cleaned up · Undo restores your words"), true) : nil
    }

    /// What will happen to speech for this pane, and where the text goes to be cleaned up.
    func idleStatus(_ plan: Plan) -> String {
        let style = plan.agentName.flatMap { plan.style == .agent ? String(localized: "Prompt for \($0)") : nil }
            ?? plan.style.displayName
        let cleanup = DictationCleanupService.applies(to: plan.style, mode: plan.mode)
            ? DictationCleanupService.model?.displayName : nil
        return "\(style) · \(plan.mode.displayName) · \(cleanup ?? String(localized: "On device"))"
    }

    /// Text as spoken that has not reached the preview or terminal yet.
    var unsettledText: String {
        let held = delivery.pendingLiveText
        return held.isEmpty || partial.isEmpty ? held + partial : held + " " + partial
    }
}

extension DictationFormatter.Style {
    var displayName: String {
        switch self {
        case .command: String(localized: "Command")
        case .prose: String(localized: "Prose")
        case .agent: String(localized: "Agent Prompt")
        }
    }
}

/// Dictation languages by ISO 639 code.
nonisolated enum DictationLanguages {
    /// Parakeet v3, Ultra and Redux.
    static let european = [
        "en", "de", "es", "fr", "it", "pt", "nl", "pl", "cs", "sk", "sl", "hr", "bg", "ro", "hu",
        "da", "sv", "fi", "et", "lv", "lt", "mt", "el", "ru", "uk",
    ]
    static let senseVoice = ["zh", "yue", "ja", "ko", "en"]
    /// Every language some model recognizes.
    static let codes = european + senseVoice.filter { !european.contains($0) }

    static func name(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}
#endif
