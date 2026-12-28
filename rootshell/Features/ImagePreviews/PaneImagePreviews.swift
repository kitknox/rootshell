//
//  PaneImagePreviews.swift
//  rootshell
//
//  The images of the agent in one pane, until the pane closes. Its log is read
//  when its screen or status says something was looked at, and when the
//  gallery opens; nothing runs in between.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

struct PaneImageEntry: Identifiable, Equatable {
    enum State: Equatable {
        case listed
        case loading
        case ready(URL)
        case failed
        case tooLarge
    }

    let id = UUID()
    let image: AgentImage
    /// `PaneImageHost.identity` of the machine its log is on.
    let origin: String
    var state = State.listed

    var name: String { image.name }

    var file: URL? {
        if case .ready(let url) = state { return url }
        return nil
    }
}

@MainActor
final class PaneImagePreviews {
    /// More new images than this at once are listed, not fetched.
    private static let automaticCount = 8
    /// Small enough that pictures keep coming on a slow link.
    private static let batchBytes: Int64 = 1024 * 1024
    private static let automaticLimit: Int64 = 50 * 1024 * 1024
    private static let requestedLimit: Int64 = 200 * 1024 * 1024
    private static let cacheLimit: Int64 = 300 * 1024 * 1024
    private static let maxEntries = 500
    /// Between two looks at the log.
    private static let interval: Duration = .seconds(2)
    /// An image this recent at the first look is one being shown now.
    private static let recent: TimeInterval = 30

    /// Oldest first.
    private(set) var entries: [PaneImageEntry] = []
    /// The newest image and its thumbnail, while the pane should show it.
    private(set) var announced: (id: UUID, thumbnail: UIImage)?
    /// When it goes away, from the first time it was on screen. Kept here since
    /// a split or a zoom gives the pane a new view.
    var announcementEnd: Date?
    /// Told of every change, for the gallery.
    var onChange: (() -> Void)?
    /// Entries the gallery is showing, which keep their copies.
    var onScreen: Set<UUID> = []
    private(set) var isClosed = false
    /// The host has no Perl to read logs with.
    private(set) var isUnsupported = false

    private weak var terminal: Ghostty.TerminalView?
    private let folder: URL
    /// The machine `log` is on.
    private var origin = ""
    private var log = ""
    private var offset: Int64 = 0
    private var known: Set<String> = []
    private var lookup: Task<Void, Never>?
    private var isLookupDue = false
    private var fetches: [UUID: Task<Void, Never>] = [:]
    /// Waiting for their turn, next first.
    private var queue: [UUID] = []
    /// Opened by the user, so nothing but closing stops them.
    private var requested: Set<UUID> = []
    /// Fetched because they are new, so they are announced.
    private var announcing: Set<UUID> = []
    private let thumbnails = NSCache<NSUUID, UIImage>()
    private var cues: Set<String>?
    private var wasWorking = false

    init(terminal: Ghostty.TerminalView) {
        self.terminal = terminal
        folder = PaneImageCenter.cacheRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        PaneImageCenter.shared.register(self)
        thumbnails.totalCostLimit = 64 * 1024 * 1024
    }

    func entry(_ id: UUID) -> PaneImageEntry? { entries.first { $0.id == id } }

    // MARK: - When to look

    /// The agent's screen, as detection just read it. A line about a file or an
    /// image that wasn't there before is worth a look.
    func noteRows(_ rows: [String]) {
        let current = Set(rows.filter(Self.isCue))
        let isNew = cues.map { !current.isSubset(of: $0) } ?? true
        cues = current
        if isNew { look() }
    }

    /// The pane's status as published. So is the end of a turn.
    func noteStatus(isWorking: Bool) {
        defer { wasWorking = isWorking }
        if wasWorking, !isWorking { look() }
    }

    nonisolated static func isCue(_ row: String) -> Bool {
        guard let start = row.firstIndex(where: \.isLetter) else { return false }
        let row = row[start...].lowercased()
        return ["read", "view", "generat", "screenshot"].contains { row.hasPrefix($0) }
            || [".png", ".jpg", ".jpeg", ".webp", ".gif"].contains { row.contains($0) }
    }

    /// Looks now, or once more after the look under way.
    func look() {
        guard !isClosed else { return }
        isLookupDue = true
        guard lookup == nil, !PaneImageCenter.shared.isPaused else { return }
        lookup = Task { [weak self] in
            while let self, self.isLookupDue, !Task.isCancelled, !PaneImageCenter.shared.isPaused {
                self.isLookupDue = false
                await self.update()
                try? await Task.sleep(for: Self.interval)
            }
            self?.lookup = nil
        }
    }

    /// Back from the background.
    func resume() {
        if isLookupDue { look() }
        readNext()
    }

    // MARK: - Reading the log

