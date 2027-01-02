//
//  SettingsSearchCatalog.swift
//  rootshell
//
//  Settings search catalog. `SettingsSearchDestination` is the single source of
//  truth for every leaf screen; search entries are generated from it, so a new
//  case cannot ship without title, icon, section, availability, and view.
//

import SwiftUI

/// Every leaf screen reachable from Settings. Section rows push these by value.
enum SettingsSearchDestination: String, Hashable, CaseIterable {
    case appIcon
    case theme
    case font
    case cursor
    case appearanceMode
    case palette
    case backgroundEffect
    case tabCloseEffects
    case paneFocusEffects
    case backgroundEffectSidebar
    case backgroundEffectKeyboard
    case backgroundEffectWindow
    case customShaders
    case transparency
    case window
    case windowTabBar
    case windowTabSwitcher
    case windowPanes
    case windowDisplay
    case windowSelection
    case battery
    case visor
    case toolbarKeys
    case touchKeys
    case touchKeyboard
    case dictation
    case dictationModels
    case dictationVocabulary
    case dictationCleanup
    case newTabAction
    case multiplexerTabCloseAction
    case keyboardShortcuts
    case keyRepeat
    case modTap
    case gestureHelp
    case swipeGestures
    case promptAndUsername
    case bookmarkedLocations
    case locale
    case terminalType
    #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
    case developerTools
    #endif
    case localShell
    case ipGeolocation
    case sshKeys
    case yubiKey
    case gpgKeys
    case savedPasswords
    case knownHosts
    case hostCertificateAuthorities
    case sshShortcuts
    case localSSHAgent
    case externalSSHAgents
    case cloudProviders
    case storageProviders
    case wifiAPProviders
    case kubernetesClusters
    case backgroundTunnels
    case roam
    case screenSharing
    case screenSharingPointer
    case screenSharingGestures
    case screenSharingKeyboard
    case screenSharingDownloads
    case browser
    case uploads
    case sshTransport
    case multiplexers
    case multiplexerTmux
    case multiplexerZellij
    case multiplexerHerdr
    case multiplexerHerdrCore
    case multiplexerZmx
    case multiplexerRex
    case codingAgents
    case taskDetection
    case pushNotifications
    case aiConfiguration
    case aiTextSize
    case mcpServer
    case voiceAgent
    case softwareUpdates
    case iCloudSync
    case backupRestore
    case syncedGroups
    case pinnedSettings
    case configFile
    case locationDiary
    case liveActivity
    case clipboardManager
    case autoRedact
    case acknowledgements
    case openSSHImport
    case ghosttyConfigImport
}

/// Compile-time facts, exposed as constants so availability reads as plain
/// boolean logic. The optimizer strips entries whose gate is a constant false.
private enum SearchBuild {
    static let isCatalyst = SettingsPlatform.isCatalyst
    static let isPhone = SettingsPlatform.isPhone
    #if os(visionOS)
    static let isVisionOS = true
    #else
    static let isVisionOS = false
    #endif
    #if STANDALONE
    static let isStandalone = true
    #else
    static let isStandalone = false
    #endif
    #if CHINA_BUILD
    static let isChinaBuild = true
    #else
    static let isChinaBuild = false
    #endif
    #if canImport(ActivityKit)
    static let hasActivityKit = true
    #else
    static let hasActivityKit = false
    #endif
    #if canImport(Merry) && !CHINA_BUILD && !targetEnvironment(macCatalyst)
    static let hasMerry = true
    #else
    static let hasMerry = false
    #endif
    static var hasBrightnessBoost: Bool {
        if #available(iOS 26.0, macOS 26.0, *) { return true }
        return false
    }
    static var supportsDuoLayout: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *) { return true }
        #endif
        return false
    }
}

extension SettingsSearchDestination {
    private struct Meta {
        let section: SettingsSection
        let title: String
        let systemImage: String
        let keywords: [String]
    }

