//
//  FileManagerSheets.swift
//  rootshell
//
//  Sheets presented by the file manager: location picker, name and path
//  entry, info and permissions, conflict resolution, shortcuts, and the
//  interactive auth prompts. All work fully from the keyboard.
//

import SwiftUI

// MARK: - Locations

/// A place the file manager can open: this device, the origin pane's session,
/// an SSH profile, or a storage provider.
struct FileManagerLocation: Identifiable {
    let id: String
    let endpoint: FileEndpoint
    let title: String
    let detail: String?
    let symbol: String
    var faviconDomain: String? = nil

    static func all(origin: FileEndpoint.PaneSource?) -> [FileManagerLocation] {
        var result: [FileManagerLocation] = [
            FileManagerLocation(id: "local", endpoint: .local, title: FileEndpoint.local.displayName, detail: nil, symbol: "internaldrive"),
        ]
        if let origin, origin.terminal != nil, !FileEndpoint.pane(origin).isLocal {
            result.append(FileManagerLocation(
                id: "pane", endpoint: .pane(origin), title: origin.displayName,
                detail: String(localized: "Current terminal connection", comment: "File manager location picker: reuse the pane's session"),
                symbol: "rectangle.connected.to.line.below"
            ))
        }
        let profiles = ConnectionProfileManager.shared.profiles
            .filter { !$0.isDeleted && $0.isSSHBased && $0.isAvailableOnCurrentPlatform }
            .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        for profile in profiles {
            let host = "\(profile.sshConfig.username)@\(profile.sshConfig.host)"
            let jumpHosts = profile.sshConfig.jumpChain.map(\.host).joined(separator: " → ")
            let via = jumpHosts.isEmpty ? "" : String(localized: " via \(jumpHosts)", comment: "File manager location picker: jump host suffix")
            let transport = profile.connectionProtocol == .trzsz ? " · tssh" : ""
            result.append(FileManagerLocation(
                id: profile.id.uuidString, endpoint: .profile(profile.id), title: profile.name,
                detail: host + via + transport, symbol: profile.iconName ?? profile.connectionProtocol.iconName
            ))
        }
        for provider in StorageProviderStore.shared.providers {
            let endpoint = FileEndpoint.storage(provider.id)
            let scope = provider.effectiveBucket ?? String(localized: "All buckets", comment: "File manager location picker: storage provider without a fixed bucket")
            result.append(FileManagerLocation(
                id: "storage:\(provider.id.uuidString)", endpoint: endpoint, title: provider.displayName,
                detail: "\(provider.preset.name) · \(scope)", symbol: endpoint.symbol,
                faviconDomain: provider.faviconDomain
            ))
        }
        return result
    }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(trimmed) || (detail?.localizedCaseInsensitiveContains(trimmed) ?? false)
    }
}

// MARK: - Location picker

struct EndpointPickerSheet: View {
    let manager: FileManagerModel
    let side: FilePaneModel.Side
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var cursor = 0
    @State private var focusRequest = 1
    @State private var arrowRepeat = ArrowKeyRepeatManager()
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    private var choices: [FileManagerLocation] {
        FileManagerLocation.all(origin: manager.originPane).filter { $0.matches(query) }
    }

