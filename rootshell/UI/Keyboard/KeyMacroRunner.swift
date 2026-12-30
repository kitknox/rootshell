//
//  KeyMacroRunner.swift
//  rootshell
//
//  Sends custom keys and swipe sequences. Steps go out at once up to the first
//  pause; what follows a pause stops as soon as the user types anything else.
//

import UIKit

@MainActor
final class KeyMacroRunner {
    static let shared = KeyMacroRunner()

    private final class Run {
        weak var target: KeyboardButtonDelegate?
        let outputs: [KeyMacro.Output]
        let completion: (() -> Void)?
        var index = 0
        var pause: Task<Void, Never>?
        init(target: KeyboardButtonDelegate, outputs: [KeyMacro.Output], completion: (() -> Void)?) {
            self.target = target; self.outputs = outputs; self.completion = completion
        }
    }
    /// The macro waiting out a pause on each target.
    private var runs: [ObjectIdentifier: Run] = [:]

    /// `completion` runs once the last step is out; a macro that stops early skips it.
    func run(_ steps: [SequenceStep], on delegate: KeyboardButtonDelegate, completion: (() -> Void)? = nil) {
        guard let target = delegate.macroTarget else { return }
        cancel(on: target)
        do {
            let steps = try KeyMacro.flatten(steps) { KeyboardToolbarManager.shared.customKey(for: $0)?.sequence }
            // Read now, while the tap that asked for it is current.
            let clipboard = steps.contains(.insert(.clipboard)) ? UIPasteboard.general.string : nil
            // Before the questions: a macro that cannot run should not ask any.
            _ = try KeyMacro.outputs(for: steps) { clipboard }
            KeyMacroPrompt.ask(KeyMacro.questions(in: steps), for: target) { [weak self, weak target] answers in
                guard let self, let target,
                      let outputs = try? KeyMacro.outputs(for: steps, answers: answers, clipboard: { clipboard }) else { return }
                let run = Run(target: target, outputs: outputs, completion: completion)
                self.runs[ObjectIdentifier(target)] = run
                self.advance(run)
            }
        } catch { KeyMacroPrompt.show(error, for: target) }
    }

    /// Stops what is left of a macro. Every way of typing calls this.
    func cancel(on delegate: KeyboardButtonDelegate) {
        guard !runs.isEmpty, let target = delegate.macroTarget else { return }
        runs.removeValue(forKey: ObjectIdentifier(target))?.pause?.cancel()
    }

    private func isCurrent(_ run: Run) -> Bool { runs.values.contains { $0 === run } }

    private func finish(_ run: Run) {
        runs = runs.filter { $0.value !== run && $0.value.target != nil }
    }

    private func advance(_ run: Run) {
        while run.index < run.outputs.count {
            // A step can be an app shortcut, which may close the terminal or start another macro.
            guard isCurrent(run) else { return }
            guard let target = run.target, target.canReceiveMacro else { return finish(run) }
            let output = run.outputs[run.index]
            run.index += 1
            let isLast = run.index == run.outputs.count
            var pause = 0
            switch output {
            case .combo(let combo):
                let data = combo.terminalData()
                if target.sendKeyCombo(combo) {
                    if target.pasteIsLate, !isLast { return finish(run) }
                } else if !data.isEmpty {
                    target.sendSequenceData(data)
                }
                // Apart, so the program does not read Escape and the next byte as Alt.
                if data.last == 0x1B, !isLast { pause = 50 }
            case .text(let text):
                let data = SequenceStep.typed(text)
                if !data.isEmpty { target.sendSequenceData(data) }
                if data.last == 0x1B, !isLast { pause = 50 }
            case .paste(let text):
                guard target.sendPaste(text) else { return finish(run) }
                if target.pasteIsLate, !isLast { return finish(run) }
            case .wait(let milliseconds): pause = milliseconds
            }
            guard pause == 0 else {
                run.pause = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(pause))
                    guard !Task.isCancelled, let self, self.isCurrent(run) else { return }
                    self.advance(run)
                }
                return
            }
        }
        guard isCurrent(run) else { return }
        finish(run)
        run.completion?()
    }
}

/// The questions a macro asks, and why one did not run.
@MainActor
private enum KeyMacroPrompt {
    /// Asks one question at a time. Cancel sends nothing at all. With nothing
    /// to ask, `then` runs before this returns.
    static func ask(_ questions: [SequenceStep.Question], for target: KeyboardButtonDelegate,
                    then: @escaping ([String: String]) -> Void) {
        guard !questions.isEmpty else { return then([:]) }
        ask(questions[...], answers: [:], for: target, restoreKeyboard: target.macroKeyboardRestorer(), then: then)
    }

    private static func ask(_ questions: ArraySlice<SequenceStep.Question>, answers: [String: String],
                            for target: KeyboardButtonDelegate, restoreKeyboard: @escaping () -> Void,
                            then: @escaping ([String: String]) -> Void) {
        guard let question = questions.first else {
            restoreKeyboard()
            return then(answers)
        }
        let alert = UIAlertController(title: question.prompt, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = question.initial
            field.isSecureTextEntry = question.isSecret
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            restoreKeyboard()
        })
        let next = questions.dropFirst()
        let action = UIAlertAction(
            title: next.isEmpty ? String(localized: "Send", comment: "Button: sends a macro with the value just typed")
                : String(localized: "Next", comment: "Button: goes to a macro's next question"),
            style: .default
        ) { [weak alert, weak target] _ in
            guard let target else { return }
            var answers = answers
            answers[question.prompt] = alert?.textFields?.first?.text ?? ""
            ask(next, answers: answers, for: target, restoreKeyboard: restoreKeyboard, then: then)
        }
        alert.addAction(action)
        alert.preferredAction = action
        present(alert, for: target)
    }

    static func show(_ problem: KeyMacro.Problem, for target: KeyboardButtonDelegate) {
        let restoreKeyboard = target.macroKeyboardRestorer()
        let alert = UIAlertController(
            title: String(localized: "Custom Key Didn’t Run", comment: "Alert title: a macro sent nothing"),
            message: problem.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            restoreKeyboard()
        })
        present(alert, for: target)
    }

    private static func present(_ alert: UIAlertController, for target: KeyboardButtonDelegate) {
        guard var presenter = target.macroView?.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed { presenter = presented }
        presenter.present(alert, animated: true)
    }
}

extension KeyMacro.Problem {
    var message: String {
        switch self {
        case .missingKey: String(localized: "It runs a custom key that has been deleted.")
        case .runsItself: String(localized: "It runs itself, directly or through another custom key.")
        case .tooLong: String(localized: "It has too many steps. A custom key can send up to \(KeyMacro.maxSteps).")
        case .emptyClipboard: String(localized: "It pastes the clipboard, which has no text.")
        }
    }
}
