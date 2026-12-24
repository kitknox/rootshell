//
//  RexKeyBindings.swift
//  rootshell
//
//  The key bindings of the server's configuration file, as this client
//  applies them. The server only resolves the keymap: matching a key,
//  waiting for the rest of a sequence and running the bound action are
//  the client's.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CoreGraphics
import Foundation

/// One resolved binding from `client.keymap`.
nonisolated struct RexBinding: Equatable, Sendable {
    /// One spelling per key, in the order pressed.
    let keys: [String]
    let action: String
    /// The arguments as a JSON object, as the user wrote them.
    var args: Data?
    /// Set for a binding that applies only inside a mode.
    var mode: String?
}

/// One key of a binding, read from the server's standard spelling:
/// `ctrl+h`, `shift+cmd+]`, `cmd+[KeyK]`, `ctrl++`.
nonisolated struct RexKeyStroke: Hashable, Sendable {
    struct Mods: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let ctrl = Mods(rawValue: 1 << 0)
        static let alt = Mods(rawValue: 1 << 1)
        static let shift = Mods(rawValue: 1 << 2)
        static let cmd = Mods(rawValue: 1 << 3)
    }

    enum Key: Hashable, Sendable {
        /// What the key types without shift, so it follows the layout.
        case character(UInt32)
        /// A key by position, named as `client.key` names keys.
        case physical(String)
    }

    var mods: Mods
    var key: Key

    /// Nil for a spelling this client cannot read; its binding never runs.
    init?(_ spelling: String) {
        var rest = Substring(spelling)
        let name: Substring
        if rest.hasSuffix("+") {
            // The plus key itself: `+`, `ctrl++`.
            name = "+"
            rest = rest.dropLast()
            if rest.hasSuffix("+") { rest = rest.dropLast() } else if !rest.isEmpty { return nil }
        } else if let plus = rest.lastIndex(of: "+") {
            name = rest[rest.index(after: plus)...]
            rest = rest[..<plus]
        } else {
            name = rest
            rest = ""
        }
        var mods: Mods = []
        for part in rest.isEmpty ? [] : rest.split(separator: "+", omittingEmptySubsequences: false) {
            switch part {
            case "ctrl": mods.insert(.ctrl)
            case "alt": mods.insert(.alt)
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.cmd)
            default: return nil
            }
        }
        guard let key = Self.key(named: name) else { return nil }
        self.mods = mods
        self.key = key
    }

    /// `positional` reads a character against the key's US legend in place of
    /// the letter typed.
    func matches(_ press: RexKeyPress, positional: Bool = false) -> Bool {
        guard mods == press.mods else { return false }
        switch key {
        case .character(let codepoint): return codepoint == (positional ? press.positionalCodepoint : press.codepoint)
        case .physical(let name): return name == press.key
        }
    }

    private static func key(named name: Substring) -> Key? {
        if name.hasPrefix("["), name.hasSuffix("]"), name.count > 2 {
            return .physical(physicalName(code: name.dropFirst().dropLast()))
        }
        if let known = named[String(name)] { return .physical(known) }
        if name.first == "f", let number = Int(name.dropFirst()), (1...25).contains(number) {
            return .physical("f\(number)")
        }
        let scalars = name.lowercased().unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        return .character(scalar.value)
    }

    private static let named: [String: String] = [
        "esc": "escape", "enter": "enter", "space": "space", "tab": "tab", "backspace": "backspace",
        "delete": "delete", "insert": "insert", "home": "home", "end": "end",
        "pageup": "page_up", "pagedown": "page_down",
        "wheelup": "wheel_up", "wheeldown": "wheel_down", "wheelleft": "wheel_left", "wheelright": "wheel_right",
        "left": "arrow_left", "right": "arrow_right", "up": "arrow_up", "down": "arrow_down",
    ]

    /// A W3C key code in the server's snake case: `KeyK` is `key_k`,
    /// `Digit1` is `digit_1`, `F13` is `f13`.
    static func physicalName(code: Substring) -> String {
        var out = ""
        var previous: Character?
        for character in code {
            if let previous, character.isUppercase || (character.isNumber && previous.isLetter && out.count > 1) {
                out.append("_")
            }
            out.append(contentsOf: character.lowercased())
            previous = character
        }
        return out
    }
}

