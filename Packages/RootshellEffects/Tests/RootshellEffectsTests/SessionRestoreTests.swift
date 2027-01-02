import Testing
import simd
@testable import RootshellEffects

@Suite struct SessionRestoreTests {
    private let frame: Float = 1 / 60

    /// The farthest any rounded corner of the icon reaches, as a fraction of the view.
    private func reach(_ pose: SessionRestoreMotion.Pose, field: Float = SessionRestoreMotion().field) -> Float {
        let corner = SIMD3<Float>(0.85, 0.85, SessionRestoreMotion.depth), signs: [Float] = [-1, 1]
        var farthest: Float = 0
        for x in signs { for y in signs { for z in signs {
            let p = pose.center + pose.rotation.act(corner * SIMD3(x, y, z) * pose.scale)
            let size = SessionRestoreMotion.cameraDistance / (SessionRestoreMotion.cameraDistance - p.z)
            farthest = max(farthest, max(abs(p.x), abs(p.y)) * size / field)
        } } }
        return farthest
    }

    @Test func keepsBouncingInsideItsView() {
        let motion = SessionRestoreMotion()
        var lowest: Float = 9, highest: Float = 0
        for i in 0..<(60 * 120) {
            let pose = motion.step(frame)
            #expect(reach(pose) < 0.98)
            #expect(pose.scale.min() >= 0 && abs(pose.bend.y) <= 0.5)
            if i > 60 {
                lowest = min(lowest, pose.center.z)
                highest = max(highest, pose.center.z)
            }
        }
        #expect(lowest < 0.3)
        #expect(highest > 1.5)
    }

    @Test func leavesPromptlyFromAnyMoment() {
        for start in stride(from: 0, through: 360, by: 7) {
            let motion = SessionRestoreMotion()
            for _ in 0..<start { _ = motion.step(frame) }
            motion.leave()
            #expect(!motion.isGone)
            var pose = motion.step(0)
            for _ in 0..<27 {
                pose = motion.step(frame)
                #expect(reach(pose) < 1)
            }
            #expect(motion.isGone)
            #expect(abs(pose.scale.x) < 0.01)
        }
    }

    @Test func comesBackWithoutAJump() {
        let landing: Float = 0.2
        for start in stride(from: 1, through: 25, by: 3) {
            let motion = SessionRestoreMotion()
            for _ in 0..<90 { _ = motion.step(frame) }
            motion.leave()
            for _ in 0..<start { _ = motion.step(frame) }
            let before = motion.step(0)
            motion.arrive()
            #expect(!motion.isGone)
            let after = motion.step(1 / 240)
            // No more than a landing moves it in the same time.
            #expect(simd_distance(before.scale, after.scale) < landing)
            #expect(simd_distance(before.center, after.center) < landing)
            var pose = after
            for _ in 0..<60 { pose = motion.step(frame) }
            #expect(pose.scale.x > 0.85)
        }
    }

    @Test func calmsDownOverALongWait() {
        func rests(after seconds: Int) -> Int {
            let motion = SessionRestoreMotion()
            for _ in 0..<(60 * seconds) { _ = motion.step(frame) }
            return (0..<(60 * 10)).count { _ in
                _ = motion.step(frame)
                return motion.isResting
            }
        }
        #expect(rests(after: 1) == 0)
        #expect(rests(after: 120) > 60 * 4)
    }

    @Test func restsOnShowUntilPoked() {
        let motion = SessionRestoreMotion(.showcase)
        for _ in 0..<180 { #expect(reach(motion.step(frame), field: motion.field) < 1) }
        #expect(motion.isResting)
        for _ in 0..<(60 * 30) { #expect(motion.step(frame).center.z < 0.3) }
        // Poked at every stage of a leap, including the full turn.
        var highest: Float = 0
        for i in 0..<900 {
            if i % 37 == 0 { motion.poke() }
            let pose = motion.step(frame)
            highest = max(highest, pose.center.z)
            #expect(reach(pose, field: motion.field) < 1)
        }
        #expect(highest > 0.8)
    }
}
