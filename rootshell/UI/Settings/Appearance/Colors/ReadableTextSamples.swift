//
//  ReadableTextSamples.swift
//  rootshell
//
//  Settings → Colors: the theme's sixteen text colors with their contrast, as
//  the terminal shows them now. Holding the panel shows the originals.
//

import SwiftUI
import UIKit

struct ReadableTextSamples: View {
    let palette: TerminalPalette
    let improves: Bool
    @Binding var isComparing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let background = palette.background
        let weak = palette.colors[..<16].count { $0.contrast(with: background) < 4.5 }
        let shows = improves && !isComparing
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: dynamicTypeSize.isAccessibilitySize ? 4 : 8), spacing: 10) {
                ForEach(0..<16, id: \.self) { index in
                    sample(index, shows: shows)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .background(background.color(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onHold(isEnabled: improves && weak > 0) { isComparing = $0 }
            .sensoryFeedback(.impact(weight: .light), trigger: isComparing)

            HStack(alignment: .firstTextBaseline) {
                summary(weak: weak)
                    .contentTransition(.opacity)
                Spacer(minLength: 12)
                if improves, weak > 0 {
                    Text(isComparing ? "Original" : "Hold to compare")
                        .themedDetail()
                        .contentTransition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .font(.footnote)
        }
        .padding(.vertical, 4)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isComparing)
    }

    private func summary(weak: Int) -> Text {
        if weak == 0 { return Text("All 16 colors are easy to read") }
        return improves ? Text("\(weak) of 16 colors adjusted", comment: "How many of the theme's text colors Improve Text Contrast changes")
            : Text("\(weak) of 16 colors are hard to read", comment: "How many of the theme's text colors have low contrast")
    }

    private func sample(_ index: Int, shows: Bool) -> some View {
        let original = palette.colors[index], background = palette.background
        let ink = shows ? TerminalPalette.readable(original, on: background) : original
        let ratio = ink.contrast(with: background)
        let number = ratio.formatted(.number.precision(.fractionLength(1)))
        return VStack(spacing: 1) {
            Text(verbatim: "Aa")
                .font(.system(.title3, design: .monospaced, weight: .semibold))
                .foregroundStyle(ink.color())
            Text(verbatim: number)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(TerminalPalette.readable(palette.foreground.mix(background, 0.35), on: background).color())
                .contentTransition(reduceMotion ? .opacity : .numericText(value: ratio))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        // The change runs along the rows the way the light crosses the terminal above.
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.35).delay(isComparing ? 0 : Double(index % 8) * 0.05), value: shows)
        .accessibilityElement()
        .accessibilityLabel(Text(Self.names[index]))
        .accessibilityValue(Text("Contrast \(number) to 1", comment: "VoiceOver: contrast ratio of a terminal color"))
    }

    private static let names: [String] = [
        String(localized: "Black", comment: "Terminal color name"), String(localized: "Red", comment: "Terminal color name"),
        String(localized: "Green", comment: "Terminal color name"), String(localized: "Yellow", comment: "Terminal color name"),
        String(localized: "Blue", comment: "Terminal color name"), String(localized: "Magenta", comment: "Terminal color name"),
        String(localized: "Cyan", comment: "Terminal color name"), String(localized: "White", comment: "Terminal color name"),
        String(localized: "Bright Black", comment: "Terminal color name"), String(localized: "Bright Red", comment: "Terminal color name"),
        String(localized: "Bright Green", comment: "Terminal color name"), String(localized: "Bright Yellow", comment: "Terminal color name"),
        String(localized: "Bright Blue", comment: "Terminal color name"), String(localized: "Bright Magenta", comment: "Terminal color name"),
        String(localized: "Bright Cyan", comment: "Terminal color name"), String(localized: "Bright White", comment: "Terminal color name"),
    ]
}

private extension View {
    /// A press and hold that leaves drags to the page.
    func onHold(isEnabled: Bool, _ onHold: @escaping (Bool) -> Void) -> some View {
        #if os(visionOS)
        // visionOS has no UIGestureRecognizerRepresentable.
        onLongPressGesture(minimumDuration: .infinity, perform: {}, onPressingChanged: { onHold(isEnabled && $0) })
        #else
        gesture(HoldGesture(isEnabled: isEnabled, onHold: onHold))
        #endif
    }
}

#if !os(visionOS)
/// SwiftUI's own sequence kept the list from scrolling.
private struct HoldGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onHold: (Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.16
        return hold
    }

    func updateUIGestureRecognizer(_ hold: UILongPressGestureRecognizer, context: Context) { hold.isEnabled = isEnabled }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        switch hold.state {
        case .began: onHold(true)
        case .ended, .cancelled, .failed: onHold(false)
        default: break
        }
    }
}
#endif