/// A key going down, as bindings see it.
nonisolated struct RexKeyPress: Equatable, Sendable {
    /// The physical key, named as `client.key` names keys.
    var key: String
    var mods: RexKeyStroke.Mods
    /// What the key types without shift, in lower case. 0 if nothing.
    var codepoint: UInt32
    /// The key's US legend, where a chord typed a Cyrillic letter, so `ctrl+c`
    /// holds on a Cyrillic layout as it does for this app's own shortcuts.
    /// 0 otherwise. `RexKeymap.press` reads it only when no binding names the
    /// press.
    var positionalCodepoint: UInt32 = 0

    /// Without a codepoint from the layout, the key's US legend stands in.
    init(key: String, mods: RexKeyStroke.Mods, codepoint: UInt32) {
        self.key = key
        self.mods = mods
        let legend = Self.usCodepoint(for: key)
        guard codepoint != 0, let scalar = UnicodeScalar(codepoint) else {
            self.codepoint = legend
            return
        }
        self.codepoint = String(scalar).lowercased().unicodeScalars.first?.value ?? codepoint
        let isChord = PositionalKeyMap.isChord(
            control: mods.contains(.ctrl), alt: mods.contains(.alt), command: mods.contains(.cmd))
        if isChord, PositionalKeyMap.latinKey(for: Character(scalar)) != nil { positionalCodepoint = legend }
    }

    /// Nil for what no binding can name: a release, a modifier on its own,
    /// a composition, or text longer than one key could type.
    init?(_ key: RexKey) {
        guard key.action != "release", !key.composing, !Self.modifierKeys.contains(key.key) else { return nil }
        var mods: RexKeyStroke.Mods = []
        for part in key.mods.split(separator: "+") {
            switch part {
            case "ctrl": mods.insert(.ctrl)
            case "alt": mods.insert(.alt)
            case "shift": mods.insert(.shift)
            case "super": mods.insert(.cmd)
            default: break
            }
        }
        guard key.key == "unidentified" else {
            self.init(key: key.key, mods: mods, codepoint: key.unshiftedCodepoint)
            return
        }
        // Typed text with no key behind it: one character stands for its key.
        guard mods.isEmpty, key.text.unicodeScalars.count == 1, let typed = key.text.unicodeScalars.first else {
            return nil
        }
        if let unshifted = Self.usUnshifted[typed] {
            self.init(key: key.key, mods: .shift, codepoint: unshifted.value)
        } else {
            let lower = String(typed).lowercased().unicodeScalars.first ?? typed
            self.init(key: key.key, mods: lower == typed ? [] : .shift, codepoint: lower.value)
        }
    }

    private static let modifierKeys: Set<String> = [
        "shift_left", "shift_right", "control_left", "control_right", "alt_left", "alt_right",
        "meta_left", "meta_right", "caps_lock", "fn", "fn_lock",
    ]

    private static let usLegends: [String: Character] = [
        "minus": "-", "equal": "=", "bracket_left": "[", "bracket_right": "]", "backslash": "\\",
        "semicolon": ";", "quote": "'", "backquote": "`", "comma": ",", "period": ".", "slash": "/",
    ]

    private static let usUnshifted: [UnicodeScalar: UnicodeScalar] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".",
        "?": "/", "~": "`",
    ]

    private static func usCodepoint(for key: String) -> UInt32 {
        if key.hasPrefix("key_") || key.hasPrefix("digit_"), let last = key.unicodeScalars.last {
            return last.value
        }
        return usLegends[key]?.unicodeScalars.first?.value ?? 0
    }
}

/// The server's bindings, and how far into a key sequence the user is. The
/// server keeps no state between keys.
nonisolated struct RexKeymap: Sendable {
    enum Outcome: Equatable, Sendable {
        /// No binding has the key: it goes where it was going.
        case unbound
        /// The key started or continued a sequence, or ended one that
        /// matched nothing. It goes nowhere.
        case swallowed
        /// The binding to run, with the keys of its sequence pressed before.
        case run(RexBinding, prefix: [String])
    }

    private struct Entry: Sendable {
        let binding: RexBinding
        let strokes: [RexKeyStroke]
        /// The action's name once an alias is resolved.
        let action: String
    }

    /// In the order to try them: the first that matches wins its key.
    private let entries: [Entry]
    private var pending: [RexKeyStroke] = []

    var isEmpty: Bool { entries.isEmpty }
    /// A sequence was started and its next key is awaited.
    var isWaiting: Bool { !pending.isEmpty }

    /// Keeps the bindings outside every mode whose keys can be read. The
    /// rest never take their key.
    init(bindings: [RexBinding] = []) {
        entries = bindings.compactMap { binding in
            guard binding.mode?.isEmpty != false, !binding.keys.isEmpty else { return nil }
            let strokes = binding.keys.compactMap(RexKeyStroke.init)
            guard strokes.count == binding.keys.count else { return nil }
            return Entry(binding: binding, strokes: strokes, action: RexBoundAction.resolve(binding).action)
        }
    }

    /// `isAvailable` says whether this client can run an action now. A
    /// binding it cannot run leaves its key to the next one that has the press
    /// the same way: named, or read by position. Named and unable to run, it
    /// still keeps the press from the bindings that read it by position.
    mutating func press(_ press: RexKeyPress, isAvailable: (String) -> Bool = { _ in true }) -> Outcome {
        let depth = pending.count
        // A binding that names the letter typed, or the key itself, has the
        // press, in any order and whether or not it can run now. Only a press
        // none names here is read by its position.
        var named = false
        var top = entries.first { entry in
            guard entry.strokes.count > depth, entry.strokes.starts(with: pending),
                  entry.strokes[depth].matches(press) else { return false }
            named = true
            return isAvailable(entry.action)
        }
        if top == nil, !named, press.positionalCodepoint != 0 {
            top = entries.first { entry in
                entry.strokes.count > depth && entry.strokes.starts(with: pending)
                    && entry.strokes[depth].matches(press, positional: true) && isAvailable(entry.action)
            }
        }
        guard let top else {
            guard depth > 0 else { return .unbound }
            pending = []
            return .swallowed
        }
        if top.strokes.count == depth + 1 {
            pending = []
            return .run(top.binding, prefix: Array(top.binding.keys.prefix(depth)))
        }
        pending.append(top.strokes[depth])
        return .swallowed
    }

    mutating func cancel() {
        pending = []
    }

    static let wheelKeys: Set<String> = ["wheel_up", "wheel_down", "wheel_left", "wheel_right"]

    /// Whether a wheel step, or this one of them, is bound on its own under
    /// these modifiers. A scroll without any always scrolls.
    func bindsWheel(_ key: String? = nil, mods: RexKeyStroke.Mods, isAvailable: (String) -> Bool = { _ in true }) -> Bool {
        guard !mods.isEmpty else { return false }
        return entries.contains { entry in
            guard entry.strokes.count == 1, entry.strokes[0].mods == mods,
                  case .physical(let name) = entry.strokes[0].key,
                  key.map({ $0 == name }) ?? Self.wheelKeys.contains(name) else { return false }
            return isAvailable(entry.action)
        }
    }
}

