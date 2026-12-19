import Foundation
import XCTest

final class MuxAutoStartFallbackTests: XCTestCase {
    func testBuiltInCommandsCheckTheRequestedBinary() {
        let launches: [(MuxAutoStart, MultiplexerType, String)] = [
            (.tmux(sessionName: "main", controlMode: false), .tmux, "exec tmux new-session -A -s \"main\""),
            (.tmux(sessionName: "dev", controlMode: true), .tmux, "exec tmux -CC new-session -A -s \"dev\""),
            (.herdr(sessionName: nil), .herdr, "exec herdr;"),
            (.herdr(sessionName: "work"), .herdr, "exec herdr --session \"work\""),
            (.zmx(sessionName: "dev"), .zmx, "ZMX_SESSION_PREFIX= exec zmx attach \"dev\"")
        ]
        for (launch, type, exec) in launches {
            XCTAssertEqual(launch.fallback, type)
            XCTAssertTrue(launch.command.contains("if command -v \(type.rawValue) "))
            XCTAssertTrue(launch.command.contains(exec))
            XCTAssertTrue(launch.command.contains("rootshell: \(type.rawValue) not found. Starting a shell."))
            XCTAssertTrue(launch.command.contains("exec \"${SHELL:-/bin/sh}\""))
        }
    }

    func testCustomCommandDoesNotWatchForFallback() {
        let custom = MuxAutoStart(custom: "tmux -L dev attach")
        XCTAssertEqual(custom.command, "tmux -L dev attach")
        XCTAssertNil(custom.fallback)
    }

    func testNoticeAtEveryReadBoundaryFiresOnce() {
        for type in [MultiplexerType.tmux, .herdr, .zmx] {
            let line = Data("\r\nrootshell: \(type.rawValue) not found. Starting a shell.\r".utf8)
            for split in line.indices {
                var scanner = MuxAutoStartFallbackScanner(expected: type)
                XCTAssertFalse(scanner.consume(line.prefix(split)))
                XCTAssertTrue(scanner.consume(line.dropFirst(split)))
                XCTAssertFalse(scanner.consume(line))
            }
        }
    }

    func testLongPromptInSameReadDoesNotHideNotice() {
        var scanner = MuxAutoStartFallbackScanner(expected: .zmx)
        let line = Data("welcome\r\r\nrootshell: zmx not found. Starting a shell.\r\r\n".utf8)
        XCTAssertTrue(scanner.consume(line + Data(repeating: 65, count: 32_768)))
    }

    func testWrongBinaryAndInlineTextDoNotConsumeTheNotice() {
        var scanner = MuxAutoStartFallbackScanner(expected: .tmux)
        XCTAssertFalse(scanner.consume(Data("\r\nrootshell: herdr not found. Starting a shell.\r\n".utf8)))
        XCTAssertFalse(scanner.consume(Data("echo rootshell: tmux not found. Starting a shell.\r\n".utf8)))
        XCTAssertFalse(scanner.consume(Data("\nrootshell: tmux not found. Starting a shell. More text\r\n".utf8)))
        XCTAssertTrue(scanner.consume(Data("rootshell: tmux not found. Starting a shell.\r\n".utf8)))
    }

    func testLaterTerminalOutputCannotClearAnAttachment() {
        var scanner = MuxAutoStartFallbackScanner(expected: .herdr)
        XCTAssertFalse(scanner.consume(Data(repeating: 65, count: 16_384)))
        XCTAssertFalse(scanner.consume(Data("\r\nrootshell: herdr not found. Starting a shell.\r\n".utf8)))
    }

    func testMoshRedrawWithoutLineEndings() {
        var scanner = MuxAutoStartFallbackScanner(expected: .tmux, isMosh: true)
        XCTAssertTrue(scanner.consume(Data("\u{1B}[1;1Hrootshell: tmux not found. Starting a shell.\u{1B}[2;1H".utf8)))
    }
}
