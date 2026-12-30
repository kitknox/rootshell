import Foundation

/// One `key = value` line of a line-based config file: the generated Ghostty
/// config and the user's rootshell config file.
nonisolated enum ConfigLine {
    /// Whether `value` stays on a single line. Ghostty starts a new directive
    /// at a line feed and the config overlay parser splits on every Unicode
    /// newline, so a value carrying a control character or a line or paragraph
    /// separator could add a directive of its own. Font and theme names come
    /// from imported files, so they can carry any of these.
    static func isWritable(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
    }

    /// `key = value`, or nil when `value` would not stay on one line.
    static func make(_ key: String, _ value: String) -> String? {
        isWritable(value) ? "\(key) = \(value)" : nil
    }
}
