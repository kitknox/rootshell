//
//  TerminalPalette.swift
//  rootshell
//
//  The 256 colors a terminal shows for a theme, worked out the way the
//  renderer does, for the illustrations in Settings → Colors.
//

import Foundation

nonisolated struct TerminalPalette: Equatable, Sendable {
    enum Extended: Int, CaseIterable, Sendable {
        /// The fixed xterm colors.
        case standard
        /// Mixed from the theme, still running dark to light.
        case theme
        /// Mixed from the theme, running from its background to its text.
        case themeLightAndDark
    }

    let background: PreviewRGB
    let foreground: PreviewRGB
    /// Indices 0...255.
    let colors: [PreviewRGB]

    var isLight: Bool { background.luminance > 0.5 }
    /// `isLight`, but moving smoothly while one palette turns into another.
    var lightness: Double { min(1, max(0, (background.luminance - 0.4) / 0.2)) }

    init(background: PreviewRGB, foreground: PreviewRGB, colors: [PreviewRGB]) {
        self.background = background
        self.foreground = foreground
        self.colors = colors
    }

    init(background: PreviewRGB, foreground: PreviewRGB, ansi: [PreviewRGB], extended: Extended) {
        self.background = background
        self.foreground = foreground
        let base = (0..<16).map { $0 < ansi.count ? ansi[$0] : foreground }
        colors = base + (extended == .standard ? Self.xterm : Self.generate(base, background, foreground, harmonious: extended == .themeLightAndDark))
    }

    private static let xterm: [PreviewRGB] = {
        let levels = [0.0, 95, 135, 175, 215, 255].map { $0 / 255 }
        let cube = (0..<216).map { PreviewRGB(levels[$0 / 36], levels[$0 / 6 % 6], levels[$0 % 6]) }
        return cube + (0..<24).map { let v = Double(8 + $0 * 10) / 255; return PreviewRGB(v, v, v) }
    }()

    /// `generate256Color` in Ghostty's color.zig.
    private static func generate(_ base: [PreviewRGB], _ background: PreviewRGB, _ foreground: PreviewRGB, harmonious: Bool) -> [PreviewRGB] {
        var corners = ([background] + base[1...6] + [foreground]).map(CIELab.init)
        if corners[7].l < corners[0].l, !harmonious { corners.swapAt(0, 7) }
        func fifth(_ i: Int) -> Double { Double(i) / 5 }
        let cube = (0..<216).map { index -> PreviewRGB in
            let r = fifth(index / 36), g = fifth(index / 6 % 6), b = fifth(index % 6)
            let edges = (0..<4).map { corners[$0 * 2].mix(corners[$0 * 2 + 1], r) }
            return edges[0].mix(edges[1], g).mix(edges[2].mix(edges[3], g), b).rgb
        }
        return cube + (1...24).map { corners[0].mix(corners[7], Double($0) / 25).rgb }
    }

    /// Text as the terminal shows it with Improve Text Contrast on: the same
    /// hue, moved just far enough to reach 4.5:1. See contrast.zig.
    static func readable(_ ink: PreviewRGB, on background: PreviewRGB) -> PreviewRGB {
        guard ink.contrast(with: background) < 4.5 else { return ink }
        let found = [false, true].compactMap { search(ink, background, lighten: $0) }
        func distance(_ c: PreviewRGB) -> Double { zip(c.components, ink.components).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        return found.min { distance($0) < distance($1) } ?? ink
    }

    private static func search(_ ink: PreviewRGB, _ background: PreviewRGB, lighten: Bool) -> PreviewRGB? {
        func flip(_ v: Int) -> Int { lighten ? 255 - v : v }
        let c = ink.components.map { flip(Int(($0 * 255).rounded())) }
        let low = c.min()!, peak = c.max()!, span = peak - low
        func rgb(_ v: [Int]) -> PreviewRGB { PreviewRGB(Double(flip(v[0])) / 255, Double(flip(v[1])) / 255, Double(flip(v[2])) / 255) }
        var best = rgb([0, 0, 0])
        guard best.contrast(with: background) >= 4.5 else { return nil }
        var lo = 0, hi = peak
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            let trial = rgb(c.map { mid >= span ? $0 - (peak - mid) : (($0 - low) * mid + span / 2) / span })
            if trial.contrast(with: background) >= 4.5 { best = trial; lo = mid } else { hi = mid }
        }
        return best
    }
}

private nonisolated struct CIELab {
    var l: Double, a: Double, b: Double

    init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }

    init(_ c: PreviewRGB) {
        let v = c.components.map { $0 > 0.04045 ? pow(($0 + 0.055) / 1.055, 2.4) : $0 / 12.92 }
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let x = f((v[0] * 0.4124564 + v[1] * 0.3575761 + v[2] * 0.1804375) / 0.95047)
        let y = f(v[0] * 0.2126729 + v[1] * 0.7151522 + v[2] * 0.0721750)
        let z = f((v[0] * 0.0193339 + v[1] * 0.1191920 + v[2] * 0.9503041) / 1.08883)
        self.init(l: 116 * y - 16, a: 500 * (x - y), b: 200 * (y - z))
    }

    func mix(_ o: CIELab, _ t: Double) -> CIELab { CIELab(l: l + (o.l - l) * t, a: a + (o.a - a) * t, b: b + (o.b - b) * t) }

    var rgb: PreviewRGB {
        func f(_ t: Double) -> Double { t * t * t > 0.008856 ? t * t * t : (t - 16 / 116) / 7.787 }
        let fy = (l + 16) / 116
        let x = f(a / 500 + fy) * 0.95047, y = f(fy), z = f(fy - b / 200) * 1.08883
        // Eight bits, as the terminal stores them, so a hex value shown is the one it uses.
        func encode(_ v: Double) -> Double {
            (min(1, max(0, v > 0.0031308 ? 1.055 * pow(v, 1 / 2.4) - 0.055 : 12.92 * v)) * 255).rounded() / 255
        }
        return PreviewRGB(encode(x * 3.2404542 - y * 1.5371385 - z * 0.4985314),
                          encode(-x * 0.9692660 + y * 1.8760108 + z * 0.0415560),
                          encode(x * 0.0556434 - y * 0.2040259 + z * 1.0572252))
    }
}
