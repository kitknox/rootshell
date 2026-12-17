//
//  VNCPictureInPicture.swift
//  rootshell
//

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVKit
import os
import rootshellVNC

/// One system window. The focused pane can change while the window keeps
/// showing the session that started it.
@MainActor
final class VNCPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = VNCPictureInPicture()
    nonisolated static var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    private weak var candidate: VNCPaneView?
    private weak var source: VNCPaneView?
    private var controller: AVPictureInPictureController?
    private var content: AVPictureInPictureVideoCallViewController?
    private weak var video: PictureView?
    private var startTimeout: Task<Void, Never>?
    private var lifecycle = VNCPictureLifecycle.idle
    private var stream: Task<Void, Never>?
    private var releaseAudio: (@Sendable () -> Void)?
    private let logger = Logger(subsystem: "com.rootshell", category: "VNCPictureInPicture")

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(deviceLocking),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateAutomaticStart),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateAutomaticStart),
            name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneDeactivating(_:)),
            name: UIScene.willDeactivateNotification, object: nil)
        // Settings can be changed from another scene while the source
        // scene is inactive and its SwiftUI updates are deferred.
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged(_:)), name: .settingsDidChange, object: nil)
    }

    @objc private func settingsChanged(_ notification: Notification) {
        let keys = notification.userInfo?[SettingsChange.userInfoKeys] as? [String]
        if keys?.contains(Settings.ScreenSharing.automaticPictureInPicture.name) == true {
            updateAutomaticStart()
        }
    }

    func update(_ pane: VNCPaneView, eligible: Bool) {
        if eligible {
            candidate = pane
        } else if candidate === pane {
            candidate = nil
        }
        updateAutomaticStart()
    }

    private var automatic: Bool {
        SettingsStore.shared.value(Settings.ScreenSharing.automaticPictureInPicture)
    }

    @objc private func sceneDeactivating(_ notification: Notification) {
        // Full-screen content can enter PiP even when inline auto-start is off.
        guard let scene = notification.object as? UIScene, scene === source?.window?.windowScene,
              lifecycle == .idle, !automatic else { return }
        reset()
    }

    @objc private func updateAutomaticStart() {
        if lifecycle == .waitingForForeground {
            guard let source, source.presentsLivePicture, let scene = source.window?.windowScene,
                  candidate == nil || candidate === source,
                  UIApplication.shared.isProtectedDataAvailable else {
                reset()
                return
            }
            if lifecycle.resumeIfReady(foreground: scene.activationState == .foregroundActive) {
                startManually(for: source)
            }
            return
        }
        guard lifecycle == .idle else { return }
        guard let candidate, candidate.presentsLivePicture, candidate.window != nil,
              UIApplication.shared.isProtectedDataAvailable else {
            reset()
            return
        }
        let automatic = self.automatic
        switch VNCPictureLifecycle.idleController(
            sameSource: source === candidate, automatic: automatic,
            background: candidate.window?.windowScene?.activationState == .background
        ) {
        case .reuse:
            controller?.canStartPictureInPictureAutomaticallyFromInline = automatic
        case .prepare:
            prepare(for: candidate, automatic: true)
        case .discard:
            reset()
        }
    }

    func toggle(for pane: VNCPaneView) {
        if source === pane, let controller, lifecycle != .idle {
            if lifecycle.toggle() == .stop { controller.stopPictureInPicture() }
            return
        }
        guard pane.presentsLivePicture, pane.window != nil,
              UIApplication.shared.isProtectedDataAvailable else {
            pane.pictureInPictureFailed = true
            return
        }
        if source !== pane { prepare(for: pane, automatic: false) }
        guard lifecycle.toggle() == .start else { return }
        startManually(for: pane)
    }

    private func startManually(for pane: VNCPaneView) {
        guard let controller else { startFailed(); return }
        logger.debug("Waiting for PiP readiness")
        // AVKit may need a run-loop turn to register a newly created source.
        startTimeout = Task { [weak pane] in
            for _ in 0..<30 {
                guard !Task.isCancelled, let pane, pane.presentsLivePicture,
                      pane.window != nil else { break }
                if controller.isPictureInPicturePossible {
                    logger.debug("Requesting PiP start")
                    controller.startPictureInPicture()
                    // A request can be dropped without a delegate callback.
                    // willStart or failure cancels this timeout.
                    try? await Task.sleep(for: .seconds(3))
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, controller === self.controller else { return }
            logger.warning("PiP start timed out, possible: \(controller.isPictureInPicturePossible)")
            startFailed()
        }
    }

    private func prepare(for pane: VNCPaneView, automatic: Bool) {
        reset()
        guard Self.isSupported else { return }
        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = pane.bounds.size
        let video = PictureView(frame: content.view.bounds)
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        video.isUserInteractionEnabled = false
        video.displayLayer.videoGravity = .resizeAspect
        content.view.addSubview(video)
        let controller = AVPictureInPictureController(contentSource: .init(
            activeVideoCallSourceView: pane, contentViewController: content))
        controller.canStartPictureInPictureAutomaticallyFromInline = automatic
        controller.delegate = self
        self.controller = controller
        self.content = content
        self.video = video
        source = pane
    }

    func invalidate(_ pane: VNCPaneView) {
        if candidate === pane { candidate = nil }
        if source === pane {
            reset()
            updateAutomaticStart()
        }
    }

    @objc private func deviceLocking() {
        reset()
    }

    private func endPresentation() {
        startTimeout?.cancel()
        startTimeout = nil
        stream?.cancel()
        stream = nil
        source?.session.isPictureInPictureActive = false
        video?.displayLayer.sampleBufferRenderer.flush()
        releaseAudio?()
        releaseAudio = nil
    }

    private func reset() {
        lifecycle = .idle
        endPresentation()
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller?.contentSource = nil
        controller = nil
        content = nil
        source = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller, let source, source.presentsLivePicture,
              let content, let video,
              UIApplication.shared.isProtectedDataAvailable else {
            controller.stopPictureInPicture()
            if controller === self.controller { startFailed() }
            return
        }
        guard stream == nil else { return }
        guard lifecycle == .startingManually || (lifecycle == .idle && automatic) else {
            controller.stopPictureInPicture()
            return
        }
        if lifecycle == .idle { lifecycle = .active }
        startTimeout?.cancel()
        startTimeout = nil
        // Preparing an automatic source must leave the bell and microphone
        // alone. Acquire playback only when AVKit actually starts PiP.
        do {
            releaseAudio = try AppAudioSession.acquirePlayback()
        } catch {
            logger.warning("Audio session activation failed: \(error.localizedDescription)")
        }
        let session = source.session
        session.isPictureInPictureActive = true
        // One sample in flight at most. The session skips unchanged frames,
        // so waiting for a build on a static desktop costs only the poll.
        stream = Task {
            let output = VNCPictureRenderer()
            let renderer = video.displayLayer.sampleBufferRenderer
            while !Task.isCancelled, session.connectionState.isConnected {
                if renderer.status == .failed { renderer.flush() }
                if renderer.isReadyForMoreMediaData,
                   let image = await session.nextPictureInPictureImage(),
                   let sample = await output.render(image),
                   !Task.isCancelled, session.connectionState.isConnected,
                   UIApplication.shared.isProtectedDataAvailable {
                    if content.preferredContentSize != image.extent.size {
                        content.preferredContentSize = image.extent.size
                    }
                    renderer.enqueue(sample)
                }
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller, stream != nil else { return }
        if lifecycle == .startingManually { lifecycle = .active }
        logger.debug("PiP started")
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard controller === self.controller else { return }
        logger.warning("PiP start failed: \(error.localizedDescription)")
        startFailed()
    }

    private func startFailed() {
        if lifecycle == .startingManually { source?.pictureInPictureFailed = true }
        reset()
        if UIApplication.shared.applicationState == .active { updateAutomaticStart() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        guard controller === self.controller, let source, let tabID = source.containingTabID else {
            completion(false)
            return
        }
        lifecycle.willStop()
        logger.debug("Restoring PiP source pane")
        NotificationCenter.default.post(name: .navigateToTerminal, object: nil,
                                        userInfo: ["tabID": tabID, "surfaceID": source.uuid])
        DispatchQueue.main.async { completion(source.isLogicallyFocused) }
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller else { return }
        lifecycle.willStop()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller else { return }
        logger.debug("PiP stopped")
        endPresentation()
        lifecycle.didStop()
        // Let AVKit unwind its delegate callback before requesting another start.
        DispatchQueue.main.async {
            guard controller === self.controller else { return }
            self.updateAutomaticStart()
        }
    }
}

private final class PictureView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}
#else
nonisolated enum VNCPictureInPicture {
    static let isSupported = false
}
#endif
