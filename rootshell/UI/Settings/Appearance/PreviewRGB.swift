//
//  PreviewRGB.swift
//  rootshell
//
//  Shared sRGB color math for the Window and Theme illustrations.
//

import SwiftUI

nonisolated struct PreviewRGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        r = Double((value >> 16) & 0xff) / 255
        g = Double((value >> 8) & 0xff) / 255
        b = Double(value & 0xff) / 255
    }

    init(_ resolved: Color.Resolved) {
        r = Double(max(0, min(1, resolved.red)))
        g = Double(max(0, min(1, resolved.green)))
        b = Double(max(0, min(1, resolved.blue)))
    }

    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var components: [Double] { [r, g, b] }
    var hex: String { "#" + components.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined() }

    /// WCAG contrast ratio.
    func contrast(with other: PreviewRGB) -> Double {
        func light(_ c: PreviewRGB) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let a = light(self), b = light(other)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func mix(_ other: PreviewRGB, _ t: Double) -> PreviewRGB {
        PreviewRGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }

    func color(_ opacity: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }

    static let black = PreviewRGB(0, 0, 0)
    static let white = PreviewRGB(1, 1, 1)
}