/// Turns scroll distance into wheel steps along the axis the scroll started on.
nonisolated struct RexWheelSteps: Sendable {
    /// Points of scrolling per step.
    static let stepLength: CGFloat = 24
    /// Each step is a request to the server: a hard flick must not queue
    /// dozens of them.
    static let maximumPerEvent = 3

    private enum Axis: Sendable { case horizontal, vertical }
    private var axis: Axis?
    private var remainder: CGFloat = 0

    /// The keys to press for one scroll event, named as `client.key` names
    /// keys. `isBound` says which have a binding under the modifiers held.
    mutating func keys(for translation: CGPoint, isBound: (String) -> Bool) -> [String] {
        if axis == nil, translation != .zero {
            axis = abs(translation.x) > abs(translation.y) ? .horizontal : .vertical
            // One notch of a wheel is a step, however short its scroll.
            let first = axis == .horizontal ? translation.x : translation.y
            remainder = first < 0 ? -Self.stepLength : Self.stepLength
        } else if let axis {
            remainder += axis == .horizontal ? translation.x : translation.y
        }
        guard let axis else { return [] }
        let steps = Int(remainder / Self.stepLength)
        guard steps != 0 else { return [] }
        remainder = abs(steps) > Self.maximumPerEvent ? 0 : remainder - CGFloat(steps) * Self.stepLength
        let vertical = steps > 0 ? "wheel_up" : "wheel_down"
        var key = vertical
        if axis == .horizontal {
            // macOS turns shift+wheel sideways, so a sideways scroll with no
            // binding of its own runs the vertical one.
            let horizontal = steps > 0 ? "wheel_left" : "wheel_right"
            key = isBound(horizontal) ? horizontal : vertical
        }
        guard isBound(key) else { return [] }
        return Array(repeating: key, count: min(abs(steps), Self.maximumPerEvent))
    }
}

nonisolated enum RexBoundAction {
    /// A key bound to a Lua function: the server runs it when it gets the key.
    static let forward = "client.key.forward"

    private static let directions = ["left", "right", "up", "down"]

    /// A binding is the server's configuration acting on this app. What it
    /// does beyond the server's own windows needs Remote Control, as when a
    /// program on the server asks: URLs and files, browser and Screen
    /// Sharing panes.
    static func needsRemoteControl(_ action: String) -> Bool {
        action == RexClientAction.openURL.rawValue || RexLocalPaneAction(rawValue: action) != nil
    }

    /// `pane.focus.left` is `pane.focus` with a direction, and so for
    /// `pane.split`. Every other binding runs as written.
    static func resolve(_ binding: RexBinding) -> (action: String, args: Data?) {
        for base in ["pane.focus", "pane.split"] where binding.action.hasPrefix(base + ".") {
            let direction = String(binding.action.dropFirst(base.count + 1))
            guard directions.contains(direction) || (direction == "auto" && base == "pane.split") else { break }
            return (base, try? JSONSerialization.data(withJSONObject: ["direction": direction]))
        }
        return (binding.action, binding.args)
    }
}
