#if !targetEnvironment(macCatalyst) && !os(visionOS)
import SwiftUI

/// Shown once, the first time the chevron's tap hides the keyboard: holding it
/// keeps the keyboard hidden. The tap can take the toolbar away with the keys,
/// so the card draws the key instead of pointing at it.
struct KeyboardPinHint: View {
    let dismiss: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @ScaledMetric(relativeTo: .subheadline) private var keySize: CGFloat = 44

    private static let title = String(localized: "Keep the Keyboard Hidden")
    private static let spokenDetail = String(
        localized: "Touch and hold the Hide Keyboard key, and tapping the terminal won't bring the keyboard back.",
        comment: "VoiceOver text of the keyboard hint")

    var body: some View {
        HStack(spacing: 14) {
            HeldKeyDemo(size: min(keySize, 60))
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.title)
                    .font(.subheadline.weight(.semibold))
                Text("Touch and hold \(Image(systemName: "chevron.down")), and tapping the terminal won't bring it back.",
                     comment: "Keyboard hint. The placeholder is the toolbar's chevron symbol; \"it\" is the keyboard.")
                    .font(.footnote)
            }
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 14)
        .padding(.trailing, 18)
        .padding(.vertical, 14)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .floatingHUDPanelBackground(cornerRadius: 24)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onTapGesture(perform: dismiss)
        .frame(maxWidth: 380)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title)
        .accessibilityValue(Self.spokenDetail)
        .accessibilityHint("Dismisses this tip")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, dismiss)
        .task {
            AccessibilityNotification.Announcement("\(Self.title). \(Self.spokenDetail)").post()
            do { try await Task.sleep(for: .seconds(voiceOverEnabled ? 20 : 8)) } catch { return }
            dismiss()
        }
    }
}

/// The chevron key acting out a long press: pressed, held while its outline
/// fills, then wearing the pinned symbol.
private struct HeldKeyDemo: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressed = false
    @State private var pinned = false
    @State private var outline: CGFloat = 0
    @State private var outlineOpacity = 1.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image(systemName: KeyboardToolbarView.dismissSymbolName(pinned: pinned, showsRestore: false))
            .font(.system(size: size * 0.4, weight: .medium))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(width: size, height: size)
            .background {
                shape.fill(.primary.opacity(pressed ? 0.16 : 0.08))
                shape.fill(.tint.opacity(pinned ? 0.16 : 0))
            }
            .overlay {
                shape
                    .trim(from: 0, to: outline)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    // A rounded rectangle's path starts mid-right; fill from the top.
                    .rotationEffect(.degrees(-90))
                    .opacity(outlineOpacity)
            }
            .scaleEffect(pressed ? 0.9 : 1)
            .task {
                if reduceMotion { outline = 1 } else { try? await act() }
            }
    }

    private func act() async throws {
        try await Task.sleep(for: .seconds(1))
        while true {
            outline = 0
            outlineOpacity = 1
            withAnimation(.smooth(duration: 0.2)) { pressed = true }
            try await Task.sleep(for: .seconds(0.2))
            withAnimation(.linear(duration: 0.7)) { outline = 1 }
            try await Task.sleep(for: .seconds(0.7))
            withAnimation(.bouncy(duration: 0.4)) { pressed = false; pinned = true }
            try await Task.sleep(for: .seconds(1.6))
            withAnimation(.smooth(duration: 0.35)) { pinned = false; outlineOpacity = 0 }
            try await Task.sleep(for: .seconds(0.9))
        }
    }
}
#endif