    private var meta: Meta {
        switch self {
        case .appIcon:
            Meta(section: .appearance, title: String(localized: "App Icon"), systemImage: "app.badge",
                 keywords: ["icon", "alternate icon", "home screen", "colorway", "radical of the unknown"])
        case .theme:
            Meta(section: .appearance, title: String(localized: "Theme"), systemImage: "paintpalette",
                 keywords: ["colors", "terminal theme", "static", "day", "night", "light", "dark", "match system"])
        case .font:
            Meta(section: .appearance, title: String(localized: "Font"), systemImage: "textformat",
                 keywords: ["typeface", "size", "ligatures", "smoothing", "blending"])
        case .cursor:
            Meta(section: .appearance, title: String(localized: "Cursor"), systemImage: "character.cursor.ibeam",
                 keywords: ["beam", "block", "underline"])
        case .appearanceMode:
            Meta(section: .appearance, title: String(localized: "Appearance Mode"), systemImage: "circle.lefthalf.filled",
                 keywords: ["light", "dark", "system"])
        case .palette:
            Meta(section: .appearance, title: String(localized: "Colors"), systemImage: "swatchpalette",
                 keywords: ["palette", "harmonious", "256", "generate", "colors", "contrast", "readability"])
        case .tabCloseEffects:
            Meta(section: .appearance, title: String(localized: "Tab Close Effects"), systemImage: "sparkles.rectangle.stack",
                 keywords: ["close", "animation", "black hole", "shatter", "glass", "slime", "goo", "drip", "melt",
                            "crt", "tv", "television", "power off", "scanline", "retro"])
        case .paneFocusEffects:
            Meta(section: .appearance, title: String(localized: "Pane Focus Effects"), systemImage: "camera.metering.center.weighted",
                 keywords: ["focus", "split", "pane", "animation", "blur", "lens", "camera", "autofocus", "jelly", "wobble",
                            "ripple", "water", "foil", "shimmer", "sparkle", "pixie", "smoke", "fog", "glass", "ember", "fire",
                            "degauss", "crt", "sleep", "doze"])
        case .backgroundEffect:
            Meta(section: .appearance, title: String(localized: "Background Effect"), systemImage: "sparkles",
                 keywords: ["effects", "wallpaper", "visuals", "aurora", "gradient", "theme gradient", "backdrop", "solar graph", "fireflies", "butterflies",
                            "jellyfish", "photo", "video", "ken burns", "theme tint", "intensity", "speed"]
                    + (SearchBuild.isChinaBuild ? [String]() : ["weather", "live weather", "rain", "snow", "clouds", "storm", "sky", "stars",
                                                                 "weather provider", "accuweather", "open-meteo"]))
        case .backgroundEffectSidebar:
            Meta(section: .appearance, title: String(localized: "Sidebar Effect"), systemImage: "sidebar.left",
                 keywords: ["layout", "sidebar", "effect", "sidebar only", "include pinned sidebar", "same as terminal"])
        case .backgroundEffectKeyboard:
            Meta(section: .appearance, title: String(localized: "Keyboard Effect"), systemImage: "keyboard",
                 keywords: ["custom keyboard", "toolbar", "effect", "background", "aquarium", "keyboard only", "show behind"])
        case .backgroundEffectWindow:
            Meta(section: .appearance, title: String(localized: "Theme Gradient Backdrop"), systemImage: "macwindow",
                 keywords: ["backdrop", "window", "theme gradient", "glow", "behind tabs", "rounded panes"])
        case .customShaders:
            Meta(section: .appearance, title: String(localized: "Custom Shaders"), systemImage: "cpu",
                 keywords: ["shader", "graphics", "metal"])
        case .transparency:
            Meta(section: .appearance, title: String(localized: "Transparency"), systemImage: "slider.horizontal.below.rectangle",
                 keywords: ["opacity", "blur", "glass"])
        case .window:
            Meta(section: .appearance, title: String(localized: "Window"), systemImage: "macwindow",
                 keywords: ["tab bar", "group menu", "project switcher", "layout", "display", "brightness", "hdr", "edr",
                            "boost", "dynamic range", "selection", "loupe", "magnifier", "native"])
        case .windowTabBar:
            Meta(section: .appearance, title: String(localized: "Tab Bar"), systemImage: "menubar.rectangle",
                 keywords: ["tabs", "tab style", "pills", "integrated", "ledger", "trough", "top", "bottom", "hide tabs"])
        case .windowTabSwitcher:
            Meta(section: .appearance, title: SearchBuild.isPhone ? String(localized: "Tab Switcher") : String(localized: "Tab Sidebar"),
                 systemImage: "sidebar.left", keywords: ["switcher", "sidebar", "translucent", "title lines"])
        case .windowPanes:
            Meta(section: .appearance, title: String(localized: "Panes & Padding"), systemImage: "rectangle.split.2x1",
                 keywords: ["split", "panes", "padding", "margins", "rounded", "border"])
        case .windowDisplay:
            Meta(section: .appearance, title: String(localized: "Display"), systemImage: "sun.max",
                 keywords: ["full screen", "always on", "brightness", "hdr", "edr", "home indicator"])
        case .windowSelection:
            Meta(section: .appearance, title: String(localized: "Text Selection"), systemImage: "character.cursor.ibeam",
                 keywords: ["selection", "copy on select", "loupe", "magnifier"])
        case .battery:
            Meta(section: .appearance, title: String(localized: "Battery"), systemImage: "battery.25percent",
                 keywords: ["power", "refresh", "fps", "hz", "thermal", "saver", "low power", "promotion",
                            "adaptive", "charging", "plugged", "power source", "battery power", "wall power"])
        case .visor:
            Meta(section: .appearance, title: String(localized: "Visor"), systemImage: "rectangle.topthird.inset.filled",
                 keywords: ["hotkey", "drop-down", "quake", "slide", "overlay", "global shortcut"])
        case .touchKeyboard:
            Meta(section: .terminal, title: String(localized: "Terminal Keyboard"), systemImage: "keyboard.badge.ellipsis",
                 keywords: ["custom keyboard", "qwerty", "vim", "emacs", "nano", "agent", "suggestions", "haptics", "haptic strength", "vibration",
                            "letter prediction", "typing accuracy", "touch accuracy", "detached", "floating",
                            "glass", "tint", "transparency", "system detached keyboard", "app window",
                            "keyboard style", "flat", "sculpted", "mechanical", "low profile", "3d", "skeuomorphic", "steampunk",
                            "phosphor", "crt", "retro", "beige box", "neon grid", "neon brightness", "synthwave", "circuit board",
                            "key click", "click sound", "typing sound",
                            "separate state per tab", "shared keyboard", "sticky modifiers",
                            "layout", "keyboard layout", "language", "ukrainian", "cyrillic", "globe"])
        case .toolbarKeys:
            Meta(section: .terminal, title: String(localized: "Toolbar Keys"), systemImage: "keyboard",
                 keywords: ["toolbar", "custom keys"])
        case .touchKeys:
            Meta(section: .terminal, title: String(localized: "Keyboard Keys"), systemImage: "arrow.up.square",
                 keywords: ["flick", "swipe up", "hold", "long press", "symbols", "numbers", "secondary", "accents",
                            "terminal keyboard", "custom keys", "remap", "letter keys", "shift key", "return key"])
        case .dictation:
            Meta(section: .terminal, title: String(localized: "Dictation"), systemImage: "mic",
                 keywords: ["dictation", "speech", "voice", "microphone", "speech to text", "transcribe", "parakeet",
                            "fluidaudio", "on device", "offline", "voice typing", "preview", "live", "hands-free",
                            "agent prompt", "voice commands", "press enter", "scratch that", "filler words"])
        case .dictationModels:
            Meta(section: .terminal, title: String(localized: "Speech Model"), systemImage: "cpu",
                 keywords: ["parakeet", "ultra", "redux", "v2", "v3", "download", "delete", "model", "storage",
                            "neural engine", "language"])
        case .dictationVocabulary:
            Meta(section: .terminal, title: String(localized: "Vocabulary Boost"), systemImage: "text.book.closed",
                 keywords: ["vocabulary", "custom words", "boost", "kubectl", "hostnames", "identifiers",
                            "context biasing", "sounds like"])
        case .dictationCleanup:
            Meta(section: .terminal, title: String(localized: "AI Cleanup"), systemImage: "sparkles",
                 keywords: ["dictation", "cleanup", "ai", "model", "reasoning", "correct", "fix", "rewrite", "polish",
                            "misheard", "punctuation", "filler words", "llm"])
        case .newTabAction:
            Meta(section: .terminal, title: String(localized: "New Tab Action"), systemImage: "plus.rectangle.on.rectangle",
                 keywords: ["new tab", "local", "ssh", "tmux", "last connection", "default"])
        case .multiplexerTabCloseAction:
            Meta(section: .terminal, title: String(localized: "Multiplexer Close Tab Action"), systemImage: "xmark.rectangle",
                 keywords: ["tmux", "herdr", "close tab", "kill window", "detach", "hide tab", "control mode"])
        case .keyboardShortcuts:
            Meta(section: .terminal, title: String(localized: "Keyboard Shortcuts"), systemImage: "command",
                 keywords: ["keybinds", "hotkeys", "category", "keybind editor", "reset"])
        case .keyRepeat:
            Meta(section: .terminal, title: String(localized: "Key Repeat"), systemImage: "repeat",
                 keywords: ["repeat", "delay", "rate", "hold", "held key", "hardware keyboard", "autorepeat", "typematic", "speed"])
        case .modTap:
            Meta(section: .terminal, title: String(localized: "Mod-Tap Keys"), systemImage: "hand.tap",
                 keywords: ["caps lock", "modifier", "tap hold", "escape", "rules", "threshold", "input source", "hold"])
        case .gestureHelp:
            Meta(section: .terminal, title: String(localized: "Gesture Help"), systemImage: "hand.tap",
                 keywords: ["gestures", "help", "walkthrough", "tutorial", "long press", "double tap",
                            "two fingers", "chevron", "hide keyboard", "collapse toolbar", "modifiers",
                            "joystick", "space", "cursor", "floating keyboard", "dock", "swipe", "pinch",
                            "font size", "selection", "scroll mode", "context menu", "new connection",
                            "right click", "right-click", "secondary click", "loupe", "magnifier",
                            "tab expose", "pull down", "previews", "sidebar", "split", "pane",
                            "screen sharing", "pencil"])
        case .swipeGestures:
            Meta(section: .terminal, title: String(localized: "Swipe Gestures"), systemImage: "hand.draw",
                 keywords: ["swipe", "gesture", "left swipe", "right swipe", "app tabs", "tmux windows",
                            "tmux sessions", "zellij tabs", "navigation", "next pane", "previous pane",
                            "pane", "zoom", "split"])
        case .promptAndUsername:
            Meta(section: .terminal, title: String(localized: "Prompt & Username"), systemImage: "person.text.rectangle",
                 keywords: ["starship", "username", "shell prompt"])
        case .bookmarkedLocations:
            Meta(section: .terminal, title: String(localized: "Bookmarked Locations"), systemImage: "bookmark",
                 keywords: ["bookmarks", "locations", "paths"])
        case .locale:
            Meta(section: .terminal, title: String(localized: "Locale"), systemImage: "globe",
                 keywords: ["lang", "language", "environment", "automatic", "custom", "don't send"])
        #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
        case .developerTools:
            Meta(section: .terminal, title: String(localized: "Developer Tools"), systemImage: "hammer",
                 keywords: ["esbuild", "tsc", "typescript", "wasm", "toolchain", "compiler"])
        #endif
        case .terminalType:
            Meta(section: .terminal, title: String(localized: "Terminal Type"), systemImage: "character.cursor.ibeam",
                 keywords: ["term", "terminfo", "xterm", "xterm-ghostty", "xterm-256color", "environment",
                            "local shell", "remote sessions", "custom", "vt100"])
        case .localShell:
            Meta(section: .terminal, title: String(localized: "Local Shell"), systemImage: "apple.terminal",
                 keywords: ["shell", "zsh", "bash", "fish", "nushell", "nu", "command", "login shell"])
        case .ipGeolocation:
            Meta(section: .terminal, title: String(localized: "IP Geolocation"), systemImage: "location",
                 keywords: ["geo", "location provider", "ipinfo", "cymru", "dns", "public ip", "clear geo cache", "disabled"])
        case .sshKeys:
            Meta(section: .connections, title: String(localized: "SSH Keys"), systemImage: "key",
                 keywords: ["public key", "private key", "agent"])
        case .yubiKey:
            Meta(section: .connections, title: String(localized: "YubiKey"), systemImage: "key.viewfinder",
                 keywords: ["hardware key", "piv", "nfc", "smart card", "usb-c", "pin", "slot"])
        case .gpgKeys:
            Meta(section: .connections, title: String(localized: "GPG Keys"), systemImage: "lock.shield",
                 keywords: ["gpg", "pgp", "openpgp", "import", "signing", "git commit signing", "export"])
        case .savedPasswords:
            Meta(section: .connections, title: String(localized: "Saved Passwords"), systemImage: "lock",
                 keywords: ["credentials", "keychain"])
        case .knownHosts:
            Meta(section: .connections, title: String(localized: "Known Hosts"), systemImage: "checkmark.shield",
                 keywords: ["fingerprints", "host keys", "clear all", "search", "fingerprint"])
        case .hostCertificateAuthorities:
            Meta(section: .connections, title: String(localized: "Certificate Authorities"), systemImage: "checkmark.seal",
                 keywords: ["ca", "host certificate", "cert-authority", "openssh certificate", "trusted ca",
                            "signed host key", "add ca", "clear all"])
        case .sshShortcuts:
            Meta(section: .connections, title: String(localized: "SSH Shortcuts"), systemImage: "bolt.horizontal",
                 keywords: ["hss", "host shorthand", "patterns", "config file", "reload"])
        case .localSSHAgent:
            Meta(section: .connections, title: String(localized: "Local SSH Agent"), systemImage: "point.3.connected.trianglepath.dotted",
                 keywords: ["ssh-agent", "SSH_AUTH_SOCK", "socket", "forwarding", "agent"])
        case .externalSSHAgents:
            Meta(section: .connections, title: String(localized: "SSH Agents"), systemImage: "key.radiowaves.forward",
                 keywords: ["1password", "secretive", "socket", "discovered", "add agent", "import identities", "external agent"])
        case .cloudProviders:
            Meta(section: .connections, title: String(localized: "Cloud Providers"), systemImage: "cloud",
                 keywords: ["aws", "azure", "digitalocean", "linode", "add account", "accounts"])
        case .storageProviders:
            Meta(section: .connections, title: String(localized: "Storage Providers"), systemImage: "externaldrive.connected.to.line.below",
                 keywords: ["s3", "bucket", "object storage", "r2", "backblaze", "b2", "wasabi", "minio", "spaces", "file manager"])
        case .wifiAPProviders:
            Meta(section: .connections, title: String(localized: "WiFi AP Providers"), systemImage: "wifi.router",
                 keywords: ["wireless", "access point", "manual ap", "bssid", "vendor", "add account"])
        case .kubernetesClusters:
            Meta(section: .connections, title: String(localized: "Kubernetes Clusters"), systemImage: "helm",
                 keywords: ["k8s", "kubectl", "clusters", "kubeconfig", "node shell", "orphaned pods"])
        case .backgroundTunnels:
            Meta(section: .connections, title: String(localized: "Background Tunnels"), systemImage: "arrow.triangle.swap",
                 keywords: ["port forwarding", "tunnels", "stop all", "event history", "profiles", "local forward"])
        case .roam:
            Meta(section: .connections, title: String(localized: "Roam"), systemImage: "antenna.radiowaves.left.and.right",
                 keywords: ["mobility", "handoff", "mosh"])
        case .screenSharing:
            Meta(section: .connections, title: String(localized: "Screen Sharing"), systemImage: "display.2",
                 keywords: ["vnc", "remote desktop", "clipboard", "panning", "pointer", "encryption", "tunnel"])
        case .screenSharingPointer:
            Meta(section: .connections, title: String(localized: "Screen Sharing Pointer"), systemImage: "cursorarrow.rays",
                 keywords: ["pointer", "cursor", "mouse", "trackpad", "touch", "panning", "vnc", "kvm"])
        case .screenSharingGestures:
            Meta(section: .connections, title: String(localized: "Screen Sharing Gestures"), systemImage: "hand.draw",
                 keywords: ["swipe", "hold", "mouse button", "right click", "middle click", "vnc", "kvm"])
        case .screenSharingKeyboard:
            Meta(section: .connections, title: String(localized: "Screen Sharing Keyboard"), systemImage: "keyboard",
                 keywords: ["hardware keyboard", "shortcuts", "toolbar", "vnc", "kvm"])
        case .screenSharingDownloads:
            Meta(section: .connections, title: String(localized: "Screen Sharing Downloads"), systemImage: "arrow.down.circle",
                 keywords: ["downloads", "drag to download", "temporary files", "file transfer", "storage", "disk space",
                            "clear all", "delete", "export", "share", "vnc"])
        case .browser:
            Meta(section: .connections, title: String(localized: "Browser", comment: "Settings page title"), systemImage: "safari",
                 keywords: ["web", "browser", "route", "proxy", "cellular", "wifi", "ad block", "content blocking", "user agent", "tailscale",
                            "client certificates", "mtls", "pkcs12", "p12", "pfx", "keychain",
                            "search engine", "suggestions", "autocomplete", "google", "duckduckgo", "duck duck go", "chatgpt", "claude",
                            "appearance", "light", "dark", "system", "theme"])
        case .uploads:
            Meta(section: .connections, title: String(localized: "Uploads"), systemImage: "arrow.up.doc",
                 keywords: ["upload", "image", "paste", "drop", "attachment", "markdown", "sftp", "pdf", "screenshot"])
        case .sshTransport:
            Meta(section: .connections, title: String(localized: "SSH Transport"), systemImage: "shield.lefthalf.filled",
                 keywords: ["ssh", "transport", "health", "probe", "post-quantum", "kex"])
        case .multiplexers:
            Meta(section: .connections, title: String(localized: "Multiplexers"), systemImage: "rectangle.split.2x1",
                 keywords: ["session manager", "multiplexer", "tmux", "zellij", "herdr", "herdr-core", "zmx", "rex", "rootplex"])
        case .multiplexerTmux:
            Meta(section: .connections, title: "tmux", systemImage: MultiplexerType.tmux.iconName,
                 keywords: ["multiplexer", "discover sessions", "discovery", "session name", "attach"])
        case .multiplexerZellij:
            Meta(section: .connections, title: "zellij", systemImage: MultiplexerType.zellij.iconName,
                 keywords: ["multiplexer", "discover sessions", "discovery"])
        case .multiplexerHerdr:
            Meta(section: .connections, title: "herdr", systemImage: MultiplexerType.herdr.iconName,
                 keywords: ["multiplexer", "discover sessions", "discovery", "session name", "attach"])
        case .multiplexerHerdrCore:
            Meta(section: .connections, title: "herdr-core", systemImage: MultiplexerType.herdrCore.iconName,
                 keywords: ["multiplexer", "discover sessions", "discovery"])
        case .multiplexerZmx:
            Meta(section: .connections, title: "zmx", systemImage: MultiplexerType.zmx.iconName,
                 keywords: ["multiplexer", "discover sessions", "discovery", "session name", "attach"])
        case .multiplexerRex:
            Meta(section: .connections, title: "rootplex & Rex", systemImage: "macwindow.on.rectangle",
                 keywords: ["multiplexer", "discover sessions", "discovery"])
        case .codingAgents:
            Meta(section: .terminal, title: String(localized: "Coding Agents"), systemImage: "sparkles.rectangle.stack",
                 keywords: ["agent", "claude code", "codex", "copilot", "cursor", "opencode", "grok", "detect", "inbox", "attention", "badge", "privacy"])
        case .taskDetection:
            Meta(section: .terminal, title: String(localized: "Command Detection"), systemImage: "clock.badge.checkmark",
                 keywords: ["command", "task", "long running", "sudo", "password", "prompt", "build", "test", "pytest",
                            "cargo", "terraform", "rsync", "transfer", "detect"])
        case .pushNotifications:
            Meta(section: .general, title: String(localized: "Push Notifications"), systemImage: "lock.shield",
                 keywords: ["push", "apns", "hook", "claude code", "codex", "remote", "encrypted", "pair", "background"])
        case .aiConfiguration:
            Meta(section: .aiAssistant, title: String(localized: "Configuration"), systemImage: "gearshape",
                 keywords: ["providers", "api key", "models"])
        case .aiTextSize:
            Meta(section: .aiAssistant, title: String(localized: "Text Size"), systemImage: "textformat.size",
                 keywords: ["font", "chat text"])
        case .mcpServer:
            Meta(section: .aiAssistant, title: String(localized: "MCP Server"), systemImage: "server.rack",
                 keywords: ["tools", "server", "integration"])
        case .voiceAgent:
            Meta(section: .aiAssistant, title: String(localized: "Voice Agent"), systemImage: "waveform",
                 keywords: ["voice", "gemini", "audio", "speech"])
        case .softwareUpdates:
            Meta(section: .general, title: String(localized: "Software Updates"), systemImage: "arrow.triangle.2.circlepath",
                 keywords: ["sparkle", "check for updates", "review update", "version", "release notes", "last checked"])
        case .iCloudSync:
            Meta(section: .general, title: String(localized: "iCloud Sync"), systemImage: "arrow.triangle.2.circlepath.icloud",
                 keywords: ["sync", "cloudkit", "backup"])
        case .backupRestore:
            Meta(section: .general, title: String(localized: "Backup & Restore"), systemImage: "archivebox",
                 keywords: ["export", "import", "archive", "encrypted", "password", "categories", "transfer", "migrate"])
        case .syncedGroups:
            Meta(section: .general, title: String(localized: "Synced Groups"), systemImage: "square.grid.2x2",
                 keywords: ["sync", "group", "groups", "icloud", "pin", "local", "device", "sync all groups", "keep all on this device"])
        case .pinnedSettings:
            Meta(section: .general, title: String(localized: "Pinned Settings"), systemImage: "pin",
                 keywords: ["pin", "pinned", "local", "device", "sync", "icloud", "sync again", "always on this device"])
        case .configFile:
            Meta(section: .general, title: String(localized: "Config File"), systemImage: "doc.text",
                 keywords: ["config", "dotfile", "text", "file", "ghostty", "rootshell.conf", "editor", "create", "edit",
                            "reload", "show in finder"])
        case .locationDiary:
            Meta(section: .general, title: String(localized: "View Diary"), systemImage: "book",
                 keywords: ["entries", "location history"])
        case .liveActivity:
            Meta(section: .general, title: String(localized: "Live Activity"), systemImage: "record.circle",
                 keywords: ["dynamic island", "activity"])
        case .clipboardManager:
            Meta(section: .general, title: String(localized: "Clipboard Manager"), systemImage: "list.clipboard",
                 keywords: ["clipboard", "history", "copy", "paste", "transform", "base64", "jwt"])
        case .autoRedact:
            Meta(section: .general, title: String(localized: "Auto-Redact"), systemImage: "eye.slash",
                 keywords: ["redact", "privacy", "pii", "mask", "hide", "email", "name", "screenshot", "recording", "sensitive"])
        case .acknowledgements:
            Meta(section: .about, title: String(localized: "Acknowledgements"), systemImage: "doc.text",
                 keywords: ["licenses", "credits"] + (SearchBuild.hasMerry ? ["merry", "locez"] : []))
        case .openSSHImport:
            Meta(section: .general, title: String(localized: "Import from OpenSSH"), systemImage: "key.horizontal",
                 keywords: ["ssh config", "ssh_config", "import", "migrate", ".ssh", "identityfile", "openssh", "hosts"])
        case .ghosttyConfigImport:
            Meta(section: .general, title: String(localized: "Import from Ghostty Config"), systemImage: "square.and.arrow.down.on.square",
                 keywords: ["ghostty", "config", "import", "migrate", "theme", "font", "keybinds", "palette"])
        }
    }

