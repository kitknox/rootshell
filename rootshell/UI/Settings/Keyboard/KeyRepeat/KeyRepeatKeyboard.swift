//
//  KeyRepeatKeyboard.swift
//  rootshell
//
//  The keyboard drawn at the top of Settings → Key Repeat: where each key
//  sits, which finger a touch typist uses for it, and what it does to the
//  line on the drawn screen.
//

import Foundation

/// Fingers in keyboard order, left pinky to right pinky.
nonisolated enum KeyRepeatFinger: Int, CaseIterable, Sendable {
    case leftPinky, leftRing, leftMiddle, leftIndex, leftThumb
    case rightThumb, rightIndex, rightMiddle, rightRing, rightPinky

    var isLeft: Bool { rawValue <= KeyRepeatFinger.leftThumb.rawValue }
    var isThumb: Bool { self == .leftThumb || self == .rightThumb }
    /// 0 for the thumb, then index out to pinky.
    var slot: Int {
        switch self {
        case .leftThumb, .rightThumb: 0
        case .leftIndex, .rightIndex: 1
        case .leftMiddle, .rightMiddle: 2
        case .leftRing, .rightRing: 3
        case .leftPinky, .rightPinky: 4
        }
    }
}

nonisolated struct KeyRepeatKey: Equatable, Sendable {
    enum Role: Sendable { case alpha, modifier, accent, space }
    enum Action: Equatable, Sendable { case insert(String), backspace, left, right, enter, none }

    var legend: String
    /// USB HID keyboard usage, as hardware key presses report it.
    var usage: Int
    var row: Int
    /// Left edge and width in key units; the board is 16 units wide.
    var x: Double
    var width: Double
    var finger: KeyRepeatFinger
    var role: Role
    var action: Action

    var centerX: Double { x + width / 2 }
    /// Shift, Control and their kind never repeat.
    var repeats: Bool { !((224...231).contains(usage) || usage == 57 || usage < 2) }
}

