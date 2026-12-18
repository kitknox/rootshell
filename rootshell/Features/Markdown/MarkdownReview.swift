import CryptoKit
import Foundation

nonisolated struct MarkdownNote: Codable, Identifiable, Equatable {
    struct Reply: Codable, Equatable {
        let author: String
        let text: String
        var created = Date.now
    }

    let id: UUID
    var line: Int
    var end: Int
    var quote: String
    var revision: String
    var context: String
    var heading: String
    var text: String
    let author: String
    var replies: [Reply] = []
    var created = Date.now
    var resolved = false
    var outdated = false

    var feedback: String {
        let state = outdated ? " (outdated)" : ""
        return "Line \(line)\(state) — \(heading)\n> \(quote)\n\(text)"
            + replies.map { "\n\($0.author): \($0.text)" }.joined()
    }
}

// Shared by readers of the same document revision. This actor builds the heading
// index and searches source lines away from the UI actor.
private actor MarkdownRevision {
    nonisolated struct Index: Sendable {
        let lines: [String]
        let headings: [Int]

        func heading(at line: Int) -> String {
            let i = headings[line]
            return i < 0 ? "" : String(lines[i].drop(while: { $0 == " " }))
        }

        init(_ source: String) {
            lines = source.components(separatedBy: "\n")
            var positions: [Int] = []
            positions.reserveCapacity(lines.count)
            var heading = -1
            var fence: (character: Character, width: Int)?
            for (i, line) in lines.enumerated() {
                defer { positions.append(heading) }
                let trimmed = line.drop(while: { $0 == " " })
                guard line.count - trimmed.count < 4, let first = trimmed.first else { continue }
                let run = trimmed.prefix(while: { $0 == first }).count
                if let current = fence {
                    if first == current.character, run >= current.width,
                        trimmed.dropFirst(run).allSatisfy(\.isWhitespace)
                    {
                        fence = nil
                    }
                } else if first == "`" || first == "~", run >= 3 {
                    fence = (first, run)
                } else if first == "#", run <= 6, trimmed.dropFirst(run).first?.isWhitespace != false {
                    heading = i
                }
            }
            headings = positions
        }

        // KMP handles overlapping multi-line contexts in linear time. A unique
        // occurrence wins even if its heading changed. Otherwise require a
        // unique match under the original heading.
        func find(_ context: String, heading: String) -> Int? {
            let pattern = context.components(separatedBy: "\n")
            var prefix = Array(repeating: 0, count: pattern.count)
            var j = 0
            for i in pattern.indices.dropFirst() {
                while j > 0 && pattern[i] != pattern[j] { j = prefix[j - 1] }
                if pattern[i] == pattern[j] { j += 1 }
                prefix[i] = j
            }
            var first: Int?
            var multiple = false
            var preferred: Int?
            var lastHeading = -2
            var matchesHeading = false
            j = 0
            for i in lines.indices {
                while j > 0 && lines[i] != pattern[j] { j = prefix[j - 1] }
                if lines[i] == pattern[j] { j += 1 }
                guard j == pattern.count else { continue }
                let start = i + 1 - j
                j = prefix[j - 1]
                if first == nil { first = start } else { multiple = true }
                if headings[start] != lastHeading {
                    lastHeading = headings[start]
                    matchesHeading = !heading.isEmpty && self.heading(at: start) == heading
                }
                if matchesHeading {
                    if preferred != nil { return nil }
                    preferred = start
                } else if multiple && heading.isEmpty {
                    return nil
                }
            }
            return multiple ? preferred : first
        }
    }

    private let source: String
    private lazy var index = Index(source)
    private struct Anchor: Hashable {
        let context: String
        let heading: String
    }
    private var matches: [Anchor: Int] = [:]

    init(_ source: String) { self.source = source }

    func project(_ original: [MarkdownNote], digest: String) -> (Index, [MarkdownNote]) {
        var notes = original
        var active: [Anchor: Int] = [:]
        for i in notes.indices where notes[i].revision != digest {
            let key = Anchor(context: notes[i].context, heading: notes[i].heading)
            let start = active[key] ?? matches[key] ?? index.find(key.context, heading: key.heading) ?? -1
            active[key] = start
            notes[i].outdated = start < 0
            if start >= 0 {
                notes[i].end = start + 1 + (notes[i].end - notes[i].line)
                notes[i].line = start + 1
                notes[i].revision = digest
            }
        }
        matches = active
        return (index, notes)
    }
}

/// One writer per document. Each view reanchors this stored snapshot to
/// its own rendered revision and owns its own remote sharing permission.
@MainActor
private final class MarkdownReviewStore {
    private static let stores = NSMapTable<NSString, MarkdownReviewStore>.strongToWeakObjects()
    static func store(for key: String) -> MarkdownReviewStore {
        if let store = stores.object(forKey: key as NSString) { return store }
        let store = MarkdownReviewStore(key: key)
        stores.setObject(store, forKey: key as NSString)
        return store
    }

