import SwiftUI
import UIKit
import WebKit

private struct MarkdownPromptHost: View {
    let prompts: FileManagerPrompts

    var body: some View {
        Color.clear
            .sheet(
                item: Binding(
                    get: { prompts.current },
                    set: {
                        if $0 == nil { prompts.respond(.cancelled) }
                    })
            ) { request in
                FileManagerPromptSheet(request: request, prompts: prompts)
            }
            .hostKeyPromptAlerts(prompts.hostKey)
    }
}

private final class PreviewBridge: NSObject, WKScriptMessageHandler {
    weak var pane: MarkdownPaneView?
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.frameInfo.isMainFrame, let args = message.body as? [String: Any] else { return }
        pane?.receive(args)
    }
}

final class MarkdownPaneView: SplitPaneView, ClientOwnedPane {
    let document: MarkdownDocument
    let review: MarkdownReview
    weak var model: TabsModel?
    private(set) var shared = false
    private let web: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private let title = UILabel()
    private let status = UILabel()
    private let menu = UIButton(type: .system)
    private var source = ""
    private var visible = true
    private var closed = false
    private var ready = false
    private var scoped = false
    private var polling: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var pending = false
    private var fileEvents: DispatchSourceFileSystemObject?
    private var watch = ""
    private weak var watchedChannel: RexControlChannel?
    private var pendingJump: [String: String]?
    private var imageQueue: Task<Void, Never>?
    private var imageBudget = 0
    private var imageGeneration = 0
    private var remoteImage: Task<Void, Never>?
    private var previewHTML = ""
    private var promptHost: UIHostingController<MarkdownPromptHost>?

