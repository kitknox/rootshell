//
//  RexPromptView.swift
//  rootshell
//
//  A question a server action puts to the user: a line of text, or a
//  choice from a list. One shows at a time; the rest wait their turn. A
//  prompt another device answers first closes here without an answer.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

@MainActor
final class RexPromptPresenter: NSObject, UIAdaptivePresentationControllerDelegate {
    /// Where to present; nil when no window of the connection is showing.
    var window: () -> UIWindow? = { nil }

    private struct Prompt {
        let callID: String
        let asker: String?
        let prompt: RexPrompt
        /// After this the server no longer takes an answer.
        let deadline: Date
        let answer: ([String: Any]) -> Void
    }

    private var waiting: [Prompt] = []
    private var current: (prompt: Prompt, controller: UIViewController)?
    /// A sheet on its way out: the next one waits until it is gone.
    private var dismissing = false
    /// Each prompt's own end, whether it is showing or waiting.
    private var expiries: [String: Task<Void, Never>] = [:]

    /// False when the prompt cannot be shown: a kind this client does not
    /// know, or no window to show it in.
    func show(
        callID: String,
        asker: String?,
        prompt: RexPrompt,
        deadline: Date,
        answer: @escaping ([String: Any]) -> Void
    ) -> Bool {
        guard prompt.kind == "input" || prompt.kind == "pick", window() != nil else { return false }
        waiting.append(Prompt(callID: callID, asker: asker, prompt: prompt, deadline: deadline, answer: answer))
        expiries[callID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.end(callID: callID)
        }
        presentNext()
        return true
    }

    /// The prompt ended elsewhere, or ran out: it closes without an answer.
    func end(callID: String) {
        expiries.removeValue(forKey: callID)?.cancel()
        waiting.removeAll { $0.callID == callID }
        guard let current, current.prompt.callID == callID else { return }
        self.current = nil
        dismiss(current.controller)
    }

    func endAll() {
        for task in expiries.values { task.cancel() }
        expiries.removeAll()
        waiting.removeAll()
        guard let current else { return }
        self.current = nil
        dismiss(current.controller)
    }

