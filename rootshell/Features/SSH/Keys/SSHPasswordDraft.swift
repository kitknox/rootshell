import Foundation

/// A prefill is valid for one Keychain entry. Editing the field makes it
/// user input, even when a save is requested before the view refreshes.
struct SSHPasswordDraft {
    struct Revision: Equatable {
        let id: UUID
        let modified: Date

        init(_ entry: SSHSavedPassword) {
            id = entry.id
            modified = entry.lastModifiedDate
        }
    }

    private var source: Revision?
    var text = "" {
        didSet { source = nil }
    }

    init() {}

    init(prefilling value: String, entry: SSHSavedPassword) {
        text = value
        source = Revision(entry)
    }

    var isPrefilled: Bool { source != nil }

    func isStale(current: SSHSavedPassword?) -> Bool {
        isPrefilled && current.map(Revision.init) != source
    }

    func valueToSave(requested: Bool) -> String? {
        requested && !isPrefilled && !text.isEmpty ? text : nil
    }
}
