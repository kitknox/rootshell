#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit

/// The tap under a key press, at the strength chosen in Settings. Each strength
/// is a different weight, which feels further apart than one weight turned up.
@MainActor
final class TerminalTouchHaptics {
    private weak var view: UIView?
    private var generator: UIImpactFeedbackGenerator?
    var strength: TerminalTouchKeyboardModel.HapticStrength {
        didSet { if strength != oldValue { generator = nil } }
    }

    init(strength: TerminalTouchKeyboardModel.HapticStrength, view: UIView? = nil) {
        self.strength = strength; self.view = view
    }

    /// `softly` for what happens under a finger already down, such as a flick taking hold.
    func play(softly: Bool = false) {
        let (style, intensity): (UIImpactFeedbackGenerator.FeedbackStyle, CGFloat) = switch strength {
        case .subtle: (.light, 0.45)
        case .light: (.light, 0.8)
        case .medium: (.medium, 0.85)
        case .strong: (.heavy, 1)
        }
        let generator = self.generator ?? view.map { UIImpactFeedbackGenerator(style: style, view: $0) }
            ?? UIImpactFeedbackGenerator(style: style)
        self.generator = generator
        generator.impactOccurred(intensity: softly ? intensity * 0.625 : intensity)
        // Keep the engine warm for the next key.
        generator.prepare()
    }
}
#endif
