//
//  PaneLayerMirror.swift
//  rootshell
//
//  A live picture of a remote screen pane, as TabPreviewMirrorView keeps of
//  terminals: the pane's framebuffer and cursor layers are mirrored by
//  sharing their `contents`, and its video layers by enqueueing the same
//  decoded frames, every tick, with the zoom and pan the device shows. The
//  pane's chrome (HUD, cards) is left out.
//

import AVFoundation
import UIKit
import rootshellVNC

@MainActor
final class PaneLayerMirror {
    /// Placed by the owner over the pane's rect; clips like the pane does.
    let layer = CALayer()

    private enum Source {
        /// A layer whose `contents` can be shared: a framebuffer surface or
        /// the cursor image.
        case contents(CALayer, isPicture: Bool)
        /// A video layer, fed from its renderer's last complete frame.
        case video(AVSampleBufferDisplayLayer, VideoBandLayerRenderer)

        var layer: CALayer {
            switch self {
            case .contents(let layer, _): layer
            case .video(let layer, _): layer
            }
        }
    }

    private final class VideoMirror {
        let layer = AVSampleBufferDisplayLayer()
        /// Held so a recycled pool buffer never reads as the frame already shown.
        var lastFrame: CVPixelBuffer?
        var formatDescription: CMVideoFormatDescription?
    }

    private var sources: [Source] = []
    private var mirrors: [ObjectIdentifier: CALayer] = [:]
    private var videoMirrors: [ObjectIdentifier: VideoMirror] = [:]
    private var lastScanAt: CFTimeInterval = 0
    /// Layers come and go with reconnects and mode changes; a rescan this
    /// often picks them up without walking the pane's tree every frame.
    private static let rescanInterval: CFTimeInterval = 0.5

    /// Whether the last sync put a remote picture up. False before the first
    /// frame, between connections, and for a picture this mirror cannot
    /// share (a CGImage fallback): the caller pictures the pane instead.
    private(set) var showsPicture = false

    init() {
        layer.masksToBounds = true
    }

    /// Whether `pane` has layers this mirror can follow.
    static func canMirror(_ pane: UIView) -> Bool {
        pane is RemoteScreenPane
    }

