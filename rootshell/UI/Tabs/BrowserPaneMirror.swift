//
//  BrowserPaneMirror.swift
//  rootshell
//

import UIKit
import WebKit

/// The accessory scene gets pixels, never a snapshot view backed by the
/// device scene. WebKit supplies the page independently of the tab's clock.
@MainActor
final class BrowserPaneMirror {
    private let page = CALayer()
    private let chrome = CALayer()
    private let overlay = CALayer()
    private var lastControlsAt: CFTimeInterval = 0

    private weak var source: WKWebView?
    private var capturing = false
    private var nextFrame: CGImage?

    init(layer: CALayer) {
        layer.addSublayer(page)
        layer.addSublayer(chrome)
        layer.addSublayer(overlay)
    }

    /// Called inside the tab mirror's disabled-actions transaction. Only this
    /// path presents frames, so a late WebKit reply can't draw while suspended
    /// or resurrect a pane after a tab switch.
    func sync(pane: BrowserPaneView, scaleX: CGFloat, scaleY: CGFloat, displayScale: CGFloat) {
        guard pane.window != nil, !pane.bounds.isEmpty else { return }
        let scale = CGAffineTransform(scaleX: scaleX, y: scaleY)
        let density = min(scaleX, scaleY) * displayScale
        // Keep synchronous UIKit work off most display ticks. A newly
        // visible or resized host gets a fresh picture immediately.
        let now = CACurrentMediaTime()
        let refresh = now - lastControlsAt >= 1.0 / 15
        if refresh { lastControlsAt = now }
        syncControls(pane.chromeView, to: chrome, scale: scale, density: density, refresh: refresh)
        syncControls(pane.overlayView, to: overlay, scale: scale, density: density, refresh: refresh)

        // Changing routes replaces the web view inside the same pane.
        if source !== pane.webView {
            source = pane.webView
            capturing = false
            nextFrame = nil
            page.contents = nil
        }
        page.isHidden = !overlay.isHidden || source == nil
        guard !page.isHidden, let webView = source, !webView.bounds.isEmpty else { return }
        page.frame = webView.frame.applying(scale)
        if let nextFrame {
            page.contents = nextFrame
            self.nextFrame = nil
        }
        // At most one request per web view. Slow pages drop ticks instead
        // of queueing work ahead of terminal frames and tab changes.
        guard !capturing else { return }
        capturing = true
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        // WebKit takes a width in device points, then applies its own scale.
        let width = webView.bounds.width * density / webView.traitCollection.displayScale
        config.snapshotWidth = NSNumber(value: Double(width))
        webView.takeSnapshot(with: config) { [weak self, weak webView] image, _ in
            guard let self, let webView, self.source === webView else { return }
            self.capturing = false
            self.nextFrame = image?.cgImage
        }
    }

    /// Only the SwiftUI hosts need a UIKit capture. The address bar can
    /// overlap the page, so preserve its transparency.
    private func syncControls(_ view: UIView?, to layer: CALayer, scale: CGAffineTransform,
                              density: CGFloat, refresh: Bool) {
        guard let view, !view.isHidden, !view.bounds.isEmpty else {
            layer.isHidden = true
            layer.contents = nil
            return
        }
        let frame = view.frame.applying(scale)
        guard refresh || layer.isHidden || layer.frame != frame else { return }
        layer.frame = frame
        layer.isHidden = false
        let format = UIGraphicsImageRendererFormat()
        format.scale = density
        format.preferredRange = .standard
        var complete = false
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { _ in
            complete = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        if complete { layer.contents = image.cgImage }
    }
}
