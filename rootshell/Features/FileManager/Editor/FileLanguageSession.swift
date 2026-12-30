#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import UIKit

@MainActor @Observable
final class FileLanguageSession {
    typealias Packet = [String: Any]

    enum Command: String, CaseIterable {
        case completion, hover, definition, references, documentSymbol, signatureHelp, formatting, rename, codeAction

        var capability: String {
            self == .formatting ? "documentFormattingProvider" : rawValue + "Provider"
        }
    }

    struct Row: Identifiable {
        let id = UUID()
        let title: String
        var detail = ""
        var severity = 0
        var range: NSRange?
        var edits: [Packet]?
        var destination: (url: URL, range: Packet)?
    }

    enum State: Equatable {
        case missing, installing, starting, ready, stopped, paused, failed(String)
    }

    private static let languages: [String: (String, String)] = [
        "ts": ("typescript", "typescript"), "mts": ("typescript", "typescript"), "cts": ("typescript", "typescript"),
        "tsx": ("typescript", "typescriptreact"), "jsx": ("typescript", "javascriptreact"),
        "js": ("typescript", "javascript"), "mjs": ("typescript", "javascript"), "cjs": ("typescript", "javascript"),
        "c": ("llvm", "c"), "h": ("llvm", "c"), "hpp": ("llvm", "cpp"), "cpp": ("llvm", "cpp"),
        "cc": ("llvm", "cpp"), "cxx": ("llvm", "cpp"), "py": ("python", "python"), "pyi": ("python", "python"),
        "go": ("go", "go"), "rs": ("rust", "rust"), "swift": ("swift", "swift"), "zig": ("zig", "zig"),
        "sh": ("shell", "shellscript"), "bash": ("shell", "shellscript"), "zsh": ("shell", "shellscript"),
        "rb": ("ruby", "ruby"), "lua": ("lua", "lua"), "toml": ("toml", "toml"),
        "json": ("json", "json"), "jsonc": ("json", "jsonc"), "html": ("html", "html"),
        "htm": ("html", "html"), "css": ("css", "css"), "yaml": ("yaml", "yaml"), "yml": ("yaml", "yaml")
    ]

    /// Each server holds a web view or a compiler, so background tabs give theirs up.
    private static let maxRunning = 3
    private struct Running { weak var session: FileLanguageSession? }
    /// Least recently used first.
    private static var running: [Running] = []

    private let server: String
    let language: String
    let tool: WasmTool
    private(set) var state: State = .paused
    private(set) var issues: [Row] = []
    private(set) var capabilities: Packet = [:]
    var title: String?
    var message: String?
    var results: [Row] = []
    var highlighted = 0
    private(set) var completing = false
    @ObservationIgnored private var completionPosition: NSRange?
    @ObservationIgnored private var automatic = false
    @ObservationIgnored private var decorationPending = false
    @ObservationIgnored private var rawDiagnostics: [Packet] = []
    var showIssues = false
    var newName = ""
    private var renameSelection: NSRange?
    var renaming: Bool { renameSelection != nil }
    private(set) var diagnosticError: String?
    private(set) var serverMessage: String?

    func clearServerMessages() {
        diagnosticError = nil
        serverMessage = nil
    }

    var rows: [Row] { showIssues ? issues : results }
    var singleFile = false
    @ObservationIgnored weak var view: UITextView?
    @ObservationIgnored private weak var document: RemoteFileEditorDocument?
    @ObservationIgnored private var transport: FileLanguageTransport?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var sentVersion = -1
    @ObservationIgnored private var previousEnd: [String: Int]?
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var pending: [Int: (method: String, version: Int, selection: NSRange)] = [:]
    @ObservationIgnored private var snapshot: EditorLSPBuffer?
    private var buffer: EditorLSPBuffer {
        if let snapshot { return snapshot }
        let value = EditorLSPBuffer(document?.text ?? "")
        snapshot = value
        return value
    }
    private var uri: String { transport?.file.absoluteString ?? "" }
    private func matchesDocument(_ candidate: String?) -> Bool {
        guard let candidate, let file = transport?.file else { return false }
        if candidate == uri { return true }
        guard let url = URL(string: candidate), url.isFileURL else { return false }
        return WasmPathSandbox.canonical(url) == WasmPathSandbox.canonical(file)
    }

