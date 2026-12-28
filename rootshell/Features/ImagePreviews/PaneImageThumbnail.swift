//
//  PaneImageThumbnail.swift
//  rootshell
//
//  Decodes saved images off the main thread, no larger than they are shown.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import ImageIO
import QuickLookThumbnailing
import UIKit

nonisolated enum PaneImageThumbnail {
    /// Decoding more than this in the app risks its memory limit.
    private static let maxPixels = 80_000_000
    /// Longest side of a full-size picture: enough to zoom into a screenshot.
    private static let maxSide = 4096
    /// Frames of an animation kept in memory at once.
    private static let maxFrames = 120

    /// A small picture of the file, or nil when it isn't an image.
    static func make(for file: URL, points: CGFloat) async -> UIImage? {
        if let image = await decoded(file, longestSide: Int(points * 3)) { return UIImage(cgImage: image, scale: 3, orientation: .up) }
        return await drawnBySystem(file, points: points)
    }

    /// The picture for the gallery, moving if the file does.
    static func full(of file: URL) async -> UIImage? {
        if let animation = await animated(file) { return animation }
        let scale = UITraitCollection.current.displayScale
        if let image = await decoded(file, longestSide: maxSide) {
            return UIImage(cgImage: image, scale: max(1, scale), orientation: .up)
        }
        return await drawnBySystem(file, points: 1024)
    }

    /// SVG, and anything too large to decode here: the system draws it in
    /// another process.
    private static func drawnBySystem(_ file: URL, points: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: points, height: points), scale: 3, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }

    @concurrent private static func decoded(_ file: URL, longestSide: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              isSafe(source) else { return nil }
        return image(from: source, at: 0, longestSide: longestSide)
    }

    @concurrent private static func animated(_ file: URL) async -> UIImage? {
        guard ["gif", "webp", "png"].contains(file.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              case let count = CGImageSourceGetCount(source), (2...maxFrames).contains(count), isSafe(source, frames: count) else { return nil }
        var frames: [UIImage] = []
        var duration = 0.0
        for index in 0..<count {
            guard !Task.isCancelled, let frame = image(from: source, at: index, longestSide: 1024) else { return nil }
            frames.append(UIImage(cgImage: frame, scale: 2, orientation: .up))
            duration += delay(of: source, at: index)
        }
        return UIImage.animatedImage(with: frames, duration: duration)
    }

    private static func image(from source: CGImageSource, at index: Int, longestSide: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary)
    }

    private static func isSafe(_ source: CGImageSource, frames: Int = 1) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return width > 0 && height > 0 && width <= maxPixels / height / frames
    }

    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let kinds: [(CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime),
        ]
        for (kind, key) in kinds {
            if let delay = (properties?[kind] as? [CFString: Any])?[key] as? Double, delay > 0 { return delay }
        }
        return 0.1
    }
}
