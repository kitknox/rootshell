//
//  TerminalSecretRedactor.swift
//  rootshell
//
//  Removes obvious credentials from terminal output before it leaves the
//  device: known token formats, values named like secrets, and random-looking
//  strings. It errs toward removing too much, and cannot recognize a plain
//  word used as a password.
//

import Foundation

nonisolated enum TerminalSecretRedactor {
    static let mark = "[removed]"

    /// `extra` strings are removed wherever they appear, ignoring case.
    static func redact(_ text: String, extra: [String] = []) -> String {
        var result = text
        let hasKey = text.range(of: "PRIVATE KEY", options: .caseInsensitive) != nil
        for rule in hasKey ? privateKeyRules + rules : rules {
            result = rule.regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: rule.template)
        }
        result = removingRandomStrings(result)
        for string in extra where !string.isEmpty {
            result = result.replacingOccurrences(of: string, with: mark, options: .caseInsensitive)
        }
        return result
    }

    // MARK: - Rules

    private struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String = mark) {
            // Patterns are constants covered by tests.
            regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
            self.template = template
        }
    }

    /// Words that name a secret, also inside a longer name like DB_PASSWORD.
    private static let secretName =
        #"(?:pass(?:word|wd|phrase|code)|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|encryption[_-]?key|credentials?|[_-]pwd|[_-]pass|auth[_-]?key)"#
    /// A quoted string, or everything up to a space or separator.
    private static let value = #"(?:"[^"\n]*"?|'[^'\n]*'?|[^\s"',;&]+)"#

    /// Output can start or end in the middle of a key. Run only when one is present: finding
    /// the start of a cut key is slow on long output.
    private static let privateKeyRules: [Rule] = [
        Rule(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----|\z)"#),
        Rule(#"(?:^[ \t]*[A-Za-z0-9+/=]{16,}[ \t]*\n)*^.*-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"#),
    ]

    private static let rules: [Rule] = [
        // Tokens with a well-known prefix.
        Rule(#"\b(?:sk|pk|rk)[-_][A-Za-z0-9_-]{16,}"#),
        Rule(#"\b(?:gh[opusr]_|github_pat_|glpat-|gldt-|npm_|pypi-|hf_|gsk_|r8_|xai-|shpat_|lin_api_|sntrys_|dop_v1_|whsec_|tskey-|hvs\.|SG\.|ya29\.|xox[a-z]-|xapp-|dckr_pat_|AGE-SECRET-KEY-)[A-Za-z0-9._-]{8,}"#),
        Rule(#"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#),
        Rule(#"\bAIza[A-Za-z0-9_-]{30,}"#),
        Rule(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*)?"#),
        // Headers.
        Rule(#"\b((?:proxy-)?authorization["']?\s*[:=]\s*["']?)[^"'\n]+"#, "$1" + mark),
        Rule(#"\b((?:set-)?cookie["']?\s*:\s*)[^\n]+"#, "$1" + mark),
        Rule(#"\b(bearer\s+)[A-Za-z0-9._~+/=-]{8,}"#, "$1" + mark),
        // user:password in a URL, and in curl's -u.
        Rule(#"\b([a-z][a-z0-9+.-]{0,20}://[^\s/:@]*:)[^\s/@]+@"#, "$1" + mark + "@"),
        Rule(#"(\s(?:-u|--user)[ =]?["']?[^\s:"']+:)[^\s"']+"#, "$1" + mark),
        // Flags, and tools that take a password as -p.
        Rule(#"(\s--?[a-z0-9-]{0,40}"# + secretName + #"(?:[ =]\s*))"# + value, "$1" + mark),
        Rule(#"\b(sshpass\s+-p\s*|(?:docker|podman)\s+login\b[^\n]{0,200}?\s-p\s*)"# + value, "$1" + mark),
        Rule(#"\b((?:mysql|mysqldump|mariadb)\b[^\n]{0,200}?\s-p)[^\s]+"#, "$1" + mark),
        // Prompts: "Password for kit: hunter2", "Verification code: 123456".
        Rule(#"((?:pass(?:word|phrase|code)|verification code|one-time code|otp|\bpin)\b[^:\n]{0,60}:[ \t]*)\S[^\n]*"#, "$1" + mark),
        // NAME=value, name: value and "name": "value".
        Rule(#"([a-z0-9_.-]{0,40}"# + secretName + #"[a-z0-9_-]{0,40}["']?[ \t]*(?:=>|:=|[:=])[ \t]*)"# + value, "$1" + mark),
    ]

    // MARK: - Random strings

    /// Long runs that switch between letters and digits or cases far more often than
    /// identifiers and paths do: keys, digests and signatures without a known format.
    private static func removingRandomStrings(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var run = ""
        func flush() {
            result += looksRandom(run) ? mark : run
            run = ""
        }
        for character in text {
            if character.isASCII, character.isLetter || character.isNumber || "+/_=-".contains(character) {
                run.append(character)
            } else {
                if !run.isEmpty { flush() }
                result.append(character)
            }
        }
        flush()
        return result
    }

    static func looksRandom(_ run: String) -> Bool {
        let characters = run.filter { $0.isLetter || $0.isNumber }
        guard characters.count >= 20 else { return false }
        if characters.count >= 32, characters.allSatisfy(\.isHexDigit) { return true }
        guard characters.contains(where: \.isNumber) else { return false }
        var switches = 0
        var previous: Int?
        for character in characters {
            let kind = character.isNumber ? 0 : character.isUppercase ? 1 : 2
            if let previous, previous != kind { switches += 1 }
            previous = kind
        }
        return Double(switches) / Double(characters.count) >= 0.34
    }
}
