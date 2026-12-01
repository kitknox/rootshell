//
//  HerdrCoreLaunchCommand.swift
//  rootshell
//
//  The shell line that turns an exec channel into an `hc connect` pipe. The
//  binary installs as `herdr-core` (the `hc` link is optional), so look it up
//  the way herdr-core's own machine dialer does, then fall back to
//  `~/.local/bin`.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum HerdrCoreLaunchCommand {

    /// herdr-core session names are plain words; anything else is ignored
    /// rather than quoted into a remote shell line.
    static func isValidSessionName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64
            && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }

    /// `sh -c '...'` running `herdr-core connect [--session S]`, or printing
    /// `HerdrCoreWire.missingMarker` and exiting 127 when it is absent.
    static func connectLine(session: String?, executable: String? = nil) -> String {
        let sessionArgument = session.flatMap { isValidSessionName($0) ? " --session \($0)" : nil } ?? ""
        let lookup: String
        if let executable {
            lookup = "p=\(LoginShellCommand.singleQuoted(executable))"
        } else {
            lookup = #"p=$(command -v herdr-core 2>/dev/null) || p="$HOME/.local/bin/herdr-core""#
        }
        let script = LoginShellCommand.pathPrefix
            + "\(lookup); [ -x \"$p\" ] || { echo \(HerdrCoreWire.missingMarker); exit 127; }; "
            + "exec \"$p\" connect\(sessionArgument)"
        return LoginShellCommand.runInPOSIXShell(script)
    }
}
