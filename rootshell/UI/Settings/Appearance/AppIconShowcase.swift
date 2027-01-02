import RootshellEffects
import SwiftUI

/// The selected app icon as a solid object, at the top of its settings page.
/// A new choice bounces the old one out and itself in; a tap makes it leap.
struct AppIconShowcase: View {
    let variant: AppIconManager.AppIconVariant
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.colorScheme) private var colorScheme
    @State private var pokes = 0

    var body: some View {
        Group {
            if reduceMotion {
                Image(variant.previewAssetName)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 128, height: 128)
            } else {
                Stage(icon: variant.restoreIcon, isLight: sheetThemeColors?.background.isLight ?? (colorScheme == .light), pokes: pokes)
                    .frame(width: 230, height: 230)
                    .contentShape(Rectangle())
                    .onTapGesture { pokes += 1 }
                    .sensoryFeedback(.impact(weight: .light), trigger: pokes)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 190, maxHeight: 190)
        // The picker below says all of this.
        .accessibilityHidden(true)
    }

    private struct Stage: UIViewRepresentable {
        let icon: SessionRestoreIcon
        let isLight: Bool
        let pokes: Int

        func makeCoordinator() -> Coordinator { Coordinator(pokes: pokes) }

        func makeUIView(context: Context) -> SessionRestoreView {
            SessionRestoreView(isShowcase: true, drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic })
        }

        func updateUIView(_ view: SessionRestoreView, context: Context) {
            view.isLight = isLight
            view.show(icon)
            if context.coordinator.pokes != pokes {
                context.coordinator.pokes = pokes
                view.poke()
            }
        }

        static func dismantleUIView(_ view: SessionRestoreView, coordinator: Coordinator) { view.stop() }

        final class Coordinator {
            var pokes: Int
            init(pokes: Int) { self.pokes = pokes }
        }
    }
}