    init(_ document: MarkdownDocument, model: TabsModel?, uuid: UUID = UUID()) {
        self.document = document
        self.model = model
        review = MarkdownReview(key: document.key)
        super.init(uuid: uuid)
        review.didChange = { [weak self] in self?.syncNotes() }
        presentation.title = (document.path as NSString).lastPathComponent
        scoped = document.scopedURL?.startAccessingSecurityScopedResource() ?? false
        backgroundColor = .systemBackground
        title.textColor = .label
        title.font = .preferredFont(forTextStyle: .headline)
        title.text = presentation.title
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.font = .preferredFont(forTextStyle: .caption1)
        status.textColor = .secondaryLabel
        status.text = String(localized: "Loading…")
        menu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menu.accessibilityLabel = String(localized: "Preview options")
        menu.showsMenuAsPrimaryAction = true
        rebuildMenu()
        let close = UIButton(
            type: .system,
            primaryAction: UIAction(image: UIImage(systemName: "xmark")) { [weak self] _ in
                guard let self else { return }
                NotificationCenter.default.post(name: .closeSplit, object: self)
            })
        close.accessibilityLabel = String(localized: "Close Preview")
        let header = UIStackView(arrangedSubviews: [title, status, menu, close])
        header.spacing = 12
        let stack = UIStackView(arrangedSubviews: [header, web])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 0, leading: 14, bottom: 0, trailing: 10)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            menu.widthAnchor.constraint(equalToConstant: 36),
            close.widthAnchor.constraint(equalToConstant: 36),
        ])
        let bridge = PreviewBridge()
        bridge.pane = self
        let scripts = web.configuration.userContentController
        scripts.add(bridge, name: "preview")
        web.isFindInteractionEnabled = true
        web.navigationDelegate = self
        do {
            for file in [
                "preview-markdown-it.umd.min.js", "preview-markdown-it-task-lists.min.js",
                "preview-markdown-it-footnote.min.js", "preview-highlight.min.js", "preview-purify.min.js",
                "MarkdownRenderer.js",
            ] {
                scripts.addUserScript(
                    WKUserScript(
                        source: try asset(file), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            }
            let css =
                try asset("preview-github.min.css") + "@media(prefers-color-scheme:dark){"
                + asset("preview-github-dark.min.css") + "}"
            previewHTML = try asset("MarkdownPreview", ext: "html").replacingOccurrences(
                of: "<style>", with: "<style>" + css)
            web.loadHTMLString(previewHTML, baseURL: nil)
        } catch { status.text = String(localized: "Missing assets") }
        #if !targetEnvironment(macCatalyst)
            for name in [
                UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification,
            ] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(resume), name: name, object: nil)
            }
        #endif
    }

    required init?(coder: NSCoder) { fatalError() }

    private func asset(_ name: String, ext: String = "txt") throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func applyTheme() {
        let theme = model?.markdownTheme
        overrideUserInterfaceStyle = theme.map { $0.isDark ? .dark : .light } ?? .unspecified
        backgroundColor = theme.map { UIColor($0.background) } ?? .systemBackground
        title.textColor = theme.map { UIColor($0.foreground) } ?? .label
        status.textColor = title.textColor.withAlphaComponent(0.8)
        tintColor = theme.map { UIColor($0.accent) }
        menu.tintColor = shared ? .systemOrange : tintColor
        web.isOpaque = false
        web.backgroundColor = backgroundColor
        web.scrollView.backgroundColor = backgroundColor
        if ready { script("preview.theme(value)", theme?.css ?? [:]) }
    }

    private func rebuildMenu() {
        var actions = [
            UIAction(title: String(localized: "Find"), image: UIImage(systemName: "magnifyingglass")) {
                [weak self] _ in
                self?.web.findInteraction?.presentFindNavigator(showingReplace: false)
            },
            UIAction(title: String(localized: "Reload"), image: UIImage(systemName: "arrow.clockwise")) {
                [weak self] _ in
                self?.document.allowRetry()
                self?.refresh()
            },
            UIAction(
                title: String(localized: "Share Markdown…"),
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak self] _ in
                if let self { share(source) }
            },
        ]
        if document.block != nil {
            actions.append(
                UIAction(
                    title: shared
                        ? String(localized: "Stop Sharing Review")
                        : String(localized: "Share Review with Rootplex"), state: shared ? .on : .off
                ) { [weak self] _ in
                    guard let self else { return }
                    if shared {
                        shared = false
                        rebuildMenu()
                        return
                    }
                    let alert = UIAlertController(
                        title: String(localized: "Share review with rootplex?"),
                        message:
                            String(
                                localized:
                                    "Agents in this session can read all comments and quoted source in this document, reply and resolve comments while this pane is shared."
                            ),
                        preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
                    alert.addAction(
                        UIAlertAction(title: String(localized: "Share"), style: .default) { [weak self] _ in
                            self?.shared = true
                            self?.rebuildMenu()
                        })
                    present(alert)
                })
        }
        menu.menu = UIMenu(children: actions)
        menu.tintColor = shared ? .systemOrange : tintColor
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        resume()
    }
    override func setOcclusion(_ visible: Bool) {
        self.visible = visible
        resume()
    }
    override func prepareForClose() {
        closed = true
        shared = false
        resume()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "preview")
        if scoped {
            document.scopedURL?.stopAccessingSecurityScopedResource()
            scoped = false
        }
    }

    @objc private func resume() {
        var active = !closed && visible && window != nil && ready
        #if !targetEnvironment(macCatalyst)
            active = active && UIApplication.shared.applicationState != .background
        #endif
        guard active != (polling != nil) else { return }
        if active {
            start()
            return
        }
        stop()
    }

    func rebind(to block: String) {
        guard document.controller != nil, document.block != block else { return }
        stop()
        document.block = block
        resume()
    }

    private func stop() {
        polling?.cancel()
        polling = nil
        pending = false
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        loading?.cancel()
        loading = nil
        cancelImages()
        fileEvents?.cancel()
        fileEvents = nil
        unwatch()
        if let host = promptHost, let endpoint = document.endpoint {
            document.resetPrompts()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            promptHost = nil
            FileConnectionPool.shared.release(endpoint)
        }
    }

    private func start() {
        if let endpoint = document.endpoint, !endpoint.isLocal {
            guard let parent = window?.rootViewController else { return }
            let host = UIHostingController(rootView: MarkdownPromptHost(prompts: document.prompts))
            parent.addChild(host)
            host.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            addSubview(host.view)
            host.didMove(toParent: parent)
            promptHost = host
            FileConnectionPool.shared.retain(endpoint)
        }
        if document.endpoint?.isLocal == true {
            let fd = open((document.path as NSString).deletingLastPathComponent, O_EVTONLY)
            if fd >= 0 {
                let events = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
                events.setEventHandler { [weak self] in self?.schedule() }
                events.setCancelHandler { Darwin.close(fd) }
                fileEvents = events
                events.resume()
            }
        }
        polling = Task { [weak self] in
            var initial = true
            while !Task.isCancelled, self != nil {
                await self?.subscribe()
                guard !Task.isCancelled else { return }
                self?.refresh(force: initial)
                initial = false
                try? await Task.sleep(for: .seconds(self?.watchedChannel == nil ? 2 : 15))
            }
        }
    }

    private func unwatch() {
        if let channel = watchedChannel, let s = document.session, let b = document.block {
            _ = channel.send(
                Rex.terminalCreator + ".unwatch_file",
                RexBlockCall(sessionId: s, blockId: b, args: ["watch": watch]))
        }
        watch = ""
        watchedChannel = nil
    }

    private func subscribe() async {
        guard let channel = document.controller?.channel, channel !== watchedChannel,
            let s = document.session, let b = document.block, document.path.hasPrefix("/")
        else { return }
        let token = UUID().uuidString
        watch = token
        do {
            _ = try await channel.request(
                Rex.terminalCreator + ".watch_file",
                RexBlockCall(sessionId: s, blockId: b, args: ["watch": token, "path": document.path]),
                as: RexEmptyPayload.self)
            guard watch == token, !Task.isCancelled else {
                _ = channel.send(
                    Rex.terminalCreator + ".unwatch_file",
                    RexBlockCall(sessionId: s, blockId: b, args: ["watch": token]))
                return
            }
            watchedChannel = channel
        } catch { /* Older servers use conditional download polling. */  }
    }

    func changed(_ token: String) { if token == watch { schedule() } }
    private func schedule() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self, selector: #selector(reload), object: nil)
        perform(#selector(reload), with: nil, afterDelay: 0.25)
    }
    @objc private func reload() { refresh() }

    func refresh(force: Bool = true) {
        guard polling != nil, !document.needsReload else { return }
        // A sheet already presented by the window would prevent a new auth sheet.
        // Leave the connection idle until the existing presenter is free.
        if document.endpoint?.isLocal == false, window?.rootViewController?.presentedViewController != nil {
            return
        }
        if loading != nil {
            pending = pending || force
            return
        }
        loading = Task { [weak self, document] in
            defer {
                if let self, !Task.isCancelled {
                    loading = nil
                    if pending {
                        pending = false
                        refresh()
                    }
                }
            }
            do {
                let bytes = try await document.read(force: force)
                guard let self, !Task.isCancelled else { return }
                status.text = String(localized: "Live")
                guard let bytes else { return }
                guard let text = String(data: bytes, encoding: .utf8), !text.contains("\0") else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                let next = text.replacingOccurrences(of: "\r\n", with: "\n")
                if next != source || review.revision.isEmpty || force {
                    try await review.update(next)
                    try Task.checkCancellation()
                    source = next
                    cancelImages()
                    script("preview.render(value[0],value[1])", [next, review.revision])
                    syncNotes()
                    if let pendingJump { jump(pendingJump) }
                }
            } catch {
                if !Task.isCancelled {
                    self?.status.text =
                        (error as? RexActionFailure)?.message
                        ?? (document.needsReload
                            ? String(localized: "Connection paused · Reload to retry")
                            : String(localized: "Offline · retrying"))
                    self?.status.accessibilityHint = error.localizedDescription
                }
            }
        }
    }

    private func script(_ js: String, _ value: Any) {
        web.callAsyncJavaScript(js, arguments: ["value": value], in: nil, in: .page) {
            [weak self] result in
            if case .failure = result { self?.status.text = String(localized: "Render error") }
        }
    }
    func jump(_ args: [String: String]) {
        if review.revision.isEmpty {
            pendingJump = args
            return
        }
        pendingJump = nil
        script("preview.jump(value)", args)
    }
    private func cancelImages() {
        imageQueue?.cancel()
        remoteImage?.cancel()
    }

    private func syncNotes() {
        guard ready else { return }
        if let data = try? JSONEncoder().encode(review.notes),
            let str = String(data: data, encoding: .utf8)
        {
            script("preview.review(JSON.parse(value))", str)
        }
    }
    fileprivate func receive(_ args: [String: Any]) {
        guard let action = args["action"] as? String, !closed else { return }
        let id = args["id"] as? String ?? ""
        let quote = args["quote"] as? String ?? ""
        let line = args["line"] as? Int ?? 1
        switch action {
        case "ready":
            ready = true
            applyTheme()
            resume()
        case "mermaid":
            if let library = try? asset("preview-mermaid.min.js") {
                web.evaluateJavaScript(library + "\n;preview.diagrams()") { [weak self] _, error in
                    if error != nil { self?.status.text = String(localized: "Diagram error") }
                }
            }
        case "images":
            guard let paths = args["paths"] as? [String], let version = args["version"] as? Int else {
                return
            }
            cancelImages()
            imageGeneration = version
            imageBudget = 16 * 1024 * 1024
            guard polling != nil else { return }
            imageQueue = Task { [weak self, document] in
                for path in paths.prefix(24) {
                    guard !Task.isCancelled, self?.imageBudget ?? 0 > 0 else { return }
                    if let data = try? await document.image(path.removingPercentEncoding ?? path) {
                        self?.displayImage(data, path: path, version: version)
                    }
                }
            }
        case "remoteImage":
            guard let path = args["path"] as? String, let version = args["version"] as? Int,
                version == imageGeneration, polling != nil, imageBudget > 0
            else { return }
            remoteImage?.cancel()
            remoteImage = Task { [weak self] in
                do {
                    let result = try await MarkdownDocument.remoteImage(path)
                    guard let self, !Task.isCancelled, version == imageGeneration else { return }
                    switch result {
                    case .image(let data): displayImage(data, path: path, version: version)
                    case .redirect(let destination):
                        script(
                            "preview.redirect(value[0],value[1],value[2])",
                            [path, destination.absoluteString, version] as [Any])
                    }
                } catch {
                    if !Task.isCancelled {
                        self?.script("preview.redirect(value[0],null,value[1])", [path, version] as [Any])
                    }
                }
            }
        case "link":
            if let str = args["url"] as? String, let url = URL(string: str),
                ["http", "https"].contains(url.scheme)
            {
                UIApplication.shared.open(url)
            }
        case "share", "send":
            let selected = review.notes.filter {
                id.isEmpty ? (action == "share" || !$0.resolved) : $0.id.uuidString == id
            }
            let body =
                quote.isEmpty
                ? selected.map(\.feedback).joined(separator: "\n\n") : "Line \(line): \(quote)"
            guard !body.isEmpty else { return }
            let draft =
                (document.endpoint?.isLocal == true ? presentation.title : document.path) + "\n" + body
            if action == "share" { share(draft) } else { send(draft) }
        default:
            func acknowledge(_ message: String) {
                if let token = args["submission"] as? Int {
                    script("preview.saved(value[0],value[1])", [token, message] as [Any])
                } else if !message.isEmpty {
                    status.text = message
                }
            }
            if action == "comment" || action == "attach" {
                guard args["revision"] as? String == review.revision else {
                    acknowledge(String(localized: "Document changed. Copy your draft and select again."))
                    return
                }
            }
            do {
                try review.change(
                    action, id: id, line: line, end: args["end"] as? Int ?? line, quote: quote,
                    text: args["text"] as? String ?? "", author: "You")
                acknowledge("")
            } catch {
                acknowledge((error as? RexActionFailure)?.message ?? String(localized: "Couldn’t save. Try again."))
            }
        }
    }

    private func displayImage(_ data: String, path: String, version: Int) {
        guard !Task.isCancelled, version == imageGeneration, data.utf8.count <= imageBudget else {
            return
        }
        imageBudget -= data.utf8.count
        script("preview.image(value[0],value[1],value[2])", [path, data, version] as [Any])
    }

    private func present(_ vc: UIViewController) {
        vc.popoverPresentationController?.sourceView = menu
        vc.popoverPresentationController?.sourceRect = menu.bounds
        window?.rootViewController?.topmostPresented.present(vc, animated: true)
    }
    private func share(_ text: String) {
        present(UIActivityViewController(activityItems: [text], applicationActivities: nil))
    }
    private func send(_ text: String) {
        let sheet = UIAlertController(
            title: String(localized: "Send to Terminal"), message: nil, preferredStyle: .actionSheet)
        var choices: [(rank: Int, label: String, terminal: Ghostty.TerminalView)] = []
        for (index, tab) in (model?.tabs ?? []).enumerated() {
            for (position, terminal) in tab.splitTree.terminalLeaves.enumerated() {
                let title = terminal.presentation.title.isEmpty ? tab.title : terminal.presentation.title
                let project = terminal.presentation.projectForGrouping
                let folder = project?.repositoryRoot ?? project?.path ?? terminal.pwd
                let matches = folder.map { document.path.hasPrefix($0 + "/") } ?? false
                let agent = terminal.presentation.detectedAgentRow != nil
                let rank = (agent ? 2 : 0) + (matches ? 1 : 0)
                let label =
                    "\(index + 1).\(position + 1)  " + (agent ? String(localized: "Agent · ") : "") + title
                choices.append((rank, label, terminal))
            }
        }
        for (_, name, terminal) in choices.sorted(by: { $0.rank > $1.rank }) {
            sheet.addAction(
                UIAlertAction(title: name, style: .default) { [weak self, weak terminal] _ in
                    let edit = UIAlertController(
                        title: String(localized: "Paste into \(name)"),
                        message: String(localized: "Review before pasting. No Return key is sent."),
                        preferredStyle: .alert)
                    edit.addTextField {
                        $0.text = text.components(separatedBy: .controlCharacters).joined(separator: " ")
                    }
                    edit.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
                    edit.addAction(
                        UIAlertAction(title: String(localized: "Paste"), style: .default) { [weak edit] _ in
                            if let value = edit?.textFields?.first?.text { terminal?.pasteText(value) }
                        })
                    self?.present(edit)
                })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(sheet)
    }
}

extension MarkdownPaneView: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(
            navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        resume()
        if !closed { webView.loadHTMLString(previewHTML, baseURL: nil) }
    }
}