    var body: some View {
        let choices = choices
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").themedDetail()
                    SidebarSearchField(
                        text: $query,
                        placeholder: String(localized: "Search locations", comment: "File manager location picker placeholder"),
                        fontSize: 16,
                        canFocus: true,
                        focusRequestID: KeyboardTracker.shared.isHardwareKeyboard ? focusRequest : 0,
                        onMoveUpBegan: { move(-1, .up, count: choices.count) },
                        onMoveUpEnded: { arrowRepeat.stop(direction: .up) },
                        onMoveDownBegan: { move(1, .down, count: choices.count) },
                        onMoveDownEnded: { arrowRepeat.stop(direction: .down) },
                        onEscape: onDismiss,
                        onSubmit: { if choices.indices.contains(cursor) { choose(choices[cursor]) } },
                        onFocusChange: { _ in }
                    )
                    .frame(height: 24)
                }
                .padding(10)
                .themedSurface(.primary.opacity(0.06))
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .padding()

                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                            Button { choose(choice) } label: {
                                HStack(spacing: 12) {
                                    FaviconIcon(domain: choice.faviconDomain, fallbackSymbol: choice.symbol).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(choice.title).foregroundStyle(.primary)
                                        if let detail = choice.detail {
                                            Text(detail).font(.caption).themedDetail().lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if manager.pane(side).endpoint == choice.endpoint {
                                        Image(systemName: "checkmark").themedForeground(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .themedSurface(index == cursor ? Color.accentColor.opacity(0.15) : sheetThemeColors?.rowBackground ?? .clear)
                            .listRowBackground(index == cursor ? Color.accentColor.opacity(0.15) : sheetThemeColors?.rowBackground)
                            .id(choice.id)
                        }
                    }
                    .listStyle(.plain)
                    .themedList()
                    .onChange(of: cursor) { _, index in
                        if choices.indices.contains(index) { proxy.scrollTo(choices[index].id) }
                    }
                }
            }
            .background(sheetThemeColors?.background.ignoresSafeArea())
            .navigationTitle(String(localized: "Choose Location", comment: "File manager location picker title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close(title: String(localized: "Cancel", comment: "Cancel button"), action: onDismiss)
                }
            }
            .onChange(of: query) { _, _ in cursor = 0 }
            .onDisappear { arrowRepeat.stop() }
        }
    }

    private func move(_ delta: Int, _ direction: ArrowKeyRepeatManager.Direction, count: Int) {
        let step = { cursor = min(max(cursor + delta, 0), max(0, count - 1)) }
        step()
        arrowRepeat.start(direction: direction, action: step)
    }

    private func choose(_ choice: FileManagerLocation) {
        arrowRepeat.stop()
        manager.pane(side).connect(to: choice.endpoint)
        manager.activeSide = side
        if case .profile(let id) = choice.endpoint { ConnectionProfileManager.shared.recordUsage(id: id) }
        onDismiss()
    }
}

// MARK: - Name / path entry

struct FileNameEntrySheet: View {
    let title: String
    let actionTitle: String
    let initialText: String
    let placeholder: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(submit)
                    .themedRow()
            }
            .themedList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close(title: String(localized: "Cancel", comment: "Cancel button"), action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionTitle, action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.height(200)])
        .onAppear {
            text = initialText
            focused = true
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed)
    }
}

// MARK: - Info and permissions

struct FileInfoSheet: View {
    let entry: RFEntry
    let endpointName: String
    let onApplyPermissions: (UInt32) -> Void
    let onDismiss: () -> Void

    @State private var mode: UInt32 = 0

    private struct PermissionRow {
        let label: String
        let masks: [UInt32]
    }

    private static let bits = [
        PermissionRow(label: String(localized: "Owner", comment: "File permissions row"), masks: [0o400, 0o200, 0o100]),
        PermissionRow(label: String(localized: "Group", comment: "File permissions row"), masks: [0o040, 0o020, 0o010]),
        PermissionRow(label: String(localized: "Everyone", comment: "File permissions row"), masks: [0o004, 0o002, 0o001]),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row(String(localized: "Location", comment: "File info label"), "\(endpointName):\(entry.path)")
                    if !entry.isDirectory {
                        row(String(localized: "Size", comment: "File info label"),
                            "\(FileRowView.sizeText(entry.size)) (\(entry.size.formatted()) bytes)")
                    }
                    if let date = entry.modifiedDate {
                        row(String(localized: "Modified", comment: "File info label"), FileRowView.dateText(date))
                    }
                    if let owner = entry.owner {
                        row(String(localized: "Owner", comment: "File info label"), owner)
                    }
                    if let target = entry.symlinkTarget {
                        row(String(localized: "Link Target", comment: "File info label"), target)
                    }
                }
                if entry.permissions != nil {
                    Section(String(localized: "Permissions", comment: "File info section")) {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                            GridRow {
                                Text("")
                                Text("Read").font(.caption)
                                Text("Write").font(.caption)
                                Text("Execute").font(.caption)
                            }
                            ForEach(Self.bits, id: \.label) { row in
                                GridRow {
                                    Text(row.label)
                                    ForEach(row.masks, id: \.self) { mask in
                                        Toggle("", isOn: binding(for: mask)).labelsHidden()
                                    }
                                }
                            }
                        }
                        .themedRow()
                        HStack {
                            Text(String(format: "%04o", mode & 0o7777)).font(.body.monospaced())
                            Text(FileRowView.permissionsText(mode)).font(.body.monospaced()).themedDetail()
                        }
                        .themedRow()
                    }
                }
            }
            .themedList()
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close(title: String(localized: "Close", comment: "Close button"), action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                }
                if entry.permissions != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        PanelBarButton.confirm(title: String(localized: "Apply", comment: "File info: apply permissions")) {
                            onApplyPermissions(mode & 0o7777)
                            onDismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(mode & 0o7777 == (entry.permissions ?? 0) & 0o7777)
                    }
                }
            }
        }
        .onAppear { mode = entry.permissions ?? 0 }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).textSelection(.enabled).multilineTextAlignment(.trailing)
        }
        .themedRow()
    }

    private func binding(for mask: UInt32) -> Binding<Bool> {
        Binding(
            get: { mode & mask != 0 },
            set: { isOn in mode = isOn ? mode | mask : mode & ~mask }
        )
    }
}

