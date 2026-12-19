//
//  LocalForegroundPoller.swift
//  rootshell
//

import Foundation

/// Share the wakeup across local PTYs. A hidden pane still needs its icon
/// and Running card updated when a job starts or ends without output.
@MainActor
final class LocalForegroundPoller<Pane: AnyObject> {
    private let panes = NSHashTable<Pane>.weakObjects()
    private let pendingOutput = NSHashTable<Pane>.weakObjects()
    private let poll: (Pane, Bool) -> Bool
    private var tick = 0
    private(set) var periodicTimer: Timer?
    private(set) var outputTimer: Timer?

    /// Return false when the pane no longer has a running local session.
    init(poll: @escaping (Pane, _ revalidate: Bool) -> Bool) {
        self.poll = poll
    }

    func register(_ pane: Pane) {
        panes.add(pane)
        guard periodicTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                // A silent exec can change the program within the same group.
                self.tick = (self.tick + 1) % 5
                self.check(self.panes.allObjects, revalidateAll: self.tick == 0)
            }
        }
        periodicTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func remove(_ pane: Pane) {
        panes.remove(pane)
        pendingOutput.remove(pane)
        stopUnusedTimers()
    }

    /// The first output starts a 300 ms window. Later output joins the
    /// batch without pushing back its deadline, even on a continuous stream.
    func noteOutput(_ pane: Pane) {
        guard panes.contains(pane), !pendingOutput.contains(pane) else { return }
        pendingOutput.add(pane)
        guard outputTimer == nil else { return }
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.outputTimer = nil
                self.check(self.pendingOutput.allObjects, revalidateAll: true)
            }
        }
        outputTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func check(_ batch: [Pane], revalidateAll: Bool) {
        for pane in batch where panes.contains(pane) {
            // If the regular tick wins the race, service the output here
            // instead of waking up again to check the same process group.
            let hasOutput = pendingOutput.contains(pane)
            if hasOutput { pendingOutput.remove(pane) }
            if !poll(pane, revalidateAll || hasOutput) { panes.remove(pane) }
        }
        stopUnusedTimers()
    }

    private func stopUnusedTimers() {
        if pendingOutput.anyObject == nil {
            outputTimer?.invalidate()
            outputTimer = nil
        }
        if panes.anyObject == nil {
            periodicTimer?.invalidate()
            periodicTimer = nil
            tick = 0
        }
    }
}
