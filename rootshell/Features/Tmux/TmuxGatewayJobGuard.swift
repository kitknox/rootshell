import Darwin
import Foundation

/// Keeps a local tmux gateway from typing into the shell once the job that
/// ran `tmux -CC` (usually `ssh host tmux -CC …`) is gone.
///
/// When that job ends without tmux's `%exit` reaching us (ssh dying after the
/// Mac slept, say), the shell gets the terminal back while control mode still
/// looks live, and the next tmux command runs as a shell command. Worse, ssh's
/// last words ("Broken pipe") make the core send a resync probe while ssh is
/// still alive but no longer reading: the probe waits in the terminal's input
/// queue, and the shell reads it as typed input once ssh exits.
///
/// The session checks the foreground group before each write and when the
/// group's leader exits, both on its serial write queue. Once the group is
/// gone, the guard flushes unread input and drops subsequent writes.
/// ROOTSHELL-TMUX (id=tmux-gateway-job-guard)
nonisolated final class TmuxGatewayJobGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let foregroundGroup: @Sendable () -> pid_t?
    private let groupExists: @Sendable (pid_t) -> Bool
    private let flushInput: @Sendable () -> Void
    private let onGone: @Sendable () -> Void
    private var tripped = false

    /// The terminal's foreground process group when control mode started:
    /// the job speaking tmux. Its leader's pid is the same number.
    let gatewayGroup: pid_t

    /// Nil if the terminal has no foreground process group to watch.
    init?(
        foregroundGroup: @escaping @Sendable () -> pid_t?,
        groupExists: @escaping @Sendable (pid_t) -> Bool,
        flushInput: @escaping @Sendable () -> Void,
        onGone: @escaping @Sendable () -> Void
    ) {
        guard let group = foregroundGroup(), group > 0 else { return nil }
        self.foregroundGroup = foregroundGroup
        self.groupExists = groupExists
        self.flushInput = flushInput
        self.onGone = onGone
        self.gatewayGroup = group
    }

    /// False, for good, once the gateway job has left the terminal.
    func allowsWrite() -> Bool {
        lock.lock()
        if tripped {
            lock.unlock()
            return false
        }
        let gone = Self.isGone(
            foreground: foregroundGroup(),
            gatewayGroup: gatewayGroup,
            gatewayGroupExists: { groupExists(gatewayGroup) })
        lock.unlock()
        if gone { jobExited() }
        return !gone
    }

    /// A pipeline can outlive its leader. After the one-shot exit notification,
    /// keep checking its remaining members even when there are no more writes.
    func checkAfterLeaderExit(on writeQueue: DispatchQueue) {
        guard allowsWrite() else { return }
        writeQueue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            self?.checkAfterLeaderExit(on: writeQueue)
        }
    }

    /// The gateway group has exited or lost the foreground.
    func jobExited() {
        lock.lock()
        let first = !tripped
        tripped = true
        lock.unlock()
        guard first else { return }
        flushInput()
        onGone()
    }

    /// The gateway job is gone when another group holds the terminal, or when
    /// it still names the job's group but no live process is left in it.
    static func isGone(
        foreground: pid_t?,
        gatewayGroup: pid_t,
        gatewayGroupExists: () -> Bool
    ) -> Bool {
        guard let foreground, foreground == gatewayGroup else { return true }
        return !gatewayGroupExists()
    }

    /// Whether a process group has a process that hasn't exited. Not
    /// `kill(-group, 0)`: for an exited process its parent hasn't collected
    /// yet it fails with EPERM, the same error as a live process of another
    /// user's, so it can't tell a dying ssh from a running `sudo`.
    static func processGroupExists(_ group: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PGRP, group]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else {
            return kill(-group, 0) == 0 || errno == EPERM
        }
        let stride = MemoryLayout<kinfo_proc>.stride
        // Room for a few processes joining between the two calls.
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 4)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else {
            return kill(-group, 0) == 0 || errno == EPERM
        }
        return procs.prefix(size / stride).contains { $0.kp_proc.p_stat != CChar(SZOMB) }
    }
}
