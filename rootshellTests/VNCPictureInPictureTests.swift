#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreImage
import XCTest

final class VNCPictureInPictureTests: XCTestCase {
    func testManualControllerReusedOnlyForSameForegroundSource() {
        let policy = VNCPictureLifecycle.idleController(sameSource:automatic:background:)
        XCTAssertEqual(policy(true, false, false), .reuse)
        XCTAssertEqual(policy(true, false, true), .discard)
        XCTAssertEqual(policy(false, false, false), .discard)
        XCTAssertEqual(policy(true, true, true), .reuse)
        XCTAssertEqual(policy(false, true, false), .prepare)
    }

    func testRepeatedManualStartsAfterRestoration() {
        var lifecycle = VNCPictureLifecycle.idle
        for _ in 0..<5 {
            XCTAssertEqual(lifecycle.toggle(), .start)
            XCTAssertEqual(lifecycle.toggle(), .none)
            lifecycle = .active
            lifecycle.willStop()
            lifecycle.didStop()
            XCTAssertEqual(lifecycle, .idle)
        }
    }

    func testTapDuringRestoreStartsOnceAfterStopAndActivation() {
        var lifecycle = VNCPictureLifecycle.active
        lifecycle.willStop()
        XCTAssertEqual(lifecycle.toggle(), .none)
        lifecycle.willStop()
        XCTAssertFalse(lifecycle.resumeIfReady(foreground: true))
        lifecycle.didStop()
        XCTAssertFalse(lifecycle.resumeIfReady(foreground: false))
        XCTAssertEqual(lifecycle.toggle(), .none)
        XCTAssertTrue(lifecycle.resumeIfReady(foreground: true))
        XCTAssertFalse(lifecycle.resumeIfReady(foreground: true))
        XCTAssertEqual(lifecycle, .startingManually)
    }

    func testToolbarStopDoesNotRestartWithoutAnotherTap() {
        var lifecycle = VNCPictureLifecycle.active
        XCTAssertEqual(lifecycle.toggle(), .stop)
        lifecycle.willStop()
        lifecycle.didStop()
        XCTAssertFalse(lifecycle.resumeIfReady(foreground: true))
        XCTAssertEqual(lifecycle, .idle)
    }

    func testRendererRejectsUnboundedAndEmptyPictures() async {
        let renderer = VNCPictureRenderer()
        let infinite = await renderer.render(CIImage(color: .white))
        let empty = await renderer.render(.empty())
        XCTAssertNil(infinite)
        XCTAssertNil(empty)
    }

    func testRendererNormalizesCroppedDisplayBeforeScaling() async throws {
        let renderer = VNCPictureRenderer()
        let region = CGRect(x: 4096, y: -256, width: 2048, height: 128)
        let picture = CIImage(color: .red).cropped(to: region)
        let sample = await renderer.render(picture)
        let buffer = try XCTUnwrap(sample?.imageBuffer)
        XCTAssertEqual(CVPixelBufferGetWidth(buffer), 1024)
        XCTAssertEqual(CVPixelBufferGetHeight(buffer), 64)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let middle = 32 * CVPixelBufferGetBytesPerRow(buffer) + 512 * 4
        XCTAssertEqual(base.load(fromByteOffset: middle + 2, as: UInt8.self), 255)
    }

    #if targetEnvironment(simulator)
    func testAudioReleasesOnlyTheLastPlaybackOwner() throws {
        let session = AVAudioSession.sharedInstance()
        let pip = try AppAudioSession.acquirePlayback()
        defer { pip() }
        try AppAudioSession.configureForBell()
        XCTAssertEqual(session.category, .playback)
        let remote = try AppAudioSession.acquirePlayback()
        defer { remote() }
        pip()
        pip()
        XCTAssertEqual(session.category, .playback)
        remote()
        XCTAssertEqual(session.category, .ambient)
    }

    func testMicrophoneAndPictureInPictureCanFinishInEitherOrder() throws {
        try AppAudioSession.configureForBell()
        let session = AVAudioSession.sharedInstance()
        let dictation = try AppAudioSession.acquireMicrophone(mode: .default, options: .duckOthers)
        defer { dictation() }
        let pip = try AppAudioSession.acquirePlayback()
        defer { pip() }
        XCTAssertEqual(session.category, .playAndRecord)
        dictation()
        XCTAssertEqual(session.category, .playback)
        let voice = try AppAudioSession.acquireMicrophone(mode: .voiceChat, options: .defaultToSpeaker)
        defer { voice() }
        pip()
        try AppAudioSession.configureForBell()
        XCTAssertEqual(session.category, .playAndRecord)
        XCTAssertEqual(session.mode, .voiceChat)
        voice()
        XCTAssertEqual(session.category, .ambient)
    }
    #endif
}
#endif
