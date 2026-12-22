#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI

extension FileLanguageSession {
    var displayName: String {
        switch language {
        case "typescript": "TypeScript"
        case "typescriptreact": "TSX"
        case "javascript": "JavaScript"
        case "javascriptreact": "JSX"
        case "shellscript": "Shell"
        case "cpp": "C++"
        case "json", "jsonc", "html", "css", "toml", "yaml": language.uppercased()
        default: language.capitalized
        }
    }
}

extension FileLanguageSession.Command {
    var label: String {
        switch self {
        case .completion: "Completions"
        case .hover: "Quick Help"
        case .definition: "Go to Definition"
        case .references: "Find References"
        case .documentSymbol: "Document Symbols"
        case .signatureHelp: "Signature Help"
        case .formatting: "Format Document"
        case .rename: "Rename Symbol"
        case .codeAction: "Code Actions"
        }
    }

    var icon: String {
        switch self {
        case .completion: "text.badge.plus"
        case .hover: "questionmark.circle"
        case .definition: "arrow.turn.down.right"
        case .references: "magnifyingglass"
        case .documentSymbol: "list.bullet.indent"
        case .signatureHelp: "function"
        case .formatting: "text.alignleft"
        case .rename: "pencil"
        case .codeAction: "lightbulb"
        }
    }
}

struct FileLanguageControls: View {
    let session: FileLanguageSession
    let touchSized: Bool

    var body: some View {
        HStack(spacing: 4) {
            if !session.issues.isEmpty {
                Button(action: session.problems) {
                    let error = session.issues.contains { $0.severity == 1 }
                    Label("\(session.issues.count)", systemImage: error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(error ? Color.red : Color.orange)
                        .frame(minWidth: 32, minHeight: touchSized ? 44 : 26)
                }
                .accessibilityLabel("\(session.issues.count) diagnostics")
            }
            Menu {
                Section(session.singleFile ? "\(session.displayName) · Single file" : session.displayName) {
                    switch session.state {
                    case .missing:
                        install
                    case .failed(let reason):
                        Text(reason)
                        if !session.tool.installed { install }
                        else { Button("Restart Server", systemImage: "arrow.clockwise", action: session.start) }
                    case .installing: Text("Installing language tools…")
                    case .starting: Text("Starting language server…")
                    case .stopped, .paused: Button("Start Server", systemImage: "play", action: session.start)
                    case .ready:
                        Button("Diagnostics (\(session.issues.count))", systemImage: "stethoscope", action: session.problems)
                        ForEach(FileLanguageSession.Command.allCases, id: \.self) { command in
                            if session.supports(command.capability) {
                                Button(command.label, systemImage: command.icon) {
                                    session.run(command)
                                }
                            }
                        }
                    }
                }
                if session.diagnosticError != nil || session.serverMessage != nil {
                    Section("Language Server") {
                        if let error = session.diagnosticError { Text("Diagnostics: \(error)") }
                        if let message = session.serverMessage { Text(verbatim: message) }
                        Button("Dismiss", action: session.clearServerMessages)
                    }
                }
                if session.state == .ready || session.state == .starting {
                    Section {
                        Button("Restart Server", systemImage: "arrow.clockwise", action: session.start)
                        Button("Stop Server", systemImage: "stop", action: session.stop)
                    }
                }
            } label: {
                Group {
                    switch session.state {
                    case .starting, .installing: ProgressView().controlSize(.small)
                    case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    case .missing: Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.secondary)
                    case .stopped, .paused: Image(systemName: "pause.circle")
                    case .ready:
                        if session.diagnosticError != nil {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                        } else if session.serverMessage != nil {
                            Image(systemName: "info.circle")
                        } else {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                }
                .frame(minWidth: touchSized ? 44 : 24, minHeight: touchSized ? 44 : 24)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Language Server")
            .help("Language Server")
        }
    }

    private var install: some View {
        Button("Install \(session.tool.rawValue) tools", systemImage: "arrow.down.circle", action: session.install)
    }
}

struct FileLanguagePanel: View {
    @Bindable var session: FileLanguageSession
    let manager: FileManagerModel

    var body: some View {
        if let title = session.title {
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if !session.rows.isEmpty {
                        Text("\(session.rows.count)").font(.caption.monospacedDigit()).themedDetail()
                    }
                    Spacer()
                    Button(action: session.dismiss) {
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss Language Results")
                }
                .padding(.leading, 12).padding(.trailing, 4)
                if session.renaming {
                    HStack {
                        TextField("New name", text: $session.newName)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(session.submitRename)
                        Button("Rename", action: session.submitRename).disabled(session.newName.isEmpty)
                    }.padding(.horizontal, 12).padding(.bottom, 8)
                } else if let message = session.message {
                    let body = Text(verbatim: message).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        body.fixedSize(horizontal: false, vertical: true)
                        ScrollView { body }
                    }.frame(maxHeight: 112, alignment: .top).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.bottom, 10)
                } else if session.rows.isEmpty {
                    if session.showIssues {
                        Label("No diagnostics", systemImage: "checkmark.circle")
                            .font(.callout).themedDetail().padding(.bottom, 12)
                    } else { ProgressView().controlSize(.small).padding(.bottom, 10) }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(session.rows) { row in
                                    Divider()
                                    Button { session.choose(row, manager: manager) } label: {
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            if row.severity > 0 {
                                                Image(systemName: row.severity == 1 ? "xmark.octagon.fill" : row.severity == 2 ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                                    .foregroundStyle(row.severity == 1 ? Color.red : row.severity == 2 ? .orange : .blue)
                                            }
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(verbatim: row.title).font(.callout)
                                                if !row.detail.isEmpty {
                                                    Text(verbatim: row.detail).font(.caption.monospaced()).themedDetail()
                                                }
                                            }
                                            Spacer(minLength: 0)
                                            if row.range != nil || row.destination != nil { Image(systemName: "arrow.up.right").font(.caption).themedDetail() }
                                        }
                                        .multilineTextAlignment(.leading)
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .frame(minHeight: 44).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                        .background(session.completing && session.results.indices.contains(session.highlighted)
                                            && session.results[session.highlighted].id == row.id ? Color.accentColor.opacity(0.16) : .clear)
                                        .id(row.id)
                                }
                            }
                        }.frame(maxHeight: min(176, CGFloat(session.rows.count) * 68))
                        .onChange(of: session.highlighted) { _, index in
                            if session.results.indices.contains(index) { proxy.scrollTo(session.results[index].id) }
                        }
                    }
                }
            }
        }
    }
}
#endif
