//
//  HardwareKeyIllustrations.swift
//  rootshell
//
//  The security key drawn on the YubiKey screens and in the PIN, insert and
//  touch prompts: a 3D model of the key's own form factor, rendered by
//  HardwareKeyModel.metal, that turns under the light, shakes off a wrong PIN,
//  slides into its port, or waits to be touched.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// The bodies HardwareKeyModel.metal can draw. Raw values match its Shape enum.
enum SecurityKeyShape: Int, CaseIterable {
    case keychainC, keychainA, nanoC, nanoA
    /// A rootshell fob, for a key that is unknown or has no model of its own.
    case generic

    /// Lengths along the key in 10 mm units, from the model's origin.
    struct Geometry {
        let middle: CGFloat
        /// Where it is touched.
        let contact: CGFloat
        /// Where the plug starts, and how far it goes into the port.
        let shoulder: CGFloat
        let plug: CGFloat
        let plugWidth: CGFloat
        /// Room for the key at any turn used here.
        let extent: CGSize
        /// Nanos are drawn larger than life, or they would be specks.
        let magnification: CGFloat
        /// Lit so the gold shows.
        let rest: SecurityKeyModelView.Turn
    }

    var geometry: Geometry {
        switch self {
        case .keychainC:
            Geometry(middle: 0.585, contact: 0.2, shoulder: 2.15, plug: 0.67, plugWidth: 0.84,
                     extent: CGSize(width: 4.8, height: 2.3), magnification: 1,
                     rest: .init(pitch: -0.46, yaw: 0.10, roll: 0.07))
        case .keychainA:
            Geometry(middle: 0.585, contact: 0.2, shoulder: 1.65, plug: 1.17, plugWidth: 1.24,
                     extent: CGSize(width: 4.8, height: 2.3), magnification: 1,
                     rest: .init(pitch: -0.46, yaw: 0.10, roll: 0.07))
        case .nanoC:
            Geometry(middle: 0, contact: -0.335, shoulder: -0.175, plug: 0.68, plugWidth: 0.84,
                     extent: CGSize(width: 1.7, height: 1.64), magnification: 1.4,
                     rest: .init(pitch: -0.46, yaw: 0.42, roll: 0.10))
        case .nanoA:
            Geometry(middle: 0, contact: -0.57, shoulder: -0.49, plug: 1.14, plugWidth: 1.24,
                     extent: CGSize(width: 1.7, height: 1.64), magnification: 1.4,
                     rest: .init(pitch: -0.46, yaw: 0.22, roll: 0.10))
        case .generic:
            Geometry(middle: 0.31, contact: 0, shoulder: 0.98, plug: 0.62, plugWidth: 0.84,
                     extent: CGSize(width: 3.1, height: 2.3), magnification: 1,
                     rest: .init(pitch: -0.42, yaw: 0.16, roll: 0.07))
        }
    }

    /// Points per 10 mm once drawn at `scale`.
    func unit(_ scale: CGFloat) -> CGFloat { scale * geometry.magnification }

    /// Where the contact sits from the middle of the view, in points.
    func contactOffset(scale: CGFloat) -> CGFloat {
        (geometry.contact - geometry.middle) * unit(scale)
    }
}

/// The key at a given attitude. Zero turn is flat to the viewer with the
/// connector to the right.
struct SecurityKeyModelView: View {
    struct Turn: Equatable {
        var pitch: Double
        var yaw: Double
        var roll: Double
    }

    var shape = SecurityKeyShape.generic
    /// The shape's own resting attitude when nil.
    var turn: Turn?
    /// Points per 10 mm of a keychain key, which is 4.5 of these long.
    let scale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let geometry = shape.geometry
        let unit = shape.unit(scale)
        let turn = turn ?? geometry.rest
        let size = CGSize(width: geometry.extent.width * unit, height: geometry.extent.height * unit)
        Rectangle()
            .fill(.white)
            .frame(width: size.width, height: size.height)
            .colorEffect(ShaderLibrary.hardwareKeyModel(
                .float2(size.width / 2 - geometry.middle * unit, size.height / 2),
                .float(unit),
                .float3(turn.pitch, turn.yaw, turn.roll),
                .float(CGFloat(shape.rawValue)),
                .float(colorScheme == .light ? 1 : 0),
                .float(1 / displayScale)
            ))
            .shadow(color: .black.opacity(0.28), radius: scale * 0.12, y: scale * 0.1)
            .accessibilityHidden(true)
    }
}

/// The key at rest, turning once under the light when it appears or `trigger`
/// changes, and over and over while `isActive`. With `refuses` it shakes its
/// head instead, once.
struct SecurityKeyTurntable: View {
    var shape = SecurityKeyShape.generic
    let scale: CGFloat
    var isActive = false
    var trigger = false
    var refuses = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0

