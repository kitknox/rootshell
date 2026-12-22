//
//  HardwareKeyIllustrations.swift
//  rootshell
//
//  The security key drawn on the YubiKey screen and in HardwareKeyPromptView:
//  one 3D model, rendered by HardwareKeyModel.metal, that turns under the light,
//  slides into its port, or waits to be touched.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// The key at a given attitude. Zero turn is flat to the viewer with the
/// connector to the right.
struct SecurityKeyModelView: View {
    struct Turn: Equatable {
        /// Lit so the gold shows its spun highlights.
        static let rest = Turn(pitch: -0.46, yaw: 0.10, roll: 0.07)

        var pitch: Double
        var yaw: Double
        var roll: Double
    }

    let turn: Turn
    /// Points per 10 mm; the key is 4.5 of these long.
    let scale: CGFloat

    /// The key's middle and its touch contact, measured from the model's origin.
    private static let middle = 0.585
    private static let contact = 0.2
    /// Where the contact sits from the middle of the view, in points.
    static func contactOffset(scale: CGFloat) -> CGFloat { (contact - middle) * scale }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let size = CGSize(width: scale * 4.8, height: scale * 2.3)
        Rectangle()
            .fill(.white)
            .frame(width: size.width, height: size.height)
            .colorEffect(ShaderLibrary.hardwareKeyModel(
                .float2(size.width / 2 - Self.middle * scale, size.height / 2),
                .float(scale),
                .float3(turn.pitch, turn.yaw, turn.roll),
                .float(colorScheme == .light ? 1 : 0),
                .float(1 / displayScale)
            ))
            .shadow(color: .black.opacity(0.28), radius: scale * 0.12, y: scale * 0.1)
            .accessibilityHidden(true)
    }
}

/// The key at rest, turning once under the light when it appears or `trigger`
/// changes, and over and over while `isActive`.
struct SecurityKeyTurntable: View {
    let scale: CGFloat
    let isActive: Bool
    let trigger: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0

    private static let duration = 3.0

    var body: some View {
        SecurityKeyModelView(turn: .rest, scale: scale)
            .hidden()
            .overlay {
                Color.clear.keyframeAnimator(initialValue: SecurityKeyModelView.Turn.rest, trigger: turns) { _, turn in
                    SecurityKeyModelView(turn: turn, scale: scale)
                } keyframes: { _ in
                    let rest = SecurityKeyModelView.Turn.rest
                    KeyframeTrack(\.yaw) {
                        CubicKeyframe(-0.42, duration: 1.0)
                        CubicKeyframe(0.38, duration: 1.2)
                        CubicKeyframe(rest.yaw, duration: 0.8)
                    }
                    KeyframeTrack(\.pitch) {
                        CubicKeyframe(-0.30, duration: 1.0)
                        CubicKeyframe(-0.56, duration: 1.2)
                        CubicKeyframe(rest.pitch, duration: 0.8)
                    }
                }
            }
            .onChange(of: trigger) { turn() }
            .task(id: isActive) {
                turn()
                while isActive {
                    do { try await Task.sleep(for: .seconds(Self.duration)) } catch { return }
                    turn()
                }
            }
    }

    private func turn() {
        if !reduceMotion { turns += 1 }
    }
}

/// The edge of a device, standing in front of the key so the connector
/// disappears into it.
private struct PortEdgeView: View {
    let slotHeight: CGFloat

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 5, style: .continuous)
            .fill(LinearGradient(
                stops: [
                    .init(color: Color(white: 0.80), location: 0),
                    .init(color: Color(white: 0.56), location: 0.10),
                    .init(color: Color(white: 0.44), location: 0.35),
                    .init(color: Color(white: 0.38), location: 1),
                ],
                startPoint: .leading, endPoint: .trailing
            ))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2, style: .continuous)
                    .fill(.black.opacity(0.7))
                    .frame(width: 2.5, height: slotHeight)
            }
            // The rest of the device trails off.
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.62), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 30)
    }
}

