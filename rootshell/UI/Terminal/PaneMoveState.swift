import Foundation
import Observation

/// The move was acknowledged. Only the second, floating operation failed.
struct PaneRefloatError: LocalizedError {
    let reason: String

    var errorDescription: String? {
        String(localized: "Pane moved as a split. Couldn’t float it: \(reason)")
    }
}

/// Lives on the tab, so a tmux reconcile replacing the split host cannot lose
/// the in-flight guard or its error message.
@MainActor
@Observable
final class PaneMoveState {
    /// SwiftUI can reuse a context menu across multiple presentations.
    var menuRevision = 0
    private(set) var requestID: UUID?
    private(set) var errorMessage: String?
    @ObservationIgnored private var clearErrorTask: Task<Void, Never>?

    private var merging = false
    /// A failed refresh after an acknowledged merge must not reopen the
    /// retiring window to local insertions before the next server view.
    var awaitingMergeLayout = false

    var isMerging: Bool { merging || awaitingMergeLayout }
    var isPending: Bool { requestID != nil || awaitingMergeLayout }

    func begin(merging: Bool = false) -> UUID? {
        guard !isPending else { return nil }
        clearErrorTask?.cancel()
        errorMessage = nil
        self.merging = merging
        let id = UUID()
        requestID = id
        return id
    }

    func finish(_ id: UUID, error: String? = nil) {
        guard requestID == id else { return }
        requestID = nil
        merging = false
        if let error { showError(error) }
    }

    func showError(_ message: String) {
        clearErrorTask?.cancel()
        errorMessage = message
        clearErrorTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.errorMessage = nil
        }
    }

    deinit { clearErrorTask?.cancel() }
}
