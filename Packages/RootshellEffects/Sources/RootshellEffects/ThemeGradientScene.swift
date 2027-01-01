//
//  ThemeGradientScene.swift
//  rootshell
//
//  Encodes one Theme Gradient frame with ThemeGradient.metal. No view code.
//

import Foundation
import Metal

/// Matches ThemeGradientUniforms in ThemeGradient.metal
private struct ThemeGradientUniforms {
    var size: SIMD2<Float>
    var pixelScale: Float
    var lightMode: Float
    var offsetsA: SIMD4<Float>
    var offsetsB: SIMD4<Float>
    var radii: SIMD4<Float>
    var warpPhases: SIMD4<Float>
    var primary: SIMD4<Float>
    var accent: SIMD4<Float>
    var mid: SIMD4<Float>
    var look: SIMD4<Float>
}

struct ThemeGradientFrame {
    /// Points the texture covers.
    var size: CGSize
    /// Height the glows are arranged in; the rest carries on beneath the keyboard.
    var sceneHeight: CGFloat
    var pose: ThemeGradientPose
    var colors: [SIMD3<Double>]
    var isLight: Bool
    var intensity: Double
    var isBackdrop: Bool
}

final class ThemeGradientScene {
    private enum Failure: Error { case unavailable(String) }

    /// The gradient is soft: this many pixels a point is enough on any screen.
    private static let pixelsPerPoint = 0.5
    private static let maximumPixels = 400_000.0
    /// For crossfades and easing, which move faster than the drift.
    static let transitionFrameRate = 30.0

    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice, library: MTLLibrary? = nil) throws {
        guard let queue = device.makeCommandQueue(), let library = library ?? device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "themeGradientVertex"),
              let fragment = library.makeFunction(name: "themeGradientFragment") else {
            throw Failure.unavailable("Metal queue, library or functions")
        }
        queue.label = "Theme Gradient"
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "themeGradient"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.queue = queue
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        assert(MemoryLayout<ThemeGradientUniforms>.stride == 144)
    }

    static func pixels(for size: CGSize) -> CGSize {
        let wanted = Double(size.width * size.height) * pixelsPerPoint * pixelsPerPoint
        let scale = pixelsPerPoint * min(1, (maximumPixels / max(wanted, 1)).squareRoot())
        return CGSize(width: max(1, (size.width * scale).rounded(.up)), height: max(1, (size.height * scale).rounded(.up)))
    }

    /// Frames a second that keep each step of the drift below what the eye picks out.
    static func driftFrameRate(speed: Double) -> Double { min(max(10 * speed, 6), 20) }

    func encode(_ frame: ThemeGradientFrame, pass: MTLRenderPassDescriptor, pixelWidth: Int, command: MTLCommandBuffer) {
        func color(_ c: SIMD3<Double>) -> SIMD4<Float> { SIMD4(SIMD3<Float>(c), 1) }
        let offsets = frame.pose.offsets.map { SIMD2<Float>($0) }
        var uniforms = ThemeGradientUniforms(
            size: SIMD2(Float(frame.size.width), Float(max(1, frame.sceneHeight))),
            pixelScale: Float(pixelWidth) / Float(frame.size.width),
            lightMode: frame.isLight ? 1 : 0,
            offsetsA: SIMD4(lowHalf: offsets[0], highHalf: offsets[1]),
            offsetsB: SIMD4(lowHalf: offsets[2], highHalf: offsets[3]),
            radii: SIMD4(frame.pose.radii),
            warpPhases: SIMD4(frame.pose.warpPhases),
            primary: color(frame.colors[0]),
            accent: color(frame.colors[1]),
            mid: color(frame.colors[2]),
            look: SIMD4(Float(frame.intensity), frame.isBackdrop ? 1 : 0, Float(frame.pose.warp), 0))
        pass.colorAttachments[0].loadAction = .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ThemeGradientUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