    var section: SettingsSection { meta.section }
    var title: String { meta.title }
    var systemImage: String { meta.systemImage }
    var keywords: [String] { meta.keywords }

    var isSuggested: Bool {
        switch self {
        case .theme, .font, .keyboardShortcuts, .sshKeys: true
        default: false
        }
    }

    /// Mirrors the `#if` around the section row that pushes this screen.
    /// Unavailable destinations get no search entry, so the `EmptyView()`
    /// fallbacks in `settingsSearchDestinationView` are unreachable.
    var isAvailable: Bool {
        guard section.isAvailable else { return false }
        switch self {
        case .appIcon:
            return AppIconManager.isSupported
        case .touchKeyboard, .touchKeys:
            return !SearchBuild.isCatalyst && !SearchBuild.isVisionOS
        case .dictation, .dictationModels, .dictationVocabulary, .dictationCleanup:
            return DictationSupport.isCompiled
        case .promptAndUsername, .bookmarkedLocations, .locationDiary:
            return !SearchBuild.isCatalyst
        case .liveActivity:
            return SearchBuild.hasActivityKit && !SearchBuild.isCatalyst
        case .visor:
            #if os(iOS) && !targetEnvironment(macCatalyst)
            return UIDevice.current.userInterfaceIdiom == .pad
            #else
            return SearchBuild.isStandalone && SearchBuild.isCatalyst
            #endif
        case .localShell, .localSSHAgent, .externalSSHAgents, .softwareUpdates:
            return SearchBuild.isStandalone && SearchBuild.isCatalyst
        case .backgroundEffectSidebar:
            // Phones are filtered per search; see `isShownOnCurrentDisplay`.
            return !SearchBuild.isVisionOS
        case .backgroundEffectKeyboard:
            return !SearchBuild.isCatalyst && !SearchBuild.isVisionOS
        case .windowDisplay:
            return !SearchBuild.isVisionOS && (!SearchBuild.isCatalyst || SearchBuild.hasBrightnessBoost)
        default:
            return true
        }
    }

    var searchEntry: SettingsSearchEntry {
        SettingsSearchEntry(
            id: rawValue,
            title: title,
            subtitle: section.title,
            systemImage: systemImage,
            action: .destination(self),
            keywords: keywords,
            isSuggested: isSuggested
        )
    }
}

extension SettingsSection {
    var isAvailable: Bool {
        switch self {
        case .aiAssistant: !SearchBuild.isChinaBuild
        case .vpn: !SearchBuild.isChinaBuild
        default: true
        }
    }

    var searchKeywords: [String] {
        switch self {
        case .appearance: ["theme", "font", "cursor", "window", "colors"]
        case .terminal: ["keyboard", "locale", "prompt", "sessions"]
        case .connections: ["ssh", "cloud", "hosts", "tmux", "vnc", "screen sharing", "remote desktop", "storage", "s3"]
        case .aiAssistant: ["providers", "mcp", "agent", "text size"]
        case .general: ["privacy", "data", "icloud", "location", "sync", "live activity",
                        "notifications", "sound", "bell", "reminders"]
        case .vpn: ["networking", "tunnel", "tailscale", "tailnet", "exit node", "shields up", "incoming connections", "magicdns", "mullvad", "headscale", "coordination server", "auth key", "pre-auth key", "wireguard", "disconnect", "dns servers",
                    "route exclusions", "split tunnel", "cidr", "auto recovery", "reconnect", "debug"]
        case .about: ["version", "acknowledgements", "licenses"]
        }
    }

    var searchEntry: SettingsSearchEntry {
        SettingsSearchEntry(
            id: "section-\(rawValue)",
            title: title,
            subtitle: String(localized: "Settings"),
            systemImage: icon,
            action: .section(self),
            keywords: searchKeywords,
            isSuggested: self != .general && self != .about
        )
    }
}

enum SettingsSearchAction: Hashable {
    case section(SettingsSection)
    case destination(SettingsSearchDestination)
}

