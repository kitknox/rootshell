//
//  RexTransferMethods.swift
//  rootshell
//
//  Arguments and results of the file methods: a terminal's uploads,
//  downloads and directory listings, the fs block that copies trees as a
//  tar, and a local server's file access.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

extension RexTerminalMethod {
    static let uploadBegin = Rex.terminalCreator + ".upload_begin"
    static let listDir = Rex.terminalCreator + ".list_dir"
}

nonisolated enum RexTransferRef {
    static func upload() -> String { "upload:" + UUID().uuidString.lowercased() }
    static func download() -> String { "download:" + UUID().uuidString.lowercased() }
}

/// One file of a batch whose paths the terminal types together.
nonisolated struct RexUploadBegin: Encodable, Sendable {
    let ref: String
    let name: String
    let size: Int
    var batch: String?
    var index: Int?
    var count: Int?
}

nonisolated struct RexTransferTicket: Decodable, Sendable {
    let ticket: String
}

nonisolated struct RexListDir: Encodable, Sendable {
    var path: String
    var files = true
}

nonisolated struct RexListDirResult: Decodable, Sendable {
    struct Entry: Decodable, Sendable, Hashable {
        let name: String
        let symlink: Bool?
        let file: Bool?

        var isDirectory: Bool { file != true }
    }
    let path: String
    let home: String
    /// `ok`, `missing`, `not_dir` or `denied`.
    let status: String
    let entries: [Entry]?
    let truncated: Bool
}

// MARK: - fs block

nonisolated enum RexFSMethod {
    static let flavor = "com.superlogical.fs.fs"
    static let uploadBegin = "com.superlogical.fs.upload_begin"
    static let downloadBegin = "com.superlogical.fs.download_begin"
}

nonisolated struct RexNewBlock: Encodable, Sendable {
    struct Options: Encodable, Sendable {
        let workingDir: String
    }
    let sessionId: String
    let flavor: String
    let options: Options
    let label: String
}

nonisolated struct RexNewBlockResult: Decodable, Sendable {
    let blockId: String?
}

nonisolated struct RexDetachedBlockClose: Encodable, Sendable {
    let sessionId: String
    let blockId: String
}

nonisolated struct RexFSUploadBegin: Encodable, Sendable {
    let ref: String
    /// Empty means the block's working directory.
    let path: String
    let roots: Int
    let entries: Int
    let size: Int64
}

nonisolated struct RexFSUploadTicket: Decodable, Sendable {
    let ticket: String
    /// The destination, absolute, for showing.
    let path: String
}

nonisolated struct RexFSDownloadBegin: Encodable, Sendable {
    let ref: String
    let paths: [String]
    let recursive: Bool
}

nonisolated struct RexFSDownloadTicket: Decodable, Sendable {
    let ticket: String
    let roots: Int
    let entries: Int
    let size: Int64
}

// MARK: - Local server file access

nonisolated struct RexGrantFileAccess: Encodable, Sendable {
    struct File: Encodable, Sendable {
        let path: String
    }
    let files: [File]
    static let method = "server.apple.grant_file_access"
}

nonisolated struct RexGrantFileAccessResult: Decodable, Sendable {
    struct File: Decodable, Sendable {
        let path: String
        /// `readable`, `granted` or `denied`; anything else counts as denied.
        let access: String

        var isReadable: Bool { access == "readable" || access == "granted" }
    }
    let files: [File]
}