    private var identifier: Packet { ["uri": uri] }
    private var selection: NSRange { view?.selectedRange ?? document?.savedSelection ?? NSRange() }

    init?(_ document: RemoteFileEditorDocument) {
        let ext: String
        switch document.entry.name {
        case ".bashrc", ".bash_profile", ".profile", ".zprofile", ".zshrc": ext = "sh"
        case "Gemfile", "Rakefile": ext = "rb"
        case "devcontainer.json", ".eslintrc.json": ext = "jsonc"
        case let name where name.hasSuffix(".json") && ["tsconfig", "jsconfig"].contains(where: name.hasPrefix): ext = "jsonc"
        default: ext = document.entry.fileExtension
        }
        guard let (server, language) = Self.languages[ext],
              let tool = EditorLanguage(rawValue: server) == nil ? WasmTool(rawValue: server) : .editor else { return nil }
        self.document = document
        self.server = server
        self.language = language
        self.tool = tool
        if !tool.installed { state = .missing }
    }

    /// The tab is on screen. Start its server if it has none, unless the user stopped it.
    func activate() {
        if state == .paused || (state == .missing && tool.installed) { start() }
        else if transport != nil { markRecent() }
    }

    private func markRecent() {
        Self.running.removeAll { $0.session == nil || $0.session === self }
        Self.running.append(Running(session: self))
        while Self.running.count > Self.maxRunning, let oldest = Self.running.first?.session {
            oldest.stop()
            oldest.state = .paused
        }
    }

    func install() {
        // Another tab may have installed it since.
        guard !tool.installed else { start(); return }
        state = .installing
        Task { [weak self, tool] in
            do {
                _ = try await WasmToolchainManager.shared.install(tool)
                if self?.state == .installing { self?.start() }
            } catch {
                if self?.state == .installing { self?.state = .failed(error.localizedDescription) }
            }
        }
    }

