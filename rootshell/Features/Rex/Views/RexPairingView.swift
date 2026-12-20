//
//  RexPairingView.swift
//  rootshell
//
//  Pairing this device with a Rex server: scan the code the server shows
//  or paste its link, then compare the six digits both sides display while
//  the server's owner allows the device.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !CHINA_BUILD

import SwiftUI
import UIKit

struct RexPairingView: View {
    /// The server was paired and saved; the caller connects to it.
    let onPaired: (RexEndpoint) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var session = RexPairingSession()
    @State private var linkText = ""
    @State private var hint: String?
    /// A scanned address being asked whether a Rex server answers there.
    @State private var checking: URL?

    var body: some View {
        NavigationStack {
            content
                .background((sheetThemeColors?.background ?? Color(.systemGroupedBackground)).ignoresSafeArea())
                .navigationTitle("Pair with a Server")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PanelBarButton.close("Cancel") {
                            session.cancel()
                            dismiss()
                        }
                    }
                }
        }
        .onChange(of: session.phase) { _, phase in
            if case .paired(let endpoint) = phase { onPaired(endpoint) }
        }
        .onDisappear { session.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle:
            if let checking {
                status(String(localized: "Reaching \(checking.host ?? "")…", comment: "Rex pairing: checking a tailnet address"))
            } else {
                entry
            }
        case .connecting:
            status(String(localized: "Reaching \(serverTitle)…", comment: "Rex pairing: connecting to the server"))
        case .waiting(let code):
            codeView(code)
        case .paired:
            status(String(localized: "Paired with \(serverTitle)", comment: "Rex pairing: finished"))
        case .failed(let message):
            failure(message)
        }
    }

    private var serverTitle: String {
        session.serverName.isEmpty ? String(localized: "the server", comment: "Rex pairing: unnamed server") : session.serverName
    }

    // MARK: - Entry

    private var entry: some View {
        Form {
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            Section {
                RexQRScannerView { text in accept(text) }
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets())
                    .themedRow()
            } footer: {
                Text("Point the camera at the code the server shows.")
            }
            #endif
            Section {
                Group {
                    TextField("rex://pair?… or https://…", text: $linkText, axis: .vertical)
                        .lineLimit(1...4)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    HStack {
                        PasteButton(payloadType: String.self) { strings in
                            guard let text = strings.first else { return }
                            linkText = text
                            accept(text)
                        }
                        Spacer()
                        Button("Pair") { accept(linkText) }
                            .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .themedRow()
            } header: {
                Text("Link or Address")
            } footer: {
                if let hint {
                    Text(hint).foregroundStyle(.red)
                } else {
                    Text("Paste the server's tailnet address (this device must be on that tailnet), or a pairing link, which works for one device for five minutes.")
                }
            }
        }
        .themedList()
    }

    private func accept(_ text: String) {
        switch RexScannedCode.parse(text) {
        case .pairing(let link):
            hint = nil
            session.start(link, deviceName: UIDevice.current.name)
        case .tailnet(let url):
            // The tailnet is the pairing: the server knows this device by
            // its tailnet identity, so the address is all there is to keep.
            // It is kept only once a Rex server has answered there.
            hint = nil
            checking = url
            Task {
                do {
                    let socket = try await RexTailnetTransport(base: url)
                        .openSocket(path: "/api/control", subprotocol: Rex.controlSubprotocol)
                    socket.close()
                    checking = nil
                    RexTailnetServerStore.add(url)
                    onPaired(.tailnet(url: url))
                } catch {
                    checking = nil
                    let host = url.host ?? ""
                    if case RexError.refused = error {
                        hint = String(
                            localized: "\(host) answered, but not as a compatible server.",
                            comment: "Rex pairing: the scanned address is some other site")
                    } else {
                        hint = String(
                            localized: "No compatible server answered at \(host). This device has to be on the same tailnet, and the server needs its own Tailscale connection turned on.",
                            comment: "Rex pairing: the scanned tailnet address is unreachable")
                    }
                }
            }
        case nil:
            if text.lowercased().contains("apps.apple.com") {
                hint = String(
                    localized: "That is the App Store code for the Rex app. A server's pairing code appears on the server once its own Tailscale connection is on.",
                    comment: "Rex pairing: the App Store QR code was scanned")
            } else {
                hint = String(
                    localized: "That is not a supported server's address or pairing link.", comment: "Rex pairing: unrecognized code")
            }
        }
    }

    // MARK: - Progress

    private func status(_ text: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func codeView(_ code: String) -> some View {
        VStack(spacing: 20) {
            Text(spaced(code))
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .accessibilityLabel(Text(code.map(String.init).joined(separator: " ")))
            Text("Check that \(serverTitle) shows the same code, then allow this device there.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            ProgressView()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Six digits read more easily as two groups of three.
    private func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return code.prefix(3) + " " + code.suffix(3)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
            Button("Try Again") {
                linkText = ""
                session.reset()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#endif
