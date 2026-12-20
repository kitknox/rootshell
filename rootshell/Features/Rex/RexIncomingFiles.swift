//
//  RexIncomingFiles.swift
//  rootshell
//
//  Turns pasted, dropped or picked items into files a Rex terminal can be
//  sent: a file URL as it is, images and PDFs as their files (or encoded
//  when only an image object is offered), other file data copied out.
//  Text and web links are not files. Folders, such as an .xccrashpoint
//  bundle, retain their URL until the target capabilities are known.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit
import UniformTypeIdentifiers

/// One file ready to send, and where it already sits on this device.
nonisolated struct RexIncomingFile: Sendable {
    let source: RexUploadSource
    /// A file the user named directly, which a server on this Mac may read
    /// in place. Nil for a copy this app made.
    let originalPath: String?
}

nonisolated struct RexIncomingFiles: Sendable {
    var files: [RexIncomingFile] = []
    var folders: [URL] {
        files.compactMap { file in
            if case .directory(let url, _) = file.source { return url }
            return nil
        }
    }
    /// Copies this app made, removed once sent.
    var temporary: [URL] = []

    private static let finderNodeType = "com.apple.finder.node"

    /// Whether the providers hold anything this loader treats as a file.
    static func carriesFiles(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { kind(of: $0) != nil }
    }

    private enum Kind {
        case fileURL
        case finderNode
        case attachment
        case data(String)
    }

    /// A file URL wins; then an image or PDF, even beside text; then other
    /// file data, unless the item is also text or a link.
    private static func kind(of provider: NSItemProvider) -> Kind? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .fileURL }
        #if targetEnvironment(macCatalyst)
        if provider.hasItemConformingToTypeIdentifier(finderNodeType) { return .finderNode }
        #endif
        if provider.canLoadObject(ofClass: UIImage.self)
            || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            return .attachment
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            return nil
        }
        let data = provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .text)
        }
        return data.map(Kind.data)
    }

    @MainActor
    static func load(_ providers: [NSItemProvider]) async -> RexIncomingFiles {
        var result = RexIncomingFiles()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RexUploads/\(UUID().uuidString)", isDirectory: true)
        for provider in providers {
            switch kind(of: provider) {
            case .fileURL, .finderNode:
                guard let url = await fileURL(from: provider) else { continue }
                await result.add(url: url, provider: provider, copyInto: folder)
            case .attachment:
                // The file behind an image keeps its bytes and name; an image
                // object alone is encoded below.
                let offered = provider.registeredTypeIdentifiers.filter {
                    UTType($0).map { $0.conforms(to: .image) || $0.conforms(to: .pdf) } ?? false
                }
                // Of several encodings, the ones terminal programs read most widely.
                let common = [UTType.png, .jpeg, .pdf].map(\.identifier)
                let type = offered.first(where: common.contains) ?? offered.first
                if let type, let copy = await copyFile(from: provider, type: type, into: folder) {
                    result.files.append(RexIncomingFile(source: .file(copy, name: copy.lastPathComponent), originalPath: nil))
                    result.temporary.append(copy)
                } else {
                    let attachments = await withCheckedContinuation { continuation in
                        PasteAttachmentDetector.load(from: [provider]) { continuation.resume(returning: $0) }
                    }
                    for attachment in attachments where !attachment.data.isEmpty {
                        result.files.append(RexIncomingFile(source: .data(attachment.data, name: attachment.suggestedName), originalPath: nil))
                    }
                }
            case .data(let type):
                if let copy = await copyFile(from: provider, type: type, into: folder) {
                    result.files.append(RexIncomingFile(source: .file(copy, name: copy.lastPathComponent), originalPath: nil))
                    result.temporary.append(copy)
                }
            case nil:
                continue
            }
        }
        return result
    }

    /// Files a document picker or photo picker already copied for us.
    static func picked(_ urls: [URL]) -> RexIncomingFiles {
        var result = RexIncomingFiles()
        for url in urls {
            result.files.append(RexIncomingFile(source: .file(url, name: url.lastPathComponent), originalPath: nil))
            result.temporary.append(url)
        }
        return result
    }

    /// A file readable where it is is sent from there; one behind a security
    /// scope (a Files drag on iOS) is copied first, as the scope ends here.
    private mutating func add(url: URL, provider: NSItemProvider, copyInto folder: URL) async {
        let access = RexFolderAccess(url)
        defer { withExtendedLifetime(access) {} }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            files.append(.init(source: .directory(url, access: access), originalPath: url.path))
            return
        }
        if access == nil, FileManager.default.isReadableFile(atPath: url.path) {
            files.append(RexIncomingFile(source: .file(url, name: url.lastPathComponent), originalPath: url.path))
            return
        }
        let slot = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = slot.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: copy)
            files.append(RexIncomingFile(source: .file(copy, name: copy.lastPathComponent), originalPath: url.path))
            temporary.append(copy)
        } catch {
            return
        }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        if provider.canLoadObject(ofClass: URL.self) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url, url.isFileURL { return url }
        }
        let identifier = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            ? UTType.fileURL.identifier : finderNodeType
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                switch item {
                case let url as URL: continuation.resume(returning: url)
                case let data as Data: continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                case let path as String: continuation.resume(returning: URL(fileURLWithPath: path))
                default: continuation.resume(returning: nil)
                }
            }
        }
    }

    /// The provider's file for `type`, copied into a folder of ours: the
    /// one it hands over is removed when the callback returns.
    private static func copyFile(from provider: NSItemProvider, type: String, into folder: URL) async -> URL? {
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else { continuation.resume(returning: nil); return }
                var name = suggestedName.map(RexFileTransfer.safeFileName) ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty, let ext = UTType(type)?.preferredFilenameExtension {
                    name += "." + ext
                }
                let slot = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let copy = slot.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
