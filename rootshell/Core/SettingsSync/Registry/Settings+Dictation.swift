//
//  Settings+Dictation.swift
//  rootshell
//
//  On-device dictation (FluidAudio Parakeet and SenseVoice) keys. Registered in every build;
//  the feature itself is compiled out of China builds.
//

import Foundation

/// On-device dictation needs FluidAudio, which is not linked into China builds.
nonisolated enum DictationSupport {
    #if canImport(FluidAudio) && !CHINA_BUILD
    static let isCompiled = true
    #else
    static let isCompiled = false
    #endif

    static var isEnabled: Bool { isCompiled && SettingsStore.shared.value(Settings.Dictation.enabled) }
}

/// Speech models offered for dictation: Parakeet for European languages, SenseVoice for CJK.
nonisolated enum DictationModel: String, CaseIterable, Sendable {
    case parakeetV3, parakeetUltra, parakeetRedux, parakeetV2English, senseVoice
}

/// How a transcript is shaped before insertion.
nonisolated enum DictationFormatting: String, CaseIterable, Sendable {
    /// Agent when a coding agent is in the foreground, otherwise command.
    case auto
    /// Shell input: spoken symbols, no sentence punctuation.
    case command
    /// Plain sentences, as recognized.
    case prose
    /// Coding-agent prompts: prose plus filler removal and spoken code idioms.
    case agent
}

nonisolated enum DictationEncoderPrecision: String, CaseIterable, Sendable {
    case int8, int4
}

extension DictationModel: SettingValue {}
extension DictationCommitMode: SettingValue {}
extension DictationFormatting: SettingValue {}
extension DictationEncoderPrecision: SettingValue {}
extension DictationCleanupLevel: SettingValue {}

