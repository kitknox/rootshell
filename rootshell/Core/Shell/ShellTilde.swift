import Foundation

/// Resolves `~`, `~/rest`, `~name` and `~name/rest` for the local shell, where
/// `name` is a bookmarked location. The map is the same UserDefaults dictionary
/// ios_system reads, so both expansion paths agree.
nonisolated enum ShellTilde {
    // UI callbacks may run without a selected ios_system session. The app
    // process HOME points at the sandbox root, outside the shell's home.
    static var defaultHome: String {
        #if targetEnvironment(macCatalyst)
        return ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        #else
        return URL.documentsDirectory.path
        #endif
    }

    static let bookmarkDefaultsKey = "ghosttyBookmarkNames"

    static func bookmarks() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: bookmarkDefaultsKey) as? [String: String] ?? [:]
    }

    static func bookmarkPath(_ name: String) -> String? {
        bookmarks()[name]
    }

    /// Expands a leading tilde prefix in already-unquoted text. Returns nil when
    /// `text` has no leading `~` or names no bookmark.
    static func expand(_ text: String, home: String) -> String? {
        guard text.hasPrefix("~") else { return nil }
        let afterTilde = text.dropFirst()
        let name = afterTilde.prefix { $0 != "/" }
        let rest = afterTilde.dropFirst(name.count)
        guard let base = name.isEmpty ? home : bookmarkPath(String(name)) else { return nil }
        return base + rest
    }
}