    private func presentNext() {
        guard current == nil, !dismissing, !waiting.isEmpty,
              let top = window()?.rootViewController?.topmostPresented else { return }
        let prompt = waiting.removeFirst()
        let callID = prompt.callID
        let view = RexPromptView(asker: prompt.asker, prompt: prompt.prompt) { [weak self] result in
            self?.finish(callID, with: result)
        }
        let controller = UIHostingController(rootView: view)
        controller.modalPresentationStyle = .formSheet
        #if !os(visionOS)
        if let sheet = controller.sheetPresentationController {
            sheet.detents = prompt.prompt.kind == "input" ? [.medium()] : [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        #endif
        controller.presentationController?.delegate = self
        top.present(controller, animated: true)
        guard controller.presentingViewController != nil else {
            // UIKit would not show it now: it stays first in line for the
            // next chance (another prompt, or one ending).
            waiting.insert(prompt, at: 0)
            return
        }
        current = (prompt, controller)
    }

    private func finish(_ callID: String, with result: [String: Any]) {
        guard let current, current.prompt.callID == callID else { return }
        self.current = nil
        expiries.removeValue(forKey: callID)?.cancel()
        // Too late: the server has stopped waiting for it.
        if current.prompt.deadline > Date() { current.prompt.answer(result) }
        dismiss(current.controller)
    }

    private func dismiss(_ controller: UIViewController) {
        guard controller.presentingViewController != nil, !controller.isBeingDismissed else {
            presentNext()
            return
        }
        dismissing = true
        controller.dismiss(animated: true) { [weak self] in
            self?.dismissing = false
            self?.presentNext()
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // Swiped away: the same as Cancel.
        guard let current, current.controller.presentationController === presentationController else { return }
        self.current = nil
        expiries.removeValue(forKey: current.prompt.callID)?.cancel()
        if current.prompt.deadline > Date() { current.prompt.answer(["cancelled": true]) }
        presentNext()
    }
}

struct RexPromptView: View {
    let asker: String?
    let prompt: RexPrompt
    let finish: ([String: Any]) -> Void

    @State private var text: String
    @State private var chosen: Set<String>
    @State private var filter = ""
    @FocusState private var fieldFocused: Bool

    init(asker: String?, prompt: RexPrompt, finish: @escaping ([String: Any]) -> Void) {
        self.asker = asker
        self.prompt = prompt
        self.finish = finish
        _text = State(initialValue: prompt.value ?? "")
        _chosen = State(initialValue: Set((prompt.items ?? []).filter { $0.selected == true }.map(\.id)))
    }

    private var isPick: Bool { prompt.kind == "pick" }
    private var isMultiple: Bool { isPick && prompt.multiple == true }
    private var allowsOther: Bool { isPick && !isMultiple && prompt.allowOther == true }

    var body: some View {
        NavigationStack {
            Group {
                if isPick { pickList } else { inputForm }
            }
            .navigationTitle(prompt.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") { finish(["cancelled": true]) }
                        .keyboardShortcut(.cancelAction)
                }
                if !isPick || isMultiple {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmLabel) { submit() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onAppear { fieldFocused = true }
    }

    private var confirmLabel: String {
        if let confirm = prompt.confirm, !confirm.isEmpty { return confirm }
        return isMultiple ? String(localized: "Choose") : String(localized: "OK")
    }

    private var footer: some View {
        Group {
            if let asker, !asker.isEmpty {
                Text("Asked by \(asker)")
            }
        }
    }

    // MARK: - Input

    private var inputForm: some View {
        Form {
            Section {
                TextField(prompt.placeholder ?? "", text: $text)
                    .focused($fieldFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(submit)
            } footer: {
                footer
            }
        }
    }

    // MARK: - Pick

    private var items: [RexPrompt.Item] {
        let all = prompt.items ?? []
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.subtitle?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var pickList: some View {
        List {
            if (prompt.items ?? []).count > 6 || allowsOther {
                Section {
                    TextField(prompt.placeholder ?? String(localized: "Filter"), text: $filter)
                        .focused($fieldFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(submitFilter)
                }
            }
            Section {
                ForEach(items, id: \.id) { item in
                    Button {
                        choose(item)
                    } label: {
                        row(item)
                    }
                    .buttonStyle(.plain)
                }
                if allowsOther, !filter.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        finish(["text": filter])
                    } label: {
                        Label("Use “\(filter)”", systemImage: "text.cursor")
                    }
                }
            } footer: {
                footer
            }
        }
    }

    private func row(_ item: RexPrompt.Item) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: item.icon))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let detail = item.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if isMultiple {
                Image(systemName: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chosen.contains(item.id) ? Color.accentColor : .secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func choose(_ item: RexPrompt.Item) {
        guard isMultiple else {
            finish(["ids": [item.id]])
            return
        }
        if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
    }

    /// Return in the filter: the only match, or the typed text when that
    /// is allowed.
    private func submitFilter() {
        if !isMultiple, items.count == 1, let only = items.first {
            finish(["ids": [only.id]])
        } else if allowsOther, !filter.isEmpty {
            finish(["text": filter])
        }
    }

    private func submit() {
        if isMultiple {
            // In the order the prompt listed them.
            finish(["ids": (prompt.items ?? []).map(\.id).filter { chosen.contains($0) }])
        } else {
            finish(["text": text])
        }
    }

    private static func symbol(for icon: String?) -> String {
        switch icon {
        case "document": return "doc"
        case "folder": return "folder"
        case "branch": return "arrow.triangle.branch"
        case "terminal": return "terminal"
        case "code": return "chevron.left.forwardslash.chevron.right"
        case "server": return "server.rack"
        case "database": return "cylinder"
        case "package": return "shippingbox"
        case "globe": return "globe"
        case "link": return "link"
        case "person": return "person"
        case "tag": return "tag"
        case "clock": return "clock"
        case "star": return "star"
        case "gear": return "gearshape"
        case "plus": return "plus"
        default: return "circle.dashed"
        }
    }
}
