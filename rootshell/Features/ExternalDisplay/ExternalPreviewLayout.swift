import CoreGraphics

/// The keyboard, toolbar and safe edges have already been removed. Use the
/// spare width beside a short landscape preview before taking more rows.
nonisolated struct ExternalPreviewRegions {
    static let previewControlsWidth: CGFloat = 252
    static let controlsHeight: CGFloat = 46

    let viewport: CGSize
    let controls: CGRect
    let addressBarHeight: CGFloat
    let inlineBrowserControls: Bool

    init(space: CGSize, stage: CGSize, browser: Bool, addressHeight: CGFloat, browserInRail: Bool = false) {
        let w = max(1, space.width)
        let h = max(1, space.height)
        addressBarHeight = browser ? min(max(0, addressHeight), h - 1) : 0
        let naturalWidth = h * stage.width / max(1, stage.height)
        // Preserve the regular browser bar, or the compact bar when navigation is in the rail.
        let minimumBarWidth: CGFloat = browserInRail ? 360 : 560
        let inlineWidth = Self.previewControlsWidth + 8
        inlineBrowserControls = browser && addressBarHeight >= 48 && h - addressBarHeight >= 44
            && w >= inlineWidth + minimumBarWidth
        if inlineBrowserControls {
            viewport = CGSize(width: w, height: h - addressBarHeight)
            controls = CGRect(x: 0, y: viewport.height, width: inlineWidth, height: addressBarHeight)
        } else if !browser, h >= 48, h < 320, w >= 520, w - naturalWidth >= 180 {
            // Stack the buttons below the overview, or put everything in
            // one row for the narrow strip above a landscape keyboard.
            let side = h >= 146 ? 184.0 : min(344, w * 0.6)
            viewport = CGSize(width: w - side, height: h)
            controls = CGRect(x: w - side, y: 0, width: side, height: h)
        } else {
            // Keep the editor mounted as the keyboard rises. Hide the zoom
            // row if it would leave less than one touch target for the page.
            let remaining = h - addressBarHeight
            let bar = remaining >= 48 + 44 ? min(60, max(48, remaining * 0.2)) : 0
            viewport = CGSize(width: w, height: remaining - bar)
            controls = CGRect(x: 0, y: viewport.height, width: w, height: bar)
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
