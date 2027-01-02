//
//  SwipeGestureManager.swift
//  rootshell
//
//  Stores user-customized horizontal-swipe bindings for the terminal.
//  Single source of truth for both the iOS direct-touch swipe gestures and
//  the Mac Catalyst trackpad swipe pan gesture.
//

import Foundation
import SwiftUI
import Observation
import os

@MainActor
@Observable
final class SwipeGestureManager {
    static let shared = SwipeGestureManager()

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SwipeGestureManager")

    static let bindingsDidChangeNotification = Notification.Name("SwipeGestureBindingsDidChange")

    // MARK: - Defaults

    static let defaultLeftBinding: SwipeGestureBinding = .preset(.nextTab)
    static let defaultRightBinding: SwipeGestureBinding = .preset(.previousTab)

    // MARK: - Observable Properties

    /// When true, didSet skips `save()` so a batch update can save once at the end.
    private var isBatching = false

    /// How the tab is divided. A new division starts with the actions each spot had.
    var grid = TerminalSwipeGrid() {
        didSet {
            guard !isBatching, grid != oldValue else { return }
            isBatching = true
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            for area in grid.areas where areaBindings[area] == nil {
                let frame = area.frame(in: unit)
                let old = TerminalSwipeArea(at: CGPoint(x: frame.midX, y: frame.midY), in: unit, grid: oldValue)
                areaBindings[area] = AreaBindings(left: binding(for: .left, area: old),
                                                  right: binding(for: .right, area: old))
            }
            isBatching = false
            save()
        }
    }
    /// Lights up the area a swipe started in and names its action.
    var showsAreas = false {
        didSet { if !isBatching { save() } }
    }
    /// Shows the other areas faintly too.
    var showsAllAreas = false {
        didSet { if !isBatching { save() } }
    }

    struct AreaBindings: Codable, Equatable {
        var left = SwipeGestureManager.defaultLeftBinding
        var right = SwipeGestureManager.defaultRightBinding
        /// Hex. Nil is the area's own hue.
        var color: String?
    }

    /// Every division used so far, so going back to one restores it.
    private var areaBindings: [TerminalSwipeArea: AreaBindings] = [:] {
        didSet { if !isBatching { save() } }
    }

    var activeTouchBindings: [SwipeGestureBinding] {
        grid.areas.isEmpty
            ? [leftBinding, rightBinding]
            : grid.areas.flatMap { [binding(for: .left, area: $0), binding(for: .right, area: $0)] }
    }

    private(set) var leftBinding: SwipeGestureBinding {
        didSet { if !isBatching { save() } }
    }

    private(set) var rightBinding: SwipeGestureBinding {
        didSet { if !isBatching { save() } }
    }

    var isCustomized: Bool {
        grid != TerminalSwipeGrid() || showsAreas || showsAllAreas
            || leftBinding != Self.defaultLeftBinding || rightBinding != Self.defaultRightBinding
            || areaBindings.values.contains { $0 != AreaBindings() }
    }

    // MARK: - Init