/// A 65% board: five rows, arrows tucked into the corner.
nonisolated enum KeyRepeatKeyboard {
    static let columns = 16.0
    static let rows = 5

    static let keys: [KeyRepeatKey] = build()

    static func index(usage: Int) -> Int? { byUsage[usage] }
    static func index(legend: String) -> Int? { keys.firstIndex { $0.legend == legend } }

    private static let byUsage: [Int: Int] = {
        var table: [Int: Int] = [:]
        for (index, key) in keys.enumerated() { table[key.usage] = index }
        // Keys this board leaves out land on their neighbours.
        table[53] = table[41]   // grave on escape
        table[230] = table[231] // right option on right command
        table[228] = table[224] // right control on left control
        return table
    }()

    /// The home-row key a finger rests on.
    static func home(_ finger: KeyRepeatFinger) -> Int {
        let legend: String
        switch finger {
        case .leftPinky: legend = "A"
        case .leftRing: legend = "S"
        case .leftMiddle: legend = "D"
        case .leftIndex: legend = "F"
        case .rightIndex: legend = "J"
        case .rightMiddle: legend = "K"
        case .rightRing: legend = "L"
        case .rightPinky: legend = ";"
        case .leftThumb, .rightThumb: legend = "space"
        }
        return index(legend: legend) ?? 0
    }

    private static func build() -> [KeyRepeatKey] {
        typealias F = KeyRepeatFinger
        var keys: [KeyRepeatKey] = []
        func row(_ index: Int, _ entries: [(String, Int, Double, F, KeyRepeatKey.Role, KeyRepeatKey.Action)]) {
            var x = 0.0
            for entry in entries {
                keys.append(KeyRepeatKey(legend: entry.0, usage: entry.1, row: index, x: x, width: entry.2,
                                         finger: entry.3, role: entry.4, action: entry.5))
                x += entry.2
            }
        }
        func alpha(_ legend: String, _ usage: Int, _ finger: F) -> (String, Int, Double, F, KeyRepeatKey.Role, KeyRepeatKey.Action) {
            (legend, usage, 1, finger, .alpha, .insert(legend.lowercased()))
        }
        func mod(_ legend: String, _ usage: Int, _ width: Double, _ finger: F,
                 _ action: KeyRepeatKey.Action = .none) -> (String, Int, Double, F, KeyRepeatKey.Role, KeyRepeatKey.Action) {
            (legend, usage, width, finger, .modifier, action)
        }

        row(0, [
            ("esc", 41, 1, .leftPinky, .accent, .none),
            alpha("1", 30, .leftPinky), alpha("2", 31, .leftRing), alpha("3", 32, .leftMiddle), alpha("4", 33, .leftIndex),
            alpha("5", 34, .leftIndex), alpha("6", 35, .rightIndex), alpha("7", 36, .rightIndex), alpha("8", 37, .rightMiddle),
            alpha("9", 38, .rightRing), alpha("0", 39, .rightPinky), alpha("-", 45, .rightPinky), alpha("=", 46, .rightPinky),
            mod("⌫", 42, 2, .rightPinky, .backspace), mod("del", 76, 1, .rightPinky, .backspace),
        ])
        row(1, [
            mod("tab", 43, 1.5, .leftPinky),
            alpha("Q", 20, .leftPinky), alpha("W", 26, .leftRing), alpha("E", 8, .leftMiddle), alpha("R", 21, .leftIndex),
            alpha("T", 23, .leftIndex), alpha("Y", 28, .rightIndex), alpha("U", 24, .rightIndex), alpha("I", 12, .rightMiddle),
            alpha("O", 18, .rightRing), alpha("P", 19, .rightPinky), alpha("[", 47, .rightPinky), alpha("]", 48, .rightPinky),
            ("\\", 49, 1.5, .rightPinky, .alpha, .insert("\\")), mod("pgup", 75, 1, .rightPinky),
        ])
        row(2, [
            mod("caps", 57, 1.75, .leftPinky),
            alpha("A", 4, .leftPinky), alpha("S", 22, .leftRing), alpha("D", 7, .leftMiddle), alpha("F", 9, .leftIndex),
            alpha("G", 10, .leftIndex), alpha("H", 11, .rightIndex), alpha("J", 13, .rightIndex), alpha("K", 14, .rightMiddle),
            alpha("L", 15, .rightRing), alpha(";", 51, .rightPinky), alpha("'", 52, .rightPinky),
            ("⏎", 40, 2.25, .rightPinky, .accent, .enter), mod("pgdn", 78, 1, .rightPinky),
        ])
        row(3, [
            mod("⇧", 225, 2.25, .leftPinky),
            alpha("Z", 29, .leftPinky), alpha("X", 27, .leftRing), alpha("C", 6, .leftMiddle), alpha("V", 25, .leftIndex),
            alpha("B", 5, .leftIndex), alpha("N", 17, .rightIndex), alpha("M", 16, .rightIndex), alpha(",", 54, .rightMiddle),
            alpha(".", 55, .rightRing), alpha("/", 56, .rightPinky),
            mod("⇧", 229, 1.75, .rightPinky), mod("↑", 82, 1, .rightMiddle), mod("end", 77, 1, .rightPinky),
        ])
        row(4, [
            mod("⌃", 224, 1.25, .leftPinky), mod("⌥", 226, 1.25, .leftRing), mod("⌘", 227, 1.25, .leftThumb),
            ("space", 44, 6.25, .rightThumb, .space, .insert(" ")),
            mod("⌘", 231, 1, .rightThumb), mod("fn", 0, 1, .rightRing), mod("⌃", 1, 1, .rightPinky),
            mod("←", 80, 1, .rightIndex, .left), mod("↓", 81, 1, .rightMiddle), mod("→", 79, 1, .rightRing, .right),
        ])
        return keys
    }
}
