// Headless visual regression harness for the production Canvas. Run scripts/theme-room/run.sh.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@main @MainActor
struct Render {
    static let output = URL(fileURLWithPath: ".build/theme-room", isDirectory: true)
    nonisolated static let phone = CGSize(width: 360, height: ThemeRoomScene.heightClearingChip(width: 360))

    static func load(_ name: String) throws -> ThemeRoomState {
        let file = try String(contentsOfFile: "Resources/themes/" + name, encoding: .utf8)
        var values = [String: String]()
        var palette = Array(repeating: "", count: 8)
        for line in file.components(separatedBy: .newlines) {
            let pair = line.components(separatedBy: " = ")
            guard pair.count == 2 else { continue }
            values[pair[0]] = pair[1]
            if pair[0] == "palette" {
                let entry = pair[1].split(separator: "=")
                if entry.count == 2, let i = Int(entry[0]), palette.indices.contains(i) {
                    palette[i] = String(entry[1])
                }
            }
        }
        guard let bg = values["background"], let fg = values["foreground"] else { throw CocoaError(.fileReadCorruptFile) }
        let p = ThemeRoomPalette(background: bg, foreground: fg, cursor: values["cursor-color"] ?? fg, palette: palette)
        return ThemeRoomState(palette: p, room: ThemeRoom(name: name, isLight: p.isLight))
    }

    static func render(_ state: ThemeRoomState, size: CGSize = phone, band: CGFloat? = nil,
                       from: ThemeRoomState? = nil, progress: Double = 1, time: Double = 4.1,
                       reduceMotion: Bool = false, pulse: ThemeRoomPulse? = nil) -> CGImage {
        let offset = band.map { ThemeRoomScene.bandOffset(size: size, band: $0) } ?? 0
        let view = Canvas { context, _ in
            context.translateBy(x: 0, y: -offset)
            ThemeRoomScene.draw(&context, size: size, from: from, to: state, progress: progress,
                                time: time, reduceMotion: reduceMotion, pulse: pulse)
        }.frame(width: size.width, height: band ?? size.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage!
    }

    static func png(_ image: CGImage, _ name: String) throws {
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
    }

    static func main() throws {
        let names = ["Catppuccin Mocha", "TokyoNight", "GitHub Light Default", "Nord", "12-bit Rainbow", "Night Owl",
                     "Dracula", "Kanagawa Wave", "Everforest Light Med", "Matrix", "Nordfox", "rootshell AMOLED",
                     "Sakura", "Chalk", "Banana Blueberry", "Cyberpunk", "Light Owl", "Homebrew",
                     "Ocean", "Solarized Dark Patched", "Ayu Light", "Catppuccin Latte"]
        let args = CommandLine.arguments
        if args.contains("--all") {
            let files = try FileManager.default.contentsOfDirectory(atPath: "Resources/themes").filter { !$0.hasPrefix(".") }
            var counts = [RoomStyle: Int]()
            for name in files.sorted() {
                try autoreleasepool {
                    let state = try load(name)
                    let image = render(state)
                    precondition(image.width == 720 && image.height > 0)
                    counts[state.room.style, default: 0] += 1
                }
            }
            for style in RoomStyle.allCases {
                precondition(counts[style] != nil)
                print("\(style)  \(counts[style]!)")
            }
            print("Rendered all \(files.count) bundled themes")
            return
        }

        let gallery = ["rootshell AMOLED", "Catppuccin Mocha", "Nord", "TokyoNight", "Kanagawa Wave", "Dracula",
                       "Ocean", "Ayu Light", "Night Owl", "Matrix", "Cyberpunk", "Sakura"]
        var images = [String: CGImage]()
        for name in names {
            let image = try render(load(name))
            try png(image, name)
            images[name] = image
        }
        let sheet = Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(0..<(gallery.count / 2), id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        let name = gallery[row * 2 + column]
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: name).font(.headline)
                            Image(decorative: images[name]!, scale: 2).clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .background(Color(white: 0.09))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        try png(renderer.cgImage!, "gallery")

        let a = try load(args.count > 1 ? args[1] : "Nord")
        let b = try load(args.count > 2 ? args[2] : "Catppuccin Mocha")
        let c = try load("TokyoNight")
        try png(render(b, band: 52), "band")
        try png(render(c, size: CGSize(width: 700, height: 110)), "landscape")
        try png(render(a, size: CGSize(width: 540, height: 270)), "tablet")

        let start = Date(timeIntervalSinceReferenceDate: 4.1)
        var transition = ThemeRoomTransition(a)
        transition.select(b, at: start)
        let interruption = start.addingTimeInterval(0.41)
        let frame = transition.frame(at: interruption)
        transition.select(c, at: interruption)
        let resumed = transition.frame(at: interruption)
        precondition(abs(frame.progress - resumed.progress) < 1e-6 && frame.to == resumed.to)
        transition.select(a, at: interruption.addingTimeInterval(0.05))
        precondition(transition.frame(at: start.addingTimeInterval(2)).to == a)

        // During Reduce Motion neither the interaction nor the clock may alter the still.
        let location = CGPoint(x: 265, y: 115)
        let still = render(b, reduceMotion: true)
        let changed = render(b, from: a, progress: 0.4, time: 9, reduceMotion: true,
                             pulse: ThemeRoomPulse(location: location, age: 0.2))
        precondition(CFEqual(still.dataProvider!.data!, changed.dataProvider!.data!))

        let url = output.appendingPathComponent("repaint.gif")
        let gif = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 90, nil)!
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        transition = ThemeRoomTransition(a)
        transition.select(b, at: start.addingTimeInterval(0.3))
        for i in 0..<90 {
            try autoreleasepool {
                let t = Double(i) / 20
                if i == 60 { transition.select(a, at: start.addingTimeInterval(t)) }
                let frame = transition.frame(at: start.addingTimeInterval(t))
                let pulse = (1.6..<3).contains(t) ? ThemeRoomPulse(location: location, age: t - 1.6) : nil
                let image = render(frame.to, from: frame.from, progress: frame.progress, time: 4.1 + t, pulse: pulse)
                if [10, 15, 20, 36].contains(i) { try png(image, "frame-\(i)") }
                let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]]
                CGImageDestinationAddImage(gif, image, props as CFDictionary)
            }
        }
        precondition(CGImageDestinationFinalize(gif))
        print("Rendered \(names.count) rooms, size variants and animation in \(output.path)")
    }
}
