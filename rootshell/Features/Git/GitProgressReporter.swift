#if !targetEnvironment(macCatalyst)

import Foundation

/// Progress flags shared by Git commands that expose libgit2 callbacks.
nonisolated struct GitProgressControl: Sendable {
    private(set) var quiet = false
    private var explicitProgress: Bool?

    /// Consume a progress-related command-line option.
    mutating func consume(_ argument: String) -> Bool {
        switch argument {
        case "-q", "--quiet":
            quiet = true
            return true
        case "--progress":
            explicitProgress = true
            return true
        case "--no-progress":
            explicitProgress = false
            return true
        default:
            return false
        }
    }

    func isEnabled(default defaultValue: Bool) -> Bool {
        !quiet && (explicitProgress ?? defaultValue)
    }
}

/// A Git command whose human-readable status and progress have their own
/// output channel. The ios_system bridge maps this channel to stderr, while
/// the direct interactive path maps both channels to the terminal.
protocol GitProgressSubcommand: GitSubcommand {
    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void,
        statusOutput: @escaping @Sendable (String) -> Void,
        progressDefault: Bool
    ) throws -> Int32
}

extension GitProgressSubcommand {
    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void
    ) throws -> Int32 {
        try run(
            repo: repo,
            args: args,
            cols: cols,
            output: output,
            statusOutput: output,
            progressDefault: true
        )
    }
}

/// Limits terminal repaint traffic while preserving useful byte-count updates
/// during a long percentage step. The latest suppressed update is flushed by
/// `finish()` so a command never ends on stale progress.
nonisolated final class GitProgressReporter: @unchecked Sendable {
    typealias Clock = @Sendable () -> UInt64

    private nonisolated struct Update: Equatable {
        let phase: String
        let label: String
        let current: Int
        let total: Int
        let suffix: String
    }

    private let enabled: Bool
    private let cols: UInt16
    private let output: @Sendable (String) -> Void
    private let now: Clock
    private let minimumIntervalNanoseconds: UInt64
    private let lock = NSLock()

    private var lastReceived: Update?
    private var lastEmitted: Update?
    private var lastEmissionTime: UInt64?
    private var hasRendered = false
    private var isFinished = false

    init(
        enabled: Bool,
        cols: UInt16,
        minimumIntervalNanoseconds: UInt64 = 100_000_000,
        now: @escaping Clock = { DispatchTime.now().uptimeNanoseconds },
        output: @escaping @Sendable (String) -> Void
    ) {
        self.enabled = enabled
        self.cols = cols
        self.minimumIntervalNanoseconds = minimumIntervalNanoseconds
        self.now = now
        self.output = output
    }

    func report(
        phase: String,
        label: String? = nil,
        current: Int,
        total: Int,
        suffix: String = ""
    ) {
        guard enabled, total > 0 else { return }

        let update = Update(
            phase: phase,
            label: label ?? phase,
            current: current,
            total: total,
            suffix: suffix
        )

        lock.lock()
        defer { lock.unlock() }

        guard !isFinished else { return }
        guard update != lastReceived else { return }
        lastReceived = update

        let timestamp = now()
        let phaseChanged = lastEmitted?.phase != update.phase
        let completed = update.current >= update.total && !(
            lastEmitted?.phase == update.phase &&
            (lastEmitted?.current ?? 0) >= (lastEmitted?.total ?? 1)
        )
        let intervalElapsed: Bool
        if let lastEmissionTime {
            intervalElapsed = timestamp &- lastEmissionTime >= minimumIntervalNanoseconds
        } else {
            intervalElapsed = true
        }

        guard phaseChanged || completed || intervalElapsed else { return }
        emit(update, at: timestamp)
    }

    /// Flush the newest throttled update and terminate the in-place progress
    /// line. No output is produced when progress was disabled or never shown.
    func finish() {
        guard enabled else { return }

        lock.lock()
        defer { lock.unlock() }

        guard !isFinished else { return }
        isFinished = true
        if let lastReceived, lastReceived != lastEmitted {
            emit(lastReceived, at: now())
        }
        if hasRendered {
            output("\r\n")
        }
    }

    private func emit(_ update: Update, at timestamp: UInt64) {
        output(GitStyle.formatProgressLine(
            label: update.label,
            current: update.current,
            total: update.total,
            cols: cols,
            suffix: update.suffix
        ))
        lastEmitted = update
        lastEmissionTime = timestamp
        hasRendered = true
    }
}

#endif
