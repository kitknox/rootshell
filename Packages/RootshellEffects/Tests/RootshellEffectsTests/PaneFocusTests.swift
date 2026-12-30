import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd
import Synchronization
import Testing
@testable import RootshellEffects

@MainActor
struct PaneFocusTests {
    @Test func focusCrossesTheSharedEdge() {
        let left = CGRect(x: 0, y: 0, width: 100, height: 200), right = CGRect(x: 108, y: 0, width: 100, height: 80)
        let across = PaneFocusPath(from: left, to: right)
        #expect(across.direction == SIMD2(1, 0))
        #expect(across.exit == CGPoint(x: 100, y: 40))
        #expect(across.entry == CGPoint(x: 108, y: 40))
        let back = PaneFocusPath(from: right, to: left)
        #expect(back.direction == SIMD2(-1, 0))
        #expect(back.exit == across.entry)
        #expect(back.entry == across.exit)

        let below = PaneFocusPath(from: left, to: CGRect(x: 0, y: 208, width: 208, height: 90))
        #expect(below.direction == SIMD2(0, 1))
        #expect(below.exit == CGPoint(x: 50, y: 200))
        #expect(below.entry == CGPoint(x: 50, y: 208))
    }

    /// Diagonal neighbors and overlapping floating panes, even one centered on the other.
    @Test(arguments: [
        CGRect(x: 120, y: 120, width: 100, height: 100), CGRect(x: -140, y: 130, width: 100, height: 100),
        CGRect(x: 40, y: 30, width: 200, height: 100), CGRect(x: 25, y: 25, width: 50, height: 50),
    ])
    func directionIsAlwaysAUnitVector(to: CGRect) {
        let from = CGRect(x: 0, y: 0, width: 100, height: 100)
        let path = PaneFocusPath(from: from, to: to)
        #expect(abs(simd_length(path.direction) - 1) < 1e-5)
        #expect(from.insetBy(dx: -1, dy: -1).contains(path.exit))
        #expect(to.insetBy(dx: -1, dy: -1).contains(path.entry))
    }

    /// The shaders read these structures by offset.
    @Test func uniformsMatchTheShaders() {
        #expect(MemoryLayout<PaneFocusPictureUniforms>.offset(of: \.tint) == 48)
        #expect(MemoryLayout<PaneFocusPictureUniforms>.offset(of: \.extended) == 80)
        #expect(MemoryLayout<PaneFocusPictureUniforms>.stride == 96)
        #expect(MemoryLayout<PaneFocusLightUniforms>.offset(of: \.tint) == 96)
        #expect(MemoryLayout<PaneFocusLightUniforms>.offset(of: \.iridescent) == 140)
        #expect(MemoryLayout<PaneFocusLightUniforms>.stride == 144)
    }

    @Test func everyEffectDrawsSomething() {
        for effect in PaneFocusEffect.allCases where effect != .off {
            #expect(effect.redrawsPicture || effect.drawsLight)
            #expect(!effect.summary.isEmpty)
        }
    }

    /// Doze has nothing to draw over a pane that only wakes up.
    @Test func dozeOnlyDrawsLightForTheLosingPane() {
        #expect(!PaneFocusEffect.doze.drawsLight(losing: false, gaining: true))
        #expect(PaneFocusEffect.doze.drawsLight(losing: true, gaining: false))
        #expect(PaneFocusEffect.smoke.drawsLight(losing: false, gaining: true))
        #expect(!PaneFocusEffect.jelly.drawsLight(losing: true, gaining: true))
    }

    @Test func nothingIsSubmittedOnceTheGateCloses() {
        let prohibited = Mutex(false)
        let gate = PaneFocusGate(drawProhibited: { prohibited.withLock { $0 } })
        var submissions = 0
        #expect(gate.submit { submissions += 1 })
        prohibited.withLock { $0 = true }
        #expect(gate.isClosed && !gate.isCancelled)
        #expect(!gate.submit { submissions += 1 })
        prohibited.withLock { $0 = false }
        #expect(gate.submit { submissions += 1 })
        gate.cancel()
        #expect(!gate.submit { submissions += 1 })
        #expect(submissions == 2)
    }

    /// Cancelling waits for a frame that is being submitted, so none lands afterwards.
    @Test func cancelWaitsForASubmissionInProgress() {
        let gate = PaneFocusGate(drawProhibited: { false })
        let finished = Mutex(false), began = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = gate.submit {
                began.signal()
                Thread.sleep(forTimeInterval: 0.05)
                finished.withLock { $0 = true }
            }
        }
        began.wait()
        gate.cancel()
        #expect(finished.withLock { $0 })
    }

    /// A gateway card hides its shell by hiding the renderer: the shell must not
    /// come back through an effect, whether hidden before it starts or during it.
    @Test func aHiddenRendererIsNeverRedrawn() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: """
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 closeScreenVertex(uint id [[vertex_id]]) {
                return float4(float2((id << 1) & 2, id & 2)*2.0 - 1.0, 0, 1);
            }
            fragment float4 focusJellyFragment() { return float4(1); }
            """, options: nil)
        let assets = try #require(PaneFocusAssets(device: device, library: library))
        let pixels = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pane = CALayer(), renderer = CALayer()
        renderer.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        renderer.contents = pixels.makeImage()
        pane.addSublayer(renderer)
        func player() -> PaneFocusPicturePlayer? {
            PaneFocusPicturePlayer(effect: .jelly, source: renderer, uniforms: .init(), assets: assets,
                                   frameRate: 60, drawProhibited: { false })
        }

        renderer.isHidden = true
        #expect(player() == nil)
        #expect(pane.sublayers?.count == 1 && renderer.opacity == 1)

        renderer.isHidden = false
        let playing = try #require(player())
        #expect(pane.sublayers?.count == 2 && renderer.opacity == 0)
        playing.step()
        #expect(pane.sublayers?.count == 2 && renderer.opacity == 0)
        renderer.isHidden = true
        playing.step()
        #expect(pane.sublayers?.count == 1 && renderer.opacity == 1)
    }
}
