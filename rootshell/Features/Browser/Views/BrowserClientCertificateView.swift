//
//  BrowserClientCertificateView.swift
//  rootshell
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A single WebKit challenge. Dismissing the sheet, stopping, changing routes
/// and closing the pane can race a Keychain read. Only the first result wins.
@MainActor
final class BrowserCertificatePrompt {
    typealias Response = (URLSession.AuthChallengeDisposition, URLCredential?)
    let request: BrowserCertificateRequest
    let route: String
    private weak var controller: UIViewController?
    private var continuation: CheckedContinuation<Response, Never>?

    init(_ request: BrowserCertificateRequest, route: String) {
        self.request = request
        self.route = route
    }

    func present(from presenter: UIViewController, in pane: BrowserPaneView) async -> Response {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                // This controller is outside the browser chrome's SwiftUI tree.
                let host = UIHostingController(rootView: BrowserClientCertificateSheet(prompt: self).browserThemed(pane))
                host.modalPresentationStyle = .formSheet
                host.preferredContentSize = CGSize(width: 500, height: 560)
                controller = host
                presenter.present(host, animated: true)
                if host.presentingViewController == nil { cancel() }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() { finish((.cancelAuthenticationChallenge, nil)) }

    func sheetDidDisappear() {
        // A full-screen document picker can temporarily cover the sheet.
        guard controller?.presentedViewController == nil else { return }
        cancel()
    }

    func finish(_ response: Response) {
        guard let continuation else { return }
        self.continuation = nil
        if let controller, !controller.isBeingDismissed {
            controller.presentingViewController?.dismiss(animated: true)
        }
        continuation.resume(returning: response)
    }
}

private struct BrowserClientCertificateSheet: View {
    let prompt: BrowserCertificatePrompt
    @Environment(\.sheetThemeColors) private var sheetColors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            BrowserClientCertificateView(prompt: prompt)
        }
        .themedSubSheet(sheetColors, fallbackScheme: colorScheme)
    }
}

struct BrowserClientCertificateView: View {
    var prompt: BrowserCertificatePrompt?
    @Environment(\.sheetThemeColors) private var sheetColors
    private let store = BrowserClientCertificates.shared
    @State private var items = [BrowserClientIdentity]()
    @State private var selected: BrowserClientIdentity?
    @State private var removing: BrowserClientIdentity?
    @State private var importing = false
    @State private var file: URL?
    @State private var password = ""
    @State private var loaded = false
    @State private var busy = false
    @State private var errorMessage: String?
    #if targetEnvironment(macCatalyst) && STANDALONE
    @State private var macItems: [BrowserMacIdentity]?
    @State private var selectedMac: BrowserMacIdentity?
    #endif

