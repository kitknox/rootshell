import Foundation
import Darwin

private final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var streams = [Data(), Data()]
    func append(_ index: Int, _ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        streams[index].append(chunk)
    }
    func value(_ index: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        return streams[index]
    }
}

@main
struct IOSCommandOutputReaderTests {
    static func makePipe() -> [Int32] {
        var fds: [Int32] = [-1, -1]
        precondition(pipe(&fds) == 0)
        precondition(fcntl(fds[1], F_SETNOSIGPIPE, 1) == 0)
        return fds
    }

    static func main() {
        // A deferred worker retains both writers indefinitely. Completion must
        // return promptly, preserve queued bytes, and close only the read ends.
        let output = makePipe(), error = makePipe()
        precondition(write(output[1], "queued output", 13) == 13)
        precondition(write(error[1], "queued error", 12) == 12)
        let reader = IOSCommandOutputReader(), captured = Captured()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            reader.drain([output[0], error[0]]) { captured.append($0, $1) }
            done.signal()
        }
        reader.finish()
        precondition(done.wait(timeout: .now() + 1) == .success)
        precondition(captured.value(0) == Data("queued output".utf8))
        precondition(captured.value(1) == Data("queued error".utf8))
        precondition(fcntl(output[1], F_GETFD) >= 0 && fcntl(error[1], F_GETFD) >= 0)
        close(output[1]); close(error[1])

        // stderr can exceed pipe capacity while stdout is open and idle.
        let idle = makePipe(), busy = makePipe()
        let streaming = IOSCommandOutputReader(), result = Captured()
        let drained = DispatchSemaphore(value: 0), written = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            streaming.drain([idle[0], busy[0]]) { result.append($0, $1) }
            drained.signal()
        }
        let data = Data((0..<524288).map { UInt8(truncatingIfNeeded: $0) })
        DispatchQueue.global().async {
            data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = write(busy[1], bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    precondition(count > 0)
                    offset += count
                }
            }
            close(busy[1]); written.signal()
        }
        precondition(written.wait(timeout: .now() + 3) == .success)
        streaming.finish()
        precondition(drained.wait(timeout: .now() + 1) == .success)
        precondition(result.value(1) == data)
        close(idle[1])
        print("Native output draining regressions passed")
    }
}
