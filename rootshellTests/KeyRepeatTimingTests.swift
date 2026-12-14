import XCTest

final class KeyRepeatTimingTests: XCTestCase {
    func testHardwareDefaultsAreTheTimingsTheAppAlwaysUsed() {
        let timing = KeyRepeatTiming.hardware(enabled: true, delayMilliseconds: 225, intervalMilliseconds: 30)
        XCTAssertEqual(timing, .defaultHardware)
        XCTAssertEqual(timing.delay, 0.225, accuracy: 1e-9)
        XCTAssertEqual(timing.interval, 0.03, accuracy: 1e-9)
        XCTAssertEqual(timing.rate, 33.333, accuracy: 0.001)
    }

    func testListArrowsKeepTheirOwnSlowerDefaults() {
        let list = KeyRepeatTiming.defaultHardware.listNavigation
        XCTAssertEqual(list.delay, 0.275, accuracy: 1e-9)
        XCTAssertEqual(list.interval, 0.045, accuracy: 1e-9)
        XCTAssertTrue(list.isEnabled)
    }

    func testListArrowsFollowTheHardwareSetting() {
        let slow = KeyRepeatTiming.hardware(enabled: false, delayMilliseconds: 600, intervalMilliseconds: 100).listNavigation
        XCTAssertEqual(slow.delay, 0.65, accuracy: 1e-9)
        XCTAssertEqual(slow.interval, 0.15, accuracy: 1e-9)
        XCTAssertFalse(slow.isEnabled)
    }

    func testHardwareValuesFromAConfigFileAreKeptSane() {
        let low = KeyRepeatTiming.hardware(enabled: true, delayMilliseconds: 0, intervalMilliseconds: 0)
        XCTAssertEqual(low.delay, 0.05, accuracy: 1e-9)
        XCTAssertEqual(low.interval, 0.005, accuracy: 1e-9)
        let high = KeyRepeatTiming.hardware(enabled: true, delayMilliseconds: 99_999, intervalMilliseconds: 99_999)
        XCTAssertEqual(high.delay, 5, accuracy: 1e-9)
        XCTAssertEqual(high.interval, 2, accuracy: 1e-9)
    }

    func testOnScreenKeysKeepTheirOwnTimingAtOneTimes() {
        // Toolbar key, toolbar joystick, Terminal Keyboard key, its joystick, its delete key.
        for (delay, interval) in [(0.225, 0.1), (0.5, 0.1), (0.35, 0.055), (0.32, 0.055), (0.42, 0.045)] {
            let timing = KeyRepeatTiming.onScreen(delay: delay, interval: interval, enabled: true, delayScale: 1, speed: 1)
            XCTAssertEqual(timing.delay, delay, accuracy: 1e-9)
            XCTAssertEqual(timing.interval, interval, accuracy: 1e-9)
        }
    }

    func testOnScreenScalesStretchTheDelayAndDivideTheInterval() {
        let timing = KeyRepeatTiming.onScreen(delay: 0.225, interval: 0.1, enabled: true, delayScale: 2, speed: 2.5)
        XCTAssertEqual(timing.delay, 0.45, accuracy: 1e-9)
        XCTAssertEqual(timing.interval, 0.04, accuracy: 1e-9)
        let clamped = KeyRepeatTiming.onScreen(delay: 0.2, interval: 0.1, enabled: false, delayScale: 100, speed: 0)
        XCTAssertEqual(clamped.delay, 0.8, accuracy: 1e-9)
        XCTAssertEqual(clamped.interval, 0.4, accuracy: 1e-9)
        XCTAssertFalse(clamped.isEnabled)
    }

    func testSystemTimingHandlesUnavailableValuesAndEitherOffSentinel() {
        XCTAssertNil(KeyRepeatTiming.system(delay: 0, interval: 0))
        XCTAssertNil(KeyRepeatTiming.system(delay: .nan, interval: 0.03))
        XCTAssertEqual(KeyRepeatTiming.system(delay: 5000, interval: 0.03)?.isEnabled, false)
        XCTAssertEqual(KeyRepeatTiming.system(delay: 0.25, interval: 5000)?.isEnabled, false)
        XCTAssertEqual(KeyRepeatTiming.system(delay: 1.41, interval: 1.8),
                       .hardware(enabled: true, delayMilliseconds: 1410, intervalMilliseconds: 1800))
    }
}