struct SettingsSearchEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let action: SettingsSearchAction
    let keywords: [String]
    let isSuggested: Bool
    /// Only consulted while building `all`.
    var isAvailable: Bool = true

    private var searchBlob: String {
        ([title, subtitle] + keywords)
            .joined(separator: " ")
            .localizedLowercase
    }

    func matchScore(for rawQuery: String) -> Int? {
        let query = rawQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedLowercase
        guard !query.isEmpty else { return nil }

        let tokens = query.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return nil }
        guard tokens.allSatisfy(searchBlob.contains) else { return nil }

        let normalizedTitle = title.localizedLowercase
        let normalizedSubtitle = subtitle.localizedLowercase

        if normalizedTitle == query {
            return 500
        }
        if normalizedTitle.hasPrefix(query) {
            return 420
        }
        if normalizedTitle.contains(query) {
            return 320
        }
        if normalizedSubtitle.contains(query) {
            return 220
        }
        return 140
    }

    /// Built once: entries depend only on build flags and `AppIconManager.isSupported`.
    static let all: [SettingsSearchEntry] = {
        var entries = SettingsSection.allCases.filter(\.isAvailable).map(\.searchEntry)
        entries += SettingsSearchDestination.allCases.filter(\.isAvailable).map(\.searchEntry)
        entries += rows.filter(\.isAvailable)
        #if DEBUG
        let ids = entries.map(\.id)
        assert(Set(ids).count == ids.count, "Duplicate settings search ids")
        #endif
        return entries
    }()

    static var suggested: [SettingsSearchEntry] {
        all.filter { $0.isSuggested && $0.isShownOnCurrentDisplay }.prefix(8).map { $0 }
    }

    /// The Duo docks a tab sidebar only while unfolded, and its hinge is detected
    /// after launch, so this is checked per search rather than when `all` is built.
    var isShownOnCurrentDisplay: Bool {
        guard action == .destination(.backgroundEffectSidebar), SearchBuild.isPhone else { return true }
        return DuoHingeEvents.hasHinge && !DuoHingeEvents.isFrontDisplay
    }

    static func filtered(for query: String) -> [SettingsSearchEntry] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return suggested }

        let matches: [(entry: SettingsSearchEntry, score: Int)] = all.compactMap { entry in
                guard entry.isShownOnCurrentDisplay else { return nil }
                guard let score = entry.matchScore(for: trimmedQuery) else { return nil }
                return (entry: entry, score: score)
            }

        return matches
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
            }
            .map(\.entry)
    }

    // MARK: - Rows that are not their own screen

    /// A setting that lives inside a leaf screen. Inherits the parent's gate.
    private static func row(
        _ id: String,
        _ title: String,
        in destination: SettingsSearchDestination,
        icon: String? = nil,
        keywords: [String],
        available: Bool = true,
        suggested: Bool = false
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            id: id,
            title: title,
            subtitle: destination.title,
            systemImage: icon ?? destination.systemImage,
            action: .destination(destination),
            keywords: keywords,
            isSuggested: suggested,
            isAvailable: destination.isAvailable && available
        )
    }

    /// A toggle or picker shown inline on a section screen.
    private static func row(
        _ id: String,
        _ title: String,
        in section: SettingsSection,
        icon: String,
        keywords: [String],
        available: Bool = true,
        suggested: Bool = false
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            id: id,
            title: title,
            subtitle: section.title,
            systemImage: icon,
            action: .section(section),
            keywords: keywords,
            isSuggested: suggested,
            isAvailable: section.isAvailable && available
        )
    }

    /// Hand-maintained, grouped by the screen the row lives on. When adding a
    /// toggle to a detail screen, add its entry under that screen's MARK.
    private static var rows: [SettingsSearchEntry] {
        let onPhone = SearchBuild.isPhone
        let isCatalyst = SearchBuild.isCatalyst
        let isVisionOS = SearchBuild.isVisionOS
        let isStandaloneMac = SearchBuild.isStandalone && isCatalyst
        let isTouch = !isCatalyst && !isVisionOS

        return [
            // MARK: Theme
            row("theme-match-system", String(localized: "Match System Theme"), in: .theme, icon: "circle.lefthalf.filled",
                keywords: ["static", "day & night", "day night", "automatic", "system appearance", "light dark"]),
            row("theme-create", String(localized: "Create Theme"), in: .theme, icon: "paintbrush",
                keywords: ["custom theme", "theme editor", "new theme"]),
            row("theme-import", String(localized: "Import Theme File"), in: .theme, icon: "square.and.arrow.down",
                keywords: ["import", "ghostty theme", ".conf"]),
            row("theme-ui-colors", String(localized: "Customize UI Colors"), in: .theme,
                keywords: ["ui overrides", "ui colors", "chrome colors"]),

            // MARK: Appearance Mode
            row("theme-aware-ui", String(localized: "Theme-Aware UI"), in: .appearanceMode,
                keywords: ["ui colors", "tinted", "chrome", "theme aware"]),
            row("soft-scroll-edges", String(localized: "Soft Scroll Edges"), in: .appearanceMode,
                keywords: ["scroll edge", "blur", "fade", "liquid glass", "toolbar"]),
            row("im-no-fun", String(localized: "I'm no fun"), in: .appearanceMode, icon: "face.smiling",
                keywords: ["jokes", "quips", "ascii", "animations", "failure", "humor"]),

            // MARK: Transparency
            row("transparency-opacity", String(localized: "Opacity"), in: .transparency,
                keywords: ["window opacity", "transparent", "see-through"]),
            row("transparency-blur", String(localized: "Background Blur"), in: .transparency,
                keywords: ["blur style", "blur radius", "glass", "frosted"]),
            row("transparency-sidebar", String(localized: "Transparent Pinned Sidebar"), in: .transparency,
                keywords: ["sidebar", "transparent"]),

            // MARK: Window
            row("window-tab-bar", String(localized: "Show Top Tab Bar"), in: .windowTabBar,
                keywords: ["tab bar", "hide tabs", "tabs"]),
            row("window-tab-bar-position", String(localized: "Tab Bar Position"), in: .windowTabBar,
                keywords: ["bottom tabs", "top tabs", "tab bar", "keyboard"]),
            row("window-tab-style", String(localized: "Tab Style"), in: .windowTabBar,
                keywords: ["tab appearance", "compact"]),
            row("window-duo-front-display", String(localized: "Duo Front Display"), in: .windowTabBar,
                keywords: ["duo", "front display", "camera", "side rail", "below camera", "behind camera", "full width"],
                available: SearchBuild.supportsDuoLayout),
            row("window-duo-top-tabs", String(localized: "Show Top Tabs Behind Camera"), in: .windowTabBar,
                keywords: ["duo", "front display", "camera", "top tabs", "hide tabs"],
                available: SearchBuild.supportsDuoLayout),
            row("window-duo-rail-overflow", String(localized: "Full Screen on Duo Side Rail Overflow"), in: .windowTabBar,
                keywords: ["duo", "side rail", "full screen", "overflow", "live activities", "clock"],
                available: SearchBuild.supportsDuoLayout),
            row("window-duo-tabs-in-rail", String(localized: "Duo Tabs in Side Rail"), in: .windowTabBar,
                keywords: ["duo", "inner display", "side rail", "vertical tabs", "tab list"],
                available: SearchBuild.supportsDuoLayout),
            row("window-duo-hide-rail", String(localized: "Hide Duo Side Rail in Full Screen"), in: .windowTabBar,
                keywords: ["duo", "inner display", "side rail", "full screen", "full width"],
                available: SearchBuild.supportsDuoLayout),
            row("window-tab-shortcuts", String(localized: "Show Tab Shortcuts"), in: .windowTabBar,
                keywords: ["tab numbers", "cmd number"]),
            row("window-group-menu", String(localized: "Show Group Menu"), in: .windowTabBar,
                keywords: ["group", "project switcher"]),
            row("window-tab-animations", String(localized: "Disable Tab Animations"), in: .windowTabBar,
                keywords: ["animation", "motion"]),
            row("window-expose-captions", String(localized: "Tab Exposé Captions"), in: .windowTabBar,
                keywords: ["expose", "captions", "previews"]),
            row("window-hover-previews", String(localized: "Tab Hover Previews"), in: .windowTabBar,
                keywords: ["hover", "activation", "preview size"], available: !isVisionOS && !onPhone),
            row("window-translucent-switcher", String(localized: "Translucent Tab Switcher"), in: .windowTabSwitcher,
                keywords: ["translucent", "blur", "switcher"], available: !isVisionOS && onPhone),
            row("window-translucent-sidebar", String(localized: "Translucent Tab Sidebar"), in: .windowTabSwitcher,
                keywords: ["translucent", "blur", "sidebar"], available: !isVisionOS && !onPhone),
            row("window-auto-hide-sidebar", String(localized: "Auto-Hide Sidebar After Selection"), in: .windowTabSwitcher,
                keywords: ["sidebar", "auto hide"], available: !isVisionOS && !onPhone),
            row("window-switcher-title-lines", String(localized: "Tab Switcher Title Lines"), in: .windowTabSwitcher,
                keywords: ["title lines", "wrap"], available: onPhone),
            row("window-sidebar-title-lines", String(localized: "Sidebar Title Lines"), in: .windowTabSwitcher,
                keywords: ["title lines", "wrap"], available: !onPhone),
            row("window-sidebar-text-size", String(localized: "Sidebar Text Size"), in: .windowTabSwitcher,
                keywords: ["sidebar", "switcher", "font size", "text size", "large controls"]),
            row("window-sidebar-button-size", String(localized: "Sidebar Button Size"), in: .windowTabSwitcher,
                keywords: ["sidebar", "switcher", "toolbar", "buttons", "tap targets"]),
            row("window-sidebar-density", String(localized: "Sidebar Row Density"), in: .windowTabSwitcher,
                keywords: ["sidebar", "switcher", "density", "compact", "dense", "row height"]),
            row("window-sidebar-agent-rows", String(localized: "Sidebar Agent Rows"), in: .windowTabSwitcher,
                keywords: ["sidebar", "switcher", "agent", "card", "one line", "two lines"]),
            row("window-sidebar-group-outlines", String(localized: "Sidebar Group Outlines"), in: .windowTabSwitcher,
                keywords: ["sidebar", "switcher", "outline", "border", "box", "indent", "groups"]),
            row("window-tabs-in-titlebar", String(localized: "Tabs in Title Bar"), in: .windowTabBar,
                keywords: ["titlebar", "tabs"], available: isCatalyst),
            row("window-hide-titlebar", String(localized: "Hide Title Bar"), in: .windowTabBar,
                keywords: ["titlebar", "hide"], available: isCatalyst),
            row("window-padding", String(localized: "Window Padding"), in: .windowPanes,
                keywords: ["horizontal", "vertical", "padding", "margins", "inset"]),
            row("window-split-border", String(localized: "Split Focus Border"), in: .windowPanes,
                keywords: ["split panes", "border", "border color", "focus"]),
            row("window-rounded-panes", String(localized: "Rounded Panes"), in: .windowPanes,
                keywords: ["rounded", "corners", "cards", "gap", "split panes", "sidebar"]),
            row("window-remote-ports", String(localized: "Show Remote Ports"), in: .windowPanes, icon: "globe",
                keywords: ["remote ports", "port forwarding", "port fowarding", "listening ports", "tcp",
                           "terminal", "globe", "overlay", "button", "icon", "bottom right"]),
            row("window-full-screen", String(localized: "Full Screen"), in: .windowDisplay,
                keywords: ["status bar", "immersive"], available: isTouch),
            row("window-always-on", String(localized: "Always On Display"), in: .windowDisplay,
                keywords: ["idle timer", "sleep", "screen lock", "stay awake"], available: isTouch),
            row("window-home-indicator", String(localized: "Extend Under Home Indicator"), in: .windowDisplay,
                keywords: ["home indicator", "safe area"], available: isTouch),
            row("window-brightness-boost", String(localized: "Brightness Boost"), in: .windowDisplay,
                keywords: ["hdr", "edr", "brightness"], available: !isVisionOS && SearchBuild.hasBrightnessBoost),
            row("window-selection-style", String(localized: "Selection Style"), in: .windowSelection,
                keywords: ["text selection", "selection colors", "foreground", "background"]),
            row("window-copy-on-select", String(localized: "Copy on Select"), in: .windowSelection,
                keywords: ["copy", "select", "clipboard"]),
            row("window-selection-loupe", String(localized: "Use Native Selection Loupe"), in: .windowSelection,
                keywords: ["loupe", "magnifier", "selection"], available: isTouch),

            // MARK: Cursor
            row("cursor-shape", String(localized: "Cursor Shape"), in: .cursor,
                keywords: ["style", "block", "bar", "underline", "hollow", "corners", "brackets", "i-beam"]),
            row("cursor-roundness", String(localized: "Cursor Roundness"), in: .cursor,
                keywords: ["rounded", "corner radius", "pill"]),
            row("cursor-allow-shape-change", String(localized: "Let Apps Change Cursor Shape"), in: .cursor,
                keywords: ["lock", "vim", "decscusr"]),
            row("cursor-inactive", String(localized: "Inactive Cursor"), in: .cursor,
                keywords: ["unfocused", "split", "hollow", "faded", "hidden"]),
            row("cursor-line", String(localized: "Cursor Line"), in: .cursor,
                keywords: ["highlight", "current line", "guide", "row"]),
            row("cursor-shadow", String(localized: "Cursor Shadow"), in: .cursor,
                keywords: ["outline", "glow"]),
            row("cursor-auto-contrast", String(localized: "Keep Cursor Visible"), in: .cursor,
                keywords: ["smart cursor color", "contrast"]),
            row("cursor-effect", String(localized: "Cursor Effect"), in: .cursor,
                keywords: ["effect", "trail", "glow"]),
            row("cursor-blinking", String(localized: "Blinking"), in: .cursor,
                keywords: ["blink", "blink style"]),
            row("cursor-color", String(localized: "Cursor Color"), in: .cursor,
                keywords: ["custom cursor color", "match text", "text under cursor"]),
            row("cursor-opacity", String(localized: "Cursor Opacity"), in: .cursor,
                keywords: ["opacity"]),
            row("cursor-size", String(localized: "Cursor Size"), in: .cursor,
                keywords: ["thickness", "height", "size adjustments"]),

            // MARK: Font
            row("font-thicken", String(localized: "Font Smoothing"), in: .font,
                keywords: ["thicken", "smoothing", "weight", "antialiasing"]),
            row("alpha-blending", String(localized: "Text Blending"), in: .font,
                keywords: ["gamma", "native", "linear", "corrected", "alpha", "blending"]),
            row("font-size", String(localized: "Font Size"), in: .font,
                keywords: ["size", "pt", "points"]),
            row("font-weight", String(localized: "Font Weight"), in: .font,
                keywords: ["weight", "variable font", "wght", "light", "bold", "thin", "heavier"]),
            row("font-face", String(localized: "Font Face"), in: .font,
                keywords: ["face", "style", "medium", "book", "light", "semibold", "heavier"]),
            row("font-cell-spacing", String(localized: "Cell Spacing"), in: .font,
                keywords: ["width", "height", "line height", "letter spacing", "cell"]),
            row("font-ligatures", String(localized: "Enable Ligatures"), in: .font,
                keywords: ["ligatures", "font features"]),
            row("font-stylistic-sets", String(localized: "Stylistic Sets"), in: .font,
                keywords: ["font features", "ss01", "stylistic"]),
            row("font-import", String(localized: "Import Font"), in: .font, icon: "plus.circle",
                keywords: ["custom font", "ttf", "otf", "install font"]),

            // MARK: Colors
            row("improve-text-contrast", String(localized: "Improve Text Contrast"), in: .palette, icon: "textformat",
                keywords: ["contrast", "readability", "legibility", "faint", "dim", "minimum contrast", "accessibility"]),
            row("palette-generate", String(localized: "Match Theme in 256-Color Programs"), in: .palette, icon: "swatchpalette",
                keywords: ["generate palette", "256", "ansi", "xterm", "standard", "color cube", "hex", "escape code"]),
            row("palette-harmonious", String(localized: "Light and Dark in 256-Color Programs"), in: .palette, icon: "circle.lefthalf.filled",
                keywords: ["harmonious mode", "harmony", "light theme"]),
            row("host-tint", String(localized: "Tint by Host"), in: .palette, icon: "paintpalette",
                keywords: ["host color", "server color", "fingerprint", "per host", "background tint"]),

            // MARK: Battery
            row("battery-refresh-rate", String(localized: "Maximum Refresh Rate"), in: .battery, icon: "gauge.with.dots.needle.67percent",
                keywords: ["fps", "hz", "promotion", "adaptive", "on battery"]),
            row("battery-saver", String(localized: "Automatic Battery Saver"), in: .battery,
                keywords: ["saver", "low power"]),

            // MARK: Background Effect
            row("effect-backdrop-transparency", String(localized: "Transparent Backdrop"), in: .backgroundEffectWindow,
                keywords: ["backdrop", "theme gradient", "transparent", "desktop", "see-through"], available: isCatalyst),
            row("effect-text-above", String(localized: "Text Above Effect"), in: .backgroundEffect,
                keywords: ["text", "glyphs", "readability", "blend", "behind text", "true colors", "weather"]),
            row("effect-photo", String(localized: "Photo Background"), in: .backgroundEffect, icon: "photo",
                keywords: ["photo", "image", "wallpaper", "ken burns", "filter", "tint"]),
            row("effect-video", String(localized: "Video Background"), in: .backgroundEffect, icon: "film",
                keywords: ["video", "looping", "wallpaper", "local video", "photos"]),

            // MARK: Custom Shaders
            row("shader-import", String(localized: "Import Shader"), in: .customShaders, icon: "square.and.arrow.down",
                keywords: ["glsl", "shadertoy", "metal", "import"]),
            row("shader-animation", String(localized: "Shader Animation"), in: .customShaders,
                keywords: ["animation", "pause", "motion"]),

            // MARK: Visor (Standalone Mac)
            row("visor-enable", String(localized: "Enable Visor"), in: .visor,
                keywords: ["enable", "visor"]),
            row("visor-hotkey", String(localized: "Visor Hotkey"), in: .visor, icon: "command",
                keywords: ["combination", "key", "global shortcut", "modifier"]),
            row("visor-position", String(localized: "Visor Position"), in: .visor,
                keywords: ["edge", "screen", "space"], available: isCatalyst),
            row("visor-size", String(localized: "Visor Size"), in: .visor,
                keywords: ["slide size", "cross axis", "percent", "pixels"], available: isCatalyst),
            row("visor-auto-hide", String(localized: "Auto-hide when focus moves to another app"), in: .visor,
                keywords: ["auto hide", "focus"], available: isCatalyst),
            row("visor-event-tap", String(localized: "Use event tap"), in: .visor,
                keywords: ["accessibility", "permission", "event tap"], available: isCatalyst),

            // MARK: Terminal › Keyboard (inline)
            row("terminal-writing-assistance", String(localized: "Writing Assistance"), in: .terminal,
                icon: TerminalWritingAssistanceMode.toolbarIcon,
                keywords: ["keyboard", "typing", "suggestions", "autocorrect", "autocorrection",
                           "spell checking", "spellcheck", "spelling", "completion", "software keyboard"],
                available: !isCatalyst),
            row("double-space-period", String(localized: "\"\u{200B}.\u{200B}\" Shortcut"), in: .terminal, icon: "character.cursor.ibeam",
                keywords: ["double", "space", "period", "shortcut", "keyboard"], available: !isCatalyst),
            row("space-cursor-speed", String(localized: "Cursor Speed"), in: .terminal, icon: "arrow.left.and.right",
                keywords: ["spacebar", "space bar", "trackpad", "cursor", "sensitivity", "arrow keys", "keyboard"], available: isTouch),
            row("persistent-toolbar", String(localized: "Persistent Toolbar"), in: .terminal, icon: "arrow.up.and.down.text.horizontal",
                keywords: ["toolbar", "keyboard dismissed", "keep visible"], available: isTouch),
            row("toolbar-hardware-keyboard", String(localized: "Show Toolbar with Hardware Keyboard"), in: .terminal, icon: "keyboard.badge.ellipsis",
                keywords: ["toolbar", "hardware keyboard", "docked"], available: isTouch),
            row("keyboard-hide-in-scrollback", String(localized: "Hide Keyboard in Scrollback"), in: .terminal, icon: "keyboard.chevron.compact.down",
                keywords: ["scrollback", "scroll", "slide", "dismiss", "keyboard", "toolbar"], available: isTouch),
            row("keyboard-hide-in-full-screen-apps", String(localized: "Hide Keyboard in Full-Screen Apps"), in: .terminal, icon: "rectangle.expand.vertical",
                keywords: ["swipe", "scroll", "resize", "grid", "keyboard", "vim", "tmux"], available: isTouch),
            row("keyboard-full-screen-swipe-only-hides", String(localized: "First Swipe Only Hides Keyboard"), in: .terminal, icon: "hand.draw",
                keywords: ["swipe", "scroll", "full screen", "hide", "keyboard", "vim", "tmux"], available: isTouch),
            row("keyboard-hide-in-all-terminals", String(localized: "Hide Keyboard in All Terminals"), in: .terminal, icon: "rectangle.on.rectangle",
                keywords: ["swipe", "scrollback", "full screen", "hide", "keyboard", "tabs", "panes", "global"], available: isTouch),
            row("keyboard-resize-grid-in-scrollback", String(localized: "Resize Grid with Keyboard"), in: .terminal, icon: "arrow.up.and.down.square",
                keywords: ["scrollback", "rows", "resize", "grid", "keyboard"], available: isTouch),
            row("key-repeat-delay", String(localized: "Delay Until Repeat"), in: .keyRepeat, icon: "timer",
                keywords: ["key repeat", "hold", "delay", "hardware keyboard", "milliseconds"]),
            row("key-repeat-rate", String(localized: "Repeat Rate"), in: .keyRepeat,
                keywords: ["key repeat", "speed", "rate", "per second", "hardware keyboard", "fast", "slow"]),
            row("key-repeat-on-screen", String(localized: "Terminal Keyboard and Toolbar Key Repeat"), in: .keyRepeat, icon: "hand.tap",
                keywords: ["on-screen", "toolbar keys", "arrow pad", "terminal keyboard", "delete", "hold", "repeat"], available: isTouch),
            row("swap-command-option", String(localized: "Swap Command and Option"), in: .terminal,
                icon: "arrow.left.arrow.right", keywords: ["cmd", "alt", "meta", "modifier", "keyboard", "key-remap"]),
            row("option-key-as-alt", String(localized: "Option Key as Alt"), in: .terminal, icon: "option",
                keywords: ["meta", "modifier", "keyboard"]),

            // MARK: Terminal › Gestures (inline)
            row("gesture-loupe-right-click", String(localized: "Right click with the loupe"), in: .gestureHelp, icon: "hand.tap",
                keywords: ["right click", "right-click", "secondary click", "loupe", "magnifier", "hold", "touch", "no mouse"], available: isTouch),
            row("tab-expose-gesture", String(localized: "Pull Down for Tab Exposé"), in: .terminal, icon: "rectangle.stack",
                keywords: ["expose", "tab previews", "pull down", "swipe down", "gesture"], available: !isVisionOS),
            row("equalize-from-divider", String(localized: "Equalize Panes from Divider"), in: .terminal, icon: "rectangle.split.2x2",
                keywords: ["equalize", "balance", "split", "pane", "divider", "double tap", "double click", "gesture"]),
            row("mouse-capture-default", String(localized: "Let Apps Capture the Mouse"), in: .terminal, icon: "computermouse",
                keywords: ["mouse", "capture", "mouse reporting", "select text", "tmux", "vim", "touch"], available: !isCatalyst),
            row("two-finger-long-press", String(localized: "Two-Finger Long Press"), in: .terminal, icon: "hand.point.up.left",
                keywords: ["gesture", "new connection", "duration", "long press"], available: !isCatalyst),
            row("trackpad-cursor-scroll-strip", String(localized: "Trackpad Scroll Strip"), in: .terminal, icon: "arrow.up.and.down",
                keywords: ["trackpad", "cursor", "mouse", "scroll", "edge", "one finger", "one handed", "wheel"], available: !isCatalyst),
            row("trackpad-cursor-scroll-strip-natural", String(localized: "Natural Strip Scrolling"), in: .terminal, icon: "arrow.up.arrow.down",
                keywords: ["trackpad", "scroll strip", "reverse", "invert", "traditional", "natural", "direction"], available: !isCatalyst),
            row("touch-scroll-speed", String(localized: "Scroll Speed"), in: .terminal, icon: "gauge.with.dots.needle.67percent",
                keywords: ["scroll", "speed", "sensitivity", "mouse wheel", "tmux", "vim", "touch"], available: !isCatalyst),
            row("touch-scroll-acceleration", String(localized: "Scroll Acceleration"), in: .terminal, icon: "hare",
                keywords: ["scroll", "acceleration", "fast", "fling", "mouse wheel", "touch"], available: !isCatalyst),

            // MARK: Terminal › Tabs (inline)
            row("confirm-close-tab", String(localized: "Confirm Before Closing Tab"), in: .terminal, icon: "questionmark.square",
                keywords: ["close tab", "confirm", "warn", "cmd w", "accidental close"]),
            row("confirm-close-pane", String(localized: "Confirm Before Closing Pane"), in: .terminal, icon: "rectangle.split.2x1",
                keywords: ["close pane", "close split", "confirm", "warn", "cmd w"]),

            // MARK: Terminal › Session (inline)
            row("restore-sessions", String(localized: "Restore Sessions on Launch"), in: .terminal, icon: "arrow.counterclockwise",
                keywords: ["session restore", "startup"], suggested: true),
            row("animate-returning-sessions", String(localized: "Animate Returning Sessions"), in: .terminal, icon: "arrow.up.and.down.and.sparkles",
                keywords: ["session restore", "animation", "reconnect", "tmux", "rex", "rootplex", "herdr", "bounce"]),
            row("persist-scrollback", String(localized: "Persist Scrollback History"), in: .terminal, icon: "clock.arrow.circlepath",
                keywords: ["history", "scrollback", "logs"]),

            // MARK: Terminal › Shell (inline)
            row("scroll-mode", String(localized: "Scroll Mode"), in: .terminal, icon: "hand.draw",
                keywords: ["touch", "gesture", "selection"], available: !isCatalyst),
            row("line-scrolling", String(localized: "Use Line Scrolling"), in: .terminal, icon: "line.3.horizontal",
                keywords: ["scroll", "pixel", "smooth", "line", "legacy"]),
            row("rubber-band-scrolling", String(localized: "Rubber Band Scrolling"), in: .terminal, icon: "arrow.up.arrow.down",
                keywords: ["scroll", "pixel", "smooth", "bounce", "rubber", "band"]),

            // MARK: Toolbar Keys (touch)
            row("toolbar-custom-keys", String(localized: "Custom Keys"), in: .toolbarKeys,
                keywords: ["new custom key", "macro", "sequence", "toolbar"]),
            row("toolbar-drawer-rows", String(localized: "Drawer Rows"), in: .toolbarKeys,
                keywords: ["drawer", "more button", "rows"]),
            row("toolbar-open-drawer", String(localized: "Open Drawer by Default"), in: .toolbarKeys,
                keywords: ["drawer", "default"]),
            row("toolbar-screen-sharing", String(localized: "Screen Sharing Toolbar"), in: .toolbarKeys,
                keywords: ["screen sharing", "vnc", "remote desktop", "separate toolbar", "toolbar layout"]),
            row("toolbar-kvm", String(localized: "KVM Toolbar"), in: .toolbarKeys,
                keywords: ["kvm", "separate toolbar", "toolbar layout"]),
            row("toolbar-pinned-keys", String(localized: "Pinned Keys"), in: .toolbarKeys,
                keywords: ["pinned", "pin", "left", "right", "sections", "overflow"]),
            row("toolbar-style", String(localized: "Toolbar Style"), in: .toolbarKeys,
                keywords: ["glass", "flat", "appearance", "system keyboard", "toolbar look"], available: !isCatalyst),
            row("toolbar-drawer-key-size", String(localized: "Same Key Width as Main Row"), in: .toolbarKeys,
                keywords: ["drawer", "spacing", "columns", "align", "key width", "key size"]),
            row("toolbar-keycaps", String(localized: "Toolbar Keycaps"), in: .toolbarKeys,
                keywords: ["keycaps", "keys", "appearance", "system keyboard"], available: !isCatalyst),
            row("toolbar-key-colors", String(localized: "Toolbar Key Colors"), in: .toolbarKeys,
                keywords: ["color", "colour", "tint", "glyph", "icon color", "symbol color", "key color",
                           "individual key", "appearance"]),
            row("toolbar-size", String(localized: "Toolbar Key Size"), in: .toolbarKeys,
                keywords: ["size", "large", "small", "height", "width", "inner display", "front display"]),
            row("toolbar-scroll-main-row", String(localized: "Scroll Main Row"), in: .toolbarKeys,
                keywords: ["scroll", "scrolling", "overflow", "main row"]),
            row("toolbar-minimum-key-width", String(localized: "Minimum Toolbar Key Width"), in: .toolbarKeys,
                keywords: ["key width", "key size", "wide", "button size", "minimum"]),
            row("toolbar-saved-layouts", String(localized: "Saved Toolbar Layouts"), in: .toolbarKeys,
                keywords: ["save", "backup", "restore", "copy", "duplicate", "layout"]),

            // MARK: Keyboard Keys (touch)
            row("touch-keys-flick", String(localized: "Flick Up for Symbols"), in: .touchKeys, icon: "arrow.up",
                keywords: ["flick", "swipe up", "numbers", "symbols", "terminal keyboard"], available: isTouch),
            row("touch-keys-hold", String(localized: "Hold for Symbols"), in: .touchKeys, icon: "hand.tap",
                keywords: ["long press", "hold", "accents", "symbols", "terminal keyboard"], available: isTouch),
            row("touch-keys-corner-labels", String(localized: "Corner Labels"), in: .touchKeys, icon: "textformat.superscript",
                keywords: ["hint", "corner", "secondary", "keycap", "terminal keyboard"], available: isTouch),

            row("touch-keys-two-finger", String(localized: "Two-Finger Swipes"), in: .touchKeys, icon: "hand.draw",
                keywords: ["two finger", "gesture", "swipe", "arrow keys", "trackpad", "cursor", "terminal keyboard"], available: isTouch),
            row("toolbar-macros", String(localized: "Custom Key Macros"), in: .toolbarKeys,
                keywords: ["macro", "snippet", "abbreviation", "text shortcut", "text replacement", "delay", "wait",
                           "repeat", "clipboard", "function key", "f1", "sequence"]),

            // MARK: Keyboard Shortcuts
            row("keybinds-ghostty-import", String(localized: "Import Keybinds from Ghostty Config"), in: .keyboardShortcuts, icon: "doc.badge.plus",
                keywords: ["ghostty config", "keybind", "import", "reload"]),

            // MARK: Prompt & Username (touch)
            row("prompt-username", String(localized: "Username"), in: .promptAndUsername,
                keywords: ["username", "identity", "whoami"]),
            row("prompt-starship", String(localized: "Starship-style Prompt"), in: .promptAndUsername,
                keywords: ["starship", "prompt theme", "clock format", "git status"]),
            row("prompt-transient", String(localized: "Transient Prompt"), in: .promptAndUsername,
                keywords: ["starship", "transient"]),
            row("prompt-right", String(localized: "Right Prompt"), in: .promptAndUsername,
                keywords: ["starship", "right prompt"]),
            row("prompt-blank-line", String(localized: "Blank Line Before Prompt"), in: .promptAndUsername,
                keywords: ["starship", "blank line", "spacing"]),
            row("prompt-custom-config", String(localized: "Custom Starship Config"), in: .promptAndUsername,
                keywords: ["starship.toml", "config", "reload", "example"]),

            // MARK: Locale
            row("locale-ascii-keyboard", String(localized: "Force ASCII Keyboard"), in: .locale,
                keywords: ["ascii", "keyboard layout", "input source"], available: !isCatalyst),

            // MARK: IP Geolocation
            row("geo-mmdb", String(localized: "Local MMDB Databases"), in: .ipGeolocation, icon: "internaldrive",
                keywords: ["mmdb", "maxmind", "geoip", "database", "import"]),
            row("geo-wifi-info", String(localized: "Enable WiFi Info"), in: .ipGeolocation, icon: "wifi",
                keywords: ["wifi", "ssid", "location permission"], available: !isCatalyst),

            // MARK: Multiplexers
            row("mux-auto-discovery", String(localized: "Automatic Discovery"), in: .multiplexers, icon: "network",
                keywords: ["discover sessions", "ssh", "remote", "local"]),
            row("mux-sort-order", String(localized: "Sort Order"), in: .multiplexers, icon: "arrow.up.arrow.down",
                keywords: ["sort", "sessions"]),
            row("mux-show-tabs", String(localized: "Show in Tab Exposé"), in: .multiplexers, icon: "rectangle.grid.2x2",
                keywords: ["tab exposé", "multiplexer tabs"]),
            row("mux-detach-banner", String(localized: "Detach Banner"), in: .multiplexers, icon: "eject.circle",
                keywords: ["detach", "banner", "reconnect", "notification"]),
            row("mux-auto-start-tmux", String(localized: "Auto-Start"), in: .multiplexerTmux, icon: "play.rectangle",
                keywords: ["custom command", "session name", "attach"]),
            row("mux-auto-start-herdr", String(localized: "Auto-Start"), in: .multiplexerHerdr, icon: "play.rectangle",
                keywords: ["custom command", "session name", "attach"]),
            row("mux-auto-start-zmx", String(localized: "Auto-Start"), in: .multiplexerZmx, icon: "play.rectangle",
                keywords: ["custom command", "session name", "attach"]),
            row("mux-auto-hide-gateway", String(localized: "Auto-hide Gateway"), in: .multiplexerTmux, icon: "eye.slash",
                keywords: ["control mode", "gateway", "attach"]),
            row("mux-auto-hide-gateway-herdr", String(localized: "Auto-hide Gateway"), in: .multiplexerHerdr, icon: "eye.slash",
                keywords: ["control mode", "gateway", "attach"]),
            row("mux-herdr-core-machines", String(localized: "Show Other Machines"), in: .multiplexerHerdrCore, icon: "server.rack",
                keywords: ["machines", "remote", "spaces", "hide"]),
            row("mux-herdr-core-background", String(localized: "Show Background Terminals"), in: .multiplexerHerdrCore, icon: "square.stack.3d.down.right",
                keywords: ["agent", "helpers", "hide"]),
            row("mux-auto-hide-rex-server", String(localized: "Auto-hide Server Tab"), in: .multiplexerRex, icon: "eye.slash",
                keywords: ["server", "status", "gateway"]),
            row("mux-rex-remote-control", String(localized: "Remote Control"), in: .multiplexerRex, icon: "dot.radiowaves.left.and.right",
                keywords: ["server", "programs", "trust"]),
            row("mux-rex-minimized", String(localized: "Minimized Panes"), in: .multiplexerRex, icon: "rectangle.bottomhalf.inset.filled",
                keywords: ["corner", "minimize", "floating"]),
            row("mux-tips", String(localized: "Multiplexer Tips"), in: .multiplexers, icon: "questionmark.circle",
                keywords: ["guide", "tips", "help"]),

            // MARK: Coding Agents
            row("agent-notifications", String(localized: "Agent Notifications"), in: .codingAgents, icon: "bell.and.waves.left.and.right",
                keywords: ["agent", "notify", "banner", "blocked", "needs input", "done"]),
            row("agent-badges", String(localized: "Status Badges"), in: .codingAgents, icon: "circlebadge.fill",
                keywords: ["badge", "attention", "dot", "card", "tab"]),
            row("agent-project-details", String(localized: "Project & Branch"), in: .codingAgents, icon: "folder.badge.questionmark",
                keywords: ["project", "folder", "git", "branch", "look up", "details"]),
            row("agent-subscription-usage", String(localized: "Subscription Usage"), in: .codingAgents, icon: "gauge.with.needle",
                keywords: ["subscription", "usage", "quota", "claude", "grok", "gauge"]),
            row("agent-image-previews", String(localized: "Image Previews"), in: .codingAgents, icon: "photo.on.rectangle",
                keywords: ["image", "picture", "screenshot", "thumbnail", "gallery", "quick look"]),
            row("agent-include-question", String(localized: "Include the Question"), in: .codingAgents, icon: "text.bubble",
                keywords: ["notification detail", "question", "agent notifications"]),

            // MARK: Command Detection
            row("task-notifications", String(localized: "Command Notifications"), in: .taskDetection, icon: "bell.and.waves.left.and.right",
                keywords: ["command", "notify", "banner", "waiting", "input", "finished", "failed"]),
            row("task-detect", String(localized: "Detect Long-Running Commands"), in: .taskDetection,
                keywords: ["long running", "command", "detection"]),
            row("task-input-prompts", String(localized: "Input Prompts"), in: .taskDetection, icon: "questionmark.key.filled",
                keywords: ["sudo", "host key", "y/n", "confirmation", "password prompt"]),
            row("task-test-runs", String(localized: "Test Runs"), in: .taskDetection, icon: "checklist",
                keywords: ["pytest", "jest", "go test", "cargo test", "swift test"]),
            row("task-builds", String(localized: "Builds"), in: .taskDetection, icon: "hammer",
                keywords: ["cargo", "ninja", "xcodebuild", "build"]),
            row("task-infrastructure", String(localized: "Infrastructure"), in: .taskDetection, icon: "server.rack",
                keywords: ["terraform", "kubectl", "docker"]),
            row("task-file-transfers", String(localized: "File Transfers"), in: .taskDetection, icon: "arrow.up.arrow.down.circle",
                keywords: ["rsync", "scp", "curl", "wget", "transfer"]),
            row("task-include-prompt", String(localized: "Include the Prompt"), in: .taskDetection, icon: "text.bubble",
                keywords: ["notification detail", "prompt", "command notifications"]),

            // MARK: SSH Keys
            row("ssh-generate-key", String(localized: "Generate New Key"), in: .sshKeys, icon: "wand.and.stars",
                keywords: ["ed25519", "rsa", "ecdsa", "generate", "secure enclave"]),
            row("ssh-import-key", String(localized: "Import Existing Key"), in: .sshKeys, icon: "square.and.arrow.down",
                keywords: ["import", "pem", "openssh", "private key"]),
            row("ssh-import-certificate", String(localized: "Import Certificate"), in: .sshKeys, icon: "checkmark.seal",
                keywords: ["user certificate", "cert", "signed key"]),
            row("ssh-openpubkey", String(localized: "Sign In with OpenPubkey"), in: .sshKeys, icon: "person.badge.key",
                keywords: ["openpubkey", "oidc", "sso", "google", "github"]),
            row("ssh-smallstep", String(localized: "Sign In with Smallstep"), in: .sshKeys, icon: "checkmark.shield",
                keywords: ["smallstep", "step-ca", "step", "certificate authority", "oidc", "sso", "short-lived"]),
            row("ssh-import-from-agent", String(localized: "Import from SSH Agent"), in: .sshKeys, icon: "key.radiowaves.forward",
                keywords: ["agent", "socket", "1password", "secretive"], available: isStandaloneMac),
            row("ssh-passkey", String(localized: "Passkey"), in: .sshKeys, icon: "person.badge.key.fill",
                keywords: ["passkey", "webauthn", "icloud keychain"]),
            row("ssh-fido2", String(localized: "FIDO2 Security Key"), in: .sshKeys, icon: "key.viewfinder",
                keywords: ["fido2", "security key", "resident key", "sk-ssh"], available: !isVisionOS),

            // MARK: Saved Passwords
            row("passwords-default-security", String(localized: "Default Security Settings"), in: .savedPasswords,
                keywords: ["storage level", "authentication", "biometric", "keychain", "face id"]),

            // MARK: Known Hosts
            row("verify-host-keys-dns", String(localized: "Verify Host Keys via DNS"), in: .knownHosts,
                keywords: ["sshfp", "dnssec", "dns", "doh", "host key", "fingerprint", "verifyhostkeydns",
                           "resolver", "cloudflare", "quad9", "google", "mullvad", "360"]),

            // MARK: SSH Transport
            row("force-ipv4", String(localized: "Force IPv4"), in: .sshTransport, icon: "network",
                keywords: ["ipv4", "ipv6", "network", "dns"]),
            row("background-session-keepalive", String(localized: "Keep SSH Alive in Background"), in: .sshTransport, icon: "bolt.horizontal",
                keywords: ["background", "battery", "keepalive", "tcp", "ssh", "tssh", "mosh", "connections"],
                available: isTouch),
            row("typing-prediction", String(localized: "Typing Prediction"), in: .sshTransport, icon: "text.cursor",
                keywords: ["latency", "lag", "echo", "local echo", "predict", "slow", "typing", "ssh", "tssh",
                           "herdr", "herdr-core", "tmux", "rootplex", "rex", "control mode"]),
            row("typing-prediction-cutoff", String(localized: "Show Predictions"), in: .sshTransport, icon: "stopwatch",
                keywords: ["latency", "lag", "echo", "predict", "threshold", "cutoff", "milliseconds", "round trip",
                           "typing prediction"]),
            row("typing-prediction-underline", String(localized: "Underline on Slow Connections"), in: .sshTransport, icon: "underline",
                keywords: ["typing prediction", "predict", "underline", "latency", "lag", "echo", "mosh"]),
            row("connection-health", String(localized: "Connection Health Monitoring"), in: .sshTransport, icon: "heart.text.square",
                keywords: ["probe", "interval", "health", "keepalive", "ssh"]),
            row("probe-interval", String(localized: "Probe Interval"), in: .sshTransport, icon: "timer",
                keywords: ["connection health", "monitoring", "keepalive", "ssh"]),
            row("public-key-compat", String(localized: "OpenSSH Public Key Compatibility"), in: .sshTransport, icon: "key",
                keywords: ["public key", "libssh2", "compatibility", "router", "embedded"]),
            row("post-quantum-warning", String(localized: "Post-Quantum Warning"), in: .sshTransport,
                keywords: ["ssh", "pq", "kex", "key exchange", "security", "post quantum"]),

            // MARK: Local SSH Agent (Standalone Mac)
            row("local-agent-enable", String(localized: "Enable Local SSH Agent"), in: .localSSHAgent,
                keywords: ["enable", "agent"]),
            row("local-agent-approval", String(localized: "Signature Approval"), in: .localSSHAgent,
                keywords: ["approve", "prompt", "sign", "per client"]),
            row("local-agent-expose", String(localized: "Expose All SSH Keys"), in: .localSSHAgent,
                keywords: ["expose", "keys", "agent"]),
            row("local-agent-audit", String(localized: "Audit Log"), in: .localSSHAgent, icon: "list.bullet.rectangle",
                keywords: ["audit", "log", "clients", "history"]),

            // MARK: Roam
            row("roam-hole-punch", String(localized: "Enable Hole-Punch"), in: .roam,
                keywords: ["mosh", "nat", "hole punch", "udp"]),
            row("roam-prediction", String(localized: "Default Prediction Mode"), in: .roam,
                keywords: ["mosh", "prediction", "local echo"]),
            row("roam-overwrite-predictions", String(localized: "Overwrite Predictions"), in: .roam,
                keywords: ["mosh", "prediction"]),
            row("roam-alternate-screen", String(localized: "Use Alternate Screen"), in: .roam,
                keywords: ["mosh", "alt screen", "alternate"]),
            row("roam-mosh-ports", String(localized: "Mosh UDP Port Range"), in: .roam,
                keywords: ["mosh", "udp", "port range", "60000"]),
            row("roam-transport", String(localized: "Default Transport"), in: .roam,
                keywords: ["tssh", "transport", "udp", "tcp"]),
            row("roam-discard-offline", String(localized: "Discard Input While Offline"), in: .roam,
                keywords: ["tssh", "offline", "queue input"]),
            row("roam-port-range", String(localized: "Port Range"), in: .roam,
                keywords: ["tssh", "port range", "min", "max", "61000"]),
            row("roam-mptcp", String(localized: "Multipath TCP"), in: .roam,
                keywords: ["mptcp", "multipath", "ssh", "wifi", "cellular"]),
            row("roam-guides", String(localized: "Roam Setup Guides"), in: .roam, icon: "questionmark.circle",
                keywords: ["guide", "tsshd", "mptcp", "hole punch", "server setup"]),

            // MARK: Screen Sharing
            row("screen-sharing-pip", String(localized: "Automatic Picture in Picture"), in: .screenSharing, icon: "pip.enter",
                keywords: ["pip", "vnc", "floating window", "background", "remote screen"],
                available: VNCPictureInPicture.isSupported),
            row("screen-sharing-ctrl-opt", String(localized: "Control+Option as Command"), in: .screenSharingKeyboard, icon: "keyboard",
                keywords: ["hardware keyboard", "command key", "vnc", "mac"]),
            row("screen-sharing-reserved", String(localized: "Route Reserved Shortcuts to Remote Computer"), in: .screenSharingKeyboard, icon: "keyboard.badge.ellipsis",
                keywords: ["reserved shortcuts", "keyboard", "vnc"]),
            row("screen-sharing-floating-toolbar", String(localized: "Floating Keyboard Toolbar"), in: .screenSharingKeyboard, icon: "rectangle.bottomthird.inset.filled",
                keywords: ["toolbar", "floating", "docked", "glass", "keys", "drag", "keyboard", "remote screen"],
                available: !isCatalyst && !isVisionOS),
            row("screen-sharing-clipboard", String(localized: "Shared Clipboard"), in: .screenSharing, icon: "doc.on.clipboard",
                keywords: ["default clipboard sync", "copy", "paste", "auto", "secure", "always on", "off"]),
            row("screen-sharing-panning", String(localized: "Screen Panning"), in: .screenSharingPointer, icon: "cursorarrow.motionlines",
                keywords: ["pointer", "edge", "continuous", "pan", "viewport",
                           "default mode", "when pointer reaches edge", "continuously with pointer"]),
            row("screen-sharing-pointer-mode", String(localized: "Default Pointer Mode"), in: .screenSharingPointer, icon: "cursorarrow.rays",
                keywords: ["pointer", "trackpad", "touch", "cursor", "relative", "absolute",
                           "default mode", "mouse"]),
            row("screen-sharing-pointer-speed", String(localized: "Pointer Speed"), in: .screenSharingPointer, icon: "speedometer",
                keywords: ["pointer", "trackpad", "speed", "sensitivity", "acceleration", "cursor"]),
            row("screen-sharing-hold-delay", String(localized: "Hold Delay"), in: .screenSharingGestures, icon: "hand.tap",
                keywords: ["touch", "hold", "drag", "delay", "long press", "mouse button", "timing"]),
            row("screen-sharing-held-button", String(localized: "Show Held Button"), in: .screenSharingGestures, icon: "computermouse",
                keywords: ["right drag", "middle drag", "middle click", "mouse button", "indicator", "two-finger", "three-finger"]),
            row("screen-sharing-swipes", String(localized: "Three-Finger Swipes"), in: .screenSharingGestures, icon: "hand.draw",
                keywords: ["swipe", "mission control", "application windows", "spaces", "gesture", "three-finger"]),
            row("screen-sharing-four-finger-navigation", String(localized: "Four-Finger Tab and Pane Swipes"), in: .screenSharingGestures, icon: "hand.raised.fingers.spread",
                keywords: ["swipe", "tab", "pane", "next pane", "previous pane", "gesture", "four-finger", "three-finger"],
                available: !isCatalyst && !isVisionOS),
            row("screen-sharing-cursor-rendering", String(localized: "Cursor Rendering"), in: .screenSharingPointer, icon: "cursorarrow",
                keywords: ["cursor", "pointer", "remote", "local",
                           "server rendered", "draw", "mouse"]),
            row("screen-sharing-cursor-size", String(localized: "Cursor Size"), in: .screenSharingPointer, icon: "arrow.up.left.and.arrow.down.right",
                keywords: ["cursor", "pointer", "size", "small", "medium", "large",
                           "bigger", "trackpad"]),
            row("screen-sharing-kvm-cursor", String(localized: "KVM Local Cursor"), in: .screenSharingPointer, icon: "smallcircle.filled.circle",
                keywords: ["kvm", "cursor", "pointer", "dot"]),
            row("screen-sharing-last-screen", String(localized: "Remember Last Screen"), in: .screenSharing, icon: "photo.on.rectangle",
                keywords: ["snapshot", "thumbnail", "picture", "reconnect", "privacy", "vnc", "kvm"]),

            // MARK: Uploads
            row("uploads-confirm", String(localized: "Ask Before Uploading"), in: .uploads, icon: "questionmark.bubble",
                keywords: ["prompt", "don't ask again", "upload sheet", "paste image", "drop", "confirm"]),
            row("uploads-format", String(localized: "Insert Uploads As"), in: .uploads, icon: "text.insert",
                keywords: ["markdown image", "file path", "format", "paste image", "default"]),
            row("uploads-directory", String(localized: "Default Upload Directory"), in: .uploads, icon: "folder",
                keywords: ["remote path", "destination", "tmp", "remembered directories", "per host"]),

            // MARK: Connections (inline)
            row("clear-connection-history", String(localized: "Clear Connection History"), in: .connections, icon: "trash",
                keywords: ["history", "recent connections"]),

            // MARK: AI Configuration
            row("ai-openai", String(localized: "OpenAI"), in: .aiConfiguration,
                keywords: ["api key", "chatgpt", "sign in", "codex", "gpt", "models", "reasoning"]),
            row("ai-anthropic", String(localized: "Anthropic"), in: .aiConfiguration,
                keywords: ["api key", "claude", "models"]),
            row("ai-bedrock", String(localized: "AWS Bedrock"), in: .aiConfiguration,
                keywords: ["aws", "account", "region", "models"]),
            row("ai-gemini", String(localized: "Google Gemini"), in: .aiConfiguration,
                keywords: ["google", "gemini", "api key", "temperature", "models"]),
            row("ai-openrouter", String(localized: "OpenRouter"), in: .aiConfiguration,
                keywords: ["api key", "temperature", "models", "free models", "provider", "tier"]),
            row("ai-custom-providers", String(localized: "Custom AI Providers"), in: .aiConfiguration, icon: "plus",
                keywords: ["custom provider", "ollama", "openai-compatible", "endpoint", "local model", "add model", "temperature"]),
            row("ai-web-search", String(localized: "Enable Web Search"), in: .aiConfiguration, icon: "magnifyingglass",
                keywords: ["web search", "default engine", "search engine"]),
            row("ai-commit-messages", String(localized: "AI Commit Messages"), in: .aiConfiguration,
                keywords: ["git", "commit", "message", "model"], available: !isCatalyst),
            row("ai-presentation", String(localized: "AI Presentation"), in: .aiConfiguration, icon: "sidebar.right",
                keywords: ["display mode", "presentation", "layout"], available: !isVisionOS && !onPhone),

            // MARK: Dictation
            row("dictation-language", String(localized: "Dictation Language"), in: .dictation, icon: "globe",
                keywords: ["language", "multilingual", "english", "german", "spanish", "french"]),
            row("dictation-insert-text", String(localized: "Insert Text"), in: .dictation, icon: "text.insert",
                keywords: ["preview", "live", "hands-free", "commit", "auto insert", "press return"]),
            row("dictation-formatting", String(localized: "Dictation Formatting"), in: .dictation, icon: "textformat",
                keywords: ["command", "prose", "agent prompt", "spoken symbols", "dash", "slash", "lowercase"]),
            row("dictation-cleanup-context", String(localized: "Use Recent Terminal Output"), in: .dictationCleanup,
                icon: "text.alignleft", keywords: ["scrollback", "history", "context", "screen", "privacy", "redact"]),
            row("dictation-cleanup-reasoning", String(localized: "Cleanup Reasoning"), in: .dictationCleanup, icon: "brain",
                keywords: ["effort", "thinking", "speed", "model"]),
            row("dictation-agent", String(localized: "Agent Prompts"), in: .dictation, icon: "sparkles",
                keywords: ["claude code", "codex", "filler words", "camel case", "snake case", "file mention",
                           "slash command", "quick replies", "new line"]),
            row("dictation-voice-commands", String(localized: "Voice Commands"), in: .dictation, icon: "command",
                keywords: ["press enter", "scratch that", "escape", "control c", "tab"]),
            row("dictation-advanced", String(localized: "Stop After Silence"), in: .dictation, icon: "timer",
                keywords: ["silence", "pause", "phrase", "threshold", "sensitivity", "keep loaded", "memory",
                           "numbers", "digits", "precision", "int4"]),

            // MARK: Voice Agent
            row("voice-selection", String(localized: "Voice"), in: .voiceAgent,
                keywords: ["voice selection", "speech", "tts"]),
            row("voice-expert", String(localized: "Expert Consultation"), in: .voiceAgent,
                keywords: ["expert model", "consult"]),

            // MARK: MCP Server
            row("mcp-enable", String(localized: "Enable MCP Server"), in: .mcpServer,
                keywords: ["mcp", "server", "enable"]),
            row("mcp-session-mode", String(localized: "Session Mode"), in: .mcpServer, icon: "lock.shield",
                keywords: ["security", "standard", "cautious", "yolo", "permissions", "confirm"]),
            row("mcp-add-to-tools", String(localized: "Add to AI Tools"), in: .mcpServer, icon: "doc.on.doc",
                keywords: ["claude code", "codex", "install", "connect", "command"]),

            // MARK: iCloud Sync
            row("icloud-enable", String(localized: "Enable iCloud Sync"), in: .iCloudSync,
                keywords: ["icloud", "sync", "enable"]),
            row("icloud-ssh-history", String(localized: "Sync SSH History"), in: .iCloudSync,
                keywords: ["ssh history", "sync"]),
            row("icloud-known-hosts", String(localized: "Sync Known Hosts"), in: .iCloudSync,
                keywords: ["known hosts", "sync"]),
            row("icloud-profiles", String(localized: "Sync Connection Profiles"), in: .iCloudSync,
                keywords: ["profiles", "connections", "sync"]),
            row("icloud-settings", String(localized: "Sync Settings"), in: .iCloudSync,
                keywords: ["settings sync", "app settings", "icloud"]),

            // MARK: Config File
            row("config-allow-edit", String(localized: "Allow Settings to Edit This File"), in: .configFile,
                keywords: ["write back", "edit", "config file"]),
            row("config-external", String(localized: "External Config File"), in: .configFile, icon: "folder",
                keywords: ["choose external file", "symlink", "dotfiles", "stop using"]),
            row("config-export", String(localized: "Export Current Settings"), in: .configFile, icon: "square.and.arrow.up",
                keywords: ["export", "dump", "config"]),

            // MARK: Backup & Restore
            row("backup-create", String(localized: "Create Backup"), in: .backupRestore,
                keywords: ["create", "encrypt", "password", "categories", "share"]),
            row("backup-restore", String(localized: "Restore Backup"), in: .backupRestore,
                keywords: ["restore", "select backup file", "password"]),

            // MARK: Privacy & Data (inline, touch)
            row("location-diary-mode", String(localized: "Location Diary Mode"), in: .general, icon: "mappin.and.ellipse",
                keywords: ["tracking", "location", "diary", "session only", "auto during active sessions"],
                available: !isCatalyst),

            // MARK: Live Activity
            row("live-activity-filter", String(localized: "Session Filter"), in: .liveActivity, icon: "line.3.horizontal.decrease.circle",
                keywords: ["filter", "sessions", "live activity"]),
            row("live-activity-wifi", String(localized: "WiFi Info"), in: .liveActivity, icon: "wifi",
                keywords: ["wifi", "ssid", "live activity"]),
            row("live-activity-network", String(localized: "Network Info"), in: .liveActivity, icon: "network",
                keywords: ["network", "ip", "live activity"]),
            row("live-activity-agents", String(localized: "Coding Agents"), in: .liveActivity, icon: "sparkles",
                keywords: ["agents", "claude", "codex", "coding", "attention", "live activity"]),
            row("live-activity-agent-messages", String(localized: "Agent Messages"), in: .liveActivity, icon: "tray",
                keywords: ["inbox", "hook", "push", "unread", "badge", "agents", "live activity"]),

            // MARK: Clipboard Manager
            row("clipboard-biometrics", String(localized: "Require Face ID / Touch ID to Open"), in: .clipboardManager, icon: "faceid",
                keywords: ["biometric", "face id", "touch id", "optic id", "lock"]),
            row("clipboard-keep-history", String(localized: "Keep History"), in: .clipboardManager, icon: "clock.arrow.circlepath",
                keywords: ["retention", "days", "history"]),

            // MARK: Auto-Redact
            row("redact-enable", String(localized: "Redact Sensitive Text"), in: .autoRedact,
                keywords: ["redact", "enable"]),
            row("redact-strings", String(localized: "Redacted Strings"), in: .autoRedact, icon: "lock",
                keywords: ["add string", "name", "email", "reveal", "custom"]),

            // MARK: Push Notifications
            row("push-background-only", String(localized: "Only When in Background"), in: .pushNotifications, icon: "moon.zzz",
                keywords: ["background", "foreground", "push"]),
            row("push-agent-logos", String(localized: "Show Agent Logos"), in: .pushNotifications, icon: "photo",
                keywords: ["logo", "icon", "push"]),
            row("push-pair", String(localized: "Pair a Computer"), in: .pushNotifications, icon: "plus.circle",
                keywords: ["pair", "pairing", "computer", "hook", "remote"]),
            row("push-hook-client", String(localized: "Install the Hook Client"), in: .pushNotifications, icon: "terminal",
                keywords: ["hook", "install", "upgrade", "shell command", "rootshell-push"]),

            // MARK: Notifications (inline)
            row("terminal-notifications", String(localized: "Terminal Notifications"), in: .general, icon: "bell",
                keywords: ["osc", "alerts"]),
            row("ssh-session-reminders", String(localized: "SSH Session Reminders"), in: .general, icon: "bell.badge",
                keywords: ["background", "reminders"], available: !isCatalyst),
            row("bell-sound", String(localized: "Bell Sound"), in: .general, icon: "speaker.wave.2",
                keywords: ["audio", "alerts"]),
            row("notification-sound", String(localized: "Notification Sound"), in: .general, icon: "music.note",
                keywords: ["audio", "reminders"]),
            row("volume", String(localized: "Volume"), in: .general, icon: "speaker.wave.3",
                keywords: ["sound level", "bell volume"]),

            // MARK: Software Updates
            row("updates-automatic", String(localized: "Automatic Updates"), in: .softwareUpdates, icon: "arrow.down.app",
                keywords: ["automatically check for updates", "download and install", "notify me", "install on quit"]),
            row("updates-interval", String(localized: "Check Interval"), in: .softwareUpdates, icon: "calendar.badge.clock",
                keywords: ["schedule", "frequency", "hourly", "daily", "weekly", "next check"]),
            row("updates-check-now", String(localized: "Check for Updates…"), in: .softwareUpdates, icon: "arrow.clockwise.circle",
                keywords: ["check now", "review update", "download update", "install and relaunch", "approval", "try again"]),
        ]
    }
}

