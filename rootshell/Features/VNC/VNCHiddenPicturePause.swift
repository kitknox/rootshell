/// Stops a remote screen's pictures while nothing shows its pane, and brings
/// back a whole one when the pane shows again. The connection stays up.
@MainActor
final class VNCHiddenPicturePause {
    /// Whether the session draws pictures nobody sees.
    private let canPause: @MainActor () -> Bool
    /// False if the server cannot pause, or not yet.
    private let pause: @MainActor () async -> Bool
    private let resume: @MainActor () async -> Void
    /// A quick look at another tab costs no pause. A pane that connects while
    /// hidden draws for this long first: its first pictures are checked for a
    /// login screen.
    private let interval: Duration

    private var isHidden = false
    private var isPaused = false
    private var isStopped = false
    /// What the last check found. Two in a row are needed for a pause.
    private var couldPause = false
    /// Counts lost connections: a pause belongs to the one it was sent on.
    private var lostConnections = 0
    private var task: Task<Void, Never>?

    init(
        interval: Duration = .seconds(5),
        canPause: @escaping @MainActor () -> Bool,
        pause: @escaping @MainActor () async -> Bool,
        resume: @escaping @MainActor () async -> Void
    ) {
        self.interval = interval
        self.canPause = canPause
        self.pause = pause
        self.resume = resume
    }

    func setHidden(_ hidden: Bool) {
        guard !isStopped, hidden != isHidden else { return }
        isHidden = hidden
        couldPause = hidden && canPause()
        let previous = task
        previous?.cancel()
        task = Task { [weak self, interval] in
            // A pause or a resume that is still being sent must finish first.
            await previous?.value
            guard hidden else {
                await self?.resumeIfPaused()
                return
            }
            // Keep checking: a reconnect starts with pictures on, and Picture
            // in Picture can end while the pane is hidden.
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.update()
            }
        }
    }

    /// The next connection starts with pictures on and draws its own first
    /// ones. The session keeps the old one on screen until then, so `canPause`
    /// alone cannot tell.
    func connectionLost() {
        lostConnections += 1
        couldPause = false
        isPaused = false
    }

    /// Final: the pane is closing.
    func stop() {
        isStopped = true
        task?.cancel()
        task = nil
    }

    private func update() async {
        guard canPause() else {
            couldPause = false
            await resumeIfPaused()
            return
        }
        guard couldPause else {
            couldPause = true
            return
        }
        let connection = lostConnections
        let paused = await pause()
        isPaused = paused && connection == lostConnections
    }

    private func resumeIfPaused() async {
        guard isPaused else { return }
        // In its own task: hiding the pane again cancels this one, and a
        // cancelled request would leave old parts in the picture.
        await Task { [resume] in await resume() }.value
        isPaused = false
    }
}
