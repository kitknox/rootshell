//
//  LocalForegroundPoller.swift
//  rootshell
//

import Foundation

/// Local panes share a wakeup. Even a hidden pane needs its icon and
/// Running card updated when a job starts or ends without output.
@MainActor
final class LocalForegroundPoller<Pane: AnyObject> {
    private let panes = NSHashTable<Pane>.weakObjects()
    private let isBackgrounded: () -> Bool
    private let poll: (Pane, Bool) -> Bool
    private var tick = 0
    private(set) var timer: Timer?

    /// Return false from poll when the local session has ended.
    init(isBackgrounded: @escaping () -> Bool, poll: @escaping (Pane, _ revalidate: Bool) -> Bool) {
        self.isBackgrounded = isBackgrounded
        self.poll = poll
    }

    func register(_ pane: Pane) {
        panes.add(pane)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.pollPanes()
            }
        }
        // Let macOS group this wakeup with others.
        timer.tolerance = 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func remove(_ pane: Pane) {
        panes.remove(pane)
        stopIfEmpty()
    }

    private func pollPanes() {
        defer { stopIfEmpty() }
        guard !isBackgrounded() else { return }
        // A silent exec can change the program within the same process group.
        tick = (tick + 1) % 5
        for pane in panes.allObjects {
            if !poll(pane, tick == 0) { panes.remove(pane) }
        }
    }

    private func stopIfEmpty() {
        guard panes.anyObject == nil else { return }
        timer?.invalidate()
        timer = nil
        tick = 0
    }
}