    func start() {
        stop()
        guard let document else { return }
        guard tool.installed else { state = .missing; return }
        do {
            let local = document.isRemote ? nil : URL(fileURLWithPath: document.entry.path).standardizedFileURL
            let channel = try FileLanguageTransport(server: server, local: local,
                                                    basename: document.entry.name)
            transport = channel
            markRecent()
            singleFile = channel.file != local
            state = .starting
            channel.listen { [weak self, weak channel] data in
                guard let self, let channel, self.transport === channel else { return }
                guard let data, let packet = try? JSONSerialization.boundedObject(with: data) as? Packet else {
                    fail("Language server disconnected.")
                    return
                }
                receive(packet)
            }
            let root = channel.root
            let client: Packet = [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "publishDiagnostics": ["versionSupport": true],
                    "diagnostic": [:] as Packet,
                    "completion": ["completionItem": ["snippetSupport": false]],
                    "hover": ["contentFormat": ["plaintext", "markdown"]],
                    "codeAction": ["codeActionLiteralSupport": ["codeActionKind": [
                        "valueSet": ["quickfix", "refactor", "source.organizeImports"]
                    ]]],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true]
                ] as Packet
            ]
            request("initialize", ["processId": NSNull(), "rootUri": root.absoluteString,
                "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
                "capabilities": client, "clientInfo": ["name": "rootshell"]])
        } catch { fail(error.localizedDescription) }
    }

    func stop() {
        debounce?.cancel()
        dismiss()
        if let channel = transport {
            if sentVersion >= 0 { notify("textDocument/didClose", ["textDocument": identifier]) }
            nextID += 1
            channel.close(id: nextID)
        }
        transport = nil
        Self.running.removeAll { $0.session == nil || $0.session === self }
        capabilities = [:]
        pending.removeAll()
        sentVersion = -1
        state = .stopped
        clearServerMessages()
        rawDiagnostics = []
        setIssues([])
    }

    private func fail(_ reason: String) {
        stop()
        state = .failed(reason)
    }

    private func notify(_ method: String, _ params: Packet) {
        transport?.send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func request(_ method: String, _ params: Packet) {
        nextID += 1
        let id = nextID
        pending[id] = (method, version, selection)
        transport?.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, pending.removeValue(forKey: id) != nil else { return }
            notify("$/cancelRequest", ["id": id])
            requestFailed(method, reason: method == "initialize" ? "Language server timed out." : "Request timed out.")
        }
    }

    private func requestFailed(_ method: String, reason: String) {
        switch method {
        case "initialize": fail(reason)
        case "textDocument/diagnostic": diagnosticError = reason
        case "textDocument/completion" where automatic: dismiss()
        default: notice(reason)
        }
    }

    private func cancelRequests(includingDiagnostics: Bool) {
        for (id, call) in pending where call.method != "initialize" &&
            (includingDiagnostics || call.method != "textDocument/diagnostic") {
            pending[id] = nil
            notify("$/cancelRequest", ["id": id])
        }
    }

    func changed() {
        version += 1
        snapshot = nil
        if state == .paused { activate() }
        guard state == .ready else { return }
        // Record intent on every edit, before cancelling the previous request.
        // A trigger and several identifier characters can all arrive in one debounce.
        let resume = shouldCompleteAfterEdit()
        cancelRequests(includingDiagnostics: true)
        dismiss()
        if resume { completionPosition = selection }
        rawDiagnostics = []
        setIssues([])
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            sync()
            guard completionPosition == selection, !completing, title == nil,
                  view?.isFirstResponder == true, view?.markedTextRange == nil else { return }
            run(.completion, automatically: true)
        }
    }

    var hasPendingCompletion: Bool { completionPosition != nil }

    private func shouldCompleteAfterEdit() -> Bool {
        guard let view, view.isFirstResponder, view.markedTextRange == nil,
              selection.length == 0, selection.location > 0, selection.location <= view.textStorage.length,
              let options = capabilities["completionProvider"] as? Packet else { return false }
        let source = view.textStorage.mutableString
        let last = source.substring(with: source.rangeOfComposedCharacterSequence(at: selection.location - 1))
        let triggers = options["triggerCharacters"] as? [String] ?? []
        if triggers.contains(last), last.first?.isWhitespace == false { return true }
        guard let previous = completionPosition, abs(previous.location - selection.location) <= 1 else { return false }
        return last == "_" || last == "$" || last.first?.isLetter == true || last.first?.isNumber == true
    }

    private func sync() {
        guard state == .ready, sentVersion != version, let document else { return }
        var doc: Packet = ["uri": uri, "version": version]
        if sentVersion < 0 {
            doc["languageId"] = language
            doc["text"] = document.text
            notify("textDocument/didOpen", ["textDocument": doc])
        } else {
            var change: Packet = ["text": document.text]
            if let previousEnd {
                change["range"] = ["start": ["line": 0, "character": 0], "end": previousEnd]
            }
            notify("textDocument/didChange", ["textDocument": doc, "contentChanges": [change]])
        }
        // For incremental-only servers express the coalesced edit as a
        // replacement of the previous document, in its own coordinates.
        let sync = capabilities["textDocumentSync"]
        let kind = (sync as? Packet)?["change"] as? Int ?? sync as? Int
        previousEnd = kind == 2 ? buffer.position(buffer.text.length) : nil
        sentVersion = version
        if supports("diagnosticProvider") || tool == .typescript { pullDiagnostics() }
    }

    private func pullDiagnostics() {
        guard state == .ready, sentVersion == version,
              !pending.values.contains(where: { $0.method == "textDocument/diagnostic" && $0.version == version })
        else { return }
        request("textDocument/diagnostic", ["textDocument": identifier])
    }

    func saved(_ text: String) {
        guard state == .ready, let options = capabilities["textDocumentSync"] as? Packet,
              let save = options["save"], save as? Bool != false else { return }
        sync()
        var params: Packet = ["textDocument": identifier]
        if (save as? Packet)?["includeText"] as? Bool == true { params["text"] = text }
        notify("textDocument/didSave", params)
    }

    func supports(_ key: String) -> Bool {
        capabilities[key] as? Bool == true || capabilities[key] is Packet
    }

    private func receive(_ packet: Packet) {
        if let method = packet["method"] as? String {
            let params = packet["params"] as? Packet ?? [:]
            if let id = packet["id"] {
                var response: Packet = ["jsonrpc": "2.0", "id": id]
                switch method {
                case "workspace/configuration":
                    response["result"] = Array(repeating: NSNull(), count: (params["items"] as? [Any])?.count ?? 0)
                case "window/workDoneProgress/create", "window/showMessageRequest":
                    response["result"] = NSNull()
                case "workspace/diagnostic/refresh":
                    response["result"] = NSNull()
                    transport?.send(response)
                    // Flush any debounced edits first. sync() may itself start
                    // a pull, which pullDiagnostics() coalesces by version.
                    sync()
                    pullDiagnostics()
                    return
                default: response["error"] = ["code": -32601, "message": "Unsupported request"]
                }
                transport?.send(response)
            } else if method == "textDocument/publishDiagnostics", sentVersion == version,
                      matchesDocument(params["uri"] as? String), (params["version"] as? Int ?? version) == version {
                diagnostics(params["diagnostics"])
            } else if method == "window/showMessage", let text = params["message"] as? String {
                serverMessage = text
            }
            return
        }
        guard let id = packet["id"] as? Int, let call = pending.removeValue(forKey: id) else { return }
        let result = packet["result"]
        let body = result as? Packet
        if let error = packet["error"] as? Packet {
            requestFailed(call.method, reason: error["message"] as? String ?? "Request failed.")
        } else if call.method == "initialize" {
            guard let caps = body?["capabilities"] as? Packet,
                  (caps["positionEncoding"] as? String ?? "utf-16") == "utf-16" else {
                fail("Incompatible language server.")
                return
            }
            capabilities = caps
            notify("initialized", [:])
            state = .ready
            sync()
        } else if call.version == version {
            if call.method == "textDocument/diagnostic" {
                diagnosticError = nil
                if body?["kind"] as? String == "full" { diagnostics(body?["items"]) }
            } else if call.selection == selection {
                present(call.method, result)
            } else { dismiss() }
        }
    }
}