    func update() async {
        guard let terminal, !isClosed, let host = PaneImageHost(for: terminal) else { return }
        if host.identity != origin {
            origin = host.identity
            log = ""
            offset = 0
            isUnsupported = false
            // What wasn't fetched is out of reach now. Back there, its log lists it again.
            queue = []
            entries.removeAll { $0.file == nil }
            known = Set(entries.map { Self.key($0.image, on: $0.origin) })
            onChange?()
        }
        guard !isUnsupported else { return }
        let origin = origin
        let reply = await host.list(after: log, offset: offset, screen: Self.screen(of: terminal))
        guard !isClosed, origin == self.origin else { return }
        switch reply {
        case .noPerl: isUnsupported = true
        case .noAgent, nil: break
        case .listing(let listing): take(listing)
        }
    }

    private static func key(_ image: AgentImage, on origin: String) -> String {
        "\(origin)\n\(image.path)\n\(image.tag)\n\(image.size)"
    }

    /// What the pane shows now, to tell its agent from others by.
    private static func screen(of terminal: Ghostty.TerminalView) -> [String] {
        guard let surface = terminal.surface, let size = terminal.surfaceSize, size.rows > 0, size.columns > 0 else { return [] }
        var isBusy = false
        let text = Ghostty.Surface.tryReadBottomRows(
            min(60, Int(size.rows)), gridRows: Int(size.rows), cols: Int(size.columns), surface: surface, busy: &isBusy)
        return (text ?? "").split(separator: "\n").map(String.init)
    }

    private func take(_ listing: AgentImageLog.Listing) {
        let isFirstLook = listing.log != log
        log = listing.log
        offset = listing.next
        // An agent opens the same picture again and again.
        let fresh = listing.images.filter { known.insert(Self.key($0, on: origin)).inserted }
        guard !fresh.isEmpty else { return }
        let added = fresh.map { PaneImageEntry(image: $0, origin: origin) }
        entries += added
        if isFirstLook {
            // A log listed again fills in around the images kept from before.
            entries = entries.enumerated().sorted { ($0.element.image.date, $0.offset) < ($1.element.image.date, $1.offset) }.map(\.element)
        }
        if entries.count > Self.maxEntries {
            let excess = entries.prefix(entries.count - Self.maxEntries).filter { !onScreen.contains($0.id) }
            excess.forEach(removeCopy)
            entries.removeAll { entry in excess.contains { $0.id == entry.id } }
        }
        let new = added.filter { !isFirstLook || listing.now.timeIntervalSince($0.image.date) < Self.recent }
        if !isConstrained {
            let ids = new.suffix(Self.automaticCount).map(\.id)
            announcing.formUnion(ids)
            want(ids)
        }
        onChange?()
    }

    // MARK: - Fetching

    /// Loads the image the user is looking at, whatever its size, at once.
    func load(_ id: UUID) {
        guard let entry = entry(id) else { return }
        switch entry.state {
        case .ready, .tooLarge: return
        case .loading where !queue.contains(id):
            // Under way unasked; from here on it is wanted.
            requested.insert(id)
            return
        case .listed, .failed, .loading: break
        }
        guard entry.image.size <= Self.requestedLimit else { return set(.tooLarge, for: id) }
        queue.removeAll { $0 == id }
        requested.insert(id)
        read([id])
    }

    /// Loads these when their turn comes, unless they are large or the network
    /// is not to be used.
    func want(_ ids: [UUID]) {
        guard !isClosed, !isConstrained else { return }
        let added = ids.filter { id in entry(id).map { $0.state == .listed && $0.image.size <= Self.automaticLimit } ?? false }
        guard !added.isEmpty else { return }
        queue += added
        for index in entries.indices where added.contains(entries[index].id) { entries[index].state = .loading }
        onChange?()
        readNext()
    }

    /// Low Data Mode, and the pane's machine is over the network.
    private var isConstrained: Bool {
        guard NetworkReachabilityMonitor.shared.isConstrained else { return false }
        return terminal.flatMap { PaneImageHost(for: $0) }?.usesNetwork != false
    }

    /// Scrolled past before their turn came.
    func unwant(_ ids: [UUID]) {
        let removed = Set(ids).intersection(queue).subtracting(announcing)
        guard !removed.isEmpty else { return }
        queue.removeAll(where: removed.contains)
        for index in entries.indices where removed.contains(entries[index].id) { entries[index].state = .listed }
    }

    /// One batch from the queue at a time.
    private var isReadingQueue = false

    private func readNext() {
        guard !isReadingQueue, !queue.isEmpty, !isClosed, !PaneImageCenter.shared.isPaused else { return }
        // What nobody asked for stays in the log if the network changed meanwhile.
        guard !isConstrained else {
            announcing = []
            unwant(queue)
            onChange?()
            return
        }
        var batch: [UUID] = [], bytes: Int64 = 0
        for id in queue.prefix(16) {
            guard let entry = entry(id) else { continue }
            let size = entry.image.size
            guard batch.isEmpty || entry.origin == self.entry(batch[0])?.origin,
                  batch.isEmpty || bytes + size <= Self.batchBytes else { break }
            batch.append(id)
            bytes += size
        }
        queue.removeAll { batch.contains($0) || entry($0) == nil }
        guard !batch.isEmpty else { return }
        isReadingQueue = true
        read(batch) { [weak self] in
            self?.isReadingQueue = false
            self?.readNext()
        }
    }

