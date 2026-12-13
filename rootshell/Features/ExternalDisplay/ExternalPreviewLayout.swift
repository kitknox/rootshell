import CoreGraphics

/// The keyboard, toolbar and safe edges have already been removed. Use the
/// spare width beside a short landscape preview before taking more rows.
nonisolated struct ExternalPreviewRegions {
    static let previewControlsWidth: CGFloat = 252
    static let controlsHeight: CGFloat = 46

    /// A bar the device keeps at its own size along the bottom: the browser's
    /// address bar, or a remote screen's HUD bar.
    struct DeviceBar {
        var height: CGFloat
        /// The narrowest the bar may get beside the inline preview controls.
        var minimumWidth: CGFloat
        /// A short landscape space may put the preview controls beside the preview.
        var allowsSideControls = false

        static func browser(height: CGFloat, inRail: Bool) -> DeviceBar {
            // The regular browser bar, or the compact bar when navigation is in the rail.
            DeviceBar(height: height, minimumWidth: inRail ? 360 : 560)
        }

        /// The HUD's measured height with room above and below it, or one
        /// button's worth until the bar has been measured.
        static func remoteHUD(barHeight: CGFloat) -> DeviceBar {
            DeviceBar(height: max(barHeight, 46) + remoteHUDPadding * 2, minimumWidth: 420, allowsSideControls: true)
        }
    }

    static let remoteHUDPadding: CGFloat = 5

    let viewport: CGSize
    let controls: CGRect
    /// Where the device bar goes; empty without one.
    let bar: CGRect
    /// The preview controls share the bar's row, at its leading end.
    let inlinesControls: Bool

    var addressBarHeight: CGFloat { bar.height }

    /// The remote HUD's slot in the bar's row, inset like the preview controls.
    var hudSlot: CGRect {
        let pad = Self.remoteHUDPadding
        return CGRect(x: bar.minX + 8, y: bar.minY + pad,
                      width: max(0, bar.width - 16), height: max(0, bar.height - pad * 2))
    }

    init(space: CGSize, stage: CGSize, deviceBar: DeviceBar?) {
        let w = max(1, space.width)
        let h = max(1, space.height)
        let barHeight = deviceBar.map { min(max(0, $0.height), h - 1) } ?? 0
        let inlineWidth = Self.previewControlsWidth + 8
        inlinesControls = deviceBar.map { barHeight >= 48 && h - barHeight >= 44 && w >= inlineWidth + $0.minimumWidth }
            ?? false
        // The preview and its controls share what the bar leaves.
        let above = h - barHeight
        let naturalWidth = above * stage.width / max(1, stage.height)
        if inlinesControls {
            viewport = CGSize(width: w, height: above)
            controls = CGRect(x: 0, y: above, width: inlineWidth, height: barHeight)
            bar = CGRect(x: inlineWidth, y: above, width: w - inlineWidth, height: barHeight)
        } else if deviceBar?.allowsSideControls ?? true,
                  above >= 48, above < 320, w >= 520, w - naturalWidth >= 180 {
            // Stack the buttons below the overview, or put everything in
            // one row for the narrow strip above a landscape keyboard.
            let side = above >= 146 ? 184.0 : min(344, w * 0.6)
            viewport = CGSize(width: w - side, height: above)
            controls = CGRect(x: w - side, y: 0, width: side, height: above)
            bar = deviceBar == nil ? .zero : CGRect(x: 0, y: above, width: w, height: barHeight)
        } else {
            // Keep the editor mounted as the keyboard rises. Hide the zoom
            // row if it would leave less than one touch target for the page.
            let row = above >= 48 + 44 ? min(60, max(48, above * 0.2)) : 0
            viewport = CGSize(width: w, height: above - row)
            controls = CGRect(x: 0, y: viewport.height, width: w, height: row)
            bar = deviceBar == nil ? .zero : CGRect(x: 0, y: above, width: w, height: barHeight)
        }
    }
}

/// Local magnification relative to fit. Keep the external stage stable while
/// panning or changing the amount of space available above the keyboard.
nonisolated struct ExternalPreviewLayout: Equatable {
    let scale: CGFloat
    let zoom: CGFloat
    let automaticZoom: CGFloat
    let origin: CGPoint
    /// Fraction of the stage visible on the device, in unit coordinates.
    let visible: CGRect

    /// Clamp the interactive outline and the committed pan identically.
    func visibleRect(centeredAt center: CGPoint?) -> CGRect {
        guard let center else { return visible }
        return Self.visibleRect(size: visible.size, center: center)
    }

    private static func visibleRect(size: CGSize, center: CGPoint) -> CGRect {
        CGRect(x: min(1 - size.width, max(0, center.x - size.width / 2)),
               y: min(1 - size.height, max(0, center.y - size.height / 2)),
               width: size.width, height: size.height)
    }

    init(stage: CGSize, available: CGSize, zoom requested: CGFloat?, center: CGPoint) {
        let width = max(1, available.width)
        let height = max(1, available.height)
        let sx = width / max(1, stage.width)
        let sy = height / max(1, stage.height)
        let fit = min(sx, sy)
        // In portrait, use the spare height to make links readable. In
        // landscape, leave the full page visible unless explicitly zoomed.
        automaticZoom = min(3, sy / fit)
        zoom = min(4, max(1, requested ?? automaticZoom))
        scale = fit * zoom
        let w = max(1, stage.width * scale)
        let h = max(1, stage.height * scale)
        visible = Self.visibleRect(size: CGSize(width: min(1, width / w), height: min(1, height / h)),
                                   center: center)
        origin = CGPoint(x: max(0, (width - w) / 2) - visible.minX * w,
                         y: max(0, (height - h) / 2) - visible.minY * h)
    }
}
