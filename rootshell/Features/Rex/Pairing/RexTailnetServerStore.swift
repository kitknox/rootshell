//
//  RexTailnetServerStore.swift
//  rootshell
//
//  The tailnet addresses of Rex servers this device has connected to. An
//  address is no secret (the tailnet decides who may reach it), so the list
//  is plain defaults on this device.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexTailnetServerStore {
    private static let defaultsKey = "rexTailnetServers"

    static func servers() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []).compactMap(URL.init(string:))
    }

    static func add(_ url: URL) {
        var all = servers()
        guard !all.contains(url) else { return }
        all.append(url)
        save(all)
    }

    static func remove(_ url: URL) {
        save(servers().filter { $0 != url })
    }

    private static func save(_ urls: [URL]) {
        UserDefaults.standard.set(urls.map(\.absoluteString), forKey: defaultsKey)
        Task { @MainActor in
            NotificationCenter.default.post(name: .rexPairedServersDidChange, object: nil)
        }
    }
}
