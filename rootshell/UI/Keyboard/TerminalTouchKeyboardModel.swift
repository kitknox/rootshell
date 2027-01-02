import Foundation
import CoreGraphics

/// Shared drawer gesture geometry for both keyboard implementations.
nonisolated struct KeyboardToolbarDrawerDrag {
    let initialCount: Int
    let origin: CGPoint
    let buttonFrame: CGRect
    let rowHeight: CGFloat
    private(set) var isDragging = false
    private(set) var isQuickSelection = false

    mutating func update(at location: CGPoint) -> Int? {
        if abs(location.x - origin.x) >= buttonFrame.width { isQuickSelection = true }
        guard isDragging || isQuickSelection || location.y < buttonFrame.minY
            || location.y > buttonFrame.maxY else { return nil }
        isDragging = true
        let height = max(rowHeight, 1)
        if location.y < buttonFrame.minY {
            return initialCount + Int(ceil((buttonFrame.minY - location.y) / height))
        }
        if location.y > buttonFrame.maxY {
            return max(0, initialCount - Int(ceil((location.y - buttonFrame.maxY) / height)))
        }
        return initialCount
    }
}

/// One partition for the system toolbar and the touch keyboard. Runtime buttons
/// reserve main-row slots without changing the user's saved configuration.
nonisolated enum KeyboardToolbarOverflow {
    /// The main row's capacity under a minimum key width. `usual` is what
    /// fits at the toolbar's own key width and `widened` at the minimum. The
    /// minimum gives way to the pinned keys: they, the drawer toggle and one
    /// key between them keep their room whenever the row has it.
    static func capacity(usual: Int, widened: Int, pinned: Int, reservedSlots: Int = 0,
                         drawerToggle: Bool, scrolls: Bool = false) -> Int {
        let needed = pinned + max(0, reservedSlots) + (drawerToggle ? 1 : 0)
            + (scrolls ? scrollingMiddleSlots : 1)
        return max(1, min(usual, max(widened, needed)))
    }

    /// The fewest keys a scrolling middle shows. With two on screen there is
    /// always one a drag can start on, whatever the other does with drags.
    static let scrollingMiddleSlots = 2

    /// Keys `keyWidth` wide, `spacing` apart, that a row `width` wide holds.
    static func keysFitting(width: CGFloat, keyWidth: CGFloat, spacing: CGFloat) -> Int {
        let step = keyWidth + spacing
        guard step > 0 else { return 0 }
        return max(1, Int((width + spacing) / step))
    }

    /// The narrowest row that draws `keys` keys at `keyWidth` and that
    /// `keysFitting` counts in full at `countedKeyWidth`.
    static func fittedWidth(keys: Int, keyWidth: CGFloat, countedKeyWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        guard keys > 0 else { return 0 }
        let count = CGFloat(keys)
        let drawn = count * keyWidth + (count - 1) * spacing
        let counted = count * (countedKeyWidth + spacing) - spacing
        // A hair over, so the count's floor never lands just short of the last key.
        return max(drawn, counted) + 0.5
    }

    /// `leading` and `trailing` are pinned: they take their slots first and
    /// `main` fills what is left. Pinned keys give way only once `main` is
    /// empty, from the end nearest the middle.
    static func layout<Slot: Equatable>(leading: [Slot] = [], main: [Slot], trailing: [Slot] = [],
                                       drawers: [[Slot]], capacity: Int,
                                       reservedSlots: Int = 0, drawerToggle: Slot,
                                       keepsDrawerToggleVisible: Bool) -> (main: [Slot], drawers: [[Slot]]) {
        let available = max(1, capacity - max(0, reservedSlots))
        var lead = Array(leading.prefix(available))
        var trail = Array(trailing.suffix(available - lead.count))
        var leadOverflow = Array(leading.dropFirst(lead.count))
        var trailOverflow = Array(trailing.dropLast(trail.count))
        let room = available - lead.count - trail.count
        var visible = Array(main.prefix(room))
        var overflow = Array(main.dropFirst(room))
        var rows = drawers.isEmpty ? [[]] : drawers
        let hasContent = (leadOverflow + overflow + trailOverflow + rows.flatMap { $0 }).contains { $0 != drawerToggle }
        if hasContent, keepsDrawerToggleVisible, !(lead + visible + trail).contains(drawerToggle) {
            if lead.count + visible.count + trail.count == available {
                if !visible.isEmpty {
                    overflow.insert(visible.removeLast(), at: 0)
                } else if !trail.isEmpty {
                    trailOverflow.append(trail.removeFirst())
                } else if !lead.isEmpty {
                    leadOverflow.insert(lead.removeLast(), at: 0)
                }
            }
            visible.append(drawerToggle)
        }
        rows[0] = leadOverflow + overflow + trailOverflow + rows[0]
        rows = rows.map { $0.filter { $0 != drawerToggle } }
        return (lead + visible + trail, rows)
    }

    /// A main row that scrolls: every key stays on the row, with `leading` and
    /// `trailing` held still and the middle scrolling between them. The drawer
    /// toggle never scrolls, so it stays reachable. nil when the row fits, or
    /// when the pinned keys leave too little to scroll in; `layout` handles
    /// those, and its overflow keeps every key reachable in the drawer.
    static func scrollingLayout<Slot: Equatable>(
        leading: [Slot] = [], main: [Slot], trailing: [Slot] = [], drawers: [[Slot]], capacity: Int,
        reservedSlots: Int = 0, drawerToggle: Slot, keepsDrawerToggleVisible: Bool
    ) -> (leading: [Slot], middle: [Slot], trailing: [Slot], drawers: [[Slot]])? {
        let available = max(1, capacity - max(0, reservedSlots))
        guard leading.count + main.count + trailing.count > available else { return nil }
        let rows = (drawers.isEmpty ? [[]] : drawers).map { $0.filter { $0 != drawerToggle } }
        var middle = main
        var trailing = trailing
        if !leading.contains(drawerToggle), !trailing.contains(drawerToggle) {
            let wasPlaced = middle.contains(drawerToggle)
            middle.removeAll { $0 == drawerToggle }
            if wasPlaced || (keepsDrawerToggleVisible && rows.contains { !$0.isEmpty }) {
                trailing.append(drawerToggle)
            }
        }
        let middleSlots = available - leading.count - trailing.count
        guard !middle.isEmpty, middleSlots >= min(scrollingMiddleSlots, middle.count) else { return nil }
        return (leading, middle, trailing, rows)
    }
}

/// A toolbar row inside a remote screen's bar, with the bar's own buttons over
/// its trailing end. Floating, the bar fits its keys; docked, or floating with
/// too little room, keys and buttons share the width there is.
nonisolated struct ToolbarHostBarGeometry: Equatable {
    /// Keys the row draws.
    var keyCount = 0
    var edgePadding: CGFloat = 0
    /// The row's width, edge padding in and the bar's buttons out, that keeps every key on it.
    var fittedRowWidth: CGFloat = 0
    /// A button's width while the bar fits its keys.
    var slotWidth: CGFloat = 46
    /// The narrowest a shared slot gets.
    var minimumSlotWidth: CGFloat = 30

    func slotWidth(availableWidth: CGFloat, buttons: Int, docked: Bool) -> CGFloat {
        if !docked, fittedWidth(buttons: buttons) <= availableWidth { return slotWidth }
        let slots = CGFloat(max(1, keyCount + buttons))
        let shared = max(minimumSlotWidth, (availableWidth - edgePadding * 2) / slots)
        return docked ? shared : min(slotWidth, shared)
    }

    func barWidth(availableWidth: CGFloat, buttons: Int, docked: Bool) -> CGFloat {
        docked ? availableWidth : min(availableWidth, fittedWidth(buttons: buttons))
    }

    private func fittedWidth(buttons: Int) -> CGFloat {
        fittedRowWidth + slotWidth * CGFloat(buttons)
    }
}