nonisolated extension Settings {
    enum Dictation {
        static let enabled = SettingKey(
            "dictationEnabled", default: true, group: .dictation, policy: .localByDefault,
            configKey: "dictation", title: String(localized: "Dictation", comment: "Setting title"))
        static let model = SettingKey(
            "dictationModel", default: DictationModel.parakeetV3, group: .dictation, policy: .localByDefault,
            configKey: "dictation-model", title: String(localized: "Speech Model", comment: "Setting title"))
        /// ISO 639-1 code, or empty for automatic.
        static let language = SettingKey(
            "dictationLanguage", default: "", group: .dictation,
            configKey: "dictation-language", title: String(localized: "Dictation Language", comment: "Setting title"))
        static let commitMode = SettingKey(
            "dictationCommitMode", default: DictationCommitMode.preview, group: .dictation,
            configKey: "dictation-commit-mode", title: String(localized: "Insert Text", comment: "Setting title"))
        static let formatting = SettingKey(
            "dictationFormatting", default: DictationFormatting.auto, group: .dictation,
            configKey: "dictation-formatting", title: String(localized: "Formatting", comment: "Setting title"))
        static let voiceCommands = SettingKey(
            "dictationVoiceCommands", default: false, group: .dictation,
            configKey: "dictation-voice-commands", title: String(localized: "Voice Commands", comment: "Setting title"))
        static let quickReplies = SettingKey(
            "dictationQuickReplies", default: false, group: .dictation,
            configKey: "dictation-quick-replies", title: String(localized: "Agent Quick Replies", comment: "Setting title"))
        static let removeFillers = SettingKey(
            "dictationRemoveFillers", default: true, group: .dictation,
            configKey: "dictation-remove-fillers", title: String(localized: "Remove Filler Words", comment: "Setting title"))
        static let spokenCode = SettingKey(
            "dictationSpokenCode", default: true, group: .dictation,
            configKey: "dictation-spoken-code", title: String(localized: "Spoken Code Idioms", comment: "Setting title"))
        static let numberNormalization = SettingKey(
            "dictationNumberNormalization", default: true, group: .dictation,
            configKey: "dictation-number-normalization", title: String(localized: "Write Numbers as Digits", comment: "Setting title"))
        /// Seconds of silence that end listening; 0 keeps listening.
        static let autoStopSilence = SettingKey(
            "dictationAutoStopSilence", default: 4.0, group: .dictation,
            configKey: "dictation-auto-stop-silence", range: 0...600, title: String(localized: "Stop After Silence", comment: "Setting title"))
        /// Silence that closes a phrase.
        static let pauseDuration = SettingKey(
            "dictationPauseDuration", default: 0.8, group: .dictation,
            configKey: "dictation-pause-duration", range: 0.1...10, title: String(localized: "Phrase Pause", comment: "Setting title"))
        static let speechThreshold = SettingKey(
            "dictationSpeechThreshold", default: 0.6, group: .dictation,
            configKey: "dictation-speech-threshold", range: 0...1, title: String(localized: "Speech Detection Threshold", comment: "Setting title"))
        static let vocabularyEnabled = SettingKey(
            "dictationVocabularyEnabled", default: false, group: .dictation,
            configKey: "dictation-vocabulary-boost", title: String(localized: "Vocabulary Boost", comment: "Setting title"))
        /// One term per entry, `term: alias, alias`.
        static let vocabulary = SettingKey(
            "dictationVocabulary", default: DictationVocabularyDefaults.terms, group: .dictation,
            configKey: "dictation-vocabulary", title: String(localized: "Vocabulary", comment: "Setting title"))
        static let screenVocabulary = SettingKey(
            "dictationScreenVocabulary", default: true, group: .dictation,
            configKey: "dictation-screen-vocabulary", title: String(localized: "Learn Words from Screen", comment: "Setting title"))
        static let encoderPrecision = SettingKey(
            "dictationEncoderPrecision", default: DictationEncoderPrecision.int8, group: .dictation,
            policy: .deviceOnly, title: String(localized: "Encoder Precision", comment: "Setting title"))
        static let keepLoadedMinutes = SettingKey(
            "dictationKeepLoadedMinutes", default: 5, group: .dictation, policy: .deviceOnly,
            title: String(localized: "Keep Model Loaded", comment: "Setting title"))

        /// Sends transcribed text to an AI provider, so each device opts in.
        static let cleanupEnabled = SettingKey(
            "dictationCleanup", default: false, group: .dictation, policy: .localByDefault,
            configKey: "dictation-cleanup", title: String(localized: "AI Cleanup", comment: "Setting title"))
        static let cleanupModel = SettingKey(
            "dictationCleanupModel", default: "", group: .dictation,
            configKey: "dictation-cleanup-model", title: String(localized: "Cleanup Model", comment: "Setting title"))
        /// An `AIReasoningEffort` raw value, or empty for the fastest the model offers.
        static let cleanupReasoning = SettingKey(
            "dictationCleanupReasoning", default: "", group: .dictation,
            configKey: "dictation-cleanup-reasoning", title: String(localized: "Cleanup Reasoning", comment: "Setting title"))
        static let cleanupLevel = SettingKey(
            "dictationCleanupLevel", default: DictationCleanupLevel.standard, group: .dictation,
            configKey: "dictation-cleanup-level", title: String(localized: "Cleanup Level", comment: "Setting title"))
        static let cleanupCommands = SettingKey(
            "dictationCleanupCommands", default: true, group: .dictation,
            configKey: "dictation-cleanup-commands", title: String(localized: "Clean Up Shell Commands", comment: "Setting title"))
        /// Sends recent scrollback with credentials removed, so each device opts in.
        static let cleanupTerminalOutput = SettingKey(
            "dictationCleanupTerminalOutput", default: false, group: .dictation, policy: .localByDefault,
            configKey: "dictation-cleanup-terminal-output",
            title: String(localized: "Use Recent Terminal Output", comment: "Setting title"))
        static let cleanupInstructions = SettingKey(
            "dictationCleanupInstructions", default: "", group: .dictation,
            configKey: "dictation-cleanup-instructions",
            title: String(localized: "Cleanup Instructions", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            enabled.erased, model.erased, language.erased, commitMode.erased, formatting.erased,
            voiceCommands.erased, quickReplies.erased, removeFillers.erased, spokenCode.erased,
            numberNormalization.erased, autoStopSilence.erased, pauseDuration.erased,
            speechThreshold.erased, vocabularyEnabled.erased, vocabulary.erased, screenVocabulary.erased,
            encoderPrecision.erased, keepLoadedMinutes.erased, cleanupEnabled.erased, cleanupModel.erased,
            cleanupReasoning.erased, cleanupLevel.erased, cleanupCommands.erased, cleanupTerminalOutput.erased,
            cleanupInstructions.erased,
        ]
    }
}

/// Seed terms for vocabulary boosting: words Parakeet commonly mishears in a terminal.
nonisolated enum DictationVocabularyDefaults {
    static let terms: [String] = [
        "kubectl: cube control, cube cuddle, cube CTL",
        "sudo: pseudo, sue do",
        "ssh", "git", "grep", "awk", "sed", "npm", "npx", "pnpm", "yarn", "brew",
        "tmux: tee mux, T mux",
        "nginx: engine x",
        "systemctl: system control, system CTL",
        "journalctl: journal control",
        "chmod: change mode, C mod", "chown: change own",
        "zsh: Z shell", "bash", "vim", "nvim: neovim", "helix",
        "rsync: R sync", "curl", "wget", "jq", "ripgrep",
        "Docker", "Kubernetes", "Terraform", "Ansible", "Postgres", "Redis",
        "localhost", "stdout", "stderr", "env", "YAML", "JSON",
        "Claude Code", "Codex",
    ]
}
