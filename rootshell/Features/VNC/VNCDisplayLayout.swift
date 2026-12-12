import CoreGraphics

/// A physical Mac desktop, in server order. A nil selection means the
/// framebuffer contains the whole desktop, including any gaps.
nonisolated struct VNCDisplayLayout: Equatable, Sendable {
    struct Display: Equatable, Identifiable, Sendable {
        let id: UInt32
        let frame: CGRect
    }

    let displays: [Display]
    let selectedID: UInt32?

    enum Change: Equatable {
        case none
        case select(UInt32)
        case reconnect(UInt32?)
    }

    func change(to id: UInt32?, preferredID: UInt32?) -> Change {
        if let id {
            guard displays.contains(where: { $0.id == id }) else { return .none }
            guard let selectedID else { return .reconnect(id) }
            // Tapping the checked row can reverse a switch still in flight.
            if id != selectedID || id != (preferredID ?? id) { return .select(id) }
        } else if selectedID != nil {
            return .reconnect(nil)
        }
        return .none
    }

    /// Preserve last-known previews for attached displays. Nil avoids
    /// publishing a pane update when the cache would be unchanged.
    func updatedThumbnails(
        _ cached: [UInt32: CGImage], adding fresh: [UInt32: CGImage]
    ) -> [UInt32: CGImage]? {
        let ids = Set(displays.map(\.id))
        var previews = cached.filter { ids.contains($0.key) }
        guard !fresh.isEmpty || previews.count != cached.count else { return nil }
        previews.merge(fresh) { _, new in new }
        return previews
    }

    /// Standard sends just the chosen monitor at the origin, or the
    /// normalized union of all monitors. Ignore a stale frame during resize.
    @concurrent
    func thumbnails(from image: CGImage) async -> [UInt32: CGImage] {
        let visible = displays.filter { selectedID == nil || $0.id == selectedID }
        let bounds = visible.reduce(CGRect.null) { $0.union($1.frame) }
        guard bounds.size == CGSize(width: image.width, height: image.height) else { return [:] }

        var result: [UInt32: CGImage] = [:]
        for display in visible {
            guard !Task.isCancelled else { break }
            let rect = display.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            guard let crop = image.cropping(to: rect) else { continue }
            let (width, height) = RemoteScreenSnapshotCodec.scaledSize(
                width: crop.width, height: crop.height, maxDimension: 288)
            // A CGImage crop alone would retain the entire desktop.
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            context.interpolationQuality = .medium
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            result[display.id] = context.makeImage()
        }
        return result
    }
}
