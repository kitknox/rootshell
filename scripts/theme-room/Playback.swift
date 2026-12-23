// A paced render pass through the catalog. Measure offscreen SwiftUI rasterization
// separately from the app's display and event handling. No frames are saved.
import Foundation
import CoreGraphics

extension Render {
    // ImageRenderer typically returns little-endian premultiplied BGRA on Mac.
    // Check the layout before inspecting the alpha byte in a native pixel.
    private static func alphaOffset(_ image: CGImage) -> Int {
        precondition(image.bitsPerPixel == 32 && image.bitsPerComponent == 8)
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        let little = order == .byteOrder32Little
        switch image.alphaInfo {
        case .premultipliedFirst, .first: return little ? 3 : 0
        case .premultipliedLast, .last: return little ? 0 : 3
        default: preconditionFailure("Playback requires a renderer with an alpha channel")
        }
    }

    static func playback(_ names: [String]) throws {
        let sizes = [phone, CGSize(width: 320, height: 162), CGSize(width: 560, height: 248),
                     CGSize(width: 680, height: 110)]
        let fps = 30.0
        let frameCount = 105
        precondition(!names.isEmpty)
        var transition = try ThemeRoomTransition(load(names.last!))
        let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        var samples = [Double]()
        var overruns = 0
        // Six phases per selection: paint, settle, tap, ambient, collapse, hold.
        // Include an interrupted paint periodically to exercise the handoff.
        for (i, name) in names.enumerated() {
            let target = try load(name)
            let size = sizes[i % sizes.count]
            let index = i * frameCount
            let stamp = epoch.addingTimeInterval(Double(index) / fps)
            let interrupted = i % 5 == 0
            transition.select(interrupted ? try load(names[(i + 1) % names.count]) : target, at: stamp) { $0.held(size: size, scale: 3, time: stamp.timeIntervalSinceReferenceDate) }
            var times = [Double]()
            for f in 0..<frameCount {
                let t = Double(f) / fps
                let due = start + Double(index + f) / fps
                let delay = due - ProcessInfo.processInfo.systemUptime
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                let now = ProcessInfo.processInfo.systemUptime
                let date = stamp.addingTimeInterval(t)
                if interrupted && f == 10 { transition.select(target, at: date) { $0.held(size: size, scale: 3, time: date.timeIntervalSinceReferenceDate) } }
                let frame = transition.frame(at: date)
                if f >= 51 { precondition(frame.to == target && frame.progress == 1) }
                let touch = ThemeRoomPulse(location: CGPoint(x: size.width * 0.7, y: size.height * 0.62), age: t - 1.7)
                let collapse = min(1, max(0, (t - 2.8) / 0.4))
                let band = round(size.height - collapse * (size.height - 52))
                autoreleasepool {
                    let image = render(frame.to, size: size, band: band, from: frame.from, progress: frame.progress,
                                       time: date.timeIntervalSinceReferenceDate, pulse: touch.age >= 0 && touch.age < 1.4 ? touch : nil)
                    // Force deferred rendering. Sample the whole width including
                    // fractional clip boundaries, avoiding the outermost pixels.
                    let bytes = image.dataProvider!.data!
                    defer { withExtendedLifetime(bytes) {} }
                    let pixels = CFDataGetBytePtr(bytes)!
                    precondition(image.width == Int(size.width * 2) && image.height == Int(band * 2))
                    let alpha = alphaOffset(image)
                    let row = (2 + (f * 7) % (image.height - 4)) * image.bytesPerRow
                    for x in 2..<(image.width - 2) {
                        precondition(pixels[row + x * 4 + alpha] >= 244,
                                     "Unexpected transparency in \(name), frame \(f), x = \(x)")
                    }
                }
                let ms = (ProcessInfo.processInfo.systemUptime - now) * 1000
                times.append(ms)
                if ms > 1000 / fps { overruns += 1 }
            }
            samples += times
            times.sort()
            print("\(i + 1)\t\(name)\t\(target.room.style)\t\(Int(size.width))\t\(times[frameCount / 2])\t\(times[frameCount * 95 / 100])\t\(times.last!)")
            fflush(stdout)
        }
        samples.sort()
        print("Frames", samples.count, "median ms", samples[samples.count / 2], "p95 ms", samples[samples.count * 95 / 100],
              "over budget", overruns)
    }
}
