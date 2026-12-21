#if !targetEnvironment(macCatalyst)

import Foundation

/// Errors produced by the shell interpreter.
///
/// Control flow signals (break, continue, return, exit) use Swift's throw
/// mechanism to unwind through arbitrary nesting depths. The interpreter's
/// loop/function/top-level executors catch and handle these appropriately.
enum ShellError: Error {
    /// Script was interrupted by CTRL-C (cancellation token set).
    case cancelled

    /// Syntax error during parsing.
    case syntaxError(line: Int, _ message: String)

    /// `break [N]` — caught by the innermost loop executor, decremented per level.
    case breakSignal(Int)

    /// `continue [N]` — caught by the innermost loop executor, decremented per level.
    case continueSignal(Int)

    /// `return [N]` — caught by the function executor.
    case returnSignal(Int32)

    /// `exit [N]` — caught by the top-level runScript().
    case exitSignal(Int32)

    /// `${VAR:?message}` when VAR is unset or empty.
    case undefinedVariable(String)

    /// Division by zero in arithmetic expression.
    case divisionByZero

    /// General arithmetic expression error.
    case arithmeticError(String)

    /// CTRL-D during `read` builtin.
    case readEOF

    /// `${VAR<junk>}` — unrecognized parameter-expansion operator.
    case badSubstitution(String)

    /// Feature not yet implemented — gives a clear error message.
    case unsupported(String)

    /// I/O error (pipe creation failed, file not found, etc.)
    case ioError(String)

    /// Function, eval or source recursion past the depth cap or the stack headroom.
    case nestingTooDeep(name: String, kind: String, depth: Int)

    /// A parser or the executor ran into `ShellStack.reserve`.
    case stackExhausted(String)
}

extension ShellError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Interrupted"
        case .syntaxError(let line, let message):
            return "syntax error near line \(line): \(message)"
        case .breakSignal:
            return "break: not in a loop"
        case .continueSignal:
            return "continue: not in a loop"
        case .returnSignal:
            return "return: not in a function"
        case .exitSignal(let code):
            return "exit \(code)"
        case .undefinedVariable(let name):
            return "\(name): parameter not set"
        case .divisionByZero:
            return "division by zero"
        case .arithmeticError(let message):
            return message
        case .readEOF:
            return "read: EOF"
        case .badSubstitution(let content):
            return "${\(content)}: bad substitution"
        case .unsupported(let feature):
            return "not supported: \(feature)"
        case .ioError(let message):
            return message
        case .nestingTooDeep(let name, let kind, let depth):
            return "\(name): maximum \(kind) nesting level exceeded (\(depth))"
        case .stackExhausted(let what):
            return "\(what) nested too deeply"
        }
    }
}

/// The interpreter and its parsers recurse on the caller's stack, which can
/// be a 512 KiB dispatch worker. Each recursive step checks it keeps a
/// reserve free instead of overflowing.
nonisolated enum ShellStack {
    /// Function, eval and source nesting stops here.
    static let nestingReserve = 128 * 1024
    /// Parsers and the executor stop here. Lower, so recursion through
    /// functions, eval and source reports the nesting limit first.
    static let reserve = 96 * 1024

    static func hasHeadroom(_ bytes: Int = ShellStack.reserve) -> Bool {
        let thread = pthread_self()
        let bottom = Int(bitPattern: pthread_get_stackaddr_np(thread)) - pthread_get_stacksize_np(thread)
        var marker = 0
        return withUnsafeMutablePointer(to: &marker) { Int(bitPattern: $0) } - bottom >= bytes
    }

    static func check(_ what: String) throws {
        guard hasHeadroom() else { throw ShellError.stackExhausted(what) }
    }
}

/// Concurrent pipeline stages running in the whole app. Each one holds a
/// dispatch worker, and a caller parks another in `group.wait()`, so
/// nested or fanned-out pipelines (`x='eval "$x" | eval "$x"'`) must not
/// reach the process's worker-thread limit. Child shells start fresh
/// environments, so the budget cannot live on one.
nonisolated enum PipelineStageBudget {
    static let limit = 128
    private static let lock = UnfairLock()
    nonisolated(unsafe) private static var inUse = 0

    static func withStages<T>(_ count: Int, _ body: () throws -> T) throws -> T {
        let acquired = lock.withLock {
            guard inUse + count <= limit else { return false }
            inUse += count
            return true
        }
        guard acquired else {
            throw ShellError.ioError("pipeline: too many stages running at once (limit \(limit))")
        }
        defer { lock.withLock { inUse -= count } }
        return try body()
    }
}

/// Thread-safe cancellation token using os_unfair_lock (matches project's UnfairLock pattern).
///
/// Checked at every loop iteration, before every command execution, and every N
/// iterations in tight builtin-only loops. The cost of checking is a single
/// os_unfair_lock round-trip (~nanoseconds, uncontended).
nonisolated final class CancellationToken: @unchecked Sendable {
    private let lock = UnfairLock()
    private var _cancelled = false

    nonisolated var isCancelled: Bool {
        lock.withLock { _cancelled }
    }

    nonisolated func cancel() {
        lock.withLock { _cancelled = true }
    }

    nonisolated func reset() {
        lock.withLock { _cancelled = false }
    }
}

#endif
