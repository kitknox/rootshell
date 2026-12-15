import Foundation

/// Oklab color space utilities for perceptually uniform gradient interpolation
/// Eliminates banding artifacts by interpolating through perceptually linear color space
enum OklabColorSpace {
    /// Convert sRGB (0-1 range) to Oklab color space
    static func sRGBToOklab(_ r: Double, _ g: Double, _ b: Double) -> (L: Double, a: Double, b: Double) {
        // Linearize sRGB (remove gamma)
        func linearize(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let lr = linearize(r)
        let lg = linearize(g)
        let lb = linearize(b)

        // Convert to LMS cone responses
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        // Apply cube root for perceptual uniformity
        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)

        // Convert to Oklab
        return (
            L: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    /// Convert Oklab back to sRGB (0-1 range, clamped)
    static func oklabToSRGB(_ L: Double, _ a: Double, _ b: Double) -> (r: Double, g: Double, b: Double) {
        // Convert from Oklab to LMS (cube root space)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b

        // Cube to get LMS
        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        // Convert LMS to linear RGB
        let lr = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let lg = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let lb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        // Apply sRGB gamma and clamp
        func gamma(_ x: Double) -> Double {
            let clamped = max(0, min(1, x))
            return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
        }

        return (gamma(lr), gamma(lg), gamma(lb))
    }

    /// Interpolate between two sRGB colors in Oklab space for perceptually smooth transitions
    static func interpolate(
        from: (Double, Double, Double),
        to: (Double, Double, Double),
        t: Double
    ) -> (Double, Double, Double) {
        let okFrom = sRGBToOklab(from.0, from.1, from.2)
        let okTo = sRGBToOklab(to.0, to.1, to.2)

        // Linear interpolation in Oklab space
        let L = okFrom.L + (okTo.L - okFrom.L) * t
        let a = okFrom.a + (okTo.a - okFrom.a) * t
        let b = okFrom.b + (okTo.b - okFrom.b) * t

        return oklabToSRGB(L, a, b)
    }
}
