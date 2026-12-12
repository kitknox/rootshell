import AVFoundation
import Foundation
import os

/// Prepare the playback policy alongside UI startup, without making a silent
/// terminal wait for the audio service. Swift's static initialization serializes
/// concurrent callers; consumers can join the same setup before using audio.
nonisolated enum AppAudioSession {
    private static let configuration: Void = {
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            // AVPlayer/AVAudioPlayer activate on playback. Voice and remote
            // audio explicitly activate their own sessions when needed.
        } catch {
            Logger(subsystem: "com.rootshell", category: "AppAudioSession")
                .warning("Failed to configure audio session: \(error.localizedDescription)")
        }
    }()

    static func prepare() {
        DispatchQueue.global(qos: .userInitiated).async {
            ensureConfigured()
        }
    }

    /// Call before creating a player or overriding the initial category.
    /// Later calls never overwrite a category selected by voice or bell audio.
    static func ensureConfigured() {
        _ = configuration
    }

    // The remote audio player runs on its own serial queue. Coordinate it
    // with the main-thread bell, PiP and microphone without hopping to main.
    private struct State {
        var playback: Set<UUID> = []
        var capture: UUID?
        var idleCategory: AVAudioSession.Category = .playback

        func restoreOutput() throws {
            let session = AVAudioSession.sharedInstance()
            let category: AVAudioSession.Category = playback.isEmpty ? idleCategory : .playback
            try session.setCategory(category, mode: .default, options: .mixWithOthers)
            if playback.isEmpty {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            } else {
                try session.setActive(true)
            }
        }
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let logger = Logger(subsystem: "com.rootshell", category: "AppAudioSession")

    static func configureForBell() throws {
        ensureConfigured()
        try state.withLock { state in
            state.idleCategory = .ambient
            guard state.capture == nil, state.playback.isEmpty else { return }
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        }
    }

    /// The returned closure releases only this caller's use of the session.
    /// A microphone already provides output and keeps its routing and mode.
    static func acquirePlayback() throws -> @Sendable () -> Void {
        ensureConfigured()
        let id = UUID()
        try state.withLock { state in
            if state.capture == nil, state.playback.isEmpty {
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
                    try session.setActive(true)
                } catch {
                    try? session.setCategory(state.idleCategory, mode: .default, options: .mixWithOthers)
                    throw error
                }
            }
            state.playback.insert(id)
        }
        return { release(id) }
    }

    /// Dictation and voice hand the microphone off synchronously. A late
    /// release from the old owner must not deactivate the new one.
    static func acquireMicrophone(
        mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions
    ) throws -> @Sendable () -> Void {
        ensureConfigured()
        let id = UUID()
        try state.withLock { state in
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playAndRecord, mode: mode, options: options)
                if mode == .voiceChat { try session.setMode(mode) }
                try session.setActive(true)
                state.capture = id
            } catch {
                if state.capture == nil { try? state.restoreOutput() }
                throw error
            }
        }
        return { release(id) }
    }

    private static func release(_ id: UUID) {
        state.withLock { state in
            if state.capture == id {
                state.capture = nil
            } else {
                guard state.playback.remove(id) != nil, state.playback.isEmpty,
                      state.capture == nil else { return }
            }
            do {
                try state.restoreOutput()
            } catch {
                logger.error("Failed to restore audio session: \(error.localizedDescription)")
            }
        }
    }
}