    /// Mirror `pane` into `layer`, whose frame the caller has set to the
    /// pane's rect at `scaleX`/`scaleY` of its size.
    func sync(pane: UIView, scaleX: CGFloat, scaleY: CGFloat) {
        let now = CACurrentMediaTime()
        if now - lastScanAt > Self.rescanInterval {
            lastScanAt = now
            rescan(pane)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var detached = false
        var showsPicture = false
        // A retired or reconnecting connection keeps its last picture on its
        // layers; none of it is live, so the caller pictures the pane instead.
        let presentsLive = (pane as? RemoteScreenPane)?.presentsLivePicture ?? false
        for source in sources {
            let key = ObjectIdentifier(source.layer)
            guard let target = mirrorLayer(for: source) else { continue }
            guard presentsLive else {
                target.isHidden = true
                target.contents = nil
                if let mirror = videoMirrors[key] { _ = feed(mirror, frame: nil) }
                continue
            }
            let isPicture: Bool
            switch source {
            case .contents(_, let picture): isPicture = picture
            case .video: isPicture = true
            }
            // A picture's own `isHidden` only swaps it for the boosted
            // brightness layer; the mirror shows the plain frame instead.
            switch visibility(of: source.layer, in: pane.layer, ignoringOwnHidden: isPicture) {
            case .detached:
                detached = true
                target.isHidden = true
                continue
            case .hidden:
                target.isHidden = true
                continue
            case .visible:
                target.isHidden = false
            }

            let rect = source.layer.convert(source.layer.bounds, to: pane.layer)
            target.frame = CGRect(
                x: rect.minX * scaleX, y: rect.minY * scaleY,
                width: rect.width * scaleX, height: rect.height * scaleY)

            switch source {
            case .contents(let src, _):
                // Re-assigned every tick: a surface drawn in place is only
                // re-read when `contents` is set.
                target.contents = src.contents
                if target.contentsRect != src.contentsRect { target.contentsRect = src.contentsRect }
                if target.contentsGravity != src.contentsGravity { target.contentsGravity = src.contentsGravity }
                if target.contentsScale != src.contentsScale { target.contentsScale = src.contentsScale }
                if target.isGeometryFlipped != src.isGeometryFlipped { target.isGeometryFlipped = src.isGeometryFlipped }
                if case .contents(_, isPicture: true) = source, Self.isSurface(src.contents) { showsPicture = true }
            case .video(_, let renderer):
                if let mirror = videoMirrors[key], feed(mirror, frame: renderer.latestComposedFrame) { showsPicture = true }
            }
        }
        self.showsPicture = showsPicture
        // A replaced layer is gone from the pane; find its successor now.
        if detached { lastScanAt = 0 }
    }

    /// Drop every shared surface and queued frame. Not while secure drawing
    /// is prohibited: flushing a video layer then is itself a commit.
    @discardableResult
    func releaseContents() -> Bool {
        guard !Ghostty.isSecureDrawProhibitedAtomic else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for mirror in mirrors.values {
            mirror.contents = nil
            mirror.removeFromSuperlayer()
        }
        for mirror in videoMirrors.values {
            mirror.layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            mirror.layer.removeFromSuperlayer()
        }
        CATransaction.commit()
        mirrors.removeAll()
        videoMirrors.removeAll()
        sources.removeAll()
        lastScanAt = 0
        showsPicture = false
        return true
    }

    // MARK: - Sources

    private func rescan(_ pane: UIView) {
        let renderers = (pane as? RemoteScreenPane)?.videoRenderers ?? []
        var found: [Source] = []
        func visit(_ layer: CALayer) {
            if let video = layer as? AVSampleBufferDisplayLayer {
                if let renderer = renderers.first(where: { $0.containerLayer === video.superlayer }) {
                    found.append(.video(video, renderer))
                }
            } else if let imageView = layer.delegate as? UIImageView, imageView.image?.isSymbolImage != true {
                // The remote cursor; symbol icons belong to chrome left out.
                found.append(.contents(layer, isPicture: false))
            } else if Self.isSurface(layer.contents) {
                found.append(.contents(layer, isPicture: true))
            }
            for sublayer in layer.sublayers ?? [] { visit(sublayer) }
        }
        visit(pane.layer)

        let oldKeys = Set(sources.map { ObjectIdentifier($0.layer) })
        let newKeys = found.map { ObjectIdentifier($0.layer) }
        sources = found
        guard Set(newKeys) != oldKeys || newKeys.count != oldKeys.count else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let keep = Set(newKeys)
        for (key, mirror) in mirrors where !keep.contains(key) {
            mirror.contents = nil
            mirror.removeFromSuperlayer()
            mirrors[key] = nil
        }
        for (key, mirror) in videoMirrors where !keep.contains(key) {
            mirror.layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            mirror.layer.removeFromSuperlayer()
            videoMirrors[key] = nil
        }
        // Stack as the pane does: tree order is back to front.
        for source in found {
            if let mirror = mirrorLayer(for: source) { layer.addSublayer(mirror) }
        }
        CATransaction.commit()
    }

    private func mirrorLayer(for source: Source) -> CALayer? {
        let key = ObjectIdentifier(source.layer)
        switch source {
        case .contents:
            if let mirror = mirrors[key] { return mirror }
            let mirror = CALayer()
            mirror.masksToBounds = true
            mirror.minificationFilter = .trilinear
            mirror.magnificationFilter = .linear
            layer.addSublayer(mirror)
            mirrors[key] = mirror
            return mirror
        case .video(let src, _):
            if let mirror = videoMirrors[key] { return mirror.layer }
            let mirror = VideoMirror()
            mirror.layer.videoGravity = src.videoGravity
            if #available(iOS 26.0, macCatalyst 26.0, *) {
                // HDR frames would otherwise be tone-mapped down, as the source does.
                mirror.layer.preferredDynamicRange = .high
            }
            layer.addSublayer(mirror.layer)
            videoMirrors[key] = mirror
            return mirror.layer
        }
    }

    private static func isSurface(_ contents: Any?) -> Bool {
        guard let contents else { return false }
        return CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID()
    }

    private enum Visibility { case visible, hidden, detached }

    private func visibility(of source: CALayer, in root: CALayer, ignoringOwnHidden: Bool) -> Visibility {
        var current: CALayer? = source
        var hidden = false
        while let layer = current, layer !== root {
            if (layer !== source || !ignoringOwnHidden) && (layer.isHidden || layer.opacity <= 0) {
                hidden = true
            }
            current = layer.superlayer
        }
        guard current === root else { return .detached }
        return hidden ? .hidden : .visible
    }

    // MARK: - Video

    /// Enqueue `frame` once, or clear the layer when there is none. Returns
    /// whether a frame is up. The renderer keeps two generations alive, so
    /// the buffer is never recycled under us.
    private func feed(_ mirror: VideoMirror, frame: CVPixelBuffer?) -> Bool {
        let videoRenderer = mirror.layer.sampleBufferRenderer
        guard let frame else {
            if mirror.lastFrame != nil {
                mirror.lastFrame = nil
                videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            }
            return false
        }
        // A failed layer shows nothing: re-enqueue even an unchanged frame.
        if videoRenderer.status == .failed {
            videoRenderer.flush()
            mirror.lastFrame = nil
        }
        guard frame !== mirror.lastFrame else { return true }
        guard let sample = makeSample(frame, mirror: mirror) else { return mirror.lastFrame != nil }
        videoRenderer.enqueue(sample)
        mirror.lastFrame = frame
        return true
    }

    private func makeSample(_ buffer: CVPixelBuffer, mirror: VideoMirror) -> CMSampleBuffer? {
        if mirror.formatDescription.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: buffer) }) ?? true {
            var created: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer,
                formatDescriptionOut: &created) == noErr else { return nil }
            mirror.formatDescription = created
        }
        guard let format = mirror.formatDescription else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
