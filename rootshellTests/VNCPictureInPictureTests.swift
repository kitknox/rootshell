#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreImage
import XCTest

final class VNCPictureInPictureTests: XCTestCase {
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
