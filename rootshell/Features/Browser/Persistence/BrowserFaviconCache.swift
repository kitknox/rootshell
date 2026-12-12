//
//  BrowserFaviconCache.swift
//  rootshell
//
//  One small snapshot per persistent WebKit store (cookie jar and route).
//  Only normalized thumbnails and hashed origins go to disk.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import CryptoKit
import Foundation

@MainActor
final class BrowserFaviconCache {
    private nonisolated struct Entry: Codable, Sendable {
        let png: Data
        let savedAt: Date
    }

    // Order writes, reads from reopened sessions and website-data removal
    // even when the session that queued a write is already gone.
    private static let io = DispatchQueue(label: "BrowserFaviconCache", qos: .utility)
    private nonisolated static let capacity = 128
    private static let refreshInterval: TimeInterval = 7 * 24 * 3600
    private let storeID: UUID?
    @Published private var entries: [String: Entry] = [:]
    // Invalidate work that was waiting for disk, page discovery or a download.
    private(set) var generation: UInt64 = 0
    private(set) var restore: Task<Void, Never>?

    init(storeID: UUID?) {
        self.storeID = storeID
        guard let storeID else { return }
        restore = Task { [weak self] in
            let saved: [String: Entry] = await withCheckedContinuation { continuation in
                Self.io.async {
                    guard let file = Self.file(for: storeID),
                          let data = try? Data(contentsOf: file),
                          let entries = try? PropertyListDecoder().decode([String: Entry].self, from: data),
                          entries.count <= Self.capacity else {
                        continuation.resume(returning: [:])
                        return
                    }
                    continuation.resume(returning: entries)
                }
            }
            guard !Task.isCancelled else { return }
            self?.entries = saved
            self?.restore = nil
        }
    }

    private nonisolated static func file(for storeID: UUID) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BrowserFavicons", isDirectory: true)
            .appendingPathComponent(storeID.uuidString + ".plist")
    }

    private static func key(_ origin: String) -> String {
        Data(SHA256.hash(data: Data(origin.utf8))).base64EncodedString()
    }

    func publisher(for origin: String) -> AnyPublisher<Data?, Never> {
        let key = Self.key(origin)
        return $entries.map { $0[key]?.png }.removeDuplicates().eraseToAnyPublisher()
    }

    /// Keep showing the last good icon while a normal page visit refreshes it.
    func needsFetch(for origin: String, generation: UInt64, now: Date = Date()) -> Bool {
        guard generation == self.generation, restore == nil else { return false }
        guard let entry = entries[Self.key(origin)] else { return true }
        return now.timeIntervalSince(entry.savedAt) >= Self.refreshInterval
    }

    func store(_ png: Data, for origin: String) {
        let key = Self.key(origin)
        if entries[key] == nil, entries.count >= Self.capacity,
           let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt }) {
            entries[oldest.key] = nil
        }
        entries[key] = Entry(png: png, savedAt: Date())
        guard let storeID else { return }
        Self.io.async { [entries] in
            guard let file = Self.file(for: storeID),
                  let data = try? PropertyListEncoder().encode(entries) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func resetMemory() {
        generation &+= 1
        restore?.cancel()
        restore = nil
        entries.removeAll()
    }

    static func removeData(for stores: [UUID]) {
        io.async {
            for id in stores {
                if let file = file(for: id) { try? FileManager.default.removeItem(at: file) }
            }
        }
    }
}