/// Platform-independent behavior shared by the touch surface and its tests.
nonisolated enum TerminalTouchKeyboardModel {
    /// Stable persisted identifiers; rendering implementations live in the style files.
    enum Style: String, CaseIterable, Sendable {
        case flat, sculpted, mechanical, steampunk, phosphor
        case beigeBox = "beige-box"
        case neonGrid = "neon-grid"
        case circuitBoard = "circuit-board"

        var displayName: String {
            switch self {
            case .flat: String(localized: "Flat")
            case .sculpted: String(localized: "Sculpted")
            case .mechanical: String(localized: "Mechanical")
            case .steampunk: String(localized: "Steampunk")
            case .phosphor: String(localized: "Phosphor")
            case .beigeBox: String(localized: "Beige Box")
            case .neonGrid: String(localized: "Neon Grid")
            case .circuitBoard: String(localized: "Circuit Board")
            }
        }

        /// Keys that move like real ones stay down for exactly as long as a finger is on them.
        var keysFollowFingers: Bool { self == .mechanical || self == .beigeBox }
    }

    enum PhosphorColor: String, CaseIterable, Sendable {
        case green, amber, white, theme

        var displayName: String {
            switch self {
            case .green: String(localized: "Green")
            case .amber: String(localized: "Amber")
            case .white: String(localized: "White")
            case .theme: String(localized: "Terminal Theme")
            }
        }
    }

    enum BackgroundEffectPlacement: String, CaseIterable, Sendable {
        case off
        case toolbar
        case entireKeyboard = "entire-keyboard"

        var displayName: String {
            switch self {
            case .off: String(localized: "Off")
            case .toolbar: String(localized: "Toolbar Only")
            case .entireKeyboard: String(localized: "Entire Keyboard")
            }
        }
    }

    /// Docked keyboard height, tallest first. Every size but `extraLarge` extends
    /// into the bottom safe area. Raw values are the persisted pre-rename names.
    enum Height: String, CaseIterable, Sendable {
        case extraLarge = "full"
        case large = "compact"
        case medium = "shorter"
        case small = "shortest"
        case extraSmall

        var displayName: String {
            switch self {
            case .extraLarge: String(localized: "Extra Large", comment: "Terminal keyboard height")
            case .large: String(localized: "Large", comment: "Terminal keyboard height")
            case .medium: String(localized: "Medium", comment: "Terminal keyboard height")
            case .small: String(localized: "Small", comment: "Terminal keyboard height")
            case .extraSmall: String(localized: "Extra Small", comment: "Terminal keyboard height")
            }
        }

        var usesBottomSafeArea: Bool { self != .extraLarge }

        /// The front display keeps its own height once set; until then it follows the inner one.
        static func resolved(inner: Self, front: Self?, isFrontDisplay: Bool) -> Self {
            isFrontDisplay ? front ?? inner : inner
        }

        /// Positive steps shrink the keyboard. Clamps at both ends.
        func stepped(by offset: Int) -> Self {
            let all = Self.allCases
            let index = min(max(all.firstIndex(of: self)! + offset, 0), all.count - 1)
            return all[index]
        }

        func rowHeight(verticallyCompact: Bool, pad: Bool) -> CGFloat {
            switch self {
            case .extraLarge, .large: verticallyCompact ? 40 : (pad ? 60 : 54)
            case .medium: verticallyCompact ? 36 : (pad ? 52 : 47)
            case .small: verticallyCompact ? 32 : (pad ? 46 : 41)
            case .extraSmall: verticallyCompact ? 29 : (pad ? 40 : 36)
            }
        }

        /// Main toolbar row, before any drawer rows.
        var toolbarRowHeight: CGFloat {
            switch self {
            case .extraLarge, .large: 48
            case .medium: 42
            case .small: 38
            case .extraSmall: 34
            }
        }

        var toolbarDrawerRowHeight: CGFloat {
            switch self {
            case .extraLarge, .large: 44
            case .medium: 40
            case .small: 36
            case .extraSmall: 33
            }
        }
    }

    /// Width of the typing rows on iPhone Duo's front display, in portrait.
    enum FrontWidth: String, CaseIterable, Sendable {
        case full, narrow

        var displayName: String {
            switch self {
            case .full: String(localized: "Full Width", comment: "Terminal keyboard width")
            case .narrow: String(localized: "Narrow", comment: "Terminal keyboard width")
            }
        }

        /// Space left on each side of the typing rows. Narrow puts the letters
        /// where the system keyboard has them: 43.5pt apart on the 466pt display.
        var margin: CGFloat { self == .narrow ? 13.5 : 0 }
    }

    enum FloatingGlassStyle: String, CaseIterable, Sendable {
        case regular, clear, solid

        var displayName: String {
            switch self {
            case .regular: String(localized: "Regular")
            case .clear: String(localized: "Clear")
            case .solid: String(localized: "Solid")
            }
        }
    }

    /// Config files can supply values outside the slider's range.
    static func floatingGlassTintOpacity(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0.25
    }

    /// How hard a key press taps back, on every keyboard style.
    enum HapticStrength: String, CaseIterable, Sendable {
        case subtle, light, medium, strong

        var displayName: String {
            switch self {
            case .subtle: String(localized: "Subtle", comment: "Terminal keyboard haptic strength")
            case .light: String(localized: "Light", comment: "Terminal keyboard haptic strength")
            case .medium: String(localized: "Medium", comment: "Terminal keyboard haptic strength")
            case .strong: String(localized: "Strong", comment: "Terminal keyboard haptic strength")
            }
        }
    }

    static let neonBrightnessRange = 0.2...1.0
    static func neonBrightness(_ value: Double) -> Double {
        value.isFinite ? min(neonBrightnessRange.upperBound, max(neonBrightnessRange.lowerBound, value)) : 1
    }

    enum Modifier: Int, CaseIterable, Sendable {
        // Matches KeyModifiers without importing UIKit into the model.
        case control = 1, alt = 2, command = 4, shift = 8
    }

    struct Modifiers: Sendable {
        private(set) var oneShot: Set<Modifier> = []
        private(set) var locked: Set<Modifier> = []
        private var held: Set<Modifier> = []
        private var used: Set<Modifier> = []
        private var lastTap: [Modifier: TimeInterval] = [:]

        var rawValue: Int { oneShot.union(locked).union(held).reduce(0) { $0 | $1.rawValue } }
        func isActive(_ modifier: Modifier) -> Bool { rawValue & modifier.rawValue != 0 }
        /// Whether a held modifier has gone into a chord.
        func isChorded(_ modifier: Modifier) -> Bool { used.contains(modifier) }
        /// A finger is down on a modifier.
        var isHolding: Bool { !held.isEmpty }

        mutating func begin(_ modifier: Modifier) {
            held.insert(modifier)
            used.remove(modifier)
        }

        mutating func end(_ modifier: Modifier, at time: TimeInterval, cancelled: Bool = false) {
            held.remove(modifier)
            defer { used.remove(modifier) }
            guard !cancelled, !used.contains(modifier) else { return }
            if locked.remove(modifier) != nil {
                lastTap[modifier] = nil
            } else if oneShot.contains(modifier), time - (lastTap[modifier] ?? -.infinity) < 0.5 {
                oneShot.remove(modifier)
                locked.insert(modifier)
                lastTap[modifier] = nil
            } else if oneShot.remove(modifier) == nil {
                oneShot.insert(modifier)
                lastTap[modifier] = time
            } else {
                lastTap[modifier] = nil
            }
        }

        /// Toolbar modifier swipes lock once the finger rests this long on the last key.
        static let sweepHold: TimeInterval = 0.2

        /// Settles one touch that swept `modifiers` in order. Released quickly they
        /// latch as one-shot, held they lock; either clears if the first was already on.
        mutating func endSweep(_ modifiers: [Modifier], at time: TimeInterval, holding: Bool, cancelled: Bool = false) {
            if modifiers.count == 1, !holding { return end(modifiers[0], at: time, cancelled: cancelled) }
            held.subtract(modifiers)
            defer { used.subtract(modifiers) }
            guard !cancelled, let first = modifiers.first, used.isDisjoint(with: modifiers) else { return }
            let clears = holding ? locked.contains(first) : oneShot.union(locked).contains(first)
            for modifier in modifiers {
                oneShot.remove(modifier)
                locked.remove(modifier)
                lastTap[modifier] = nil
                guard !clears else { continue }
                if holding { locked.insert(modifier) } else { oneShot.insert(modifier) }
            }
        }

        /// The modifier a held sweep presses twice on its own: one already locked, held alone.
        func heldSweepDoublePress(_ modifiers: [Modifier], holding: Bool) -> Modifier? {
            guard holding, modifiers.count == 1, let first = modifiers.first,
                  used.isDisjoint(with: modifiers), locked.contains(first) else { return nil }
            return first
        }

        /// Whether a held sweep would lock, or nil once a key press made it a chord.
        func heldSweepLocks(_ modifiers: [Modifier]) -> Bool? {
            guard let first = modifiers.first, used.isDisjoint(with: modifiers) else { return nil }
            return !locked.contains(first)
        }

        mutating func consume(_ rawValue: Int? = nil) {
            let consumed = rawValue.map { value in Set(Modifier.allCases.filter { value & $0.rawValue != 0 }) }
                ?? oneShot.union(held)
            used.formUnion(held.intersection(consumed))
            oneShot.subtract(consumed)
            for modifier in consumed { lastTap[modifier] = nil }
        }

        mutating func cancelHeld() { held.removeAll(); used.removeAll() }
        mutating func reset() { self = Self() }

        /// A page change rebuilds the typing rows and leaves the toolbar as it
        /// is. The touches on its modifiers stay down, `fixed` on its caps and
        /// `scrolling` in its scrolling row, each with whether a key has made
        /// it a chord. Every other hold ends unlatched: Shift on the typing
        /// rows, whose key goes. Returns whether that ended the last hold.
        mutating func keepToolbarHolds<Fixed: Equatable, Scrolling: Equatable>(
            fixed: [ModifierSweep<Fixed>], scrolling: [ModifierSweep<Scrolling>]
        ) -> Bool {
            let wasHolding = isHolding
            let kept = Set(fixed.flatMap(\.modifiers) + scrolling.flatMap(\.modifiers))
            held.formIntersection(kept)
            used.formIntersection(kept)
            return wasHolding && !isHolding
        }
    }

    /// One touch swiping across toolbar modifiers; `Key` identifies a keycap.
    struct ModifierSweep<Key: Equatable> {
        private(set) var keys: [Key]
        private(set) var modifiers: [Modifier]
        private var hovered: Key?
        private var entered: TimeInterval
        /// Set once the finger rests past `sweepHold`; keys joined later lock too.
        private(set) var held = false

        init(_ key: Key, modifier: Modifier, at time: TimeInterval) {
            keys = [key]; modifiers = [modifier]; hovered = key; entered = time
        }

        /// Moves onto `key`, or off every modifier with nil. Entering any key,
        /// even one crossed before, restarts the hold; returns whether it did.
        mutating func hover(_ key: Key?, modifier: Modifier?, at time: TimeInterval) -> Bool {
            defer { hovered = key }
            guard let key, let modifier, key != hovered else { return false }
            if !keys.contains(key) { keys.append(key); modifiers.append(modifier) }
            entered = time
            return true
        }

        /// Only time resting on a modifier counts; off every key the hold waits.
        func holding(at time: TimeInterval) -> Bool {
            held || (hovered != nil && time - entered >= Modifiers.sweepHold)
        }

        /// Records the hold when due; returns whether this call did.
        mutating func commitHold(at time: TimeInterval) -> Bool {
            guard !held, holding(at: time) else { return false }
            held = true
            return true
        }
    }

    /// One store per window. Reference values let placement and keyboard-choice
    /// changes stay current without copying input-host state between terminals.
    struct StateStore<State> {
        private var shared: State?
        private var tabs: [UUID: State] = [:]
        private var lastState: State?
        private var perTab = false

        mutating func activate(tabID: UUID?, perTab: Bool, make: () -> State,
                               copyChoices: (State, State) -> Void) -> State {
            let selected = state(tabID: tabID, perTab: perTab, make: make)
            // A settings sheet may resign the terminal before changing scope.
            // Seed the new scope from the last displayed state on next focus.
            if self.perTab != perTab, let lastState { copyChoices(lastState, selected) }
            self.perTab = perTab
            lastState = selected
            return selected
        }

        mutating func state(tabID: UUID?, perTab: Bool, make: () -> State) -> State {
            guard perTab, let tabID else {
                if let shared { return shared }
                let state = make()
                shared = state
                return state
            }
            if let state = tabs[tabID] { return state }
            let state = make()
            tabs[tabID] = state
            return state
        }
    }

    /// Durable presentation choices. Touches, repeats, suggestions and prediction
    /// context belong to the input host and must never travel to another terminal.
    struct PresentationState {
        var modifiers = Modifiers()
        var page = Page.letters
        /// The layout the layout key chose here; nil shows the default one.
        /// Settings holds the default and the enabled layouts, never this.
        var layout: Layout?
        var preset = Preset.shell
        var toolPage = ToolPage.typing
        var toolbarDrawer = ToolbarDrawerState.closed
        var drawerOffset = CGPoint.zero
        var toolbarOffsets: [Int: CGPoint] = [:]

        func suspendingInput() -> Self {
            var result = self
            result.modifiers.cancelHeld()
            return result
        }
    }

    enum Page: CaseIterable { case letters, numbers, symbols }

    /// A letter key by its place, so a second character stays put across layouts.
    struct LetterPosition: Hashable, Sendable {
        let row: Int, column: Int
        /// The persisted name.
        var id: String { "\(row)-\(column)" }

        init(row: Int, column: Int) { self.row = row; self.column = column }
        init?(id: String) {
            let parts = id.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            self.init(row: parts[0], column: parts[1])
        }

        /// The digits, every US punctuation key, and the shifted symbols commands
        /// use most. With Shift these reach all of printable ASCII.
        private static let defaults = ["1234567890", "~/-_=|:;'", "`\\@,.[]"].map(Array.init)

        /// Nil past the US columns, where national layouts add letters.
        var defaultCharacter: String? {
            guard Self.defaults.indices.contains(row), Self.defaults[row].indices.contains(column) else { return nil }
            return String(Self.defaults[row][column])
        }
    }

    /// A typing key by what stays the same about it, to hold what the user put on it.
    enum KeyPlace: Hashable, Sendable {
        case letter(LetterPosition)
        /// A key on the number or symbol page, which keeps its character on both.
        case character(String)
        case shift, delete, space, `return`
        /// 123, #+= or ABC, whichever the page shows.
        case page
        /// The key for Apple's keyboard, and the one for the next layout.
        case keyboard, globe

        static let actions: [KeyPlace] = [.shift, .delete, .space, .return, .page, .keyboard, .globe]

        /// Nil for a key no typing row has.
        init?(_ key: Key, page: Page, layout: Layout) {
            switch key.action {
            case .text(" "): self = .space
            case .text(let text) where page == .letters:
                guard let position = layout.position(of: text) else { return nil }
                self = .letter(position)
            case .text(let text): self = .character(text)
            case .modifier(.shift): self = .shift
            case .key("\u{7f}"): self = .delete
            case .key("\r"): self = .return
            case .page: self = .page
            case .switchKeyboard: self = .keyboard
            case .nextLayout: self = .globe
            default: return nil
            }
        }

        /// The persisted name.
        var id: String {
            switch self {
            case .letter(let position): position.id
            case .character(let text): "character \(text)"
            case .shift: "shift"
            case .delete: "delete"
            case .space: "space"
            case .return: "return"
            case .page: "page"
            case .keyboard: "keyboard"
            case .globe: "globe"
            }
        }

        /// Only letters start out with a second character.
        var defaultCharacter: String? {
            if case .letter(let position) = self { return position.defaultCharacter }
            return nil
        }

        /// A hold on Shift chords, on Delete repeats, on Space moves the cursor,
        /// and on the last two opens a menu.
        var takesHold: Bool {
            switch self {
            case .shift, .delete, .space, .keyboard, .globe: false
            default: true
            }
        }
    }

    /// What Shift makes of a symbol on a US keyboard; nil where it has no pair.
    static func usShifted(_ text: String) -> String? {
        guard text.count == 1, let character = text.first else { return nil }
        return usShiftPairs[character].map { String($0) }
    }
    private static let usShiftPairs = Dictionary(uniqueKeysWithValues:
        zip("1234567890-=[]\\;',./`", "!@#$%^&*()_+{}|:\"<>?~"))

    /// Which letter keys show their second character in the corner.
    enum CornerLabels: String, CaseIterable, Sendable {
        case all, numbers, off

        var displayName: String {
            switch self {
            case .all: String(localized: "All", comment: "Terminal keyboard corner labels")
            case .numbers: String(localized: "Numbers Only", comment: "Terminal keyboard corner labels")
            case .off: String(localized: "Off", comment: "Terminal keyboard corner labels")
            }
        }
    }
    enum Action: Hashable {
        case text(String), key(String), modifier(Modifier)
        case page, switchKeyboard, nextLayout, drawer, dismiss, joystick, compose, paste, tabs
        case toolbar(String), custom(UUID)
    }

    struct Key: Hashable {
        let title: String
        let action: Action
        var symbol: String? = nil
        var weight: Double = 1
        var accessibility: String? = nil
        /// A toolbar key's glyph color, as hex. Part of the key, so a new
        /// color rebuilds the caps like any other toolbar change.
        var glyphColor: String? = nil

        var isText: Bool { if case .text = action { return true }; return false }
        /// The title where there is room for a character or two.
        var shortTitle: String { String(title.prefix(2)) }
        var returnsToLetters: Bool {
            switch action {
            case .text(" "), .text("'"), .key("\r"): true
            default: false
            }
        }
        var letter: String? {
            guard case .text(let text) = action, text.count == 1, text.first?.isLetter == true else { return nil }
            return text.lowercased()
        }
        /// F and J carry the homing ridges, or the letters a layout puts in their place.
        var isHomeKey: Bool {
            guard case .text(let text) = action else { return false }
            let key = PositionalKeyMap.latinKey(for: text) ?? text
            return key == "f" || key == "j"
        }
    }

    struct HitTarget {
        let key: Key
        let frame: CGRect
    }

    struct TypingGeometry {
        let targets: [HitTarget]
        let bounds: CGRect
        /// An ordinary one-unit key (LatinIME's "most common key"), so size-relative
        /// rules don't loosen on wide keys like Space.
        let typicalKeySize: CGSize

        init(targets: [HitTarget], bounds: CGRect) {
            self.targets = targets
            self.bounds = bounds
            let sizes = targets.filter { $0.key.isText && $0.key.weight == 1 }.map(\.frame.size)
            func median(_ values: [CGFloat]) -> CGFloat { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
            typicalKeySize = CGSize(width: median(sizes.map(\.width)), height: median(sizes.map(\.height)))
        }

        private func distance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
            hypot(max(rect.minX - point.x, 0, point.x - rect.maxX),
                  max(rect.minY - point.y, 0, point.y - rect.maxY))
        }

        func hit(at point: CGPoint) -> Int? {
            guard point.x.isFinite, point.y.isFinite, bounds.contains(point) else { return nil }
            if let contained = targets.firstIndex(where: { $0.frame.contains(point) }) { return contained }
            // Recover unclaimed margins without enlarging action keys.
            return targets.indices.filter { targets[$0].key.isText && distance(point, to: targets[$0].frame) <= 17 }
                .min { distance(point, to: targets[$0].frame) < distance(point, to: targets[$1].frame) }
        }

        /// Fast drift onto another key is two merged taps; drift within one
        /// wide key such as Space is still a single press.
        func splitsMergedDrift(from origin: CGPoint, to point: CGPoint, elapsed: TimeInterval, selected: Int?) -> Bool {
            guard let destination = hit(at: point), destination != selected else { return false }
            return TerminalTouchKeyboardModel.isMergedDrift(from: origin, to: point, elapsed: elapsed, keySize: typicalKeySize)
        }

        func textHit(at point: CGPoint) -> Int? {
            guard let index = hit(at: point), targets[index].key.isText else { return nil }
            return index
        }

        func predictedHit(at point: CGPoint, prior: LetterPrior?) -> Int? {
            guard let geometric = hit(at: point), let prior, !prior.isEmpty,
                  let letter = targets[geometric].key.letter else { return hit(at: point) }
            let base = targets[geometric].frame
            guard base.contains(point) else { return geometric }
            // Anchored core: the prior never overrides a tap in the middle half of a key.
            guard !base.insetBy(dx: base.width * 0.25, dy: base.height * 0.25).contains(point) else { return geometric }
            let boundaryDistance = min(point.x - base.minX, base.maxX - point.x,
                                       point.y - base.minY, base.maxY - point.y)
            func spatial(_ rect: CGRect) -> Double {
                // Gaussian finger spread of about a third of a key, so a weak
                // prior only wins near the edge and a strong one reaches further.
                let x = (point.x - rect.midX) / max(1, rect.width * 0.35)
                let y = (point.y - rect.midY) / max(1, rect.height * 0.35)
                return Double(-0.5 * (x * x + y * y))
            }
            let baseScore = spatial(base)
            var best = geometric, bestScore = baseScore + 0.15
            for index in targets.indices where index != geometric {
                let candidate = targets[index]
                let isSpace = candidate.key.action == .text(" ")
                let next = isSpace ? " " : candidate.key.letter
                guard let next, base.insetBy(dx: -0.01, dy: -0.01).intersects(candidate.frame) else { continue }
                if isSpace {
                    // Space's width flattens its spatial cost; it still needs a near miss.
                    let allowance = min(10, base.height * 0.25)
                    guard boundaryDistance <= allowance, distance(point, to: candidate.frame) <= allowance else { continue }
                }
                let ratio = min(4, max(0.25, prior.weight(for: next) / prior.weight(for: letter)))
                guard ratio > 1 else { continue }
                let score = spatial(candidate.frame) + log(ratio)
                if score > bestScore { best = index; bestScore = score }
            }
            return best
        }
    }

    /// A quick upward stroke off a letter key, which types the key's second character.
    struct Flick {
        /// The key under the finger; Letter Prediction never moves a flick.
        let key: Int
        let origin: CGPoint
        let began: TimeInterval
        /// The upward travel that turns the letter into its second character.
        let reach: CGFloat
        /// Keys above that a slow drag could be correcting to. The top row has none, so there any stroke up flicks.
        let slidesUp: Bool
        private(set) var active = false
        /// Set by the first flick, so pulling back and flicking again needs no new touch.
        private var armed = false

        /// A stroke that takes longer to leave its key is a slide to another one.
        static let window: TimeInterval = 0.3
        static func reach(keyHeight: CGFloat) -> CGFloat { max(16, keyHeight * 0.4) }

        init(key: Int, origin: CGPoint, began: TimeInterval, keyHeight: CGFloat, slidesUp: Bool = true) {
            self.key = key; self.origin = origin; self.began = began; self.slidesUp = slidesUp
            reach = Self.reach(keyHeight: keyHeight)
        }

        /// Returns whether the stroke owns this movement, which then slides to no other key.
        mutating func move(to point: CGPoint, at time: TimeInterval) -> Bool {
            let up = origin.y - point.y, across = abs(point.x - origin.x)
            if active {
                // Back down on the key takes the letter again.
                if up < reach * 0.5 { active = false }
                return true
            }
            guard armed || !slidesUp || time - began <= Self.window, up > 0, across <= up else { return false }
            if up >= reach { active = true; armed = true }
            return true
        }
    }

    /// A contact keeps its selection until movement indicates a deliberate slide.
    struct TouchSelection {
        let initialPoint: CGPoint
        let modifiers: Int
        let prior: LetterPrior?
        private(set) var anchor: CGPoint
        private(set) var latestPoint: CGPoint
        private(set) var selected: Int?
        private(set) var dragged = false
        private(set) var consumed = false
        /// Nil on a key that has no second character.
        private var flick: Flick?
        private var latestTime: TimeInterval

        init(point: CGPoint, selected: Int, modifiers: Int, prior: LetterPrior? = nil, flick: Flick? = nil) {
            initialPoint = point; anchor = point; latestPoint = point
            self.selected = selected; self.modifiers = modifiers
            self.prior = prior
            self.flick = flick
            latestTime = flick?.began ?? 0
        }

        var flicked: Bool { flick?.active == true }
        /// The key this touch types from.
        var target: Int? { flicked ? flick?.key : selected }

        /// Whether an upward stroke owns this movement. A touch that has slid to
        /// another key no longer flicks.
        mutating func trackFlick(to point: CGPoint, at time: TimeInterval) -> Bool {
            guard !consumed, !dragged, flick != nil else { return false }
            latestTime = time
            guard flick?.move(to: point, at: time) == true else { return false }
            latestPoint = point
            return true
        }

        @discardableResult
        mutating func move(to point: CGPoint, in geometry: TypingGeometry, dockedPad: Bool) -> Bool {
            guard !consumed else { return false }
            latestPoint = point
            let threshold: CGFloat = dockedPad ? (dragged ? 34 : 42) : (dragged ? 12 : 18)
            let displacement = max(abs(point.x - anchor.x), abs(point.y - anchor.y))
            // Fractional cell origins must not move an exact boundary below its threshold.
            guard displacement + 0.0001 >= threshold else { return false }
            // Leaving the typing area keeps the last key, as the system keyboard does,
            // but still counts as a slide so holds (accents, cursor) disarm.
            guard geometry.bounds.contains(point) else {
                anchor = point
                dragged = true
                return true
            }
            let next = geometry.textHit(at: point) == nil ? nil : geometry.predictedHit(at: point, prior: prior)
            if let next, next != selected, let selected {
                let old = geometry.targets[selected].frame
                // Finger roll drifts across rows more than columns, so a row
                // change needs the finger well past the old key's edge.
                guard !old.insetBy(dx: -0.1 * old.width, dy: -0.35 * old.height).contains(point) else { return false }
                let frame = geometry.targets[next].frame
                let interior = frame.insetBy(dx: min(10, frame.width * 0.25), dy: min(10, frame.height * 0.25))
                // Finger roll can travel far while barely entering another
                // cell. A slide must reach its interior before changing keys.
                guard interior.contains(point) else { return false }
            }
            anchor = point
            dragged = true
            selected = next
            return true
        }

        mutating func takeSelection() -> Int? {
            guard !consumed else { return nil }
            consumed = true
            return target
        }

        /// `time` is the lift's; nil finishes at the last movement.
        mutating func finish(at point: CGPoint, time: TimeInterval? = nil, in geometry: TypingGeometry, dockedPad: Bool,
                             cancelled: Bool = false) -> Int? {
            guard !cancelled else { cancel(); return nil }
            // Before the bounds: a flick off the top row ends above the keys.
            if trackFlick(to: point, at: time ?? latestTime) { return takeSelection() }
            if geometry.bounds.contains(point) {
                // Releasing on an action key still cancels the letter.
                guard geometry.textHit(at: point) != nil else { cancel(); return nil }
                move(to: point, in: geometry, dockedPad: dockedPad)
            }
            return takeSelection()
        }

        mutating func cancel() { consumed = true; selected = nil }
    }

    struct PredictionSnapshot: Equatable {
        /// The word being typed, in the case it was typed: lowercasing is the layout's.
        let token: String
        let revision: UInt64
    }

    /// Read-only typing context, with no authority to replace terminal text.
    struct PredictionContext {
        private(set) var text = ""
        private(set) var revision: UInt64 = 0

        var snapshot: PredictionSnapshot? {
            let token = String(text.reversed().prefix { !$0.isWhitespace }.reversed())
            // A plain word in any script; the layout decides whether it is one of its own.
            // Not "all lowercase": the Ukrainian apostrophe is a letter without case.
            guard (1...32).contains(token.count), token.allSatisfy(\.isLetter),
                  !token.dropFirst().contains(where: \.isUppercase) else { return nil }
            return PredictionSnapshot(token: token, revision: revision)
        }

        mutating func append(_ value: String) {
            guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { reset(); return }
            text = String((text + value).suffix(128))
            revision &+= 1
        }

        mutating func backspace() {
            if !text.isEmpty { text.removeLast() }
            revision &+= 1
        }

        mutating func reset() { text = ""; revision &+= 1 }

        mutating func apply(_ mutation: TerminalCorrectionContext.Mutation, attributed: Bool) {
            switch mutation {
            case .text(let text, _) where attributed: append(text)
            case .backspace where attributed: backspace()
            default: reset()
            }
        }
    }

    /// A system dictionary Letter Prediction reads, as far as it was found to work.
    struct PredictionDictionary: Equatable {
        let language: String
        /// False where the checker passes any string, so it cannot tell a finished word.
        let spells: Bool
    }

    struct LetterPrior {
        private var weights: [String: Double] = [:]
        var isEmpty: Bool { weights.isEmpty }

        init(prefix: String, completions: [String], isCompleteWord: Bool = false, layout: Layout = .us) {
            if isCompleteWord { weights[" "] = 1 }
            var seen = Set<String>()
            let matching = completions.compactMap(layout.predictionWord).filter {
                $0.hasPrefix(prefix) && $0.count > prefix.count && seen.insert($0).inserted
            }.prefix(32)
            for (rank, word) in matching.enumerated() {
                // A letter held on another key is a touch on that key.
                let key = layout.predictionKey(for: word[word.index(word.startIndex, offsetBy: prefix.count)])
                weights[key, default: 0] += 1 / Double(rank + 1)
            }
        }

        /// One prefix read in several dictionaries: each ranks its own words,
        /// and a word finished in any of them is finished.
        init(merging priors: [LetterPrior]) {
            for prior in priors { weights.merge(prior.weights, uniquingKeysWith: +) }
            if let space = weights[" "] { weights[" "] = min(1, space) }
        }

        func weight(for letter: String) -> Double { 0.1 + (weights[letter] ?? 0) }
    }

    struct PredictionCache {
        private var values: [String: LetterPrior] = [:]
        private var order: [String] = []

        subscript(prefix: String) -> LetterPrior? { values[prefix] }

        mutating func prior(for prefix: String, load: () -> LetterPrior) -> LetterPrior {
            if let cached = values[prefix] { return cached }
            let prior = load()
            values[prefix] = prior
            order.append(prefix)
            if order.count > 128 { values.removeValue(forKey: order.removeFirst()) }
            return prior
        }

        mutating func removeAll() { values.removeAll(); order.removeAll() }
    }

    enum ToolPage: Int, CaseIterable {
        case typing, dictation, symbols, navigation, shortcuts

        var title: String {
            switch self {
            case .typing: return String(localized: "Keyboard")
            case .dictation: return String(localized: "Dictation")
            case .symbols: return String(localized: "Symbols")
            case .navigation: return String(localized: "Navigation")
            case .shortcuts: return String(localized: "Shortcuts")
            }
        }

        /// Pages in swipe order; Dictation only when the feature is available and on.
        static func pages(dictation: Bool) -> [Self] {
            dictation ? allCases : allCases.filter { $0 != .dictation }
        }

        func moved(by offset: Int, in pages: [Self] = Self.allCases) -> Self {
            guard let index = pages.firstIndex(of: self) else { return .typing }
            let count = pages.count
            return pages[(index + offset % count + count) % count]
        }
    }

    /// A deliberate horizontal stroke changes pages; ordinary key correction
    /// and vertical scrolling do not. The view excludes contacts owned by holds.
    static func pageSwipe(translation: CGPoint, duration: TimeInterval) -> Int? {
        guard abs(translation.x) >= 70, abs(translation.x) > abs(translation.y) * 2,
              abs(translation.x) >= 300 * max(0, duration) else { return nil }
        return translation.x < 0 ? 1 : -1
    }

    /// The vertical counterpart of `pageSwipe`: down shrinks (+1), up grows (-1).
    /// `growTravel` is how far up a stroke goes before it grows the keyboard.
    static func heightSwipe(translation: CGPoint, duration: TimeInterval, growTravel: CGFloat = 0) -> Int? {
        guard translation.y >= 0 || -translation.y >= growTravel else { return nil }
        return pageSwipe(translation: CGPoint(x: translation.y, y: translation.x), duration: duration).map { -$0 }
    }

    /// Off a key that flicks, growing the keyboard takes a stroke well past a flick.
    static func flickGrowTravel(rowHeight: CGFloat) -> CGFloat { max(110, rowHeight * 2) }

    /// The arrow a joystick drag points at; nil inside the dead zone.
    static func joystickArrow(dx: Double, dy: Double) -> String? {
        guard hypot(dx, dy) >= 18 else { return nil }
        return abs(dx) > abs(dy) ? (dx > 0 ? "\u{1b}[C" : "\u{1b}[D") : (dy > 0 ? "\u{1b}[B" : "\u{1b}[A")
    }

    static func cursorSpeed(_ value: Double) -> Double {
        value.isFinite ? min(3, max(0.5, value)) : 1
    }

    /// Turns a Space-hold drag into arrow keys. Slow drags move one cell per
    /// `step`; faster ones accelerate. Travel short of a step carries over,
    /// and arrows on one axis discard drift on the other.
    struct CursorDrag {
        static let step = CGSize(width: 12, height: 18)
        static let maxArrowsPerMove = 64

        let speedScale: Double
        private let rowHeight: CGFloat
        private let acceleratesRows: Bool
        private var last: CGPoint
        private var lastTime: TimeInterval
        private var speed: Double = 0
        private var pending = CGVector.zero

        init(at point: CGPoint, time: TimeInterval, speedScale: Double, rowHeight: CGFloat = Self.step.height,
             acceleratesRows: Bool = true) {
            last = point; lastTime = time; self.speedScale = speedScale
            self.rowHeight = rowHeight; self.acceleratesRows = acceleratesRows
        }

        /// 1x up to 250 pt/s, rising to 4.5x by about 1800 pt/s.
        static func gain(speed: Double) -> Double {
            min(4.5, max(1, 1 + (speed - 250) / 450))
        }

        mutating func move(to point: CGPoint, at time: TimeInterval) -> (arrow: String, count: Int)? {
            let dx = point.x - last.x, dy = point.y - last.y
            let dt = max(time - lastTime, 1.0 / 240)
            last = point; lastTime = time
            // ~50 ms smoothing keeps one jittery sample from spiking the gain.
            speed += (hypot(dx, dy) / dt - speed) * min(1, dt / 0.05)
            let gain = Self.gain(speed: speed) * speedScale
            // Reversing drops the carried remainder so the first arrow back is one step away.
            if dx * pending.dx < 0 { pending.dx = 0 }
            if dy * pending.dy < 0 { pending.dy = 0 }
            pending.dx += dx * gain / Self.step.width
            pending.dy += dy * (acceleratesRows ? gain : speedScale) / rowHeight
            let horizontal = abs(pending.dx) >= abs(pending.dy)
            let value = horizontal ? pending.dx : pending.dy
            // The tolerance keeps twelve 1/12 steps from summing just short of one.
            let count = Int(abs(value) + 1e-9)
            guard count > 0 else { return nil }
            let taken = value < 0 ? -Double(count) : Double(count)
            if horizontal {
                pending.dx -= taken; pending.dy = 0
            } else {
                pending.dy -= taken; pending.dx = 0
            }
            let arrow = horizontal ? (value > 0 ? "\u{1b}[C" : "\u{1b}[D") : (value > 0 ? "\u{1b}[B" : "\u{1b}[A")
            return (arrow, min(count, Self.maxArrowsPerMove))
        }
    }

    /// Two fingers that land together on the keys and move the same way. Until
    /// they have, each is still a key being typed.
    struct TwoFingerSwipe {
        enum Direction: String, CaseIterable, Codable, Sendable {
            case left, right, up, down

            var arrow: String {
                switch self {
                case .left: "\u{1b}[D"
                case .right: "\u{1b}[C"
                case .up: "\u{1b}[A"
                case .down: "\u{1b}[B"
                }
            }
            init?(arrow: String) {
                guard let match = Self.allCases.first(where: { $0.arrow == arrow }) else { return nil }
                self = match
            }
        }

        /// How far apart the fingers can land. Two thumbs typing are slower than one hand's fingers.
        static let landing: TimeInterval = 0.1
        /// How long the fingers have to show it is a swipe. After that they are two keys.
        static let window: TimeInterval = 0.3
        static let reach: CGFloat = 18
        /// A line of history or of a menu should not take a precise hand.
        static let rowHeight: CGFloat = 28

        let began: TimeInterval
        private let origins: [CGPoint]
        private var points: [CGPoint]

        init(first: CGPoint, second: CGPoint, began: TimeInterval) {
            origins = [first, second]; points = origins; self.began = began
        }

        mutating func move(finger: Int, to point: CGPoint) { points[finger] = point }

        /// The point between the fingers.
        var center: CGPoint { CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2) }
        private var travel: [CGVector] {
            zip(origins, points).map { CGVector(dx: $1.x - $0.x, dy: $1.y - $0.y) }
        }

        /// nil until both fingers have moved, and moved alike. A pinch never does.
        var direction: Direction? {
            let travel = travel, lengths = travel.map { hypot($0.dx, $0.dy) }
            guard lengths[0] >= Self.reach / 2, lengths[1] >= Self.reach / 2, lengths[0] + lengths[1] >= Self.reach * 2,
                  travel[0].dx * travel[1].dx + travel[0].dy * travel[1].dy >= 0.7 * lengths[0] * lengths[1] else { return nil }
            let dx = travel[0].dx + travel[1].dx, dy = travel[0].dy + travel[1].dy
            return abs(dx) >= abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
        }
    }

    /// A letter this recent means the user is mid-word (LatinIME's 350ms).
    /// Merged-touch splitting and page swipes both use it, so no touch can be both.
    static let typingBurst: TimeInterval = 0.35
    /// How long a fast-typing touch can still turn out to be two merged taps.
    static let mergeWindow: TimeInterval = 0.08

    /// A finger bouncing on release lands again almost at once, in the same place.
    static func isTouchBounce(down: CGPoint, at time: TimeInterval, lastUp: CGPoint, at upTime: TimeInterval) -> Bool {
        time - upTime < 0.04 && hypot(down.x - lastUp.x, down.y - lastUp.y) < 12.6
    }

    /// Mid-word, a toolbar key only fires on a deliberate hit away from its edges.
    static func isClearlyInside(_ point: CGPoint, _ frame: CGRect) -> Bool {
        frame.insetBy(dx: frame.width * 0.15, dy: frame.height * 0.15).contains(point)
    }

    /// Two taps can also merge over a few samples instead of one jump. A fast,
    /// mostly horizontal travel of half a key diagonal is not a finger roll.
    static func isMergedDrift(from origin: CGPoint, to point: CGPoint, elapsed: TimeInterval, keySize: CGSize) -> Bool {
        let dx = abs(point.x - origin.x), dy = abs(point.y - origin.y)
        let diagonal = hypot(keySize.width, keySize.height)
        return diagonal > 0 && elapsed <= mergeWindow && dx >= dy && hypot(dx, dy) >= 0.53 * diagonal
    }

    /// Taps land below key centres on the letter rows, so the boundaries under
    /// the first two rows move down by these fractions of a row (LatinIME
    /// touch-position-correction). Logged taps hit Space high, so its edge stays.
    static let rowBoundaryOffsets: [CGFloat] = [0.038, 0.088]

    static func touchCorrectedFrames(_ rows: [[CGRect]]) -> [[CGRect]] {
        func shift(below row: Int) -> CGFloat { rowBoundaryOffsets.indices.contains(row) ? rowBoundaryOffsets[row] : 0 }
        return rows.enumerated().map { index, row in
            row.map { frame in
                let top = shift(below: index - 1) * frame.height
                let bottom = shift(below: index) * frame.height
                return CGRect(x: frame.minX, y: frame.minY + top, width: frame.width, height: frame.height - top + bottom)
            }
        }
    }

    /// Reaches Shift, Delete and the other outer action keys across the margin
    /// beside them. Letters recover their margin in `TypingGeometry.hit`.
    static func extendingOuterActions(keys: [[Key]], frames: [[CGRect]], by margin: CGFloat) -> [[CGRect]] {
        guard margin > 0 else { return frames }
        return zip(keys, frames).map { keys, frames in
            var frames = frames
            if let key = keys.first, !key.isText, let frame = frames.first {
                frames[0] = CGRect(x: frame.minX - margin, y: frame.minY, width: frame.width + margin, height: frame.height)
            }
            if let key = keys.last, !key.isText, let last = frames.indices.last {
                frames[last].size.width += margin
            }
            return frames
        }
    }

    /// Hit geometry for laid-out rows. `overhang` extends the top row upward.
    /// The row correction is phone data; LatinIME ships none for tablets.
    static func typingGeometry(keys: [[Key]], frames: [[CGRect]], minX: CGFloat, width: CGFloat,
                               overhang: CGFloat, touchCorrection: Bool) -> TypingGeometry {
        let top = frames.first?.first?.minY ?? 0
        let bottom = frames.last?.first?.maxY ?? top
        let hitFrames = touchCorrection ? touchCorrectedFrames(frames) : frames
        let targets = zip(keys.flatMap { $0 }, hitFrames.flatMap { $0 })
            .map { HitTarget(key: $0, frame: $1) }
        return TypingGeometry(targets: targets, bounds: CGRect(x: minX, y: top - overhang, width: width,
                                                              height: bottom - top + overhang))
    }

    /// One thumb lifting as another lands can arrive as a single touch that
    /// jumps. No finger covers this distance between two digitizer samples.
    static func isTouchJump(from previous: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - previous.x, point.y - previous.y) > 60
    }

    /// The top row also claims the bottom strip of the row above it:
    /// a stray letter costs less than a stray Esc or Ctrl.
    static let topRowOverhang: CGFloat = 6

    enum ToolbarDrawerState: Equatable {
        case closed, stacked(Int), cycling(Int)

        func toggled(rowCount: Int, cycle: Bool) -> Self {
            guard rowCount > 0 else { return .closed }
            switch self {
            case .closed: return cycle ? .cycling(0) : .stacked(1)
            case .stacked(let count): return !cycle && count < rowCount ? .stacked(count + 1) : .closed
            case .cycling(let index): return cycle && index + 1 < rowCount ? .cycling(index + 1) : .closed
            }
        }

        func clamped(rowCount: Int) -> Self {
            guard rowCount > 0 else { return .closed }
            switch self {
            case .closed: return .closed
            case .stacked(let count): return .stacked(min(count, rowCount))
            case .cycling(let index): return .cycling(min(index, rowCount - 1))
            }
        }

        func visibleRows(rowCount: Int) -> [Int] {
            guard rowCount > 0 else { return [] }
            switch self {
            case .closed: return []
            case .stacked(let count): return Array((0..<min(count, rowCount)).reversed())
            case .cycling(let index): return [min(index, rowCount - 1)]
            }
        }
    }

    /// The most a toolbar key asks for while no minimum width is set.
    static let widestToolbarKey = 40.0

    /// Keys the keyboard's own toolbar row holds at a width. `keyWidth` is the
    /// system keyboard toolbar's, which counts here up to `widestToolbarKey`.
    /// A wider `minimumKeyWidth` fits fewer.
    static func toolbarCapacity(width: CGFloat, keyWidth: Double, minimumKeyWidth: Double = 0) -> Int {
        max(1, Int(max(0, width - 10) / max(min(keyWidth, widestToolbarKey), minimumKeyWidth)))
    }

    /// Split rows spend width on the fold instead of gaps between sections.
    /// A pinned drawer toggle already counts toward the pinned slots.
    static func toolbarCapacity<Slot: Equatable>(
        width: CGFloat, keyWidth: Double, minimumKeyWidth: Double, leading: [Slot], main: [Slot], trailing: [Slot],
        drawers: [[Slot]], drawerToggle: Slot?, scrolls: Bool = false, fold: ClosedRange<Double>? = nil
    ) -> Int {
        let pinned = leading.count + trailing.count
        let toggle = drawerToggle.flatMap { leading.contains($0) || trailing.contains($0) ? nil : $0 }
        func capacity(middle: Int, trailingCount: Int) -> Int {
            let spacing = fold.map(splitFoldBlock)
                ?? toolbarSectionGaps(leading: leading.count, middle: middle, trailing: trailingCount)
            let rowWidth = width - spacing
            return KeyboardToolbarOverflow.capacity(
                usual: toolbarCapacity(width: rowWidth, keyWidth: keyWidth),
                widened: toolbarCapacity(width: rowWidth, keyWidth: keyWidth, minimumKeyWidth: minimumKeyWidth),
                pinned: pinned, drawerToggle: toggle != nil, scrolls: scrolls && fold == nil)
        }

        let slots = capacity(middle: main.count, trailingCount: trailing.count)
        guard fold == nil, let toggle else { return slots }
        let overflows = pinned + main.count > slots
        let hasDrawerKeys = drawers.contains { row in row.contains { $0 != toggle } }
        // A drawer can put a toggle in an otherwise empty middle.
        if main.isEmpty, overflows || hasDrawerKeys {
            return capacity(middle: 1, trailingCount: trailing.count)
        }
        // Only an overflowing scrolling row moves the toggle to the trailing end.
        if scrolls, overflows, trailing.isEmpty, main.contains(toggle) || hasDrawerKeys {
            return capacity(middle: main.count, trailingCount: 1)
        }
        return slots
    }

    /// Where a scrolling row comes to rest: on a whole key, and a key onward
    /// in the direction of a flick, so a short drag never springs back.
    static func snappedScrollOffset(target: Double, velocity: Double, unit: Double, furthest: Double) -> Double {
        guard unit > 0 else { return min(max(0, target), max(0, furthest)) }
        let keys = target / unit
        let whole = velocity > 0 ? (keys - 0.1).rounded(.up) : velocity < 0 ? (keys + 0.1).rounded(.down) : keys.rounded()
        return min(max(0, furthest), max(0, whole * unit))
    }

    /// Keep configured rows intact. Main-row overflow joins the first drawer,
    /// including a button displaced to keep the drawer toggle reachable.
    static func toolbarKeys(leading: [Key] = [], main: [Key], trailing: [Key] = [], drawers: [[Key]], capacity: Int,
                            drawerToggle: Key? = nil) -> (main: [Key], drawers: [[Key]]) {
        KeyboardToolbarOverflow.layout(leading: leading, main: main, trailing: trailing, drawers: drawers,
            capacity: capacity,
            drawerToggle: drawerToggle ?? Key(title: "…", action: .drawer),
            keepsDrawerToggleVisible: drawerToggle != nil)
    }

    /// Contrast is computed in linear light, after decoding the sRGB channels.
    struct RGB: Equatable {
        let red: Double
        let green: Double
        let blue: Double

        static let black = RGB(red: 0, green: 0, blue: 0)
        static let white = RGB(red: 1, green: 1, blue: 1)

        var luminance: Double {
            func linear(_ component: Double) -> Double {
                let value = min(1, max(0, component))
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(against other: RGB) -> Double {
            (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
        }

        func readableInk(preferred: RGB) -> RGB {
            if preferred.contrast(against: self) >= 4.5 { return preferred }
            return Self.white.contrast(against: self) > Self.black.contrast(against: self) ? .white : .black
        }
    }

    /// Paired neutral colors remain legible through keyboard-window trait changes.
    /// Both cap and ink must resolve from the same appearance, including Shift.
    static func keyColors(dark: Bool, pressed: Bool, selected: Bool) -> (background: Double, ink: Double) {
        if selected { return dark ? (0.96, 0.08) : (0.12, 1.0) }
        // Native keyboards use one fill for letters and utilities in both appearances.
        if dark { return (pressed ? 0.36 : 0.27, 1.0) }
        return (pressed ? 0.75 : 1.0, 0.08)
    }

    /// A detached card moves the Apple Keyboard key to its footer, as Apple's
    /// floating keyboard does with its globe, so the row matches Apple's widths.
    /// `layoutKey` adds the key that steps through the enabled layouts, beside
    /// the page key, where Apple's keyboards have their globe. It is on every
    /// page, so Space stays where it is, and takes its width from Space; on a
    /// detached card it goes to the footer too.
    static func rows(page: Page, floating: Bool = false, layout: Layout = .us, layoutKey: Bool = false) -> [[Key]] {
        func text(_ string: String) -> [Key] { string.map { Key(title: String($0), action: .text(String($0))) } }
        let shift = Key(title: "Shift", action: .modifier(.shift), symbol: "shift", weight: 1.5)
        let delete = Key(title: "Delete", action: .key("\u{7f}"), symbol: "delete.left", weight: 1.5)
        let first: [Key]
        let second: [Key]
        let third: [Key]
        switch page {
        case .letters:
            let letters = layout.letterRows
            // Shift and Delete fill the third row out to the widest row.
            let edge = (Double(letters.map(\.count).max() ?? 10) - Double(letters[2].count)) / 2
            func edged(_ key: Key) -> Key { var key = key; key.weight = edge; return key }
            first = text(letters[0])
            second = text(letters[1])
            third = [edged(shift)] + text(letters[2]) + [edged(delete)]
        case .numbers:
            first = text("1234567890")
            second = text("-/:;()$&@\"")
            third = [Key(title: "#+=", action: .page, weight: 1.5)] + text(".,?!'[]") + [delete]
        case .symbols:
            first = text("[]{}#%^*+=")
            second = text("_\\|~<>€£¥•")
            third = [Key(title: "123", action: .page, weight: 1.5)] + text(".,?!'`;") + [delete]
        }
        let layoutKeyWidth = layoutKey && !floating ? layoutKeyWeight : 0
        let layoutKeys = layoutKey
            ? [Key(title: "Next Layout", action: .nextLayout, symbol: "globe", weight: layoutKeyWidth)] : []
        return [first, second, third, [
            Key(title: page == .letters ? "123" : layout.lettersKeyTitle, action: .page, weight: floating ? 2.5 : 1.25)
        ] + layoutKeys + [
            Key(title: "Apple Keyboard", action: .switchKeyboard, symbol: "keyboard", weight: floating ? 0 : 1.15),
            Key(title: "space", action: .text(" "), weight: (floating ? 5 : 5.8) - layoutKeyWidth, accessibility: "Space. Hold and drag to move the terminal cursor."),
            Key(title: "return", action: .key("\r"), symbol: "return", weight: floating ? 2.5 : 1.8)
        ]]
    }

    /// With the keys on either side of it, this leaves a split bottom row no
    /// wider than the US typing rows.
    static let layoutKeyWeight = 1.1

    /// Letter units across the widest of the three typing rows.
    static func columns(_ rows: [[Key]]) -> Double { rows.prefix(3).map(weight).max() ?? 10 }

    /// Centers a shorter typing row so every letter key keeps one width.
    static func rowInset(weight: Double, columns: Double, width: Double) -> Double {
        2 + max(0, columns - weight) / 2 * width / max(1, columns)
    }

    /// Full cells are hit targets; the visual caps are inset inside them.
    static func frames(keys: [Key], width: Double, y: Double, height: Double, inset: Double = 0) -> [CGRect] {
        let unit = max(0, width - inset * 2) / max(1, keys.reduce(0) { $0 + $1.weight })
        var x = inset
        return keys.map { key in
            defer { x += unit * key.weight }
            return CGRect(x: x, y: y, width: unit * key.weight, height: height)
        }
    }

    /// The character preview over a phone's portrait keys; its legends are sized for this height.
    static let phonePreviewSize = CGSize(width: 52, height: 55)

    /// Wider keys (landscape, iPad, Duo's inner display) get a preview that
    /// overhangs them as far as a phone's does, and a little more height.
    static func previewSize(key: CGSize) -> CGSize {
        let width = max(phonePreviewSize.width, (key.width + 12).rounded())
        let rise = min(10, (width - phonePreviewSize.width) / 4)
        return CGSize(width: width, height: max(phonePreviewSize.height, (key.height + rise).rounded()))
    }

    /// Space the toolbar leaves between a pinned section and the keys beside it.
    static let toolbarSectionGap: Double = 14

    static func toolbarSectionGaps(leading: Int, middle: Int, trailing: Int) -> Double {
        let sections = [leading, middle, trailing].filter { $0 > 0 }.count
        return Double(max(0, sections - 1)) * toolbarSectionGap
    }

    /// `frames` with the pinned sections standing apart: the first `leading`
    /// keys and the last `trailing` keys each keep a gap from the middle. Every
    /// key still gets one unit per weight.
    static func sectionedFrames(keys: [Key], leading: Int, trailing: Int, width: Double, y: Double,
                                height: Double, inset: Double = 0) -> [CGRect] {
        let leading = min(max(0, leading), keys.count)
        let trailing = min(max(0, trailing), keys.count - leading)
        let middle = keys.count - leading - trailing
        let gaps = toolbarSectionGaps(leading: leading, middle: middle, trailing: trailing)
        return frames(keys: keys, width: width - gaps, y: y, height: height, inset: inset).enumerated().map { index, frame in
            // A key moves over by one gap for each section with keys before its own.
            var sectionsBefore = 0
            if index >= leading, leading > 0 { sectionsBefore += 1 }
            if index >= leading + middle, middle > 0 { sectionsBefore += 1 }
            return frame.offsetBy(dx: Double(sectionsBefore) * toolbarSectionGap, dy: 0)
        }
    }

    static let fixedHeightMinimumRowHeight = 30.0

    /// UIKit can fix a docked keyboard's height (iPhone Duo's laptop pose).
    /// Rows grow to fill it up to a comfortable size; the remainder goes above
    /// the toolbar so the keys stay on the bottom edge.
    static func fixedHeightLayout(height: Double, chrome: Double, rowCount: Int) -> (rowHeight: Double, top: Double) {
        guard rowCount > 0 else { return (0, max(0, height - chrome)) }
        let rowHeight = min(80, max(fixedHeightMinimumRowHeight, (height - chrome) / Double(rowCount)))
        return (rowHeight, max(0, height - chrome - rowHeight * Double(rowCount)))
    }

    /// One typing row divided around the half-open Duo's vertical fold.
    struct SplitRow: Equatable {
        var left: [Key]
        var right: [Key]
    }

    struct SplitMetrics: Equatable {
        let unit: Double
        let halfWidth: Double
        let leftMinX: Double
        let rightMinX: Double
    }

    private static func weight(_ keys: [Key]) -> Double { keys.reduce(0) { $0 + $1.weight } }

    /// Mirrors the system's split keyboard: an odd run of text keys repeats its
    /// middle key in both halves (G, V), and Space appears in each half, widened
    /// to match the widest row.
    static func splitRows(_ rows: [[Key]]) -> [SplitRow] {
        let space = Action.text(" ")
        let split = rows.map { row -> SplitRow in
            if let index = row.firstIndex(where: { $0.action == space }) {
                return SplitRow(left: Array(row[...index]), right: Array(row[index...]))
            }
            let leading = Array(row.prefix { !$0.isText })
            let rest = row.dropFirst(leading.count)
            let trailing = Array(rest.reversed().prefix { !$0.isText }.reversed())
            let text = Array(rest.dropLast(trailing.count))
            let half = text.count / 2
            let left = text.count.isMultiple(of: 2) ? text[..<half] : text[...half]
            return SplitRow(left: leading + left, right: Array(text[half...]) + trailing)
        }
        let widest = split.filter { !$0.left.contains { $0.action == space } }
            .flatMap { [weight($0.left), weight($0.right)] }.max() ?? 0
        func widened(_ keys: [Key]) -> [Key] {
            guard let index = keys.firstIndex(where: { $0.action == space }) else { return keys }
            var keys = keys
            keys[index].weight = max(2, widest - (weight(keys) - keys[index].weight))
            return keys
        }
        return split.map { SplitRow(left: widened($0.left), right: widened($0.right)) }
    }

    static let splitEdgeInset = 2.0
    static let splitFoldClearance = 12.0

    /// As the system keyboard does, each half is centered in its side of the
    /// fold, or with `hugsEdges` (iPad) sits at the screen edge under a thumb.
    /// One key unit is capped near the system's size. nil when either side is
    /// too narrow for usable keys.
    static func splitMetrics(_ rows: [SplitRow], width: Double, fold: ClosedRange<Double>,
                             hugsEdges: Bool = false) -> SplitMetrics? {
        let widest = rows.flatMap { [weight($0.left), weight($0.right)] }.max() ?? 0
        let leftMax = fold.lowerBound - splitFoldClearance
        let rightMin = fold.upperBound + splitFoldClearance
        let side = min(leftMax - splitEdgeInset, width - splitEdgeInset - rightMin)
        guard widest > 0, side / widest >= 30 else { return nil }
        let unit = min(56, side / widest)
        let half = unit * widest
        if hugsEdges {
            return SplitMetrics(unit: unit, halfWidth: half, leftMinX: splitEdgeInset,
                                rightMinX: width - splitEdgeInset - half)
        }
        return SplitMetrics(unit: unit, halfWidth: half, leftMinX: (splitEdgeInset + leftMax - half) / 2,
                            rightMinX: (rightMin + width - splitEdgeInset - half) / 2)
    }

    /// The system's landscape keyboard on the Duo's 951pt inner display spans
    /// about 790pt, centered; docked rows stop there too.
    static let maxDockedWidth = 790.0

    /// Space left on each side of the docked rows on a wide Duo display.
    static func dockedMargin(width: Double) -> Double { max(0, (width - maxDockedWidth) / 2) }

    /// A row narrower than its half sits against the outer edge, or with
    /// `towardFold` against the fold, giving the system's half-key stagger.
    /// `outerInset` keeps the bottom row clear of the rounded screen corners.
    static func splitFrames(_ row: SplitRow, metrics: SplitMetrics, width: Double, y: Double,
                            height: Double, towardFold: Bool = false, outerInset: Double = 0) -> [CGRect] {
        let edge = splitEdgeInset + outerInset
        let leftMinX = max(metrics.leftMinX, edge)
        let rightMaxX = min(metrics.rightMinX + metrics.halfWidth, width - edge)
        func place(_ keys: [Key], minX: Double, maxX: Double, outerIsMin: Bool) -> [CGRect] {
            let span = max(0, maxX - minX)
            let used = min(span, metrics.unit * weight(keys))
            let start = outerIsMin != towardFold ? minX : maxX - used
            return frames(keys: keys, width: used, y: y, height: height).map { $0.offsetBy(dx: start, dy: 0) }
        }
        return place(row.left, minX: leftMinX, maxX: metrics.leftMinX + metrics.halfWidth, outerIsMin: true)
            + place(row.right, minX: metrics.rightMinX, maxX: rightMaxX, outerIsMin: false)
    }

    /// Equal columns on both sides of the fold, each block hugging its outer edge.
    struct SplitColumns: Equatable {
        let unit: Double
        let leftCount: Int
        let rightStart: Double

        var leftEnd: Double { Double(leftCount) * unit }

        func x(column: Int) -> Double {
            column < leftCount ? Double(column) * unit : rightStart + Double(column - leftCount) * unit
        }

        /// Sequential origins; anything that would reach the fold moves to the right-hand block.
        func positions(widths: [Double]) -> [Double] {
            var x = 0.0
            return widths.map { width in
                if x < rightStart, x + width > leftEnd + 0.001 { x = rightStart }
                defer { x += width }
                return x
            }
        }
    }

    /// Columns for `count` slots across `width`, shared out in proportion to
    /// the room on each side of `fold` (same coordinates as `width`).
    static func splitColumns(count: Int, width: Double, fold: ClosedRange<Double>) -> SplitColumns? {
        let left = fold.lowerBound - splitFoldClearance
        let right = width - fold.upperBound - splitFoldClearance
        guard count > 0, left > 0, right > 0 else { return nil }
        let leftCount = count == 1 ? 1 : min(count - 1, max(1, Int((Double(count) * left / (left + right)).rounded())))
        let rightCount = count - leftCount
        let unit = rightCount == 0 ? left / Double(leftCount) : min(left / Double(leftCount), right / Double(rightCount))
        return SplitColumns(unit: unit, leftCount: leftCount, rightStart: width - Double(rightCount) * unit)
    }

    /// The width a split row loses to the fold and its clearance.
    static func splitFoldBlock(_ fold: ClosedRange<Double>) -> Double {
        fold.upperBound - fold.lowerBound + splitFoldClearance * 2
    }

    enum Placement: Equatable { case docked, floating }

    static func placementAfterPinch(_ scale: CGFloat, from placement: Placement) -> Placement {
        guard scale.isFinite else { return placement }
        switch placement {
        case .docked: return scale < 0.78 ? .floating : .docked
        case .floating: return scale > 1.22 ? .docked : .floating
        }
    }

    /// The anchor describes the available travel, not the screen coordinates,
    /// so a floating keyboard remains reachable after rotation/window resizing.
    static func floatingFrame(in available: CGRect, height: CGFloat, anchor: CGPoint) -> CGRect {
        let size = CGSize(width: min(320, max(0, available.width)), height: min(max(0, height), max(0, available.height)))
        let x = min(1, max(0, anchor.x.isFinite ? anchor.x : 1))
        let y = min(1, max(0, anchor.y.isFinite ? anchor.y : 1))
        return CGRect(x: available.minX + (available.width - size.width) * x,
                      y: available.minY + (available.height - size.height) * y, width: size.width, height: size.height)
    }

    /// Grow drawers upward while keeping the typing area and bottom edge fixed.
    /// Only move the bottom edge when the available region requires clamping.
    static func resizedFloatingFrame(_ frame: CGRect, height: CGFloat, in available: CGRect) -> CGRect {
        let size = floatingFrame(in: available, height: height, anchor: .zero).size
        return CGRect(x: min(max(frame.minX, available.minX), available.maxX - size.width),
                      y: min(max(frame.maxY - size.height, available.minY), available.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Moves a floating card off the Duo's fold, to the side holding most of it
    /// when the card fits there. All rects share coordinates.
    static func floatingFrame(_ frame: CGRect, avoiding fold: CGRect?, in available: CGRect) -> CGRect {
        guard let fold, frame.intersects(fold) else { return frame }
        var moved = frame
        if fold.height > fold.width {
            let fitsBefore = fold.minX - available.minX >= frame.width, fitsAfter = available.maxX - fold.maxX >= frame.width
            if fitsBefore && (frame.midX < fold.midX || !fitsAfter) { moved.origin.x = fold.minX - frame.width }
            else if fitsAfter { moved.origin.x = fold.maxX }
        } else {
            let fitsBefore = fold.minY - available.minY >= frame.height, fitsAfter = available.maxY - fold.maxY >= frame.height
            if fitsBefore && (frame.midY < fold.midY || !fitsAfter) { moved.origin.y = fold.minY - frame.height }
            else if fitsAfter { moved.origin.y = fold.maxY }
        }
        return moved
    }

    static func floatingAnchor(for frame: CGRect, in available: CGRect) -> CGPoint {
        let travelX = available.width - frame.width, travelY = available.height - frame.height
        return CGPoint(x: travelX > 0 ? min(1, max(0, (frame.minX - available.minX) / travelX)) : 0.5,
                       y: travelY > 0 ? min(1, max(0, (frame.minY - available.minY) / travelY)) : 0.5)
    }

    /// Detect an existing native floating input region.
    static func isFloatingInput(width: CGFloat, hostWidth: CGFloat, isPad: Bool) -> Bool {
        isPad && width > 0 && width <= 400 && width < hostWidth - 1
    }

    struct Shortcut {
        let title: String
        let key: String
        var modifiers: Int = 0
        var chord: String {
            (modifiers & 1 != 0 ? "⌃" : "") + (modifiers & 2 != 0 ? "⌥" : "")
                + (modifiers & 8 != 0 ? "⇧" : "")
                + (["\u{1b}": "Esc", "\t": "Tab", "\r": "Return"][key] ?? key)
        }
    }

    enum Preset: String, CaseIterable {
        case shell = "Shell", vim = "Vim", emacs = "Emacs", nano = "Nano", agent = "Agent"

        /// Insert literal text so commands can take arguments before Return.
        /// Availability depends on the coding agent running in the terminal.
        var slashCommands: [String] {
            guard self == .agent else { return [] }
            return ["/model", "/copy", "/help", "/clear", "/compact", "/resume",
                    "/status", "/diff", "/review", "/plan", "/init", "/exit"]
        }

        var shortcuts: [Shortcut] {
            func ctrl(_ title: String, _ key: String) -> Shortcut { Shortcut(title: title, key: key, modifiers: 1) }
            switch self {
            case .shell:
                return [ctrl("Interrupt", "c"), ctrl("EOF", "d"), ctrl("Clear", "l"), ctrl("History", "r"),
                        ctrl("Line start", "a"), ctrl("Line end", "e"), ctrl("Delete word", "w")]
            case .vim:
                return [Shortcut(title: "Normal mode", key: "\u{1b}"), Shortcut(title: "Command", key: ":"),
                        Shortcut(title: "Search", key: "/"), Shortcut(title: "Next match", key: "n"),
                        Shortcut(title: "Previous match", key: "N"), Shortcut(title: "Undo", key: "u"),
                        ctrl("Redo", "r"), ctrl("Half page down", "d"), ctrl("Half page up", "u")]
            case .emacs:
                return [ctrl("Cancel", "g"), ctrl("Prefix", "x"), Shortcut(title: "Command", key: "x", modifiers: 2),
                        ctrl("Search", "s"), ctrl("Line start", "a"), ctrl("Line end", "e"), ctrl("Kill line", "k"), ctrl("Yank", "y")]
            case .nano:
                return [ctrl("Write out", "o"), ctrl("Exit", "x"), ctrl("Search", "w"),
                        ctrl("Cut", "k"), ctrl("Uncut", "u"), ctrl("Help", "g")]
            case .agent:
                return [Shortcut(title: "Escape", key: "\u{1b}"), ctrl("Interrupt", "c"),
                        Shortcut(title: "Tab", key: "\t"), Shortcut(title: "Backtab", key: "\t", modifiers: 8),
                        Shortcut(title: "Shift-Return", key: "\r", modifiers: 8)]
            }
        }
    }

    struct SuggestionContext: Equatable, Sendable {
        let document: String
        let generation: UInt64
        let documentGeneration: UInt64
        let range: NSRange
        var word: String { (document as NSString).substring(with: range) }

        init?(document: String, eligibleCount: Int, generation: UInt64, documentGeneration: UInt64) {
            let suffix = document.reversed().prefix { $0.isASCII && $0.isLetter }.reversed()
            let word = String(suffix)
            guard word.count >= 2, word.count <= 32, word.utf16.count <= eligibleCount else { return nil }
            let prefix = document.dropLast(word.count)
            // Never guess inside a path, identifier, flag, or shell expansion.
            guard prefix.isEmpty || prefix.last?.isWhitespace == true else { return nil }
            self.init(document: document, endingIn: word, generation: generation, documentGeneration: documentGeneration)
        }

        /// `word` is an abbreviation that ends the document.
        init?(document: String, abbreviation word: String, eligibleCount: Int, generation: UInt64, documentGeneration: UInt64) {
            guard document.hasSuffix(word), word.utf16.count <= eligibleCount else { return nil }
            self.init(document: document, endingIn: word, generation: generation, documentGeneration: documentGeneration)
        }

        private init(document: String, endingIn word: String, generation: UInt64, documentGeneration: UInt64) {
            self.document = document
            self.generation = generation
            self.documentGeneration = documentGeneration
            self.range = NSRange(location: document.utf16.count - word.utf16.count, length: word.utf16.count)
        }
    }
}
