#if canImport(Merry) && !CHINA_BUILD && !targetEnvironment(macCatalyst)

import Foundation
import Merry

extension LocalShellSession {
    /// Handle a `merry` command: the Merry coding agent TUI in this pane.
    func handleMerryCommand(_ command: String) {
        var args = command.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        args.removeFirst()

        var launchMode = TuiSession.LaunchMode.new
        var modelID: String?
        while !args.isEmpty {
            let arg = args.removeFirst()
            switch arg {
            case "-h", "--help":
                displayMerryHelp()
                return
            case "-r", "--resume":
                launchMode = .resumePicker
            case "-m", "--model":
                guard !args.isEmpty else { return merryFail("\(arg) needs a model id") }
                modelID = args.removeFirst()
            default:
                return merryFail("unknown argument '\(arg)'. Try merry --help.")
            }
        }

        let provider: Merry.Provider
        switch MerryProviderResolver.resolve(modelID: modelID) {
        case .success(let resolved): provider = resolved
        case .failure(let failure): return merryFail(failure.localizedDescription)
        }

        let sink = outputSink
        let merry = MerryCommand(
            onOutput: { data in sink.emit(data) },
            onComplete: { [weak self] in
                guard let self else { return }
                self.activeMerryCommand = nil
                self.sessionMode = .localShell
                guard self.isRunning else { return }
                self.onTitleChange?(self.formatPathForTitle(self.sessionCurrentDirectory))
                self.displayPrompt()
            }
        )

        do {
            try merry.start(
                workspace: sessionCurrentDirectory,
                provider: provider,
                launchMode: launchMode,
                cols: pty.windowSize.cols,
                rows: pty.windowSize.rows,
                onKeyboardInteractiveChallenge: { [weak self, weak merry] challenge in
                    guard let self, let merry, self.activeMerryCommand === merry else { return nil }
                    return await self.handleKeyboardInteractiveChallenge(challenge)
                }
            )
        } catch {
            return merryFail(error.localizedDescription)
        }

        sessionMode = .merryRunning
        activeMerryCommand = merry
        onTitleChange?("merry")
    }

    private func merryFail(_ message: String) {
        onOutput?("\r\nmerry: \(message)\r\n")
        displayPrompt()
    }

    private func displayMerryHelp() {
        let helpText = """

usage: merry [options]

Merry coding agent by Locez (https://github.com/locez/merry)
Uses the model selected in Settings > AI Assistant.

Shell tools start in this workspace. Use help or command -v to
discover commands. SSH needs a trusted host, saved authentication
and a remote command, for example ssh user@host 'pwd'.

Options:
  -m, --model <id>   Use this model instead of the selected one
  -r, --resume       Pick a previous session to resume
  -h, --help         Show this help

"""
        onOutput?(normalizeLineEndings(helpText))
        displayPrompt()
    }
}

#endif
