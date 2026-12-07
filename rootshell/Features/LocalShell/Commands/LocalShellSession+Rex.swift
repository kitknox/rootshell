#if !targetEnvironment(macCatalyst)

import Foundation

extension LocalShellSession {

    /// `rex cp` typed at the prompt; Ctrl-C cancels it.
    func handleRexCommand(_ command: String) {
        switch RexCopyCommand.parse(command) {
        case .help:
            finishRexCommand(output: RexCopyCommand.helpText, status: 0)
        case .error(let message):
            finishRexCommand(output: "rex: \(message)\n", status: 1)
        case .copy(let copy):
            let sink = outputSink
            sessionMode = .rexCopyRunning
            onTitleChange?("rex cp")
            activeRexCopyTask = Task { @MainActor [weak self, directory = sessionCurrentDirectory] in
                let status = await RexCopyRunner.run(copy, directory: directory, inline: true) {
                    sink.emitString($0.replacingOccurrences(of: "\n", with: "\r\n"))
                }
                guard let self else { return }
                self.activeRexCopyTask = nil
                self.sessionMode = .localShell
                self.finishRexCommand(output: "", status: status)
            }
        }
    }

    private func finishRexCommand(output: String, status: Int32) {
        lastCommandSucceeded = status == 0
        scriptCommandExitCode = status
        if !output.isEmpty { onOutput?(normalizeLineEndings(output)) }
        guard isRunning else { return }
        onTitleChange?(formatPathForTitle(sessionCurrentDirectory))
        displayPrompt()
    }
}

#endif
