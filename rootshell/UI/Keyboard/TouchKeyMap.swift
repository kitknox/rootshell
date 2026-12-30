//
//  TouchKeyMap.swift
//  rootshell
//
//  What the terminal keyboard's keys do besides their own job: a flick up,
//  a flick with Shift, the choices a hold offers, and a swipe with two
//  fingers. Each can be a character or any key the toolbars use, custom keys
//  included.
//

import Foundation

/// One thing a key can type on a flick or a hold.
nonisolated enum TouchKeyOutput: Codable, Hashable, Sendable {
    /// Turned off, where a missing entry would mean the default.
    case none
    case text(String)
    case slot(KeySlot)

    var slot: KeySlot? {
        if case .slot(let slot) = self { return slot }
        return nil
    }
}

/// What a two-finger swipe across the keys does.
nonisolated enum TwoFingerAction: Codable, Hashable, Sendable {
    /// Moves the cursor for as long as the fingers do.
    case arrows
    /// Once per swipe.
    case key(TouchKeyOutput)
    case preset(SwipeGesturePreset)
}

/// The user's changes to the keys. Anything not here is the default.
nonisolated struct TouchKeyMap: Codable, Equatable, Sendable {
    typealias Layout = TerminalTouchKeyboardModel.Layout
    typealias Place = TerminalTouchKeyboardModel.KeyPlace
    typealias TwoFingerDirection = TerminalTouchKeyboardModel.TwoFingerSwipe.Direction

    struct Flick: Codable, Hashable, Sendable {
        var plain: TouchKeyOutput?
        var shifted: TouchKeyOutput?
        var isEmpty: Bool { plain == nil && shifted == nil }
    }

    /// By `KeyPlace.id`, so a symbol keeps its place when the layout changes.
    private(set) var flicks: [String: Flick] = [:]
    /// By layout and character, since accents belong to a language, or by
    /// `KeyPlace.id` for a key that types none.
    private(set) var holds: [String: [TouchKeyOutput]] = [:]

    /// By direction. One that is not here sends arrow keys.
    private(set) var twoFingerSwipes: [String: TwoFingerAction] = [:]

    var isEmpty: Bool { flicks.isEmpty && holds.isEmpty && twoFingerSwipes.isEmpty }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        flicks = try container.decode([String: Flick].self, forKey: .flicks)
        holds = try container.decode([String: [TouchKeyOutput]].self, forKey: .holds)
        // Newer than the rest, and an action only a newer build knows must not lose it.
        twoFingerSwipes = (try? container.decodeIfPresent([String: TwoFingerAction].self, forKey: .twoFingerSwipes)) ?? [:]
    }

    // MARK: Two-finger swipes

    func twoFingerAction(_ direction: TwoFingerDirection) -> TwoFingerAction {
        twoFingerSwipes[direction.rawValue] ?? .arrows
    }

    mutating func setTwoFingerAction(_ action: TwoFingerAction, for direction: TwoFingerDirection) {
        twoFingerSwipes[direction.rawValue] = action == .arrows ? nil : action
    }

    // MARK: Flicks

    static func defaultFlick(at place: Place) -> TouchKeyOutput {
        place.defaultCharacter.map { .text($0) } ?? .none
    }

    /// Shift takes a symbol to its US pair. Anything else stays itself, so
    /// Shift and a flick on Tab is Shift-Tab.
    static func defaultShifted(for plain: TouchKeyOutput) -> TouchKeyOutput {
        guard case .text(let text) = plain else { return plain }
        return .text(TerminalTouchKeyboardModel.usShifted(text) ?? text.uppercasedCharacter)
    }

    func flick(at place: Place, shifted: Bool) -> TouchKeyOutput {
        let flick = flicks[place.id]
        let plain = flick?.plain ?? Self.defaultFlick(at: place)
        return shifted ? flick?.shifted ?? Self.defaultShifted(for: plain) : plain
    }

    func isFlickCustomized(at place: Place) -> Bool { flicks[place.id] != nil }

    /// nil, or what would be typed anyway, goes back to the default.
    mutating func setFlick(_ output: TouchKeyOutput?, shifted: Bool, at place: Place) {
        var flick = flicks[place.id] ?? Flick()
        if shifted {
            flick.shifted = output == Self.defaultShifted(for: self.flick(at: place, shifted: false)) ? nil : output
        } else {
            flick.plain = output == Self.defaultFlick(at: place) ? nil : output
        }
        flicks[place.id] = flick.isEmpty ? nil : flick
    }

    // MARK: Holds

    /// `text` is what the key types, nil for one like Return.
    private static func holdKey(_ place: Place, _ text: String?, _ layout: Layout) -> String {
        text.map { "\(layout.rawValue) \($0)" } ?? place.id
    }

    static func defaultHold(for text: String?, layout: Layout) -> [TouchKeyOutput] {
        guard let text else { return [] }
        return (layout.variants(for: text, shifted: false) ?? [text]).map { .text($0) }
    }

    /// The hold list the user made for a key; nil keeps the layout's own.
    func customHold(at place: Place, text: String?, layout: Layout) -> [TouchKeyOutput]? {
        holds[Self.holdKey(place, text, layout)]
    }

    mutating func setHold(_ outputs: [TouchKeyOutput]?, at place: Place, text: String?, layout: Layout) {
        holds[Self.holdKey(place, text, layout)] = outputs == Self.defaultHold(for: text, layout: layout) ? nil : outputs
    }

    // MARK: Changes

    mutating func reset(_ place: Place, text: String?, layout: Layout) {
        holds[Self.holdKey(place, text, layout)] = nil
        flicks[place.id] = nil
    }

    func isCustomized(_ place: Place, text: String?, layout: Layout) -> Bool {
        customHold(at: place, text: text, layout: layout) != nil || isFlickCustomized(at: place)
    }

    /// Drops every use of keys that are gone. What is left and says no more than
    /// the default goes too, so the key is no longer customized.
    mutating func removeSlots(where isGone: (KeySlot) -> Bool) {
        func gone(_ output: TouchKeyOutput?) -> Bool { output?.slot.map(isGone) == true }
        for (id, flick) in flicks where gone(flick.plain) || gone(flick.shifted) {
            var flick = flick
            if gone(flick.plain) { flick.plain = nil }
            if gone(flick.shifted) { flick.shifted = nil }
            let plain = flick.plain ?? Self.defaultFlick(id: id)
            if flick.shifted == Self.defaultShifted(for: plain) { flick.shifted = nil }
            flicks[id] = flick.isEmpty ? nil : flick
        }
        for (key, list) in holds where list.contains(where: gone) {
            let kept = list.filter { !gone($0) }
            holds[key] = kept == Self.defaultHold(key: key) ? nil : kept
        }
        twoFingerSwipes = twoFingerSwipes.filter { _, action in
            if case .key(let output) = action { return !gone(output) }
            return true
        }
    }

    /// The defaults by their stored names.
    private static func defaultFlick(id: String) -> TouchKeyOutput {
        TerminalTouchKeyboardModel.LetterPosition(id: id).map { defaultFlick(at: .letter($0)) } ?? .none
    }
    private static func defaultHold(key: String) -> [TouchKeyOutput]? {
        let parts = key.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        // A layout a newer build knows: its list stays as it is.
        return Layout(rawValue: parts[0]).map { defaultHold(for: parts[1], layout: $0) }
    }
}

private nonisolated extension String {
    /// Uppercased only where that keeps it one character.
    var uppercasedCharacter: String {
        let upper = uppercased()
        return upper.count == count ? upper : self
    }
}

nonisolated extension KeyID {
    /// Whether a typing key can hold this key. The joystick needs a key of its
    /// own to drag, and Writing Assistance is a menu.
    var fitsTouchKey: Bool { self != .arrowDrawerToggle && self != .writingAssistance }
}