// MARK: - Conflicts

struct TransferConflictSheet: View {
    let question: FileTransferCenter.ConflictQuestion
    @State private var applyToAll = false
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    private var center: FileTransferCenter { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text("“\(question.name)” already exists in \(question.destinationDirectory).")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "doc.on.doc").themedForeground(.orange)
            }
            Text(question.job.title).font(.caption).themedDetail()
            Toggle(String(localized: "Apply to all conflicts in this transfer", comment: "File transfer conflict option"), isOn: $applyToAll)
            HStack {
                Button(String(localized: "Stop", comment: "File transfer conflict: cancel the job"), role: .cancel) {
                    center.cancelConflict()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(String(localized: "Skip", comment: "File transfer conflict: skip item")) { answer(.skip) }
                    .keyboardShortcut("s", modifiers: [])
                Button(String(localized: "Keep Both", comment: "File transfer conflict: keep both")) { answer(.keepBoth) }
                    .keyboardShortcut("k", modifiers: [])
                if question.isDirectory {
                    Button(String(localized: "Merge", comment: "File transfer conflict: merge folders")) { answer(.merge) }
                        .keyboardShortcut("m", modifiers: [])
                }
                Button(String(localized: "Replace", comment: "File transfer conflict: overwrite")) { answer(.replace) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .buttonStyle(.bordered)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(sheetThemeColors?.background.ignoresSafeArea())
        .presentationDetents([.height(210)])
        .interactiveDismissDisabled()
    }

    private func answer(_ resolution: TransferConflictResolution) {
        center.resolveConflict(resolution, applyToAll: applyToAll)
    }
}

// MARK: - Shortcuts

/// Every shortcut at a glance: two columns where they fit, one on a phone.
struct FileManagerShortcutsSheet: View {
    let onDismiss: () -> Void

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    private static let twoColumnMinWidth: CGFloat = 600

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    Group {
                        if geometry.size.width >= Self.twoColumnMinWidth {
                            HStack(alignment: .top, spacing: 36) {
                                column([.navigate, .view])
                                column([.select, .transfer, .manage, .queue])
                            }
                        } else {
                            column([.navigate, .select, .transfer, .manage, .view, .queue])
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
            }
            .background(sheetThemeColors?.background.ignoresSafeArea())
            .background {
                // Esc and ⌘/ close what ⌘/ opened; Return is on Done.
                Group {
                    Button("", action: onDismiss).keyboardShortcut(.cancelAction)
                    Button("", action: onDismiss).keyboardShortcut("/", modifiers: .command)
                }
                .opacity(0)
                .accessibilityHidden(true)
            }
            .navigationTitle(String(localized: "Keyboard Shortcuts", comment: "File manager shortcuts sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Done", comment: "Done button"), action: onDismiss)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .presentationSizing(.page)
    }

    private func column(_ groups: [FileManagerShortcut.Group]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(groups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 7) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .themedForeground(Color.accentColor)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(FileManagerShortcut.all.filter { $0.group == group }, id: \.command) { shortcut in
                        row(shortcut.title, keycaps: shortcut.keycaps, spoken: shortcut.glyph)
                    }
                    if group == .view, let sequence = KeybindManager.shared.sequence(for: .toggle_file_manager) {
                        row(String(localized: "Open or close the file manager", comment: "File manager shortcut list"),
                            keycaps: [Self.keycaps(sequence.symbolDescription)], spoken: sequence.symbolDescription)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "⇧⌘U" as a cap per modifier, then the rest.
    private static func keycaps(_ symbols: String) -> [String] {
        let modifiers = symbols.prefix { "⌃⌥⇧⌘".contains($0) }
        let key = String(symbols.dropFirst(modifiers.count))
        return modifiers.map { String($0) } + (key.isEmpty ? [] : [key])
    }

    private func row(_ title: String, keycaps: [[String]], spoken: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            ForEach(Array(keycaps.enumerated()), id: \.offset) { index, caps in
                if index > 0 {
                    Text("or", comment: "File manager shortcut list: between two ways to press a shortcut")
                        .font(.caption)
                        .themedDetail()
                }
                HStack(spacing: 3) {
                    ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in keycap(cap) }
                }
            }
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken)
    }

    private func keycap(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: text.count > 1 ? 12 : 14, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .frame(minWidth: 25, minHeight: 24)
            .themedSurface(Color.primary.opacity(0.10))
            .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
            }
    }
}

