//
//  ToolbarKeyCatalog.swift
//  rootshell
//
//  Every built-in and custom key, grouped by kind and searchable, for the
//  sheets that pick one.
//

import Foundation

struct ToolbarKeyGroup: Identifiable {
    let title: String
    let slots: [KeySlot]
    /// Ends in a row that makes a new custom key.
    var offersNew = false
    var id: String { title }

    @MainActor
    static func all(for context: ToolbarContext, manager: KeyboardToolbarManager, matching search: String,
                    where isIncluded: (KeyID) -> Bool = { _ in true }) -> [ToolbarKeyGroup] {
        let builtIn = KeyID.allCases.filter { $0.isAvailable(in: context) && isIncluded($0) }
        func keys(_ categories: KeyID.KeyCategory...) -> [KeySlot] {
            builtIn.filter { categories.contains($0.category) }.map(KeySlot.builtIn)
        }
        let all = [
            ToolbarKeyGroup(title: String(localized: "Custom Keys"), slots: manager.customKeys.map { .custom($0.id) },
                            offersNew: true),
            ToolbarKeyGroup(title: String(localized: "Modifiers"), slots: keys(.modifier)),
            ToolbarKeyGroup(title: String(localized: "Navigation"), slots: keys(.special, .navigation)),
            ToolbarKeyGroup(title: String(localized: "Actions"), slots: keys(.action, .toggle)),
            ToolbarKeyGroup(title: String(localized: "Symbols"), slots: keys(.symbol)),
        ].filter { $0.offersNew || !$0.slots.isEmpty }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        func matches(_ slot: KeySlot) -> Bool {
            ToolbarKeyChip.label(for: slot, manager: manager).localizedCaseInsensitiveContains(query)
                || slot.keyID?.keyValue.localizedCaseInsensitiveContains(query) == true
        }
        return all.map { ToolbarKeyGroup(title: $0.title, slots: $0.slots.filter(matches)) }.filter { !$0.slots.isEmpty }
    }
}