    private let revisions = NSMapTable<NSString, MarkdownRevision>.strongToWeakObjects()
    private(set) var version = 0

    func revision(_ digest: String, source: String) -> MarkdownRevision {
        if let existing = revisions.object(forKey: digest as NSString) { return existing }
        let value = MarkdownRevision(source)
        revisions.setObject(value, forKey: digest as NSString)
        return value
    }

    let readers = NSHashTable<MarkdownReview>.weakObjects()
    private let url: URL
    private(set) var notes: [MarkdownNote] = []
    private var loadFailure: Error?

    init(key: String) {
        url = URL.applicationSupportDirectory.appending(path: "MarkdownReviews")
            .appending(path: MarkdownReview.digest(key) + ".json")
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                notes = try JSONDecoder().decode([MarkdownNote].self, from: Data(contentsOf: url))
            } catch {
                loadFailure = error
            }
        }
    }

    func save(_ next: [MarkdownNote]) throws {
        if let loadFailure { throw loadFailure }
        let data = try JSONEncoder().encode(next)
        guard data.count < 512 * 1024 else { throw RexActionFailure.refused(String(localized: "Review is too large")) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        version += 1
        notes = next
        for reader in readers.allObjects { reader.reloadNotes() }
    }
}

@MainActor
final class MarkdownReview {
    private let store: MarkdownReviewStore
    private(set) var notes: [MarkdownNote] = []
    private var document: MarkdownRevision?
    private var index: MarkdownRevision.Index?
    private var projection: Task<Void, Never>?
    private(set) var revision = ""
    var didChange: (() -> Void)?

    init(key: String) {
        store = .store(for: key)
        store.readers.add(self)
    }

    fileprivate func reloadNotes() {
        guard let document else { return }
        projection?.cancel()
        let snapshot = store.notes
        let digest = revision
        // Publish edits and replies synchronously for the action response.
        // Only a new or moved anchor from another revision needs a search.
        let previous = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var needsProjection = false
        notes = snapshot.map { saved in
            guard saved.revision != digest else { return saved }
            var note = saved
            if let prior = previous[saved.id], prior.context == saved.context, prior.heading == saved.heading,
                prior.revision == digest
            {
                note.line = prior.line
                note.end = prior.end
                note.revision = digest
            } else {
                note.outdated = true
                needsProjection = true
            }
            return note
        }
        didChange?()
        guard needsProjection else { return }
        projection = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let (_, projected) = await document.project(snapshot, digest: digest)
            guard !Task.isCancelled, let self, self.document === document else { return }
            notes = projected
            didChange?()
        }
    }

    nonisolated static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @concurrent nonisolated private static func sourceDigest(_ source: String) async -> String {
        digest(source)
    }

    func update(_ source: String) async throws {
        let digest = await Self.sourceDigest(source)
        if digest == revision { return }
        let next = store.revision(digest, source: source)
        while true {
            try Task.checkCancellation()
            let version = store.version
            let (index, projected) = await next.project(store.notes, digest: digest)
            try Task.checkCancellation()
            guard version == store.version else { continue }
            projection?.cancel()
            document = next
            self.index = index
            revision = digest
            notes = projected
            return
        }
    }

    func change(
        _ action: String, id: String, line: Int, end: Int, quote: String,
        text: String, author: String
    ) throws {

        let invalid = RexActionFailure.refused(String(localized: "Invalid review selection or comment"))
        guard text.utf8.count <= 16384, quote.utf8.count <= 32768 else { throw invalid }
        var next = store.notes
        let index = next.firstIndex { $0.id.uuidString == id }
        switch action {
        case "comment", "attach":
            guard let source = self.index, line > 0, end >= line, end <= source.lines.count else { throw invalid }
            let lines = source.lines
            let context = lines[(line - 1)..<end].joined(separator: "\n")
            guard context.utf8.count <= 65536 else {
                throw RexActionFailure.refused(String(localized: "Select a smaller passage (up to 64 KiB)."))
            }
            let heading = source.heading(at: line - 1)
            if action == "attach", let index {
                next[index].context = context
                next[index].line = line
                next[index].end = end
                next[index].quote = quote
                next[index].heading = heading
                next[index].revision = revision
                next[index].outdated = false
            } else if action == "comment" {
                next.append(
                    MarkdownNote(
                        id: UUID(), line: line, end: end, quote: quote.isEmpty ? context : quote,
                        revision: revision, context: context, heading: heading, text: text, author: author))
            } else {
                throw invalid
            }
        default:
            guard let index else { throw invalid }
            switch action {
            case "edit": next[index].text = text
            case "reply":
                guard !text.isEmpty else { throw invalid }
                next[index].replies.append(.init(author: author, text: text))
            case "delete": next.remove(at: index)
            case "resolve", "reopen": next[index].resolved = action == "resolve"
            default: throw invalid
            }
        }
        try store.save(next)
    }
}
