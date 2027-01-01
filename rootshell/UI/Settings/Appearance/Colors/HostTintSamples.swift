//
//  HostTintSamples.swift
//  rootshell
//
//  Settings → Colors: the user's own servers, each in the shade Tint by Host
//  gives it. Tapping one shows it on the terminal in the header.
//

import SwiftUI

struct HostTintSample: Identifiable, Equatable {
    let id: String
    let name: String
    let fingerprint: String

    func background(_ theme: PreviewRGB) -> PreviewRGB {
        let c = theme.components.map { UInt8(($0 * 255).rounded()) }
        return PreviewRGB(hex: HostTint.tintedBackground(red: c[0], green: c[1], blue: c[2], fingerprint: fingerprint)) ?? theme
    }

    /// The name as a prompt shows it: the host's own part, or a whole address.
    var short: String {
        let isAddress = name.contains(":") || name.allSatisfy { $0.isNumber || $0 == "." }
        let text = isAddress ? name : String(name.prefix { $0 != "." })
        return text.count > 15 ? text.prefix(14) + "…" : text
    }

    /// The most recently used servers, one for each host key.
    static func known(_ hosts: [KnownHost]) -> [HostTintSample] {
        var seen = Set<String>()
        return hosts.filter { seen.insert($0.fingerprint).inserted }.prefix(12).map {
            HostTintSample(id: $0.id.uuidString, name: $0.hostname, fingerprint: $0.fingerprint)
        }
    }

    /// Stand-ins until there is a server to show, picked for shades that differ.
    static let examples = ["web", "api", "db", "build"].map { HostTintSample(id: $0, name: $0, fingerprint: "rootshell-example-\($0)") }
}

struct HostTintSamples: View {
    let samples: [HostTintSample]
    let palette: TerminalPalette
    let improves: Bool
    let isOn: Bool
    let selection: String?
    let select: (HostTintSample) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(samples.enumerated()), id: \.element.id) { index, sample in
                    let background = isOn ? sample.background(palette.background) : palette.background
                    ColorChoiceTile(title: sample.name, isSelected: isOn && selection == sample.id, height: 62) {
                        select(sample)
                    } preview: {
                        prompt(sample, on: background)
                            .background(background.color())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45).delay(Double(min(index, 5)) * 0.06), value: isOn)
                    }
                    .frame(width: 112)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .disabled(!isOn)
    }

    private func prompt(_ sample: HostTintSample, on background: PreviewRGB) -> some View {
        func ink(_ color: PreviewRGB) -> Color { (improves ? TerminalPalette.readable(color, on: background) : color).color() }
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: sample.short).foregroundStyle(ink(palette.colors[4]))
            HStack(spacing: 6) {
                Text(verbatim: "❯").foregroundStyle(ink(palette.colors[2]))
                Text(verbatim: "uptime").foregroundStyle(ink(palette.foreground))
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}
