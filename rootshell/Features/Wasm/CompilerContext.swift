#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation

/// The files an editor check needs besides the open one. Paths are relative to the workspace.
nonisolated struct SwiftModule {
    static let maxFiles = 200
    static let maxBytes = 2 * 1024 * 1024

    let name: String
    private(set) var siblings: [String]
    /// Siblings left out because this device lacks a module they import.
    private(set) var omitted: [String] = []
    let root: URL
    private var imports: [String: Set<String>] = [:]
    let isPackageTarget: Bool
    /// Too much source to check on every edit.
    let isTooLarge: Bool

    init(workspace: URL, path: String) {
        let sandbox = WasmPathSandbox(root: workspace, cwd: workspace)
        root = sandbox.root
        let file = sandbox.root.appending(path: path)
        let target = Self.packageTarget(of: file)
        isPackageTarget = target != nil
        name = target.map { Self.identifier($0.lastPathComponent) } ?? "main"
        // A workspace opened below the target can only see its own part of it.
        let folder = target.map { sandbox.virtualPath(for: $0) == nil ? sandbox.root : $0 }
            ?? file.deletingLastPathComponent()

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if target == nil { options.insert(.skipsSubdirectoryDescendants) }
        var found = [String]()
        var bytes = 0
        var large = false
        let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: options)
        for case let url as URL in entries ?? .init() where url.pathExtension == "swift" {
            guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let relative = sandbox.virtualPath(for: url)?.dropFirst(),
                  relative != path, !relative.hasPrefix("-"), !relative.hasPrefix("@") else { continue }
            found.append(String(relative))
            bytes += info.fileSize ?? 0
            if found.count > Self.maxFiles || bytes > Self.maxBytes { large = true; break }
            imports[String(relative)] = (try? String(contentsOf: url, encoding: .utf8)).map(Self.imports)
        }
        // A loose folder is only a guess at a module, so a huge one is not worth following.
        siblings = large && target == nil ? [] : found.sorted()
        isTooLarge = large && target != nil
    }

    mutating func omit(importing modules: Set<String>) {
        let imports = imports
        omit { imports[$0]?.isDisjoint(with: modules) == false }
    }

    mutating func omit(_ file: String) {
        omit { $0 == file }
    }

    private mutating func omit(where excluded: (String) -> Bool) {
        omitted += siblings.filter(excluded)
        siblings.removeAll(where: excluded)
    }

    /// Drops the errors in the open file that an omitted sibling explains.
    func withoutOmissionErrors(_ log: String, in file: String, source: String) -> (log: String, dropped: Bool) {
        let (own, hidden, all) = declarations(source, of: omitted)
        var kept = [Substring]()
        var dropped = false
        var skipping = false
        for line in log.split(separator: "\n") {
            // Source excerpts and notes follow the diagnostic they belong to.
            if line.contains(#/^[^:]+:\d+:\d+: (?:error|warning|remark): /#) {
                skipping = (line.hasPrefix(file + ":") || line.hasPrefix("/" + file + ":"))
                    && line.contains(" error: ") && hidden.explains(line, in: own, module: all)
            }
            if skipping { dropped = true } else { kept.append(line) }
        }
        return (kept.joined(separator: "\n"), dropped)
    }

    /// Whether a file checked alone is missing something its siblings declare.
    func siblingsExplain(_ errors: [Substring], source: String) -> Bool {
        let (own, others, all) = declarations(source, of: siblings)
        return errors.contains { others.explains($0, in: own, module: all) }
    }

    private func declarations(_ source: String, of files: [String])
        -> (own: SwiftDeclarations, files: SwiftDeclarations, all: SwiftDeclarations) {
        var own = SwiftDeclarations(), some = SwiftDeclarations(), all = SwiftDeclarations()
        own.add(source)
        all.add(source)
        for file in siblings + omitted {
            guard let text = try? String(contentsOf: root.appending(path: file), encoding: .utf8) else { continue }
            all.add(text)
            if files.contains(file) { some.add(text) }
        }
        return (own, some, all)
    }

    /// Modules imported near the top of a file, except inside #if.
    static func imports(_ source: String) -> Set<String> {
        let modifiers = ["public", "package", "internal", "fileprivate", "private"]
        let kinds = ["struct", "class", "enum", "protocol", "typealias", "func", "let", "var"]
        var depth = 0
        var result = Set<String>()
        for line in source.split(separator: "\n", maxSplits: 200, omittingEmptySubsequences: false).prefix(200) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.first == "#if" { depth += 1 }
            if words.first == "#endif" { depth = max(0, depth - 1) }
            guard depth == 0, let i = words.firstIndex(of: "import"), i + 1 < words.count,
                  words[..<i].allSatisfy({ $0.hasPrefix("@") || modifiers.contains(String($0)) }) else { continue }
            let name = kinds.contains(String(words[i + 1])) && i + 2 < words.count ? words[i + 2] : words[i + 1]
            result.insert(String(name.prefix { $0 != "." && $0 != ";" }))
        }
        return result
    }

    /// The Sources/Name or Tests/Name folder of the enclosing Swift package.
    static func packageTarget(of file: URL) -> URL? {
        var folder = file.deletingLastPathComponent()
        while WasmToolRunner.allowedWorkspace(folder), folder.pathComponents.count > 2 {
            let parent = folder.deletingLastPathComponent()
            if ["Sources", "Tests"].contains(parent.lastPathComponent) {
                let manifest = parent.deletingLastPathComponent().appending(path: "Package.swift")
                if WasmToolRunner.allowedWorkspace(manifest), FileManager.default.fileExists(atPath: manifest.path) { return folder }
            }
            folder = parent
        }
        return nil
    }

    /// Whether a module exists but cannot be on this device: an Apple framework, or one
    /// the package names. Anything else may be a typo.
    static func isKnown(_ module: String, for file: URL) -> Bool {
        if appleFrameworks.contains(module) { return true }
        guard let target = packageTarget(of: file) else { return false }
        let sources = target.deletingLastPathComponent()
        let package = sources.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: package.appending(path: "Sources/\(module)").path) { return true }
        let manifest = try? String(contentsOf: package.appending(path: "Package.swift"), encoding: .utf8)
        return manifest?.contains("\"\(module)\"") == true
    }

    private static let appleFrameworks: Set<String> = [
        "ARKit", "AVFoundation", "AVKit", "Accelerate", "AppIntents", "AppKit", "AudioToolbox", "AuthenticationServices",
        "BackgroundTasks", "CarPlay", "Charts", "CloudKit", "Combine", "Contacts", "CoreAudio", "CoreBluetooth", "CoreData",
        "CoreFoundation", "CoreGraphics", "CoreImage", "CoreLocation", "CoreML", "CoreMedia", "CoreMotion", "CoreSpotlight",
        "CoreText", "CoreVideo", "CryptoKit", "Darwin", "Dispatch", "EventKit", "FoundationModels", "GameController", "GameKit",
        "HealthKit", "HomeKit", "ImageIO", "Intents", "LocalAuthentication", "MapKit", "MediaPlayer", "MessageUI", "Metal",
        "MetalKit", "MusicKit", "NaturalLanguage", "Network", "NetworkExtension", "OSLog", "ObjectiveC", "PDFKit", "PencilKit",
        "Photos", "PhotosUI", "QuartzCore", "QuickLook", "RealityKit", "SafariServices", "SceneKit", "Security", "Speech",
        "SpriteKit", "StoreKit", "SwiftData", "SwiftUI", "SystemConfiguration", "Testing", "TipKit", "UIKit",
        "UniformTypeIdentifiers", "UserNotifications", "Vision", "WatchConnectivity", "WatchKit", "WeatherKit", "WebKit",
        "WidgetKit", "XCTest", "os"
    ]

    static func identifier(_ name: String) -> String {
        let text = String(name.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar == "_" || CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : "_"
        })
        return text.isEmpty || text.first?.isNumber == true ? "_" + text : text
    }
}

