//
//  BrowserConnectionInfo.swift
//  rootshell
//
//  Connection Info payload for browser panes.
//

import Foundation

struct BrowserConnectionInfo: Sendable {
    let url: URL?
    let routeDescription: String
    let sessionDescription: String
    let connectedAt: Date

    var host: String { url?.host() ?? "" }
    var port: Int { url?.port ?? (url?.scheme == "http" ? 80 : 443) }
}
