//
//  WindowFocusRegistry.swift
//  rootshell
//
//  Tracks per-window focus state for routing commands and focus updates.
//

import UIKit

@MainActor
final class WindowFocusRegistry {
    static let shared = WindowFocusRegistry()
    static let pinPresenterAvailable = Notification.Name("rootshell.pinPresenterAvailable")

    private var keyStateBySceneId: [String: Bool] = [:]
    private var lastKeySceneId: String?
    /// Survives the app losing key status; cleared only when its scene goes away.
    private var mostRecentKeySceneId: String?

    private init() {}

    func update(sceneSessionId: String, isKey: Bool) {
        guard !sceneSessionId.isEmpty else { return }
        let previous = activeSceneSessionId()
        defer { notifyIfActiveSceneChanged(from: previous) }
        let isNewScene = keyStateBySceneId.updateValue(isKey, forKey: sceneSessionId) == nil
        if isKey {
            lastKeySceneId = sceneSessionId
            mostRecentKeySceneId = sceneSessionId
        } else if lastKeySceneId == sceneSessionId {
            lastKeySceneId = keyStateBySceneId.first(where: { $0.value })?.key
        }
        if isNewScene || isKey {
            NotificationCenter.default.post(name: Self.pinPresenterAvailable, object: nil)
        }
    }

    func hasMainView(in sceneID: String) -> Bool {
        keyStateBySceneId[sceneID] != nil
    }

    func remove(sceneSessionId: String) {
        guard !sceneSessionId.isEmpty else { return }
        let previous = activeSceneSessionId()
        defer { notifyIfActiveSceneChanged(from: previous) }
        keyStateBySceneId.removeValue(forKey: sceneSessionId)
        if mostRecentKeySceneId == sceneSessionId {
            mostRecentKeySceneId = nil
        }
        if lastKeySceneId == sceneSessionId {
            lastKeySceneId = keyStateBySceneId.first(where: { $0.value })?.key
        }
    }

    func activeSceneSessionId() -> String? {
        if let lastKeySceneId, keyStateBySceneId[lastKeySceneId] == true {
            return lastKeySceneId
        }
        return keyStateBySceneId.first(where: { $0.value })?.key
    }

    /// Several scenes can be foreground-active with their own UIKit key window.
    /// Resolve focus once per prompt so a later focus change cannot duplicate it.
    func securityKeyPromptWindow(where canPresent: (String) -> Bool = { _ in true }) -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { scene in
                #if STANDALONE && targetEnvironment(macCatalyst)
                if CatalystSceneDelegate.isVisorScene(scene), !VisorController.shared.isVisible {
                    return false
                }
                #endif
                return scene.keyWindow != nil && canPresent(scene.session.persistentIdentifier)
            }
        // CoreNFC can finish closing before UIKit reactivates the scene.
        let active = scenes.filter { $0.activationState == .foregroundActive }
        let candidates = active.isEmpty ? scenes.filter { $0.activationState == .foregroundInactive } : active
        if let id = activeSceneSessionId(),
           let scene = candidates.first(where: { $0.session.persistentIdentifier == id }) {
            return scene.keyWindow
        }
        // The focus reporter can still be attaching during launch.
        if let focused = candidates.first(where: { scene in
            #if targetEnvironment(macCatalyst)
            return WindowAccessor.keyState(forSceneSessionId: scene.session.persistentIdentifier) == true
            #else
            return scene.keyWindow?.traitCollection.activeAppearance == .active
            #endif
        }) {
            return focused.keyWindow
        }
        // Agent requests can arrive while another app owns keyboard focus.
        if let recent = candidates.first(where: { $0.session.persistentIdentifier == mostRecentKeySceneId }) {
            return recent.keyWindow
        }
        return candidates.min { $0.session.persistentIdentifier < $1.session.persistentIdentifier }?.keyWindow
    }

    /// Recheck the editor and browser shortcuts that follow the focused scene.
    private func notifyIfActiveSceneChanged(from previous: String?) {
        guard activeSceneSessionId() != previous else { return }
        MenuShortcutState.shared.refreshFocusedSceneShortcuts()
    }

    /// The key scene, or the last one that was key while another app is active.
    func mostRecentKeySceneSessionId() -> String? {
        activeSceneSessionId() ?? mostRecentKeySceneId
    }
}
