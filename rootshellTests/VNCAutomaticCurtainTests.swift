import XCTest

final class VNCAutomaticCurtainTests: XCTestCase {
    private var curtain = VNCAutomaticCurtain.idle
    private var requests = 0

    private func update(
        enabled: Bool = true,
        connected: Bool = true,
        supported: Bool = true,
        curtained: Bool = false,
        requestFailed: Bool = false
    ) {
        let next = curtain.next(
            enabled: enabled, connected: connected, supported: supported,
            curtained: curtained, requestFailed: requestFailed)
        if next != curtain, next == .requesting { requests += 1 }
        curtain = next
    }

    func testDisabledOrConnectingDoesNothing() {
        update(enabled: false, supported: false)
        update(enabled: false)
        update(connected: false)
        XCTAssertEqual(curtain, .idle)
        XCTAssertEqual(requests, 0)
    }

    func testWarnsWhileUnsupportedAndRequestsOnceWhenSupportArrives() {
        update(supported: false)
        XCTAssertEqual(curtain, .waitingForSupport)
        XCTAssertEqual(requests, 0)
        update()
        update(supported: false)
        update()
        XCTAssertEqual(curtain, .requesting)
        XCTAssertEqual(requests, 1)
    }

    func testManualOffIsRespectedUntilReconnect() {
        update()
        update(curtained: true)
        update()
        XCTAssertEqual(curtain, .finished)
        XCTAssertEqual(requests, 1)
        update(connected: false)
        update()
        XCTAssertEqual(requests, 2)
    }

    func testAlreadyCurtainedDoesNotOverwriteMessageOrUndoManualOff() {
        update(supported: false, curtained: true)
        update()
        XCTAssertEqual(curtain, .finished)
        XCTAssertEqual(requests, 0)
    }

    func testFailureDoesNotRetryUntilReconnect() {
        update()
        update(requestFailed: true)
        update()
        XCTAssertEqual(curtain, .finished)
        XCTAssertEqual(requests, 1)
        update(connected: false)
        update(supported: false)
        XCTAssertEqual(curtain, .waitingForSupport)
        update()
        XCTAssertEqual(requests, 2)
    }
}