    /// Whether to go on with these, asked before each part of a large one.
    private func mayRead(_ ids: [UUID]) -> Bool {
        !requested.isDisjoint(with: ids) || !isConstrained && !PaneImageCenter.shared.isPaused
    }

    private func read(_ ids: [UUID], then finish: (() -> Void)? = nil) {
        let images = ids.compactMap { entry($0)?.image }
        guard images.count == ids.count, let origin = ids.first.flatMap(entry)?.origin else {
            finish?()
            return
        }
        ids.forEach { set(.loading, for: $0) }
        let key = UUID()
        fetches[key] = Task { [weak self, folder] in
            let host = self?.terminal.flatMap { PaneImageHost(for: $0) }
            // Another machine has nothing to do with these; back on theirs, they load.
            let data = host?.identity == origin ? await host?.read(images, while: { self?.mayRead(ids) ?? false }) ?? images.map { _ in nil } : images.map { _ in nil }
            for (id, (image, data)) in zip(ids, zip(images, data)) {
                let file = if let data { await Self.save(data, named: image.name, in: folder) } else { URL?.none }
                guard let self, !self.isClosed else {
                    // Closing deleted the folder, and saving made it again.
                    try? FileManager.default.removeItem(at: folder)
                    return
                }
                guard self.entry(id) != nil else {
                    if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    continue
                }
                if let file {
                    self.set(.ready(file), for: id)
                } else if self.mayRead([id]) {
                    self.set(.failed, for: id)
                } else if self.isConstrained {
                    self.set(.listed, for: id)
                } else {
                    // Stopped for the background: next when the app is back.
                    self.queue.insert(id, at: 0)
                }
                self.requested.remove(id)
                if let file, self.announcing.remove(id) != nil { await self.announce(id, file: file) }
            }
            guard let self, !self.isClosed else { return }
            self.fetches[key] = nil
            self.trim(keeping: ids)
            finish?()
        }
    }

    // MARK: - Thumbnails

    func cachedThumbnail(_ id: UUID) -> UIImage? { thumbnails.object(forKey: id as NSUUID) }

    /// Nil when the image isn't here or can't be drawn.
    func thumbnail(_ id: UUID) async -> UIImage? {
        if let cached = cachedThumbnail(id) { return cached }
        guard let file = entry(id)?.file, let image = await PaneImageThumbnail.make(for: file, points: 220) else { return nil }
        thumbnails.setObject(image, forKey: id as NSUUID, cost: Int(image.size.width * image.size.height * image.scale * image.scale) * 4)
        return image
    }

    private func set(_ state: PaneImageEntry.State, for id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state != state else { return }
        entries[index].state = state
        onChange?()
    }

    /// Shown and shared under its own name. A log may hold it in another format
    /// than the file had, so the extension follows the bytes.
    @concurrent private nonisolated static func save(_ data: Data, named name: String, in folder: URL) async -> URL? {
        let home = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let kinds: [([UInt8], String)] = [([0x89, 0x50, 0x4E, 0x47], "png"), ([0xFF, 0xD8, 0xFF], "jpg"), (Array("GIF8".utf8), "gif")]
        var file = home.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        if let kind = kinds.first(where: { data.starts(with: $0.0) })?.1, file.pathExtension.lowercased() != kind,
           kind != "jpg" || file.pathExtension.lowercased() != "jpeg" {
            file = file.deletingPathExtension().appendingPathExtension(kind)
        }
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        } catch { return nil }
    }

    private func announce(_ id: UUID, file: URL) async {
        guard entries.last(where: { $0.file != nil })?.id == id, onChange == nil,
              let thumbnail = await PaneImageThumbnail.make(for: file, points: 96),
              !isClosed, onChange == nil, entries.last(where: { $0.file != nil })?.id == id else { return }
        announced = (id, thumbnail)
        announcementEnd = nil
        terminal?.enclosingTerminalScrollView?.updateImageStack()
    }

    /// Drops the oldest copies over the limit. The log still has them.
    private func trim(keeping ids: [UUID]) {
        var bytes = entries.reduce(Int64(0)) { $0 + ($1.file == nil ? 0 : $1.image.size) }
        for index in entries.indices where bytes > Self.cacheLimit {
            let entry = entries[index]
            guard entry.file != nil, !ids.contains(entry.id), entry.id != announced?.id, !onScreen.contains(entry.id) else { continue }
            removeCopy(entry)
            entries[index].state = .listed
            bytes -= entry.image.size
        }
    }

    private func removeCopy(_ entry: PaneImageEntry) {
        if let file = entry.file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    // MARK: -

    func dismissAnnouncement() {
        announced = nil
    }

    /// The pane closed or the setting went off.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        lookup?.cancel()
        fetches.values.forEach { $0.cancel() }
        announced = nil
        terminal?.enclosingTerminalScrollView?.updateImageStack()
        onChange?()
        let folder = folder
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }
}
