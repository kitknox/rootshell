#if DEBUG && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os

/// Each child has its own rootshell session and streams. Never let a libuv
/// process ID reach Darwin kill(), or block the editor while waiting for EOF.
nonisolated enum NeovimJobs {
    private static let jobs = OSAllocatedUnfairLock(initialState: [Int32: Task<Void, Never>]())

    static func exports(_ env: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> [String: String] {
        var values: [String: String] = [:]
        var i = 0
        while let entry = env?[i] {
            let pair = String(cString: entry).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            i += 1
        }
        return values
    }

    static func cancel(_ id: Int32) {
        jobs.withLock { $0[id] }?.cancel()
    }

    static func launch(
        _ id: Int32, _ args: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ cwd: UnsafePointer<CChar>?,
        _ env: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ input: Int32, _ output: Int32, _ errorFD: Int32,
        _ done: (@convention(c) (Int32, Int32) -> Void)?
    ) {
        var words = [String]()
        while let word = args?[words.count] { words.append(String(cString: word)) }
        let argv = words
        let directory = cwd.map { String(cString: $0) } ?? ""
        let environment = exports(env)
        let ports = Ports(input, output, errorFD)
        jobs.withLock { tasks in
            tasks[id] = Task.detached {
                let code: Int32
                do {
                    code = try await LocalShellProcess(workspace: directory).run(
                        argv: argv, stream: input < 0 ? nil : ShellInput(next: ports.read),
                        exports: environment,
                        stdout: { ports.write($0, to: output) },
                        stderr: { ports.write($0, to: errorFD) })
                } catch {
                    code = 1
                }
                _ = jobs.withLock { $0.removeValue(forKey: id) }
                ports.finish()
                done?(id, code)
            }
        }
    }

    /// The stdin producer may still be draining after its consumer exits.
    /// Keep its fd alive until that producer releases the ports.
    private nonisolated final class Ports: Sendable {
        let input: Int32
        let output: Int32
        let error: Int32
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(_ input: Int32, _ output: Int32, _ error: Int32) {
            self.input = input
            self.output = output
            self.error = error
            for fd in [output, error] where fd >= 0 {
                _ = fcntl(fd, F_SETNOSIGPIPE, 1)
            }
        }

        func read() -> Data? {
            var bytes = [UInt8](repeating: 0, count: 16384)
            var p = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            while !stopped.withLock({ $0 }) {
                let ready = poll(&p, 1, 100)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                if ready < 0 { return nil }
                let n = Darwin.read(input, &bytes, bytes.count)
                if n < 0 && errno == EINTR { continue }
                return n > 0 ? Data(bytes.prefix(n)) : nil
            }
            return nil
        }

        func write(_ data: Data, to fd: Int32) {
            guard fd >= 0 else { return }
            data.withUnsafeBytes { bytes in
                guard let start = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    let n = Darwin.write(fd, start.advanced(by: offset), bytes.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { return }
                    offset += n
                }
            }
        }

        func finish() {
            stopped.withLock { $0 = true }
            if output >= 0 { close(output) }
            if error >= 0 { close(error) }
        }

        deinit { if input >= 0 { close(input) } }
    }
}
#endif
