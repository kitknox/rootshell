import Foundation
import simd

/// An app icon as `SessionRestoreView` can build it: one of the shapes in
/// SessionRestore.metal and the colors to make it from.
public nonisolated struct SessionRestoreIcon: Equatable, Sendable {
    /// Raw values are the `design` constant in SessionRestore.metal.
    enum Design: Int32, CaseIterable {
        /// A hash rooted in earth, in a metal frame.
        case rooted
        /// The same without the frame.
        case bare
        /// A hash and an underscore in a metal frame.
        case prompt
        /// A monitor standing on its roots.
        case monitor
        /// A square root over a prompt.
        case radical
    }
    enum Pattern: Float { case gradient, screen, stripes, glowingStripes }

    var design: Design
    var pattern = Pattern.gradient
    /// How much of what lies behind shows through the ground.
    var groundClearness: Float = 0
    /// Display P3, as the icons write them.
    private(set) var colors: Colors

    /// Matches Palette in SessionRestore.metal.
    struct Colors: Equatable { var backTop, backBottom, groundTop, groundBottom, markTop, markBottom, root, accent: SIMD4<Float> }

    private static func p3(_ r: Float, _ g: Float, _ b: Float) -> SIMD4<Float> { SIMD4(r, g, b, 1) }
    private static func sRGB(_ hex: UInt32) -> SIMD4<Float> {
        func linear(_ byte: UInt32) -> Float {
            let x = Float(byte & 255) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        func encoded(_ x: Float) -> Float { x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
        let r = linear(hex >> 16), g = linear(hex >> 8), b = linear(hex)
        return p3(encoded(0.8225 * r + 0.1774 * g), encoded(0.0332 * r + 0.9669 * g), encoded(0.0171 * r + 0.0724 * g + 0.9108 * b))
    }

    public static let blue = SessionRestoreIcon(design: .rooted, colors: blueColors)
    public static let blueNoBorder = SessionRestoreIcon(design: .bare, colors: blueColors)
    private static let blueColors = Colors(
        backTop: p3(0.298, 0.643, 0.906), backBottom: p3(0.102, 0.145, 0.251),
        groundTop: p3(0.345, 0.322, 0.262), groundBottom: p3(0.262, 0.240, 0.222),
        markTop: p3(0.850, 0.905, 0.930), markBottom: p3(0.600, 0.665, 0.735),
        root: p3(0.480, 0.435, 0.350), accent: p3(0.45, 0.74, 0.95))

    public static let black = SessionRestoreIcon(design: .rooted, colors: Colors(
        backTop: p3(0.030, 0.030, 0.034), backBottom: p3(0.012, 0.012, 0.014),
        groundTop: p3(0.315, 0.235, 0.145), groundBottom: p3(0.205, 0.150, 0.095),
        markTop: p3(0.870, 0.865, 0.870), markBottom: p3(0.590, 0.580, 0.580),
        root: p3(0.480, 0.390, 0.285), accent: p3(0.95, 0.88, 0.76)))

    public static let crt = SessionRestoreIcon(design: .rooted, pattern: .screen, colors: Colors(
        backTop: p3(0.020, 0.030, 0.020), backBottom: p3(0.020, 0.060, 0.085),
        groundTop: p3(0.085, 0.185, 0.110), groundBottom: p3(0.065, 0.150, 0.085),
        markTop: p3(0.40, 0.86, 0.26), markBottom: p3(0.36, 0.80, 0.24),
        root: p3(0.40, 0.76, 0.36), accent: p3(0.46, 0.95, 0.32)))

    public static let sixColors = SessionRestoreIcon(design: .bare, pattern: .stripes, groundClearness: 0.80, colors: Colors(
        backTop: p3(0.92, 0.57, 0.19), backBottom: p3(0.47, 0.19, 0.65),
        groundTop: p3(0.90, 0.90, 0.90), groundBottom: p3(0.84, 0.84, 0.86),
        markTop: p3(0.955, 0.930, 0.890), markBottom: p3(0.935, 0.850, 0.850),
        root: p3(0.930, 0.800, 0.825), accent: p3(1, 0.93, 0.84)))

    public static let sixColorsDark = SessionRestoreIcon(design: .bare, pattern: .glowingStripes, groundClearness: 0.72, colors: Colors(
        backTop: p3(0.55, 0.30, 0.08), backBottom: p3(0.28, 0.08, 0.30),
        groundTop: p3(0.58, 0.58, 0.58), groundBottom: p3(0.42, 0.42, 0.44),
        markTop: p3(0.910, 0.895, 0.870), markBottom: p3(0.860, 0.800, 0.790),
        root: p3(0.800, 0.740, 0.750), accent: p3(1, 0.78, 0.50)))

    public static let underscore = SessionRestoreIcon(design: .prompt, colors: Colors(
        backTop: p3(0.008, 0.018, 0.060), backBottom: p3(0.010, 0.085, 0.205),
        groundTop: .zero, groundBottom: .zero,
        markTop: p3(0.880, 0.905, 0.950), markBottom: p3(0.610, 0.660, 0.720),
        root: .zero, accent: p3(0.42, 0.62, 0.95)))

    public static let original = SessionRestoreIcon(design: .monitor, colors: Colors(
        backTop: p3(0.145, 0.400, 0.920), backBottom: p3(0.090, 0.270, 0.690),
        groundTop: p3(0.470, 0.955, 1), groundBottom: p3(0.300, 0.610, 1),
        markTop: p3(0.975, 0.985, 1), markBottom: p3(0.880, 0.930, 1),
        root: p3(0.270, 0.570, 1), accent: p3(0.47, 0.90, 1)))

    /// The Radical of the Unknown icons, as sRGB hex from their `icon.json`.
    public static func radical(background: UInt32, zone: UInt32, bar: UInt32, prompt: UInt32) -> SessionRestoreIcon {
        SessionRestoreIcon(design: .radical, colors: Colors(
            backTop: sRGB(background), backBottom: sRGB(background), groundTop: sRGB(zone), groundBottom: sRGB(bar),
            markTop: sRGB(prompt), markBottom: sRGB(prompt), root: sRGB(bar), accent: sRGB(prompt)))
    }
}