/// Insert phase: the key squares up to the port, slides home, seats with a
/// small nudge, then backs out to try again.
struct YubiKeyInsertIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pose {
        var x: CGFloat = -34
        var turn = SecurityKeyModelView.Turn(pitch: -0.42, yaw: 0.42, roll: 0)
    }

    private static let scale: CGFloat = 21

    var body: some View {
        ZStack(alignment: .trailing) {
            if reduceMotion {
                key(Pose(x: -12, turn: .init(pitch: -0.36, yaw: 0, roll: 0)))
            } else {
                Color.clear.keyframeAnimator(initialValue: Pose()) { _, pose in
                    key(pose)
                } keyframes: { _ in
                    // Every track totals 3.8s so the loop stays in sync.
                    KeyframeTrack(\.x) {
                        CubicKeyframe(-16, duration: 0.9)
                        CubicKeyframe(0, duration: 0.45)
                        CubicKeyframe(0, duration: 0.9)
                        CubicKeyframe(-34, duration: 0.8)
                        LinearKeyframe(-34, duration: 0.75)
                    }
                    // Flat to the port before the connector reaches it.
                    KeyframeTrack(\.turn.yaw) {
                        CubicKeyframe(0, duration: 0.85)
                        LinearKeyframe(0, duration: 1.4)
                        CubicKeyframe(-0.25, duration: 0.75)
                        CubicKeyframe(0.42, duration: 0.8)
                    }
                    KeyframeTrack(\.turn.pitch) {
                        CubicKeyframe(-0.30, duration: 0.85)
                        CubicKeyframe(-0.24, duration: 0.5)
                        CubicKeyframe(-0.30, duration: 0.9)
                        CubicKeyframe(-0.52, duration: 0.75)
                        CubicKeyframe(-0.42, duration: 0.8)
                    }
                }
            }
            PortEdgeView(slotHeight: 0.84 * Self.scale)
        }
        .frame(width: 164, height: 64)
        .accessibilityHidden(true)
    }

    /// At x = 0 the connector is fully behind the device's edge.
    private func key(_ pose: Pose) -> some View {
        SecurityKeyModelView(turn: pose.turn, scale: Self.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .offset(x: pose.x - 12.5)
    }
}

/// Touch phase: the key held up to the light with sonar rings leaving its gold
/// contact and a fingertip nudging toward it.
struct YubiKeyTouchIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scale: CGFloat = 32

    var body: some View {
        let contact = SecurityKeyModelView.contactOffset(scale: Self.scale)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            ZStack {
                SecurityKeyModelView(
                    turn: .init(pitch: -0.40 + 0.07 * sin(t * 0.9), yaw: -0.10 + 0.24 * sin(t * 1.3), roll: 0),
                    scale: Self.scale
                )
                if !reduceMotion {
                    rings(at: t).offset(x: contact)
                }
            }
        }
        .overlay {
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 24))
                .foregroundStyle(.orange)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .offset(x: contact + 17, y: 17)
                .symbolEffect(.wiggle, options: .repeat(.periodic(delay: 2.0)), isActive: !reduceMotion)
        }
        .frame(width: 164, height: 78)
        .accessibilityHidden(true)
    }

    private func rings(at t: TimeInterval) -> some View {
        Canvas { g, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            // Three rings phase-offset by a third of the cycle so the stagger
            // never drifts.
            for i in 0..<3 {
                let p = ((t / 1.8) + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                let radius = 17 + p * 20
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                g.stroke(
                    Circle().path(in: rect),
                    with: .color(.orange.opacity((1 - p) * 0.6)),
                    lineWidth: 2
                )
            }
        }
    }
}

#Preview("Insert") {
    YubiKeyInsertIllustration()
        .padding()
}

#Preview("Touch") {
    YubiKeyTouchIllustration()
        .padding()
}
