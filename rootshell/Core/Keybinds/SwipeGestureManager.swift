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

    var separateAreasEnabled = false {
        didSet { if !isBatching { save() } }
    }
    /// Also splits each half into a left and a right area.
    var separateSidesEnabled = false {
        didSet { if !isBatching { save() } }
    }
    /// Tints the area a swipe started in.
    var showsAreas = false {
        didSet { if !isBatching { save() } }
    }

    struct AreaBindings: Codable, Equatable {
        var left = SwipeGestureManager.defaultLeftBinding
        var right = SwipeGestureManager.defaultRightBinding
    }

    private var areaBindings: [TerminalSwipeArea: AreaBindings] = [:] {
        didSet { if !isBatching { save() } }
    }

    /// The separate areas, top to bottom. Empty while every swipe is shared.
    var activeAreas: [TerminalSwipeArea] {
        guard separateAreasEnabled else { return [] }
        return separateSidesEnabled ? TerminalSwipeArea.allCases : [.topLeft, .bottomLeft]
    }

    var activeTouchBindings: [SwipeGestureBinding] {
        separateAreasEnabled
            ? activeAreas.flatMap { [areaBinding(for: .left, area: $0), areaBinding(for: .right, area: $0)] }
            : [leftBinding, rightBinding]
    }

    private(set) var leftBinding: SwipeGestureBinding {
        didSet { if !isBatching { save() } }
    }

    private(set) var rightBinding: SwipeGestureBinding {
        didSet { if !isBatching { save() } }
    }

    var isCustomized: Bool {
        separateAreasEnabled || separateSidesEnabled || showsAreas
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
        if separateAreasEnabled, let area { return areaBinding(for: direction, area: area) }
        switch direction {
        case .left: return leftBinding
        case .right: return rightBinding
        }
    }

    private func areaBinding(for direction: SwipeDirection, area: TerminalSwipeArea) -> SwipeGestureBinding {
        let bindings = areaBindings[separateSidesEnabled ? area : area.half] ?? AreaBindings()
        return direction == .left ? bindings.left : bindings.right
    }

    func setBinding(_ binding: SwipeGestureBinding, for direction: SwipeDirection, area: TerminalSwipeArea? = nil) {
        if let area {
            // A whole half sets both its sides, so separating them later starts from it.
            let targets = separateSidesEnabled ? [area] : TerminalSwipeArea.allCases.filter { $0.half == area.half }
            var areas = areaBindings
            for target in targets {
                switch direction {
                case .left: areas[target, default: AreaBindings()].left = binding
                case .right: areas[target, default: AreaBindings()].right = binding
                }
            }
            areaBindings = areas
            return
        }
        switch direction {
        case .left: leftBinding = binding
        case .right: rightBinding = binding
        }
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
        // The half, then the swipe's direction. With separate sides, the left side.
        var topLeft: SwipeGestureBinding?
        var topRight: SwipeGestureBinding?
        var bottomLeft: SwipeGestureBinding?
        var bottomRight: SwipeGestureBinding?
        var separateSidesEnabled: Bool?
        var topRightSide: AreaBindings?
        var bottomRightSide: AreaBindings?
        var showsAreas: Bool?
    }

    private func restoreAreas(_ stored: StoredBindings?) {
        separateAreasEnabled = stored?.separateAreasEnabled ?? false
        separateSidesEnabled = stored?.separateSidesEnabled ?? false
        showsAreas = stored?.showsAreas ?? false
        let left = stored?.left ?? Self.defaultLeftBinding, right = stored?.right ?? Self.defaultRightBinding
        let top = AreaBindings(left: stored?.topLeft ?? left, right: stored?.topRight ?? right)
        let bottom = AreaBindings(left: stored?.bottomLeft ?? left, right: stored?.bottomRight ?? right)
        areaBindings = [
            .topLeft: top, .topRight: stored?.topRightSide ?? top,
            .bottomLeft: bottom, .bottomRight: stored?.bottomRightSide ?? bottom,
        ]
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
        let stored = StoredBindings(left: leftBinding, right: rightBinding,
            separateAreasEnabled: separateAreasEnabled,
            topLeft: areaBindings[.topLeft]?.left, topRight: areaBindings[.topLeft]?.right,
            bottomLeft: areaBindings[.bottomLeft]?.left, bottomRight: areaBindings[.bottomLeft]?.right,
            separateSidesEnabled: separateSidesEnabled, topRightSide: areaBindings[.topRight],
            bottomRightSide: areaBindings[.bottomRight], showsAreas: showsAreas)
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