    private init() {
        let stored = Self.load()
        leftBinding = stored?.left ?? Self.defaultLeftBinding
        rightBinding = stored?.right ?? Self.defaultRightBinding
        isBatching = true
        restoreAreas(stored)
        isBatching = false

        SettingsRefreshHub.shared.register(keys: [Settings.Gestures.swipeBindings.name]) { [weak self] keys in
            self?.reload(keys: keys)
        }

        // Observe toolbar custom-key changes so we can clear any swipe binding
        // that referenced a now-deleted custom key. Without this the recognizer
        // would stay enabled and silently consume the gesture. Singleton lives
        // for the app's lifetime so we don't track the observer for removal.
        NotificationCenter.default.addObserver(
            forName: KeyboardToolbarManager.layoutDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearOrphanedReferences()
            }
        }
    }

    /// Reset any `customKeyRef` binding whose target has been deleted from
    /// KeyboardToolbarManager. Called whenever the toolbar layout changes.
    private func clearOrphanedReferences() {
        let manager = KeyboardToolbarManager.shared
        var areas = areaBindings
        for (area, bindings) in areas {
            if case .customKeyRef(let id) = bindings.left, manager.customKey(for: id) == nil {
                areas[area]?.left = .preset(.none)
            }
            if case .customKeyRef(let id) = bindings.right, manager.customKey(for: id) == nil {
                areas[area]?.right = .preset(.none)
            }
        }
        if areas != areaBindings { areaBindings = areas }
        if case .customKeyRef(let id) = leftBinding, manager.customKey(for: id) == nil {
            leftBinding = .preset(.none)
        }
        if case .customKeyRef(let id) = rightBinding, manager.customKey(for: id) == nil {
            rightBinding = .preset(.none)
        }
    }

    // MARK: - Public API

    func binding(for direction: SwipeDirection, area: TerminalSwipeArea? = nil) -> SwipeGestureBinding {
        if let area, let bindings = areaBindings[area] {
            return direction == .left ? bindings.left : bindings.right
        }
        switch direction {
        case .left: return leftBinding
        case .right: return rightBinding
        }
    }

    func setBinding(_ binding: SwipeGestureBinding, for direction: SwipeDirection, area: TerminalSwipeArea? = nil) {
        if let area {
            switch direction {
            case .left: areaBindings[area, default: AreaBindings()].left = binding
            case .right: areaBindings[area, default: AreaBindings()].right = binding
            }
            return
        }
        switch direction {
        case .left: leftBinding = binding
        case .right: rightBinding = binding
        }
    }

    func color(for area: TerminalSwipeArea) -> Color {
        areaBindings[area]?.color.flatMap { Color(hex: $0) }
            ?? Color(hue: area.hue, saturation: 0.75, brightness: 1)
    }

    func setColor(_ color: Color, for area: TerminalSwipeArea) {
        areaBindings[area, default: AreaBindings()].color = color.hexString
    }

    /// Set both bindings in one operation. Saves and posts the change
    /// notification once instead of twice — important so the gesture
    /// recognizer doesn't rebuild itself in the middle of the update.
    func setBindings(left: SwipeGestureBinding, right: SwipeGestureBinding) {
        guard left != leftBinding || right != rightBinding else { return }
        isBatching = true
        leftBinding = left
        rightBinding = right
        isBatching = false
        save()
    }

    /// Swap the left and right bindings.
    func swapBindings() {
        setBindings(left: rightBinding, right: leftBinding)
    }

    func resetToDefaults() {
        isBatching = true
        restoreAreas(nil)
        leftBinding = Self.defaultLeftBinding
        rightBinding = Self.defaultRightBinding
        isBatching = false
        save()
    }

    // MARK: - Persistence

    private struct StoredBindings: Codable {
        let left: SwipeGestureBinding
        let right: SwipeGestureBinding
        var separateAreasEnabled: Bool?
        // The half, then the swipe's direction. Builds without a grid read only these.
        var topLeft: SwipeGestureBinding?
        var topRight: SwipeGestureBinding?
        var bottomLeft: SwipeGestureBinding?
        var bottomRight: SwipeGestureBinding?
        var grid: TerminalSwipeGrid?
        var areas: [StoredArea]?
        var showsAreas: Bool?
        var showsAllAreas: Bool?
    }

    private struct StoredArea: Codable {
        let area: TerminalSwipeArea
        let bindings: AreaBindings
    }

    private static let halves = TerminalSwipeGrid(rows: 2, columns: 1)

    private func restoreAreas(_ stored: StoredBindings?) {
        grid = stored?.grid ?? (stored?.separateAreasEnabled == true ? Self.halves : TerminalSwipeGrid())
        let limits = TerminalSwipeGrid.limits
        grid.rows = min(max(grid.rows, limits.lowerBound), limits.upperBound)
        grid.columns = min(max(grid.columns, limits.lowerBound), limits.upperBound)
        showsAreas = stored?.showsAreas ?? false
        showsAllAreas = stored?.showsAllAreas ?? false
        if let areas = stored?.areas {
            areaBindings = Dictionary(areas.map { ($0.area, $0.bindings) }, uniquingKeysWith: { $1 })
        } else if let stored, stored.separateAreasEnabled != nil {
            let halves = Self.halves.areas
            areaBindings = [
                halves[0]: AreaBindings(left: stored.topLeft ?? stored.left, right: stored.topRight ?? stored.right),
                halves[1]: AreaBindings(left: stored.bottomLeft ?? stored.left, right: stored.bottomRight ?? stored.right),
            ]
        } else {
            areaBindings = [:]
        }
    }

    /// Re-reads owned keys after an external batch (iCloud, restore, config file).
    func reload(keys: Set<String>) {
        guard keys.contains(Settings.Gestures.swipeBindings.name) else { return }
        isBatching = true
        let stored = Self.load()
        restoreAreas(stored)
        leftBinding = stored?.left ?? Self.defaultLeftBinding
        rightBinding = stored?.right ?? Self.defaultRightBinding
        isBatching = false
        NotificationCenter.default.post(name: Self.bindingsDidChangeNotification, object: nil)
    }

    private func save() {
        let top = grid.areas.first.flatMap { areaBindings[$0] }
        let bottom = grid.areas.last.flatMap { areaBindings[$0] }
        let stored = StoredBindings(left: leftBinding, right: rightBinding,
            separateAreasEnabled: grid.rows > 1,
            topLeft: top?.left, topRight: top?.right, bottomLeft: bottom?.left, bottomRight: bottom?.right,
            grid: grid, areas: areaBindings.map { StoredArea(area: $0.key, bindings: $0.value) },
            showsAreas: showsAreas, showsAllAreas: showsAllAreas)
        do {
            let data = try JSONEncoder().encode(stored)
            SettingsStore.shared.set(Settings.Gestures.swipeBindings, data)
        } catch {
            Self.logger.error("Failed to save swipe gesture bindings: \(error.localizedDescription)")
        }
        NotificationCenter.default.post(name: Self.bindingsDidChangeNotification, object: nil)
    }

    private static func load() -> StoredBindings? {
        guard let data = SettingsStore.shared.get(Settings.Gestures.swipeBindings) else { return nil }
        do {
            return try JSONDecoder().decode(StoredBindings.self, from: data)
        } catch {
            logger.error("Failed to load swipe gesture bindings: \(error.localizedDescription)")
            return nil
        }
    }
}
