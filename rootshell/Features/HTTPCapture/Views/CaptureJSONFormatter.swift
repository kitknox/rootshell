#if !CHINA_BUILD

import Foundation

nonisolated enum CaptureJSONFormatter {
    private static let maxDepth = 128
    private static let maxBytes = 4 << 20

    /// Re-indents JSON without parsing, so key order and number formatting survive.
    /// Return the original text if nesting or repeated indentation makes the preview too large.
    @concurrent static func pretty(_ data: Data) async -> String {
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.count <= maxBytes else { return text }
        let indent = "  "
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var level = 0
        var inString = false
        var escaped = false
        var pendingEmpty = false
        for ch in text.unicodeScalars {
            guard out.utf8.count < maxBytes, !Task.isCancelled else { return text }
            if inString {
                out.unicodeScalars.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" { continue }
            if pendingEmpty {
                pendingEmpty = false
                if ch == "}" || ch == "]" {
                    level -= 1
                    out.unicodeScalars.append(ch)
                    continue
                }
                out.append("\n" + String(repeating: indent, count: level))
            }
            switch ch {
            case "\"":
                inString = true
                out.unicodeScalars.append(ch)
            case "{", "[":
                out.unicodeScalars.append(ch)
                guard level < maxDepth else { return text }
                level += 1
                pendingEmpty = true
            case "}", "]":
                level = max(0, level - 1)
                out.append("\n" + String(repeating: indent, count: level) + String(ch))
            case ",":
                out.append(",\n" + String(repeating: indent, count: level))
            case ":":
                out.append(": ")
            default:
                out.unicodeScalars.append(ch)
            }
        }
        return out.utf8.count <= maxBytes ? out : text
    }
}

#endif
