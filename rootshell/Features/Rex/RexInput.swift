//
//  RexInput.swift
//  rootshell
//
//  Typed input as a Rex server takes it. Keys travel as key events, which
//  the server runs in order and encodes against its own terminal state;
//  bytes the app made itself are turned back into key events where they
//  can be, because only those may be sent without waiting for an answer.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// One key event, named as the server names keys.
nonisolated struct RexKey: Encodable, Equatable, Sendable {
    var key: String
    var mods = ""
    var consumedMods = ""
    var text = ""
    var unshiftedCodepoint: UInt32 = 0
    var composing = false
    var action = "press"

    /// Text with no physical key behind it: a software keyboard, dictation.
    static func text(_ text: String) -> RexKey {
        RexKey(key: "unidentified", text: text)
    }

    static func named(_ key: String, mods: String = "") -> RexKey {
        RexKey(key: key, mods: mods)
    }
}

nonisolated struct RexKeyMods: Equatable, Sendable {
    var shift = false
    var ctrl = false
    var alt = false
    var command = false
    var capsLock = false
    var shiftRight = false
    var ctrlRight = false
    var altRight = false
    var commandRight = false

    /// Joined with `+` in the order the server reads them.
    var wire: String {
        var parts: [String] = []
        if shift { parts.append("shift") }
        if ctrl { parts.append("ctrl") }
        if alt { parts.append("alt") }
        if command { parts.append("super") }
        if capsLock { parts.append("caps_lock") }
        if shiftRight { parts.append("shift_side") }
        if ctrlRight { parts.append("ctrl_side") }
        if altRight { parts.append("alt_side") }
        if commandRight { parts.append("super_side") }
        return parts.joined(separator: "+")
    }
}

nonisolated enum RexKeyNames {
    /// The server's name for a key, by its USB HID keyboard usage.
    static func name(hidUsage: Int) -> String {
        switch hidUsage {
        case 0x04...0x1D:
            return "key_" + String(UnicodeScalar(UInt8(ascii: "a") + UInt8(hidUsage - 0x04)))
        case 0x1E...0x26:
            return "digit_\(hidUsage - 0x1D)"
        case 0x3A...0x45:
            return "f\(hidUsage - 0x39)"
        case 0x59...0x61:
            return "numpad_\(hidUsage - 0x58)"
        case 0x68...0x73:
            return "f\(hidUsage - 0x68 + 13)"
        default:
            return other[hidUsage] ?? "unidentified"
        }
    }

    private static let other: [Int: String] = [
        0x27: "digit_0", 0x28: "enter", 0x29: "escape", 0x2A: "backspace", 0x2B: "tab", 0x2C: "space",
        0x2D: "minus", 0x2E: "equal", 0x2F: "bracket_left", 0x30: "bracket_right", 0x31: "backslash",
        0x32: "backslash", 0x33: "semicolon", 0x34: "quote", 0x35: "backquote", 0x36: "comma",
        0x37: "period", 0x38: "slash", 0x39: "caps_lock", 0x46: "print_screen", 0x47: "scroll_lock",
        0x48: "pause", 0x49: "insert", 0x4A: "home", 0x4B: "page_up", 0x4C: "delete", 0x4D: "end",
        0x4E: "page_down", 0x4F: "arrow_right", 0x50: "arrow_left", 0x51: "arrow_down", 0x52: "arrow_up",
        0x53: "num_lock", 0x54: "numpad_divide", 0x55: "numpad_multiply", 0x56: "numpad_subtract",
        0x57: "numpad_add", 0x58: "numpad_enter", 0x62: "numpad_0", 0x63: "numpad_decimal",
        0x64: "intl_backslash", 0x65: "context_menu", 0x67: "numpad_equal", 0x87: "intl_ro",
        0x89: "intl_yen", 0xE0: "control_left", 0xE1: "shift_left", 0xE2: "alt_left", 0xE3: "meta_left",
        0xE4: "control_right", 0xE5: "shift_right", 0xE6: "alt_right", 0xE7: "meta_right",
    ]
}

nonisolated enum RexInputItem: Equatable, Sendable {
    case key(RexKey)
    /// The last key of a sequence bound to a function on the server, with
    /// the keys pressed before it.
    case sequenceKey(RexKey, prefix: [String])
    /// Bytes with no key event to stand for them.
    case write(Data)
    case paste(String)
}

nonisolated enum RexTypedInput {
    /// Bytes the app typed for the user, as key events where each piece is
    /// text or a key the server names. From the first piece that is neither,
    /// the rest goes as bytes, so no sequence is split between the two.
    static func items(for data: Data) -> [RexInputItem] {
        let bytes = [UInt8](data)
        var items: [RexInputItem] = []
        var text: [UInt8] = []
        func flushText(_ text: inout [UInt8], _ items: inout [RexInputItem]) -> Bool {
            guard !text.isEmpty else { return true }
            guard let string = String(bytes: text, encoding: .utf8) else { return false }
            items.append(.key(.text(string)))
            text.removeAll(keepingCapacity: true)
            return true
        }
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte >= 0x20, byte != 0x7F {
                text.append(byte)
                index += 1
                continue
            }
            let start = index - text.count
            guard flushText(&text, &items) else {
                items.append(.write(Data(bytes[start...])))
                return items
            }
            guard let (key, length) = controlKey(bytes, at: index) else {
                items.append(.write(Data(bytes[index...])))
                return items
            }
            items.append(.key(key))
            index += length
        }
        let start = bytes.count - text.count
        if !flushText(&text, &items) { items.append(.write(Data(bytes[start...]))) }
        return items
    }

    /// The key a control byte or a short escape sequence stands for.
    private static func controlKey(_ bytes: [UInt8], at index: Int) -> (RexKey, Int)? {
        switch bytes[index] {
        case 0x0D: return (.named("enter"), 1)
        case 0x09: return (.named("tab"), 1)
        case 0x7F: return (.named("backspace"), 1)
        case 0x1B: return escapeKey(bytes, at: index)
        case 0x01...0x1A:
            let letter = String(UnicodeScalar(UInt8(ascii: "a") + bytes[index] - 1))
            var key = RexKey.named("key_" + letter, mods: "ctrl")
            key.unshiftedCodepoint = UInt32(UInt8(ascii: "a") + bytes[index] - 1)
            return (key, 1)
        default:
            return nil
        }
    }

    private static func escapeKey(_ bytes: [UInt8], at index: Int) -> (RexKey, Int)? {
        let rest = bytes[(index + 1)...]
        guard let introducer = rest.first else { return (.named("escape"), 1) }
        guard introducer == 0x5B || introducer == 0x4F else { return nil }
        let tail = Array(rest.dropFirst().prefix(2))
        guard let final = tail.first else { return nil }
        switch final {
        case 0x41: return (.named("arrow_up"), 3)
        case 0x42: return (.named("arrow_down"), 3)
        case 0x43: return (.named("arrow_right"), 3)
        case 0x44: return (.named("arrow_left"), 3)
        case 0x48: return (.named("home"), 3)
        case 0x46: return (.named("end"), 3)
        case 0x5A where introducer == 0x5B: return (.named("tab", mods: "shift"), 3)
        case 0x33, 0x35, 0x36:
            guard introducer == 0x5B, tail.count == 2, tail[1] == 0x7E else { return nil }
            let name = final == 0x33 ? "delete" : final == 0x35 ? "page_up" : "page_down"
            return (.named(name), 4)
        default:
            return nil
        }
    }
}