nonisolated enum RustCrate {
    /// The src folder of the enclosing Cargo package.
    static func sources(of file: URL) -> URL? {
        var folder = file.deletingLastPathComponent()
        while WasmToolRunner.allowedWorkspace(folder), folder.pathComponents.count > 2 {
            let parent = folder.deletingLastPathComponent()
            if folder.lastPathComponent == "src", WasmToolRunner.allowedWorkspace(parent),
               FileManager.default.fileExists(atPath: parent.appending(path: "Cargo.toml").path) { return folder }
            folder = parent
        }
        return nil
    }

    private static func isPackage(_ folder: URL) -> Bool {
        WasmToolRunner.allowedWorkspace(folder) && FileManager.default.fileExists(atPath: folder.appending(path: "Cargo.toml").path)
    }

    /// An integration test or benchmark. Its functions exist only in a test build.
    static func isTest(_ file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        return ["tests", "benches"].contains(folder.lastPathComponent) && isPackage(folder.deletingLastPathComponent())
    }

    /// A path Cargo builds as a program, so it must have a main function.
    static func isProgram(_ file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        let parts = folder.pathComponents
        if file.lastPathComponent == "main.rs" { return true }
        if parts.suffix(2) == ["src", "bin"] {
            return isPackage(folder.deletingLastPathComponent().deletingLastPathComponent())
        }
        if parts.last == "examples" { return isPackage(folder.deletingLastPathComponent()) }
        return file.lastPathComponent == "build.rs" && isPackage(folder)
    }

    /// Crate roots that could contain this file. Empty for a root itself or a file outside a package.
    static func roots(workspace: URL, path: String) -> [String] {
        let sandbox = WasmPathSandbox(root: workspace, cwd: workspace)
        let file = sandbox.root.appending(path: path)
        guard let folder = sources(of: file),
              let inner = WasmPathSandbox(root: folder, cwd: folder).virtualPath(for: file)?.dropFirst() else { return [] }
        let parts = inner.split(separator: "/")
        let names = parts.first == "bin" ? (parts.count > 2 ? ["bin/\(parts[1])/main.rs"] : []) : ["lib.rs", "main.rs"]
        guard !names.contains(String(inner)) else { return [] }
        return names.compactMap { name in
            let url = folder.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return sandbox.virtualPath(for: url).map { String($0.dropFirst()) }
        }
    }

    /// The files rustc read, from its dep-info on stdout. Empty if it stopped before resolving modules.
    static func inputs(_ output: String) -> Set<String> {
        // dep-info ends with one "path:" line per file.
        Set(output.split(separator: "\n").filter { $0.hasSuffix(":") }.map {
            let name = $0.dropLast().replacingOccurrences(of: "\\ ", with: " ")
            return name.hasPrefix("/") ? String(name.dropFirst()) : name
        })
    }
}
#endif
