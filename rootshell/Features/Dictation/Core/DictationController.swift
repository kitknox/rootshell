#if canImport(FluidAudio) && !CHINA_BUILD
//
//  DictationController.swift
//  rootshell
//
//  The single listening session shared by the keyboard pane and the HUD.
//  Only one microphone owner exists at a time, so this is app-wide.
//

import AVFoundation
import Foundation
import Observation
import UIKit
import os

@MainActor
@Observable
final class DictationController {
    static let shared = DictationController()
    /// Owner token for sessions started from the floating HUD.
    static let hudOwner = NSObject()

    enum Phase: Equatable {
        case idle, preparing, listening, finishing
        case failed(String)
    }

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "Dictation")

    private(set) var phase: Phase = .idle
    /// Dictated text on its way to the terminal.
    let delivery: DictationDelivery
    /// The phrase still being spoken.
    private(set) var partial = ""
    private(set) var level: Float = 0
    private(set) var agentName: String?
    /// Changes when the plan last given out no longer fits its pane.
    private var planRevision = 0

    var isActive: Bool { phase == .preparing || phase == .listening || phase == .finishing }
    var isListening: Bool { phase == .listening }
    var style: DictationFormatter.Style { delivery.style }
    var hasPreview: Bool { delivery.showsPreview && (!delivery.phrases.isEmpty || !partial.isEmpty) }

    var model: DictationModel { SettingsStore.shared.get(Settings.Dictation.model) }
    var modelReady: Bool { DictationModelStore.shared.isReady(model) }

    /// The surface that started listening, so hiding another one never stops it.
    @ObservationIgnored private weak var owner: AnyObject?
    @ObservationIgnored private var formatter = DictationFormatter(.init(style: .command))
    @ObservationIgnored private var recognizer: DictationRecognizer?
    @ObservationIgnored private let capture = DictationAudioCapture()
    @ObservationIgnored private let audioSession = AudioSessionManager()
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    /// The session holding a use of the engine's models, released exactly once.
    @ObservationIgnored private var leasedSession: UUID?
    @ObservationIgnored private var pendingInsert: Bool?
    /// The pane to follow once the current session ends.
    @ObservationIgnored private weak var nextTarget: DictationTarget?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let planViews = NSHashTable<AnyObject>.weakObjects()
    @ObservationIgnored private var planCheck: Task<Void, Never>?
    @ObservationIgnored private var plannedAgent: String?

    private init() {
        delivery = DictationDelivery(
            mode: SettingsStore.shared.get(Settings.Dictation.commitMode),
            cleans: { style, mode in
                UIApplication.shared.applicationState != .background
                    && DictationCleanupService.applies(to: style, mode: mode)
            },
            clean: { try await DictationCleanupService.clean($0) })
        capture.onLevel = { [weak self] in self?.level = $0 }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .microphoneCaptureWillBegin, object: nil, queue: .main) { [weak self] note in
            let other = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, other != ObjectIdentifier(self) else { return }
                self.cancel()
            }
        })
        // Leaving the foreground or losing the audio route ends listening cleanly.
        for name in [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.stop()
                    // A suspended request would type its text whenever the app came back.
                    if name == UIApplication.didEnterBackgroundNotification { self?.delivery.settle() }
                }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.isActive == false else { return }
                Task { await DictationEngine.shared.unload() }
            }
        })
    }

    // MARK: - Session

    /// How speech for a pane is shaped and delivered. Worked out again whenever it is shown or
    /// used, so it follows the pane in front.
    struct Plan: Equatable {
        var style: DictationFormatter.Style
        var agentName: String?
        var mode: DictationCommitMode
    }

    /// A view that shows the plan came or went.
    func setShown(_ shown: Bool, by view: AnyObject) {
        if shown { planViews.add(view) } else { planViews.remove(view) }
    }

    /// An agent quitting back to a bare prompt shows up only as new output, so look again once
    /// the output pauses.
    func contentChanged(in target: DictationTarget) {
        guard !isActive, planCheck == nil, target === delivery.target, planViews.anyObject != nil else { return }
        planCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.planCheck = nil
            guard let target = self.delivery.target, target.dictationAgentName != self.plannedAgent else { return }
            self.planRevision &+= 1
        }
    }

    func plan(for target: DictationTarget) -> Plan {
        // Read so that views showing the plan draw again when it changes.
        _ = planRevision
        let settings = SettingsStore.shared
        let mode = settings.get(Settings.Dictation.commitMode)
        let formatting = settings.get(Settings.Dictation.formatting)
        let agent = target.dictationAgentName
        if target === delivery.target { plannedAgent = agent }
        let preferred = formatting == .auto ? target.dictationPreferredStyle : nil
        return Plan(
            style: preferred ?? Self.style(formatting, agent: agent != nil), agentName: agent,
            mode: mode == .handsFree && !target.dictationAllowsAutoSubmit ? .live : mode)
    }

    /// Follows the pane in front. Listening ends with the pane it was for; its last phrase still
    /// belongs there, so delivery moves on once that is decoded.
    func focus(_ target: DictationTarget?, owner: AnyObject) {
        nextTarget = nil
        guard let target, target !== delivery.target else { return }
        guard isActive else { return delivery.adopt(target) }
        guard self.owner === owner else { return }
        nextTarget = target
        stop()
    }

    private func sessionEnded(commit: Bool? = nil) {
        delivery.finished(commit: commit)
        if let nextTarget {
            self.nextTarget = nil
            delivery.adopt(nextTarget)
        }
    }

    func toggle(target: DictationTarget, owner: AnyObject? = nil) {
        isActive ? stop() : start(target: target, owner: owner)
    }

    func start(target: DictationTarget, owner: AnyObject? = nil) {
        guard !isActive else { return }
        let settings = SettingsStore.shared
        let model = settings.get(Settings.Dictation.model)
        guard DictationModelStore.shared.isReady(model) else {
            phase = .failed(DictationError.modelMissing.localizedDescription)
            return
        }
        let plan = plan(for: target)
        self.owner = owner
        agentName = plan.agentName
        delivery.begin(target: target, style: plan.style, mode: plan.mode)
        formatter = DictationFormatter(.init(
            style: plan.style,
            removeFillers: settings.get(Settings.Dictation.removeFillers),
            spokenCode: settings.get(Settings.Dictation.spokenCode),
            voiceCommands: settings.get(Settings.Dictation.voiceCommands),
            quickReplies: settings.get(Settings.Dictation.quickReplies)))
        partial = ""
        phase = .preparing
        let session = UUID()
        self.session = session
        startTask = Task { await self.begin(session: session, model: model, target: target) }
    }

    /// Stops listening; the phrase in progress is still decoded.
    func stop() {
        switch phase {
        case .preparing:
            cancel()
        case .listening:
            phase = .finishing
            capture.stop()
            let recognizer = recognizer
            Task { await recognizer?.finish() }
        default:
            break
        }
    }

    /// Stops only a session the given surface started.
    func stop(ownedBy owner: AnyObject) {
        guard isActive, self.owner === owner else { return }
        stop()
    }

    /// Stops listening and drops the phrase in progress.
    func cancel() {
        releaseModels()
        startTask?.cancel()
        startTask = nil
        session = UUID()
        capture.stop()
        let recognizer = recognizer
        self.recognizer = nil
        Task { await recognizer?.cancel() }
        eventsTask?.cancel()
        eventsTask = nil
        audioSession.deactivate()
        partial = ""
        level = 0
        pendingInsert = nil
        if isActive { phase = .idle }
        sessionEnded()
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
        delivery.clearNotice()
    }

    // MARK: - Preview actions

    /// Sends the preview to the terminal. While listening, finishes the phrase first.
    func insert(submit: Bool, into target: DictationTarget? = nil) {
        if !delivery.isHolding, phase == .listening || phase == .finishing {
            pendingInsert = submit
            stop()
            return
        }
        if !isActive { delivery.adopt(target) }
        delivery.insert(submit: submit)
    }

    /// Return from the pane or HUD. Ends the phrase run, so Undo and spacing start fresh.
    func submit(to target: DictationTarget?) {
        if !isActive { delivery.adopt(target) }
        delivery.submitLine()
    }

    func clear() {
        delivery.clear()
        partial = ""
    }

    /// Returns this session's use of the models, once. Other sessions' uses keep them loaded.
    private func releaseModels() {
        guard leasedSession != nil else { return }
        leasedSession = nil
        let minutes = SettingsStore.shared.get(Settings.Dictation.keepLoadedMinutes)
        Task { await DictationEngine.shared.release(keepLoadedMinutes: minutes) }
    }

    // MARK: - Private

    private func begin(session: UUID, model: DictationModel, target: DictationTarget) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            fail(DictationError.microphoneDenied, session: session)
            return
        }
        guard self.session == session else { return }
        NotificationCenter.default.post(name: .microphoneCaptureWillBegin, object: self)
        let settings = SettingsStore.shared
        let engine = DictationEngine.shared
        // Cancelled on every exit that doesn't hand it to self.recognizer; its task
        // would otherwise wait forever for audio.
        var pendingRecognizer: DictationRecognizer?
        do {
            try await engine.acquire(model: model, precision: settings.get(Settings.Dictation.encoderPrecision))
            guard self.session == session else {
                // Cancelled while loading; this use was never recorded, so return it here.
                let minutes = settings.get(Settings.Dictation.keepLoadedMinutes)
                await engine.release(keepLoadedMinutes: minutes)
                return
            }
            leasedSession = session
            let boost = settings.get(Settings.Dictation.vocabularyEnabled) && model.supportsVocabularyBoost
                && DictationModelStore.shared.state(.vocabulary) == .ready
            await engine.configureVocabulary(boost ? vocabulary(for: target) : [])
            let vad = try await engine.vadManager()
            // A cancel since the lease was taken already released it.
            guard self.session == session else { return }

            let language = settings.get(Settings.Dictation.language)
            var silence = settings.get(Settings.Dictation.autoStopSilence)
            // Prompts and hands-free conversations run long; give them room to think.
            if silence > 0, style == .agent || delivery.mode == .handsFree { silence = max(silence, 60) }
            let recognizer = DictationRecognizer(engine: engine, vad: vad, configuration: .init(
                language: language.isEmpty ? nil : language,
                speechThreshold: settings.get(Settings.Dictation.speechThreshold),
                pauseDuration: settings.get(Settings.Dictation.pauseDuration),
                autoStopSilence: silence,
                normalizeNumbers: settings.get(Settings.Dictation.numberNormalization) && model.usesNumberNormalizer,
                boost: boost))
            pendingRecognizer = recognizer
            await recognizer.start()
            guard self.session == session else {
                await recognizer.cancel()
                return
            }

            // No suspension from here to handoff, so a cancel cannot slip in between.
            try audioSession.activateForDictation()
            try capture.start { samples in recognizer.append(samples) }
            self.recognizer = recognizer
            pendingRecognizer = nil
            phase = .listening
            eventsTask = Task { [weak self] in
                for await event in recognizer.events {
                    self?.handle(event, session: session)
                }
                self?.finished(session: session)
            }
        } catch {
            await pendingRecognizer?.cancel()
            fail(error, session: session)
        }
    }

    private func handle(_ event: DictationRecognizer.Event, session: UUID) {
        guard self.session == session else { return }
        switch event {
        case .speechStarted:
            delivery.speechStarted()
        case .partial(let text):
            partial = formatter.format(text)
        case .phrase(let text, let isWholeUtterance):
            partial = ""
            // A piece of a long utterance is only text: commands match a whole one.
            delivery.receive(isWholeUtterance ? formatter.steps(for: text) : formatter.textStep(text))
        case .utteranceEnded:
            delivery.utteranceEnded()
        case .silenceTimeout:
            stop()
        case .failed(let message):
            Self.logger.error("Dictation failed: \(message, privacy: .public)")
            fail(DictationError.audioUnavailable(message), session: session)
        }
    }

    private func finished(session: UUID) {
        guard self.session == session else { return }
        capture.stop()
        audioSession.deactivate()
        recognizer = nil
        eventsTask = nil
        startTask = nil
        partial = ""
        level = 0
        if isActive { phase = .idle }
        releaseModels()
        let commit = pendingInsert
        pendingInsert = nil
        sessionEnded(commit: commit)
    }

    private func fail(_ error: Error, session: UUID) {
        guard self.session == session else { return }
        cancel()
        phase = .failed(error.localizedDescription)
    }

    private func vocabulary(for target: DictationTarget) -> [DictationVocabulary.Entry] {
        let settings = SettingsStore.shared
        var entries = settings.get(Settings.Dictation.vocabulary).compactMap(DictationVocabulary.parse)
        if settings.get(Settings.Dictation.screenVocabulary), let text = target.dictationScreenText {
            let known = Set(entries.map { $0.term.lowercased() })
            entries += DictationVocabulary.screenTerms(from: text).filter { !known.contains($0.term.lowercased()) }
        }
        return entries
    }

    static func style(_ formatting: DictationFormatting, agent: Bool) -> DictationFormatter.Style {
        switch formatting {
        case .auto: agent ? .agent : .command
        case .command: .command
        case .prose: .prose
        case .agent: .agent
        }
    }
}
#endif