/// The screen for each destination. Views whose files are `#if`-gated keep an
/// `EmptyView()` fallback; `isAvailable` keeps those branches unreachable.
@ViewBuilder
func settingsSearchDestinationView(for destination: SettingsSearchDestination) -> some View {
    switch destination {
    case .appIcon:
        AppIconSettingsView()
    case .theme:
        ThemeSettingsView()
    case .font:
        FontSettingsView()
    case .cursor:
        CursorSettingsView()
    case .palette:
        PaletteSettingsView()
    case .appearanceMode:
        AppearanceModeSettingsView()
    case .tabCloseEffects:
        TabCloseEffectSettingsView()
    case .paneFocusEffects:
        PaneFocusEffectSettingsView()
    case .backgroundEffect:
        EffectSettingsView()
    case .backgroundEffectSidebar:
        EffectSettingsView(initialArea: .sidebar)
    case .backgroundEffectKeyboard:
        EffectSettingsView(initialArea: .keyboard)
    case .backgroundEffectWindow:
        EffectSettingsView(initialArea: .window)
    case .customShaders:
        ShaderSettingsView()
    case .transparency:
        TransparencySettingsView()
    case .window:
        WindowSettingsView()
    case .windowTabBar:
        WindowTabBarSettingsView()
    case .windowTabSwitcher:
        WindowTabSwitcherSettingsView()
    case .windowPanes:
        WindowPanesSettingsView()
    case .windowDisplay:
        WindowDisplaySettingsView()
    case .windowSelection:
        WindowSelectionSettingsView()
    case .battery:
        BatterySettingsView()
    case .visor:
        #if STANDALONE && targetEnvironment(macCatalyst)
        VisorSettingsView()
        #elseif os(iOS)
        iPadVisorSettingsView()
        #else
        EmptyView()
        #endif
    case .touchKeyboard:
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        TerminalTouchKeyboardSettingsView()
        #else
        EmptyView()
        #endif
    case .toolbarKeys:
        KeyboardToolbarSettingsView()
    case .touchKeys:
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        TouchKeysSettingsView()
        #else
        EmptyView()
        #endif
    case .dictation:
        #if canImport(FluidAudio) && !CHINA_BUILD
        DictationSettingsView()
        #else
        EmptyView()
        #endif
    case .dictationModels:
        #if canImport(FluidAudio) && !CHINA_BUILD
        DictationModelsView()
        #else
        EmptyView()
        #endif
    case .dictationVocabulary:
        #if canImport(FluidAudio) && !CHINA_BUILD
        DictationVocabularyView()
        #else
        EmptyView()
        #endif
    case .dictationCleanup:
        #if canImport(FluidAudio) && !CHINA_BUILD
        DictationCleanupSettingsView()
        #else
        EmptyView()
        #endif
    case .newTabAction:
        NewTabActionPickerView()
    case .multiplexerTabCloseAction:
        MultiplexerTabCloseActionPickerView()
    case .keyboardShortcuts:
        KeyboardShortcutsSettingsView()
    case .keyRepeat:
        KeyRepeatSettingsView()
    case .modTap:
        ModTapSettingsView()
    case .gestureHelp:
        GestureHelpView()
    case .swipeGestures:
        SwipeGesturesSettingsView()
    case .promptAndUsername:
        #if !targetEnvironment(macCatalyst)
        PromptSettingsView()
        #else
        EmptyView()
        #endif
    case .bookmarkedLocations:
        #if !targetEnvironment(macCatalyst)
        BookmarkedLocationsView()
        #else
        EmptyView()
        #endif
    case .locale:
        LocaleSettingsView()
    #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
    case .developerTools:
        DeveloperToolsSettingsView()
    #endif
    case .terminalType:
        TerminalTypeSettingsView()
    case .localShell:
        #if STANDALONE && targetEnvironment(macCatalyst)
        LocalShellSettingsView()
        #else
        EmptyView()
        #endif
    case .ipGeolocation:
        GeoProviderSettingsView()
    case .sshKeys:
        SSHKeyManagementView()
    case .yubiKey:
        YubiKeyManagementView()
    case .gpgKeys:
        GPGKeyManagementView()
    case .savedPasswords:
        SavedPasswordsView()
    case .knownHosts:
        KnownHostsView()
    case .hostCertificateAuthorities:
        HostCertificateAuthoritiesView()
    case .sshShortcuts:
        HSSConfigSettingsView()
    case .localSSHAgent:
        #if targetEnvironment(macCatalyst) && STANDALONE
        LocalSSHAgentSettingsView()
        #else
        EmptyView()
        #endif
    case .externalSSHAgents:
        #if targetEnvironment(macCatalyst) && STANDALONE
        ExternalSSHAgentsView()
        #else
        EmptyView()
        #endif
    case .cloudProviders:
        CloudProvidersSettingsView()
    case .storageProviders:
        StorageProvidersSettingsView()
    case .wifiAPProviders:
        WiFiAPProvidersSettingsView()
    case .kubernetesClusters:
        KubernetesSettingsView()
    case .backgroundTunnels:
        TunnelSettingsView()
    case .roam:
        RoamSettingsView()
    case .screenSharing:
        ScreenSharingSettingsView()
    case .screenSharingPointer:
        ScreenSharingPointerSettingsView()
    case .screenSharingGestures:
        ScreenSharingGestureSettingsView()
    case .screenSharingKeyboard:
        ScreenSharingKeyboardSettingsView()
    case .screenSharingDownloads:
        ScreenSharingDownloadsView()
    case .browser:
        BrowserSettingsView()
    case .uploads:
        AttachmentUploadSettingsView()
    case .sshTransport:
        SSHTransportSettingsView()
    case .multiplexers:
        MultiplexerSettingsView()
    case .multiplexerTmux:
        MultiplexerDetailSettingsView(page: .tmux)
    case .multiplexerZellij:
        MultiplexerDetailSettingsView(page: .zellij)
    case .multiplexerHerdr:
        MultiplexerDetailSettingsView(page: .herdr)
    case .multiplexerHerdrCore:
        MultiplexerDetailSettingsView(page: .herdrCore)
    case .multiplexerZmx:
        MultiplexerDetailSettingsView(page: .zmx)
    case .multiplexerRex:
        MultiplexerDetailSettingsView(page: .rex)
    case .codingAgents:
        CodingAgentSettingsView()
    case .taskDetection:
        TaskDetectionSettingsView()
    case .pushNotifications:
        PushNotificationSettingsView()
    case .aiConfiguration:
        #if !CHINA_BUILD
        AIAgentSettingsView()
        #else
        EmptyView()
        #endif
    case .aiTextSize:
        #if !CHINA_BUILD
        AIAgentFontSettingsView()
        #else
        EmptyView()
        #endif
    case .mcpServer:
        #if !CHINA_BUILD
        MCPSettingsView()
        #else
        EmptyView()
        #endif
    case .voiceAgent:
        #if !CHINA_BUILD
        VoiceAgentSettingsView()
        #else
        EmptyView()
        #endif
    case .softwareUpdates:
        #if STANDALONE && targetEnvironment(macCatalyst)
        SoftwareUpdatesView()
        #else
        EmptyView()
        #endif
    case .iCloudSync:
        CloudSyncSettingsView()
    case .backupRestore:
        BackupRestoreView()
    case .syncedGroups:
        SyncedGroupsView()
    case .pinnedSettings:
        PinnedSettingsView()
    case .configFile:
        ConfigFileSettingsView()
    case .locationDiary:
        #if !targetEnvironment(macCatalyst)
        LocationDiaryView()
        #else
        EmptyView()
        #endif
    case .liveActivity:
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        LiveActivitySettingsView()
        #else
        EmptyView()
        #endif
    case .clipboardManager:
        ClipboardManagerSettingsView()
    case .autoRedact:
        AutoRedactSettingsView()
    case .acknowledgements:
        LicenseAcknowledgementsView()
    case .openSSHImport:
        OpenSSHImportView()
    case .ghosttyConfigImport:
        GhosttyConfigImportView()
    }
}