    var body: some View {
        Form {
            if let prompt {
                Section {
                    Label {
                        Text(verbatim: prompt.request.endpoint)
                            .font(.callout.monospaced())
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "lock.shield").foregroundStyle(.secondary)
                    }
                    .themedRow()
                    LabeledContent(String(localized: "Route", comment: "Browser route popover title"), value: prompt.route)
                        .themedRow()
                } footer: {
                    Text("This server is asking you to identify yourself. Only send a certificate if you recognize the address. The connection may be reused during this session.")
                }
            }
            Section {
                ForEach(items) { item in
                    if prompt != nil {
                        choice(item, isSelected: selected?.id == item.id) {
                            #if targetEnvironment(macCatalyst) && STANDALONE
                            selectedMac = nil
                            #endif
                            selected = item
                        }
                    } else {
                        HStack {
                            details(item)
                            Spacer()
                            Button("Remove", systemImage: "trash", role: .destructive) { removing = item }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(item.subject)")
                        }
                        .themedRow()
                    }
                }
                if items.isEmpty && !busy {
                    Text(prompt == nil ? String(localized: "No imported certificates.") : String(localized: "No matching imported certificates."))
                        .foregroundStyle(.secondary)
                        .themedRow()
                }
                Button("Import to Keychain…", systemImage: "square.and.arrow.down") { importing = true }
                    .themedRow()
            } header: {
                Text("Imported Certificates")
            } footer: {
                Text("Import a PKCS#12 file (.p12 or .pfx) with its private key. Imported identities stay on this device until you remove them in Browser settings, even in private browsing. The file password isn’t saved.")
            }
            #if targetEnvironment(macCatalyst) && STANDALONE
            if let prompt {
                Section("Mac Keychain") {
                    if let macItems {
                        if macItems.isEmpty {
                            Text("No matching Mac identities.").foregroundStyle(.secondary).themedRow()
                        }
                        ForEach(macItems, id: \.item.id) { entry in
                            choice(entry.item, isSelected: selectedMac?.item.id == entry.item.id) {
                                selected = nil
                                selectedMac = entry
                            }
                        }
                    } else {
                        Button("Show Mac Keychain Certificates", systemImage: "key") {
                            run { macItems = try await store.systemIdentities(for: prompt.request) }
                        }
                        .themedRow()
                    }
                }
            } else {
                Section {
                    Text("You can also choose an existing Mac keychain identity when a site asks for a certificate. Manage those identities in Keychain Access.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .themedRow()
                }
            }
            #endif
            if let prompt {
                Section {
                    Button("Continue Without Certificate") { prompt.finish((.useCredential, nil)) }
                        .themedRow()
                }
            }
            if busy {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).themedRow()
            }
        }
        .themedList()
        .disabled(busy)
        .navigationTitle(String(localized: "Client Certificates", comment: "Browser setting"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let prompt {
                ToolbarItem(placement: .cancellationAction) { PanelBarButton.close("Cancel") { prompt.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Send") { send(to: prompt) }
                        .accessibilityLabel("Send Certificate")
                        .disabled(busy || !hasSelection)
                }
            }
        }
        .task {
            // Returning from a full-screen file picker can reappear just as
            // the import starts. Its own refresh will update the list.
            guard !loaded else { return }
            loaded = true
            run { try await refresh() }
        }
        .onDisappear {
            password = ""
            prompt?.sheetDidDisappear()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pkcs12]) { result in
            switch result {
            case .success(let url): file = url
            case .failure: errorMessage = BrowserCertificateError.file.localizedDescription
            }
        }
        .alert("Import Client Certificate", isPresented: isPresent($file), presenting: file) { url in
            SecureField("File Password", text: $password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { password = "" }
            Button("Import") {
                let passphrase = password
                password = ""
                run {
                    try await store.importFile(url, password: passphrase)
                    try await refresh()
                }
            }
        } message: { _ in
            Text("Enter the PKCS#12 password. Leave it blank if the file has no password.")
        }
        .alert("Remove Client Certificate?", isPresented: isPresent($removing), presenting: removing) { item in
            Button("Remove", role: .destructive) {
                run {
                    try await store.remove(item)
                    try await refresh()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This deletes the imported certificate for \(item.subject) and its private key from this device. Existing connections may remain signed in.")
        }
        .alert("Client Certificates", isPresented: isPresent($errorMessage), presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in Text(verbatim: message) }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func details(_ item: BrowserClientIdentity) -> some View {
        let failure = sheetColors?.terminal?.palette.dropFirst().first.flatMap { Color(hex: $0) } ?? .red
        let date = item.expires.formatted(date: .abbreviated, time: .omitted)
        let fingerprint = stride(from: 0, to: item.id.count, by: 8)
            .map { item.id.dropFirst($0).prefix(8) }.joined(separator: " ")
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: item.subject).foregroundStyle(.primary)
            if let issuer = item.issuer { Text("Issued by \(issuer)").font(.caption).foregroundStyle(.secondary) }
            if item.validFrom > .now {
                Text("Valid from \(item.validFrom.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(failure)
            } else if item.isCurrent {
                Text("Expires \(date)").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Expired \(date)").font(.caption).foregroundStyle(failure)
            }
            Text(verbatim: "SHA-256  " + fingerprint)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func choice(_ item: BrowserClientIdentity, isSelected: Bool, select: @escaping () -> Void) -> some View {
        Button(action: select) {
            HStack {
                details(item)
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .foregroundStyle(sheetColors?.accentColor ?? .accentColor)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .themedRow()
    }

    private var hasSelection: Bool {
        #if targetEnvironment(macCatalyst) && STANDALONE
        if selectedMac != nil { return true }
        #endif
        return selected != nil
    }

    private func send(to prompt: BrowserCertificatePrompt) {
        #if targetEnvironment(macCatalyst) && STANDALONE
        if let selectedMac {
            guard selectedMac.item.matches(prompt.request) else {
                errorMessage = BrowserCertificateError.unsuitable.localizedDescription
                return
            }
            prompt.finish((.useCredential, selectedMac.item.credential(identity: selectedMac.identity)))
            return
        }
        #endif
        guard let selected else { return }
        run {
            let credential = try await store.credential(for: selected, request: prompt.request)
            prompt.finish((.useCredential, credential))
        }
    }

    private func refresh() async throws {
        let saved = try await store.imported()
        if let prompt {
            items = saved.filter { $0.matches(prompt.request) }
            if let id = selected?.id { selected = items.first { $0.id == id } }
        } else {
            items = saved
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { errorMessage = ((error as? BrowserCertificateError) ?? .keychain).localizedDescription }
        }
    }
}
