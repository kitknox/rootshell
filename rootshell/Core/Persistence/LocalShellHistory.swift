#if targetEnvironment(macCatalyst)
import Foundation

/// Shell-owned history files. The terminal UUID survives both window restore
/// and Reopen Closed Tab. The helper session UUID changes on every spawn.
nonisolated enum LocalShellHistory {
    private static var root: URL {
        URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "rootshell", directoryHint: .isDirectory)
            .appending(path: "ShellHistory", directoryHint: .isDirectory)
    }

    // A tab can outlive a change to Settings > Local Shell. Only restore
    // known presets, never an executable command line from writable state.
    private static func preset(_ value: String) -> String? {
        guard ["bash", "zsh", "fish"].contains((value as NSString).lastPathComponent),
              let path = LocalShellSettings.presets.first(where: { $0 == value }),
              LocalShellSettings.isValid(path) else { return nil }
        return path
    }

    static func restoredShell(_ id: UUID, fallback: String?) -> String? {
        let marker = root.appendingPathComponent(id.uuidString).appendingPathComponent("shell")
        guard let saved = try? String(contentsOf: marker, encoding: .utf8) else { return fallback }
        return saved == "login" ? nil : (preset(saved) ?? fallback)
    }

    static func prepare(_ id: UUID, shell: String?) -> String? {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var folder = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let marker = directory.appendingPathComponent("shell")
            if let shell, preset(shell) == nil {
                // A custom command replaces any prior preset. Never persist it.
                if FileManager.default.fileExists(atPath: marker.path) {
                    try FileManager.default.removeItem(at: marker)
                }
            } else {
                try (shell ?? "login").write(to: marker, atomically: true, encoding: .utf8)
            }
            return directory.path
        } catch {
            return nil // Ordinary shell history is still available.
        }
    }

    static func remove(_ id: UUID) {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let fm = FileManager.default
        // fish can replace the named link with a regular file on rewrite.
        // Only unlink this pane's recorded name, never a directory or a
        // symlink that someone has redirected elsewhere.
        let name = "rootshell_\(id.uuidString.replacingOccurrences(of: "-", with: ""))_history"
        if let link = try? fm.destinationOfSymbolicLink(atPath: directory.appendingPathComponent("fish-link").path),
           link.hasPrefix("/"), link.hasSuffix("/fish/\(name)") {
            let target = try? fm.destinationOfSymbolicLink(atPath: link)
            if target == directory.appendingPathComponent("fish").path
                || (try? fm.attributesOfItem(atPath: link)[.type] as? FileAttributeType) == .typeRegular {
                _ = unlink(link)
            }
        }
        try? fm.removeItem(at: directory)
    }

    static func removeOrphans(keeping ids: Set<UUID>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names {
            guard let id = UUID(uuidString: name), !ids.contains(id) else { continue }
            remove(id)
        }
    }
}
#endif