extension FileLanguageSession {
    func dismiss() {
        cancelRequests(includingDiagnostics: false)
        title = nil
        message = nil
        results = []
        highlighted = 0
        completing = false
        automatic = false
        completionPosition = nil
        showIssues = false
        renameSelection = nil
        newName = ""
    }

    func selectionChanged() {
        retryDecoration()
        if let renameSelection, renameSelection != selection { dismiss(); return }
        if let completionPosition, completionPosition != selection {
            // UIKit may report the selection first during a keystroke.
            Task { [weak self] in
                guard let self, self.completionPosition == completionPosition,
                      selection != completionPosition else { return }
                dismiss()
            }
        }
    }

    func moveCompletion(_ delta: Int) {
        guard completing, !results.isEmpty else { return }
        highlighted = (highlighted + results.count + delta) % results.count
    }

    func acceptCompletion() {
        guard completing, results.indices.contains(highlighted) else { return }
        choose(results[highlighted])
    }

    func problems() {
        dismiss()
        title = "Diagnostics"
        showIssues = true
    }

    private func notice(_ text: String) {
        let heading = title
        dismiss()
        title = heading ?? "Language Server"
        message = text
    }

    private func diagnostics(_ value: Any?) {
        let entries = value as? [Packet] ?? []
        rawDiagnostics = Array(entries.prefix(500))
        setIssues(entries.prefix(500).compactMap { item in
            guard let text = item["message"] as? String, let span = buffer.displayRange(item["range"]) else { return nil }
            let pos = buffer.index.lineAndColumn(forUTF16Offset: span.location)
            return Row(title: text, detail: "Ln \(pos.line), Col \(pos.column)",
                       severity: item["severity"] as? Int ?? 1, range: span)
        }.sorted { ($0.range?.location ?? 0) < ($1.range?.location ?? 0) })
    }

    func retryDecoration() {
        if decorationPending, view?.markedTextRange == nil { decorate() }
    }

    private func setIssues(_ values: [Row]) {
        guard !values.isEmpty || !issues.isEmpty else { retryDecoration(); return }
        if values.isEmpty {
            // Input methods and undo can restore attributed text at the end of
            // the edit transaction. Clear inherited marks after it completes.
            Task { [weak self] in self?.decorate() }
        }
        issues = values
        decorate()
    }

    func decorate() {
        guard let view else { return }
        decorationPending = view.markedTextRange != nil
        guard !decorationPending else { return }
        view.typingAttributes.removeValue(forKey: .underlineStyle)
        view.typingAttributes.removeValue(forKey: .underlineColor)
        let layout = view.textStorage
        layout.beginEditing()
        defer { layout.endEditing() }
        let full = NSRange(location: 0, length: view.textStorage.length)
        layout.removeAttribute(.underlineStyle, range: full)
        layout.removeAttribute(.underlineColor, range: full)
        // The most severe color wins where issues overlap.
        for issue in issues.sorted(by: { $0.severity > $1.severity }) {
            guard var span = issue.range, NSMaxRange(span) <= full.length else { continue }
            if span.length == 0, full.length > 0 {
                span = (view.textStorage.string as NSString).rangeOfComposedCharacterSequence(at: min(span.location, full.length - 1))
            }
            let color: UIColor = issue.severity == 1 ? .systemRed : issue.severity == 2 ? .systemOrange : .systemBlue
            layout.addAttributes([.underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
                                           .underlineColor: color], range: span)
        }
    }