    private static let duration = 3.0

    var body: some View {
        let rest = shape.geometry.rest
        SecurityKeyModelView(shape: shape, scale: scale)
            .hidden()
            .overlay {
                Color.clear.keyframeAnimator(initialValue: rest, trigger: turns) { _, turn in
                    SecurityKeyModelView(shape: shape, turn: turn, scale: scale)
                } keyframes: { _ in
                    KeyframeTrack(\.yaw) {
                        if refuses {
                            CubicKeyframe(rest.yaw - 0.42, duration: 0.12)
                            CubicKeyframe(rest.yaw + 0.36, duration: 0.15)
                            CubicKeyframe(rest.yaw - 0.24, duration: 0.14)
                            CubicKeyframe(rest.yaw + 0.12, duration: 0.13)
                            CubicKeyframe(rest.yaw, duration: 0.16)
                        } else {
                            CubicKeyframe(rest.yaw - 0.52, duration: 1.0)
                            CubicKeyframe(rest.yaw + 0.28, duration: 1.2)
                            CubicKeyframe(rest.yaw, duration: 0.8)
                        }
                    }
                    KeyframeTrack(\.pitch) {
                        if refuses {
                            LinearKeyframe(rest.pitch, duration: 0.7)
                        } else {
                            CubicKeyframe(rest.pitch + 0.16, duration: 1.0)
                            CubicKeyframe(rest.pitch - 0.10, duration: 1.2)
                            CubicKeyframe(rest.pitch, duration: 0.8)
                        }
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
    let width: CGFloat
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
            .frame(width: width)
    }
}

/// Insert phase: the key squares up to the port, slides home, seats with a
/// small nudge, then backs out to try again.
struct YubiKeyInsertIllustration: View {
    var shape = SecurityKeyShape.generic

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pose {
        var x: CGFloat
        var turn = SecurityKeyModelView.Turn(pitch: -0.42, yaw: 0.42, roll: 0)
    }

    private static let scale: CGFloat = 21
    private static let portWidth: CGFloat = 30

    /// Far enough out for the plug to clear the port.
    private var out: CGFloat { -(shape.geometry.plug * shape.unit(Self.scale) + 20) }

    /// The key at its furthest out, and the port.
    private var width: CGFloat {
        let geometry = shape.geometry
        let behind = geometry.shoulder - geometry.middle + geometry.extent.width / 2
        return behind * shape.unit(Self.scale) - out + Self.portWidth
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if reduceMotion {
                key(Pose(x: out * 0.35, turn: .init(pitch: -0.36, yaw: 0, roll: 0)))
            } else {
                Color.clear.keyframeAnimator(initialValue: Pose(x: out)) { _, pose in
                    key(pose)
                } keyframes: { _ in
                    // Every track totals 3.8s so the loop stays in sync.
                    KeyframeTrack(\.x) {
                        CubicKeyframe(out * 0.47, duration: 0.9)
                        CubicKeyframe(0, duration: 0.45)
                        CubicKeyframe(0, duration: 0.9)
                        CubicKeyframe(out, duration: 0.8)
                        LinearKeyframe(out, duration: 0.75)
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
            PortEdgeView(width: Self.portWidth, slotHeight: shape.geometry.plugWidth * shape.unit(Self.scale))
        }
        .frame(width: width, height: 64)
        .accessibilityHidden(true)
    }

    /// At x = 0 the plug is fully behind the device's edge.
    private func key(_ pose: Pose) -> some View {
        let geometry = shape.geometry
        let shoulder = (geometry.shoulder - geometry.middle) * shape.unit(Self.scale)
        return SecurityKeyModelView(shape: shape, turn: pose.turn, scale: Self.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: width / 2 - Self.portWidth - shoulder + pose.x)
            // Nothing past the port's opaque part: the device fades out behind it,
            // and a USB-A Nano is longer than what is drawn of it.
            .mask {
                Rectangle()
                    .padding(.trailing, Self.portWidth / 2)
                    .padding([.leading, .vertical], -8)
            }
    }
}

/// Touch phase: the key held up to the light with sonar rings leaving its gold
/// contact and a fingertip nudging toward it.
struct YubiKeyTouchIllustration: View {
    var shape = SecurityKeyShape.generic

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scale: CGFloat = 32

    var body: some View {
        let contact = shape.contactOffset(scale: Self.scale)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let turn = SecurityKeyModelView.Turn(
                pitch: -0.40 + 0.07 * sin(t * 0.9), yaw: -0.10 + 0.24 * sin(t * 1.3), roll: 0
            )
            ZStack {
                SecurityKeyModelView(shape: shape, turn: turn, scale: Self.scale)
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
