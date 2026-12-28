//
//  CompletionQuoting.swift
//  rootshell
//

import Foundation

/// Escaping for file names that tab completion splices into the local shell's
/// line buffer.
///
/// ShellTokenizer reads Unicode scalars, so escaping works per scalar too. A
/// Swift Character can hold a quote or operator together with a following
/// combining mark; comparing whole Characters would let that quote or operator
/// through unescaped.
nonisolated enum CompletionQuoting {
    private static let unquotedSpecials: Set<Unicode.Scalar> = [
        " ", "\"", "'", "$", "`", "\\", "(", ")", "&", "|", ";", "<", ">", "!",
        "{", "}", "[", "]", "?", "*", "#",
    ]

    private static let doubleQuotedSpecials: Set<Unicode.Scalar> = ["$", "`", "\\", "\""]

    /// Backslash-escapes characters that are special outside quotes.
    static func escapeUnquoted(_ name: String) -> String {
        var result = ""
        for scalar in name.unicodeScalars {
            if unquotedSpecials.contains(scalar) {
                result.unicodeScalars.append("\\")
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// Escapes text for the inside of a double-quoted word.
    static func escapeInDoubleQuotes(_ name: String) -> String {
        var result = ""
        for scalar in name.unicodeScalars {
            if doubleQuotedSpecials.contains(scalar) {
                result.unicodeScalars.append("\\")
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// Escapes text for the inside of a single-quoted word: `'` becomes `'\''`.
    static func escapeInSingleQuotes(_ name: String) -> String {
        var result = ""
        for scalar in name.unicodeScalars {
            if scalar == "'" {
                result += "'\\''"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// Whether a name can be offered as a completion. Names containing a
    /// control character (C0, DEL or C1) are not: no escape makes a newline
    /// safe in the line buffer, since backslash-newline is a line continuation,
    /// and the completion list prints names to the terminal as they are.
    static func isInsertable(_ name: String) -> Bool {
        !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}