    func submitRename() {
        guard let target = renameSelection else { return }
        guard target == selection, view?.markedTextRange == nil else { dismiss(); return }
        guard !newName.isEmpty else { return }
        let name = newName
        dismiss()
        title = Command.rename.label
        sync()
        request("textDocument/rename", ["textDocument": identifier,
                                        "position": buffer.position(target.location), "newName": name])
    }

    func run(_ command: Command, automatically: Bool = false) {
        guard supports(command.capability), let document, view?.markedTextRange == nil else { return }
        dismiss()
        automatic = automatically
        completing = command == .completion
        if completing { completionPosition = selection }
        if !automatic { title = command.label }
        if command == .rename {
            renameSelection = selection
            return
        }
        sync()
        let pos = buffer.position(selection.location)
        var params: Packet = ["textDocument": identifier, "position": pos]
        switch command {
        case .references: params["context"] = ["includeDeclaration": true]
        case .formatting:
            let indent = document.indentation
            params["options"] = ["tabSize": indent == .tabs ? 4 : indent.insertString.count, "insertSpaces": indent != .tabs] as Packet
        case .codeAction:
            params["range"] = ["start": pos, "end": buffer.position(NSMaxRange(selection))]
            params["context"] = ["diagnostics": rawDiagnostics.filter {
                guard let span = buffer.displayRange($0["range"]) else { return false }
                return span.location <= NSMaxRange(selection) && selection.location <= NSMaxRange(span)
            }]
        default: break
        }
        request("textDocument/" + command.rawValue, params)
    }

    private func content(_ value: Any?) -> String {
        if let items = value as? [Any] { return items.map(content).joined(separator: "\n\n") }
        return (value as? Packet)?["value"] as? String ?? value as? String ?? ""
    }

    private func localEdits(_ value: Any?) -> [Packet]? {
        guard let edit = value as? Packet else { return nil }
        if let changes = edit["changes"] as? [String: [Packet]], changes.count == 1,
           edit["documentChanges"] == nil, let change = changes.first, matchesDocument(change.key) {
            return change.value
        }
        if edit["changes"] == nil, let changes = edit["documentChanges"] as? [Packet], changes.count == 1,
           let target = changes[0]["textDocument"] as? Packet, matchesDocument(target["uri"] as? String),
           (target["version"] as? Int ?? version) == version { return changes[0]["edits"] as? [Packet] }
        return nil
    }

