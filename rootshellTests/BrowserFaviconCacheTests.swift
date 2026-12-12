import Combine
import Foundation
import XCTest

nonisolated final class BrowserFaviconCacheTests: XCTestCase {
    private let origin = "https://example.org"
    private let icon = Data([1, 2, 3])

    @MainActor func testRestoredPaneReceivesIconWithoutNavigation() async {
        let id = UUID()
        defer { BrowserFaviconCache.removeData(for: [id]) }
        let first = BrowserFaviconCache(storeID: id)
        await first.restore?.value
        first.store(icon, for: origin)

        let reopened = BrowserFaviconCache(storeID: id)
        var received: [Data?] = []
        let subscription = reopened.publisher(for: origin).sink { received.append($0) }
        defer { subscription.cancel() }
        XCTAssertEqual(received, [nil])
        await reopened.restore?.value
        XCTAssertEqual(received, [nil, icon])
        XCTAssertFalse(reopened.needsFetch(for: origin, generation: reopened.generation))
        XCTAssertTrue(reopened.needsFetch(for: "https://example.org:8443", generation: reopened.generation))
        XCTAssertTrue(reopened.needsFetch(for: "http://example.org", generation: reopened.generation))

        reopened.store(Data([4]), for: "https://other.example.org")
        XCTAssertEqual(received, [nil, icon])
        reopened.resetMemory()
        XCTAssertEqual(received, [nil, icon, nil])
    }

    @MainActor func testStoresAreIsolatedAndRemovalWinsOverPendingWritesAndReads() async {
        let base = UUID(), route = UUID(), other = UUID()
        defer { BrowserFaviconCache.removeData(for: [base, route, other]) }
        for id in [base, route, other] {
            let cache = BrowserFaviconCache(storeID: id)
            await cache.restore?.value
            XCTAssertTrue(cache.needsFetch(for: origin, generation: cache.generation))
            cache.store(icon, for: origin)
        }
        let clearing = BrowserFaviconCache(storeID: base)
        let generation = clearing.generation
        let pending = clearing.restore
        clearing.resetMemory()
        BrowserFaviconCache.removeData(for: [base, route])
        await pending?.value
        XCTAssertFalse(clearing.needsFetch(for: origin, generation: generation))
        XCTAssertTrue(clearing.needsFetch(for: origin, generation: clearing.generation))
        for id in [base, route, other] {
            let reopened = BrowserFaviconCache(storeID: id)
            await reopened.restore?.value
            XCTAssertEqual(reopened.needsFetch(for: origin, generation: reopened.generation), id != other)
        }
    }

    @MainActor func testStaleIconRemainsVisibleUntilReplaced() {
        let cache = BrowserFaviconCache(storeID: nil)
        cache.store(icon, for: origin)
        let later = Date().addingTimeInterval(8 * 24 * 3600)
        XCTAssertTrue(cache.needsFetch(for: origin, generation: cache.generation, now: later))

        var received: [Data?] = []
        let subscription = cache.publisher(for: origin).sink { received.append($0) }
        defer { subscription.cancel() }
        XCTAssertEqual(received, [icon])
        let replacement = Data([4])
        cache.store(replacement, for: origin)
        XCTAssertEqual(received, [icon, replacement])
    }

    @MainActor func testPrivateIconsAreOnlySharedWithinTheLiveSession() {
        let cache = BrowserFaviconCache(storeID: nil)
        XCTAssertNil(cache.restore)
        var received: [Data?] = []
        let subscription = cache.publisher(for: origin).sink { received.append($0) }
        defer { subscription.cancel() }
        cache.store(icon, for: origin)
        XCTAssertEqual(received, [nil, icon])
        let other = BrowserFaviconCache(storeID: nil)
        XCTAssertTrue(other.needsFetch(for: origin, generation: other.generation))
    }
}
