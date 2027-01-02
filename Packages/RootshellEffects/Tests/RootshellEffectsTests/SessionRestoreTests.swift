import Testing
import simd
@testable import RootshellEffects

@MainActor
struct SessionRestoreTests {
    private static let split = [
        SessionRestoreSlot(center: SIMD2(0.28, 0.5), size: SIMD2(0.56, 1), cursor: SIMD4(0.1, 0.2, 0.02, 0.04)),
        SessionRestoreSlot(center: SIMD2(0.78, 0.25), size: SIMD2(0.44, 0.5)),
        SessionRestoreSlot(center: SIMD2(0.78, 0.75), size: SIMD2(0.44, 0.5)),
    ]

    /// Steps at 60 fps and returns the last frame of a landing begun after `wait`.
    private func landing(after wait: Float, on slots: [SessionRestoreSlot], aspect: Float,
                         cue: (SessionRestoreMotion) -> Void = { _ in }) -> (SessionRestoreMotion, [SessionRestoreMotion.Slab]) {
        let motion = SessionRestoreMotion(aspect: aspect)
        var time: Float = 0
        while time < wait {
            if time >= wait / 2 { cue(motion) }
            _ = motion.step(1 / 60, landed: 0)
            time += 1 / 60
        }
        motion.land(on: slots)
        return (motion, motion.step(1 / 60, landed: SessionRestoreMotion.landing))
    }

    @Test(arguments: [0, 0.05, 0.4, 1.2, 2.6, 4.35, 9] as [Float])
    func landsExactlyOnThePanesFromAnyMoment(wait: Float) {
        for aspect in [0.46, 1.33, 2.4] as [Float] {
            for count in 1...3 {
                let slots = Array(Self.split.prefix(count))
                let cues: [(SessionRestoreMotion) -> Void] = [{ _ in }, { $0.wake() }, { $0.gather(into: slots) }]
                for cue in cues {
                    let (motion, slabs) = landing(after: wait, on: slots, aspect: aspect, cue: cue)
                    #expect(Set(slabs.map(\.slot)) == Set(slots.indices))
                    #expect(slabs.count == count)
                    for slab in slabs {
                        let slot = slots[slab.slot], full = slot.size * motion.camera.halfField
                        #expect(simd_distance(slab.center, motion.camera.point(slot.center)) < 0.001)
                        #expect(simd_distance(SIMD2(slab.half.x, slab.half.y), full) < 0.001)
                        #expect(slab.live == 1 && slab.eyeFade == 1 && slab.lamp < 0.001)
                    }
                }
            }
        }
    }

    @Test func morePanesThanSlabsEachGetOne() {
        let slots = (0..<12).map {
            SessionRestoreSlot(center: SIMD2((Float($0 % 4) + 0.5) / 4, (Float($0 / 4) + 0.5) / 3), size: SIMD2(0.25, 1.0 / 3))
        }
        let (_, slabs) = landing(after: 1, on: slots, aspect: 1.33)
        #expect(slabs.map(\.slot).sorted() == Array(0..<SessionRestoreMotion.maximumSlabs))
    }

    @Test func aLongWaitStaysFiniteAndOnTheFloor() {
        let motion = SessionRestoreMotion(aspect: 0.46)
        for frame in 0..<3600 {
            let slabs = motion.step(1 / 60, landed: 0)
            for slab in slabs {
                #expect(slab.center.y.isFinite && abs(slab.center.x) < 2.5)
                if frame > 300 { #expect(slab.center.y < 1) }
            }
        }
        #expect(motion.isDozing)
    }

    /// The square is the one `hashMark` leaves open in SessionRestore.metal.
    @Test func theEyeStaysInsideTheHash() {
        for aspect in [0.46, 1.33] as [Float] {
            let motion = SessionRestoreMotion(aspect: aspect)
            for frame in 0..<900 {
                if frame == 600 { motion.wake() }
                for slab in motion.step(1 / 60, landed: 0) {
                    let square = SIMD2<Float>(0.108, 0.118) * (1.45 * min(slab.half.x, slab.half.y))
                    #expect(abs(slab.eye.x) + slab.eye.z <= square.x * 1.001)
                    #expect(abs(slab.eye.y) + slab.eye.w <= square.y * 1.001)
                }
            }
        }
    }
}
