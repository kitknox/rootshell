import Foundation
import XCTest

final class GitGrepScanTests: XCTestCase {
    /// Serves bytes the way a file does, and counts what was asked for.
    private final class Reader {
        private let bytes: [UInt8]
        private let largestRead: Int
        /// Fails every read once this many bytes have been served.
        private let interruptAfter: Int
        private(set) var served = 0
        private(set) var largestRequest = 0

        init(_ bytes: [UInt8], largestRead: Int = .max, interruptAfter: Int = .max) {
            self.bytes = bytes
            self.largestRead = largestRead
            self.interruptAfter = interruptAfter
        }

        convenience init(_ text: String, largestRead: Int = .max) {
            self.init(Array(text.utf8), largestRead: largestRead)
        }

        var lines: GitGrepLines {
            GitGrepLines { [self] buffer in
                largestRequest = max(largestRequest, buffer.count)
                if served >= interruptAfter { return -1 }
                let count = min(buffer.count, largestRead, bytes.count - served)
                buffer.copyBytes(from: bytes[served..<(served + count)])
                served += count
                return count
            }
        }
    }

    private struct Result {
        var hits: Int
        /// "3:text" for a match, "3-text" for context, "--" for a gap.
        var output: [String]
        var failed: Bool
    }

    private func scan(_ reader: Reader, before: Int = 0, after: Int = 0, limit: Int = .max) -> Result {
        var lines = reader.lines
        var output: [String] = []
        let hits = GitGrepScan(before: before, after: after, limit: limit)
            .run(&lines, matches: { $0.contains("x") }, emit: { event in
                switch event {
                case .gap: output.append("--")
                case .line(let number, let text, let isHit): output.append("\(number)\(isHit ? ":" : "-")\(text)")
                }
            })
        return Result(hits: hits, output: output, failed: lines.failed)
    }

    private let block = GitGrepLines.blockSize

    // MARK: Stopping early

    func testFirstMatchReadsOneBlock() {
        // What -q, -l, -L and -m 1 ask for.
        let reader = Reader(String(repeating: "x\n", count: 1_000_000))
        let result = scan(reader, limit: 1)
        XCTAssertEqual(result.hits, 1)
        XCTAssertEqual(result.output, ["1:x"])
        XCTAssertEqual(reader.served, block)
    }

    func testLimitStopsInTheBlockThatReachesIt() {
        let reader = Reader(String(repeating: "x\n", count: 1_000_000))
        XCTAssertEqual(scan(reader, limit: block / 2 + 1).hits, block / 2 + 1)
        XCTAssertEqual(reader.served, block * 2)
    }

    func testLimitReadsOnlyItsTrailingContext() {
        let reader = Reader(String(repeating: "x\n", count: 1_000_000))
        let result = scan(reader, before: 3, after: 2, limit: 1)
        XCTAssertEqual(result.hits, 1)
        // Later matches are context once the limit is reached, as in git.
        XCTAssertEqual(result.output, ["1:x", "2-x", "3-x"])
        XCTAssertEqual(reader.served, block)
    }

    func testZeroLimitReadsNothing() {
        let reader = Reader("x\n")
        XCTAssertEqual(scan(reader, after: 5, limit: 0).hits, 0)
        XCTAssertEqual(reader.served, 0)
    }