// MARK: - Auth prompts

struct FileManagerPromptSheet: View {
    let request: FileManagerPrompts.Request
    let prompts: FileManagerPrompts

    @State private var password = ""
    @FocusState private var passwordFocused: Bool

    var body: some View {
        switch request {
        case .keyboardInteractive(let challenge, let label, let round):
            KeyboardInteractivePromptView(
                challenge: challenge,
                sessionLabel: label,
                onSubmit: { prompts.respond(.responses($0)) },
                onCancel: { prompts.respond(.cancelled) }
            )
            .id(round)
        case .keyResolution(let config, let keys, let profileID):
            KeyResolutionSheet(
                unresolvedKeys: keys,
                config: config,
                profileID: profileID,
                connectionIdentity: nil,
                onResolved: { prompts.respond(.config($0)) },
                onCancel: { prompts.respond(.cancelled) }
            )
        case .password(let label):
            NavigationStack {
                Form {
                    SecureField(String(localized: "Password", comment: "Password field"), text: $password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .onSubmit { prompts.respond(.password(password)) }
                        .themedRow()
                }
                .themedList()
                .navigationTitle(label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PanelBarButton.close(title: String(localized: "Cancel", comment: "Cancel button")) { prompts.respond(.cancelled) }
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        PanelBarButton.confirm(title: String(localized: "Connect", comment: "Password prompt: connect")) { prompts.respond(.password(password)) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(password.isEmpty)
                    }
                }
            }
            .presentationDetents([.height(200)])
            .onAppear { passwordFocused = true }
        case .sudo(let prompt):
            sudoPrompt(prompt)
                .id(prompt.id)
        }
    }

    private func sudoPrompt(_ prompt: SudoPrompt) -> some View {
        let fieldTitle = prompt.promptText
            ?? prompt.account.map { String(localized: "Password for \($0)", comment: "sudo prompt field; the argument is a user name") }
            ?? String(localized: "Password", comment: "Password field")
        return NavigationStack {
            Form {
                if !prompt.info.isEmpty {
                    Section {
                        Text(prompt.info.suffix(8).joined(separator: "\n"))
                            .font(.callout)
                            .themedDetail()
                            .themedRow()
                    }
                }
                Section {
                    SecureField(fieldTitle, text: $password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .onSubmit { if !password.isEmpty { prompts.respond(.password(password)) } }
                        .themedRow()
                } header: {
                    if prompt.promptText != nil { Text(fieldTitle) }
                } footer: {
                    if prompt.isRetry {
                        Text(String(localized: "Incorrect, try again.", comment: "sudo prompt: the previous answer was rejected"))
                            .themedForeground(.red)
                    }
                }
            }
            .themedList()
            .navigationTitle(String(localized: "sudo on \(prompt.host)", comment: "sudo prompt title; the argument is a host name"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close(title: String(localized: "Cancel", comment: "Cancel button")) { prompts.respond(.cancelled) }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Authenticate", comment: "sudo prompt: send the answer")) { prompts.respond(.password(password)) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty)
                }
            }
        }
        .presentationDetents(prompt.info.isEmpty && prompt.promptText == nil ? [.height(220)] : [.medium])
        .onAppear { passwordFocused = true }
    }
}