    private func present(_ method: String, _ result: Any?) {
        let object = result as? Packet
        let items = result as? [Packet] ?? []
        switch method {
        case "textDocument/hover":
            let text = content(object?["contents"])
            notice(text.isEmpty ? "No documentation at the cursor." : text)
        case "textDocument/signatureHelp":
            results = (object?["signatures"] as? [Packet] ?? []).compactMap { item in
                guard let label = item["label"] as? String else { return nil }
                return Row(title: label, detail: content(item["documentation"]))
            }
        case "textDocument/completion":
            let entries = object?["items"] as? [Packet] ?? items
            var start = selection.location
            while start > 0, let scalar = Unicode.Scalar(buffer.text.character(at: start - 1)),
                  CharacterSet.alphanumerics.contains(scalar) || scalar == "_" { start -= 1 }
            let prefix = buffer.text.substring(with: NSRange(location: start, length: selection.location - start))
            let fallback = ["start": buffer.position(start), "end": buffer.position(NSMaxRange(selection))]
            results = Array(entries.lazy.compactMap { item -> Row? in
                guard let label = item["label"] as? String, item["insertTextFormat"] as? Int != 2 else { return nil }
                let filter = item["filterText"] as? String ?? label
                guard prefix.isEmpty || filter.localizedCaseInsensitiveContains(prefix) else { return nil }
                var edit = item["textEdit"] as? Packet ?? ["newText": item["insertText"] as? String ?? label]
                if edit["range"] == nil { edit["range"] = edit["replace"] ?? fallback }
                return Row(title: label, detail: item["detail"] as? String ?? "",
                           edits: [edit] + (item["additionalTextEdits"] as? [Packet] ?? []))
            }.prefix(500))
        case "textDocument/formatting":
            if items.isEmpty { notice("Already formatted.") } else { apply(items) }
            return
        case "textDocument/rename":
            guard let edits = localEdits(result) else { notice("Rename requires edits outside this buffer or is unavailable."); return }
            apply(edits)
            return
        case "textDocument/codeAction":
            results = items.compactMap { item in
                guard let label = item["title"] as? String, let edits = localEdits(item["edit"]),
                      item["command"] == nil, item["disabled"] == nil else { return nil }
                return Row(title: label, edits: edits)
            }
        default:
            var locations = Array((object.map { [$0] } ?? items).reversed())
            var rows = [Row]()
            while let item = locations.popLast(), rows.count < 1000 {
                if let children = item["children"] as? [Packet] { locations += children.reversed() }
                let location = item["location"] as? Packet ?? item
                let target = location["uri"] as? String ?? location["targetUri"] as? String ?? uri
                guard let range = (location["selectionRange"] ?? location["range"] ?? location["targetSelectionRange"]) as? Packet else { continue }
                if !matchesDocument(target) {
                    guard !singleFile, let url = URL(string: target), url.isFileURL,
                          let root = transport?.root,
                          let path = WasmPathSandbox(root: root, cwd: root).virtualPath(for: url),
                          let pos = range["start"] as? [String: Int], let line = pos["line"], (0..<Int.max).contains(line) else { continue }
                    rows.append(Row(title: String(path.dropFirst()), detail: "Ln \(line + 1)", destination: (url, range)))
                    continue
                }
                guard let span = buffer.displayRange(range) else { continue }
                let line = buffer.index.lineNumber(forUTF16Offset: span.location)
                rows.append(Row(title: item["name"] as? String ?? buffer.snippet(at: span.location),
                                detail: "Ln \(line)", range: span))
            }
            results = rows
            if method == "textDocument/definition", results.count == 1, results[0].range != nil { choose(results[0]); dismiss(); return }
        }
        if automatic {
            if results.isEmpty { dismiss() }
            else { title = Command.completion.label }
            return
        }
        if results.isEmpty && message == nil { notice("No results in this file.") }
    }

    /// Only a user-selected location can open another file. Resolve it again
    /// at activation and keep navigation inside the server's local workspace.
    func choose(_ row: Row, manager: FileManagerModel? = nil) {
        if let destination = row.destination {
            let url = destination.url.standardizedFileURL
            guard let manager, !singleFile, let root = transport?.root,
                  let document, !document.isRemote, WasmToolRunner.allowedWorkspace(url),
                  WasmPathSandbox(root: root, cwd: root).virtualPath(for: url.resolvingSymlinksInPath()) != nil,
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize else {
                notice("This location is unavailable in the current workspace.")
                return
            }
            let entry = RFEntry(name: url.lastPathComponent, path: url.path, isDirectory: false, isSymlink: false,
                                isHidden: url.lastPathComponent.hasPrefix("."), isExecutable: false,
                                size: Int64(size), modifiedDate: nil)
            manager.editInApp(entry, on: document.endpoint)
            if let opened = manager.focusedEditor, opened.entry.path == entry.path {
                opened.pendingLanguageRange = destination.range
            }
            return
        }
        if let completionPosition, completionPosition != selection { dismiss(); return }
        if let edits = row.edits { apply(edits); return }
        guard let span = row.range, let view, NSMaxRange(span) <= view.textStorage.length else { return }
        view.selectedRange = span
        view.scrollRangeToVisible(span)
        view.becomeFirstResponder()
    }

    private func apply(_ edits: [Packet]) {
        guard let view, view.markedTextRange == nil, sentVersion == version,
              view.textStorage.string.utf8.elementsEqual((buffer.text as String).utf8),
              let (span, value) = buffer.replacement(edits),
              let start = view.position(from: view.beginningOfDocument, offset: span.location),
              let end = view.position(from: start, offset: span.length),
              let range = view.textRange(from: start, to: end) else {
            notice("Couldn’t apply these edits. Request them again.")
            return
        }
        dismiss()
        view.becomeFirstResponder()
        view.replace(range, withText: value)
    }
}
#endif