    func testInterruptedReadStopsTheScan() {
        let reader = Reader([UInt8](repeating: 0x0A, count: block * 10), interruptAfter: block * 2)
        let result = scan(reader, before: 2, after: 2)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.hits, 0)
        XCTAssertEqual(reader.served, block * 2)
    }

    func testInterruptedReadDropsTheUnfinishedLine() {
        let result = scan(Reader(Array("x\nx unfinished".utf8), interruptAfter: 14))
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.output, ["1:x"])
    }

    func testReadsStayOneBlockAfterALongLine() {
        let reader = Reader(String(repeating: "p", count: block * 8) + "\n" + String(repeating: "a\n", count: block * 8))
        _ = scan(reader)
        XCTAssertLessThanOrEqual(reader.largestRequest, block)
    }

    // MARK: Files

    func testFileThatGrowsWhileReadEndsAtItsOpeningSize() {
        var lines = GitGrepLines(source: GitGrepLines.fileSource(size: block + 4, isStopped: { false }) { buffer in
            for index in buffer.indices { buffer[index] = index % 2 == 0 ? 0x78 : 0x0A }
            return buffer.count
        })
        XCTAssertEqual(GitGrepScan().run(&lines, matches: { $0 == "x" }, emit: { _ in }), block / 2 + 2)
        XCTAssertFalse(lines.failed)
    }

    /// Reads "x\n" with each of `errors` coming first.
    private func readFile(errors: [Int32], isStopped: @escaping () -> Bool = { false }) -> (line: String?, failed: Bool, reads: Int) {
        var pending = errors
        var reads = 0
        var lines = GitGrepLines(source: GitGrepLines.fileSource(size: 2, isStopped: isStopped) { buffer in
            reads += 1
            if !pending.isEmpty {
                errno = pending.removeFirst()
                return -1
            }
            buffer.copyBytes(from: [0x78, 0x0A])
            return 2
        })
        let line = lines.next()
        return (line, lines.failed, reads)
    }

    func testInterruptedSystemCallIsRetried() {
        let result = readFile(errors: [EINTR, EINTR])
        XCTAssertEqual(result.line, "x")
        XCTAssertFalse(result.failed)
        XCTAssertEqual(result.reads, 3)
    }

    func testInterruptedSystemCallIsNotRetriedOnceStopped() {
        var checks = 0
        let result = readFile(errors: [EINTR, EINTR], isStopped: { checks += 1; return checks > 1 })
        XCTAssertNil(result.line)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.reads, 1)
    }

    func testReadErrorFails() {
        let result = readFile(errors: [EIO])
        XCTAssertNil(result.line)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.reads, 1)
    }

    // MARK: Context

    func testContextGroupsAndGaps() {
        let text = "a\nb\nx1\nc\nx2\nd\ne\nf\ng\nx3\n"
        XCTAssertEqual(scan(Reader(text), before: 1, after: 1).output,
                       ["2-b", "3:x1", "4-c", "5:x2", "6-d", "--", "9-g", "10:x3"])
        XCTAssertEqual(scan(Reader(text), before: 2, after: 2).output,
                       ["1-a", "2-b", "3:x1", "4-c", "5:x2", "6-d", "7-e", "8-f", "9-g", "10:x3"])
        XCTAssertEqual(scan(Reader(text)).output, ["3:x1", "5:x2", "10:x3"])
    }

    func testLeadingContextKeepsTheLastLinesInOrder() {
        XCTAssertEqual(scan(Reader("a\nb\nc\nd\ne\nx\n"), before: 3).output, ["3-c", "4-d", "5-e", "6:x"])
    }

    func testHugeContextIsBoundedByTheFile() {
        XCTAssertEqual(scan(Reader("a\nx\nb\n"), before: .max, after: .max).output, ["1-a", "2:x", "3-b"])
    }

    // MARK: Lines

    func testLinesAreTheSameHoweverReadsAreSplit() {
        let text = "x\r\n\r\ncaf\u{E9} x\n\nlast x"
        for size in [1, 2, 3, 7, Int.max] {
            XCTAssertEqual(scan(Reader(text, largestRead: size), before: 9, after: 9).output,
                           ["1:x\r", "2-\r", "3:caf\u{E9} x", "4-", "5:last x"], "read size \(size)")
        }
    }

    func testLineLongerThanABlock() {
        let long = String(repeating: "p", count: block * 3 + 5) + "x"
        XCTAssertEqual(scan(Reader("a\n\(long)\nb\nx\n")).output, ["2:\(long)", "4:x"])
    }

    func testEmptyFileHasNoLines() {
        XCTAssertEqual(scan(Reader(""), before: 1, after: 1).output, [])
    }

    // MARK: Binary

    func testBinaryLooksAtTheFirst8000Bytes() {
        var bytes = [UInt8](repeating: 0x61, count: block * 4)
        bytes[8000] = 0
        let text = Reader(bytes, largestRead: 100)
        var lines = text.lines
        XCTAssertFalse(lines.isBinary())
        XCTAssertEqual(text.served, 8000)

        bytes[7999] = 0
        lines = Reader(bytes, largestRead: 100).lines
        XCTAssertTrue(lines.isBinary())
    }

    func testBinaryCheckLosesNoLines() {
        var lines = Reader("a\nx\n").lines
        XCTAssertFalse(lines.isBinary())
        XCTAssertEqual(lines.next(), "a")
        XCTAssertEqual(lines.next(), "x")
        XCTAssertNil(lines.next())
    }
}
