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
        return ThemeRoomState(palette: p, room: ThemeRoom(name: name, isLight: p.isLight)).painted()
    }

    static func render(_ state: ThemeRoomState, size: CGSize = phone, band: CGFloat? = nil,
                       from: ThemeRoomState? = nil, progress: Double = 1, time: Double = 4.1,
                       reduceMotion: Bool = false, pulse: ThemeRoomPulse? = nil) -> CGImage {
        let view = ThemeRoomPicture(size: size, band: band, from: from, to: state, progress: progress, time: time, reduceMotion: reduceMotion, pulse: pulse)
            .environment(\.displayScale, 2)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage!
    }

    static func png(_ image: CGImage, _ name: String) throws {
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
    }

    static func main() throws {
        ThemeRoomPicture.library = ShaderLibrary(url: output.appendingPathComponent("room.metallib"))
        let args = CommandLine.arguments
        if args.contains("--all") || args.contains("--playback") {
            let files = try FileManager.default.contentsOfDirectory(atPath: "Resources/themes").filter { !$0.hasPrefix(".") }
            if args.contains("--playback") { return try playback(files.sorted()) }
            var counts = [RoomStyle: Int]()
            let day = try load("Catppuccin Latte")
            let night = try load("Nord")
            for name in files.sorted() {
                try autoreleasepool {
                    let state = try load(name)
                    checkRoom(state, name: name, prior: state.palette.isLight ? night : day)
                    counts[state.room.style, default: 0] += 1
                }
            }
            for style in RoomStyle.allCases {
                precondition(counts[style] != nil)
                print("\(style)  \(counts[style]!)")
            }
            print("Checked all \(files.count) bundled themes, cropped bands and reduced-motion stills")
            return
        }

        let gallery = ["Catppuccin Mocha", "TokyoNight Storm", "Nord", "Gruvbox Dark", "Rose Pine", "Kanagawa Wave",
                       "Mariana", "Galaxy", "Dracula", "Cyberpunk", "Ayu Light", "rootshell AMOLED"]
        let families = ["Catppuccin Latte", "Catppuccin Frappe", "Catppuccin Mocha", "Catppuccin Macchiato",
                        "TokyoNight Moon", "TokyoNight Storm", "Nord Light", "Firewatch", "Sakura", "Everforest Dark Hard",
                        "Builtin Solarized Light", "iTerm2 Solarized Dark"]
        let details = ["GitHub Dark", "GitLab Light", "Xcode Dark", "IBM 5153 CGA", "12-bit Rainbow", "Matrix",
                       "Under The Sea", "Ocean", "Night Owl", "Spacegray", "Black Metal (Mayhem)", "Pencil Light"]
        if args.contains("--tour") {
            try animate(gallery.map(load), tour: true)
            print("Rendered a tour of \(gallery.count) rooms in \(output.path)")
            return
        }
        let extra = ["TokyoNight", "GitHub Light Default", "Everforest Light Med", "Nordfox", "Chalk",
                     "Banana Blueberry", "Light Owl", "Homebrew", "Solarized Dark Patched"]
        let names = Set(gallery + families + details + extra)
        var images = [String: CGImage]()
        for name in names {
            let image = try render(load(name))
            try png(image, name)
            images[name] = image
        }
        try contactSheet(gallery, images: images, filename: "gallery")
        try contactSheet(families, images: images, filename: "families")
        try contactSheet(details, images: images, filename: "details")

        let a = try load(args.count > 1 ? args[1] : "Nord")
        let b = try load(args.count > 2 ? args[2] : "Catppuccin Mocha")
        let c = try load("TokyoNight")
        try png(render(b, band: 52), "band")
        try png(render(c, size: CGSize(width: 700, height: 110)), "landscape")
        try png(render(a, size: CGSize(width: 540, height: 270)), "tablet")

        let start = Date(timeIntervalSinceReferenceDate: 4.1)
        var transition = ThemeRoomTransition(a)
        transition.select(b, at: start) { $0 }
        let interruption = start.addingTimeInterval(0.41)
        let frame = transition.frame(at: interruption)
        transition.select(c, at: interruption) { $0 }
        let resumed = transition.frame(at: interruption)
        precondition(abs(frame.progress - resumed.progress) < 1e-6 && frame.to == resumed.to)
        transition.select(a, at: interruption.addingTimeInterval(0.05)) { $0 }
        precondition(transition.frame(at: start.addingTimeInterval(2)).to == a)

        // During Reduce Motion neither the interaction nor the clock may alter the still.
        let still = render(b, reduceMotion: true)
        let changed = render(b, from: a, progress: 0.4, time: 9, reduceMotion: true,
                             pulse: ThemeRoomPulse(location: CGPoint(x: 265, y: 115), age: 0.2))
        precondition(CFEqual(still.dataProvider!.data!, changed.dataProvider!.data!))

        try animate([a, b], tour: false)
        print("Rendered \(names.count) rooms, size variants and animation in \(output.path)")
    }

    private static func contactSheet(_ gallery: [String], images: [String: CGImage], filename: String) throws {
        precondition(gallery.count.isMultiple(of: 2))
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
        try png(renderer.cgImage!, filename)
    }

    private static func animate(_ rooms: [ThemeRoomState], tour: Bool) throws {
        let url = output.appendingPathComponent(tour ? "tour.gif" : "repaint.gif")
        let length = tour ? rooms.count * 60 : 90
        let gif = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, length, nil)!
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let start = Date(timeIntervalSinceReferenceDate: 4.1)
        var transition = ThemeRoomTransition(rooms[0])
        for i in 0..<length {
            try autoreleasepool {
                let t = Double(i) / 20
                let date = start.addingTimeInterval(t)
                let hold = { (room: ThemeRoomState) in room.held(size: phone, scale: 3, time: 4.1 + t) }
                if tour && i % 60 == 30 {
                    transition.select(rooms[(i / 60 + 1) % rooms.count], at: date, leaving: hold)
                } else if !tour && (i == 6 || i == 60) {
                    transition.select(rooms[i == 6 ? 1 : 0], at: date, leaving: hold)
                }
                let frame = transition.frame(at: date)
                let age = tour ? Double(i % 60) / 20 - 0.2 : t - 1.6
                let location = tour ? CGPoint(x: 244, y: 87) : CGPoint(x: 265, y: 115)
                let pulse = (0..<1.4).contains(age) ? ThemeRoomPulse(location: location, age: age) : nil
                let image = render(frame.to, from: frame.from, progress: frame.progress, time: 4.1 + t, pulse: pulse)
                if !tour && [10, 15, 20, 36].contains(i) { try png(image, "frame-\(i)") }
                let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]]
                CGImageDestinationAddImage(gif, image, props as CFDictionary)
            }
        }
        precondition(CGImageDestinationFinalize(gif))
    }
}
