//
//  RexController+Open.swift
//  rootshell
//
//  `rex open` on the server: a URL opens on this device, a link to the
//  server's own localhost goes through a forward first, and a file comes
//  down through the terminal it was opened from.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import QuickLook
import UIKit

extension RexController {

    /// Schemes this app handles itself: a host must not drive it with them.
    private static let ownSchemes: Set<String> = ["rootshell", "ssh", "mosh"]

    func openFromServer(_ text: String, sessionID: String?, blockID: String?) async throws {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
            throw RexActionFailure.refused("“\(text)” is not a URL")
        }
        #if !targetEnvironment(macCatalyst)
        guard !Ghostty.isAppBackgroundedAtomic else {
            throw RexActionFailure.refused("rootshell is in the background")
        }
        #endif
        if scheme == "file" {
            try await openServerFile(path: url.path, sessionID: sessionID, blockID: blockID)
            return
        }
        guard !Self.ownSchemes.contains(scheme) else {
            throw RexActionFailure.refused("rootshell does not open its own \(scheme): links from a server")
        }
        let target = try await reachableURL(url)
        guard await UIApplication.shared.open(target) else {
            throw RexActionFailure.failed("No app on this device opens \(scheme): links")
        }
    }

    // MARK: - Localhost

    /// `localhost` and its subdomains, `::1`, and IPv4 addresses in
    /// 127.0.0.0/8. A name that merely starts with "127." is a real host.
    nonisolated static func isLoopback(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } && UInt8($0) != nil }) else {
            return false
        }
        return octets[0] == "127"
    }

    /// A link to the server's localhost, rewritten to a forward that
    /// reaches it from here. The forward keeps the port when it can, so
    /// a sign-in page's redirect still matches.
    private func reachableURL(_ url: URL) async throws -> URL {
        guard let host = url.host, Self.isLoopback(host), transport?.isRemote == true else { return url }
        guard let gateway = gatewayTerminal else {
            throw RexActionFailure.unsupported(
                "rootshell can open a link to the server's localhost only when it reaches the server over SSH")
        }
        let defaultPort = url.scheme?.lowercased() == "https" ? 443 : 80
        guard let port = UInt16(exactly: url.port ?? defaultPort) else { return url }
        let dial = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let local: UInt16
        do {
            local = try await gateway.remotePortForwarder.forward(RemotePort(number: port, bind: .loopback(dial)))
        } catch {
            throw RexActionFailure.failed("Could not forward port \(port): \(Self.message(for: error))")
        }
        // The forward listens on 127.0.0.1 only. A name keeps its spelling,
        // which a sign-in redirect may have to match; an address becomes
        // the listener's.
        let named = dial.lowercased() == "localhost" || dial.lowercased().hasSuffix(".localhost")
        guard local != port || !named, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        if !named { components.host = "127.0.0.1" }
        components.port = Int(local)
        return components.url ?? url
    }

    // MARK: - Files

    /// Brings a file on the server's machine to this device and opens it.
    private func openServerFile(path: String, sessionID: String?, blockID: String?) async throws {
        #if targetEnvironment(macCatalyst)
        // A server on this Mac: the file is already here.
        if transport?.isRemote == false, FileManager.default.isReadableFile(atPath: path) {
            try await Self.present(file: URL(fileURLWithPath: path), over: presentationWindow)
            return
        }
        #endif
        guard let channel, let transport else { throw RexActionFailure.refused("rootshell is not connected") }
        let source: (session: String, block: String)
        if let sessionID, let blockID {
            source = (sessionID, blockID)
        } else if let sessionID, let focused = views[sessionID]?.windows
                    .first(where: { $0.windowId == views[sessionID]?.activeWindowId })?.focusedBlockId {
            source = (sessionID, focused)
        } else {
            throw RexActionFailure.refused("rex open can send a file only from a Rex terminal")
        }
        let begin: RexDownloadTicket
        do {
            begin = try await channel.request(
                RexTerminalMethod.downloadBegin,
                RexBlockCall(sessionId: source.session, blockId: source.block, args: RexDownloadBegin(
                    ref: "download:" + UUID().uuidString.lowercased(), path: path)),
                as: RexDownloadTicket.self
            ).value
        } catch let remote as RexRemoteError {
            throw RexActionFailure.refused(remote.message)
        }
        guard let ticket = begin.ticket else { throw RexActionFailure.failed("The server sent no download ticket") }
        // The asker hears the outcome: `rex open` stops at the first file
        // that fails, and opens the rest in order.
        let file = try await Self.download(ticket: ticket, name: begin.name, over: transport)
        try await Self.present(file: file, over: presentationWindow)
    }

    /// Writes a bytes stream to a new file in a folder of its own.
    nonisolated private static func download(ticket: String, name: String, over transport: any RexTransport) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RexOpen", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = name.replacingOccurrences(of: "/", with: "_")
        let file = folder.appendingPathComponent(safeName.isEmpty ? "download" : safeName)
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw RexActionFailure.failed("Could not save \(safeName) on this device")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let stream = try await RexDataStream.open(transport: transport, ticket: ticket, subprotocol: RexBytes.subprotocol)
        do {
            while let chunk = try await stream.next() {
                try handle.write(contentsOf: chunk)
            }
        } catch {
            stream.end()
            throw RexActionFailure.failed("The download of \(safeName) stopped: \(message(for: error))")
        }
        return file
    }

    /// Opens a local file the way this platform can: its default app on a
    /// Mac, else a preview with the share button for another app.
    private static func present(file: URL, over window: UIWindow?) async throws {
        #if targetEnvironment(macCatalyst)
        if await UIApplication.shared.open(file) { return }
        #endif
        guard RexFilePreview.present(file, over: window) else {
            throw RexActionFailure.refused("rootshell has no window open to show \(file.lastPathComponent)")
        }
    }
}

/// A Quick Look preview of one downloaded file.
@MainActor
final class RexFilePreview: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private static var showing: Set<RexFilePreview> = []
    private let file: URL

    private init(file: URL) {
        self.file = file
    }

    /// False when there is no window to show it in.
    static func present(_ file: URL, over window: UIWindow?) -> Bool {
        guard let top = window?.rootViewController?.topmostPresented else { return false }
        let preview = RexFilePreview(file: file)
        let controller = QLPreviewController()
        controller.dataSource = preview
        controller.delegate = preview
        showing.insert(preview)
        top.present(controller, animated: true)
        return true
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { file as NSURL }
    }

    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        MainActor.assumeIsolated { _ = Self.showing.remove(self) }
    }
}

extension UIViewController {
    /// The controller showing on top of this one's presentations.
    var topmostPresented: UIViewController {
        var top = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}
