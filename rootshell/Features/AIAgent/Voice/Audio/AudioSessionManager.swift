#if !CHINA_BUILD
//
//  AudioSessionManager.swift
//  rootshell
//
//  Manages AVAudioSession category switching for voice agent mode and
//  dictation. AppAudioSession restores any playback still in use on exit.
//

@preconcurrency import AVFoundation
import os.log

extension Notification.Name {
    /// Posted by a feature about to take the microphone; the object is the new owner.
    /// Other capture owners stop so dictation and the voice agent never overlap.
    static let microphoneCaptureWillBegin = Notification.Name("com.rootshell.microphoneCaptureWillBegin")
}

@MainActor
final class AudioSessionManager {

    @ObservationIgnored
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "AudioSessionManager")

    private var releaseMicrophone: (@Sendable () -> Void)?

    /// Activate audio session for voice agent (mic + speaker).
    func activateForVoice() throws {
        #if os(iOS) || os(visionOS)
        releaseMicrophone = try AppAudioSession.acquireMicrophone(
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
        )
        let session = AVAudioSession.sharedInstance()
        let category = session.category.rawValue
        let mode = session.mode.rawValue
        let routeOutputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        if session.mode != .voiceChat {
            Self.logger.error("Voice audio session active without voiceChat mode. category=\(category) mode=\(mode) outputs=\(routeOutputs)")
        } else {
            Self.logger.info("Audio session activated for voice agent category=\(category) mode=\(mode) outputs=\(routeOutputs)")
        }
        #endif
    }

    /// Activate audio session for dictation: record only, other audio ducked.
    func activateForDictation() throws {
        #if os(iOS) || os(visionOS)
        releaseMicrophone = try AppAudioSession.acquireMicrophone(
            mode: .default, options: [.defaultToSpeaker, .duckOthers, .allowBluetoothHFP])
        #endif
    }

    func deactivate() {
        releaseMicrophone?()
        releaseMicrophone = nil
    }

    deinit {
        releaseMicrophone?()
    }
}
#endif
