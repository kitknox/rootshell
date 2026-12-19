#if !targetEnvironment(macCatalyst)

import Foundation
import os

/// Limits output before it becomes a shell variable or an argument. A partial
/// value could change the meaning of a later command, so overflow is fatal.
nonisolated final class ShellCommandCapture: Sendable {
    static let byteLimit = 4 * 1024 * 1024
    static let overflow = ShellError.ioError("command substitution exceeded 4 MiB. Filter the output or redirect it to a file")

    // Merged stderr can arrive concurrently with a pipeline's final stdout.
    // nil marks overflow and releases the accumulated data immediately.
    private let bytes = OSAllocatedUnfairLock<Data?>(initialState: Data())

    var exceededLimit: Bool { bytes.withLock { $0 == nil } }

    @discardableResult
    func append(_ chunk: Data) -> Bool {
        bytes.withLock { buffer in
            guard let count = buffer?.count, chunk.count <= Self.byteLimit - count else {
                buffer = nil
                return false
            }
            buffer?.append(chunk)
            return true
        }
    }

    func text() throws -> String {
        guard let data = bytes.withLock({ $0 }) else { throw Self.overflow }
        return String(decoding: data, as: UTF8.self)
    }
}

#endif
