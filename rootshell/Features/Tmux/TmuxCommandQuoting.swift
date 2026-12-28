//
//  TmuxCommandQuoting.swift
//  rootshell
//

import Foundation

/// Quoting for arguments sent to the tmux command parser.
///
/// tmux parses bytes, so these work per Unicode scalar. A Swift `Character`
/// comparison (or a non-literal `replacingOccurrences`) does not match a `'`
/// or `#` followed by a combining mark such as U+0301, because the pair is a
/// single grapheme cluster; tmux would still see the bare `'` and close the
/// quote.
nonisolated enum TmuxCommandQuoting {
    /// Single quotes; adjacent tokens join, so `'` becomes `'\''`.
    static func quoted(_ value: String) -> String {
        var out = "'"
        for scalar in value.unicodeScalars {
            if scalar == "'" {
                out += "'\\''"
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        out += "'"
        return out
    }

    /// For arguments tmux runs through format expansion (`-c start-directory`).
    static func quotedFormatLiteral(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            if scalar == "#" {
                escaped += "##"
            } else {
                escaped.unicodeScalars.append(scalar)
            }
        }
        return quoted(escaped)
    }
}
