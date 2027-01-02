// RenderBench: a minimal host for GhosttyKit surfaces that replays scripted
// terminal output (agent spinners, redraws, streaming text) and reports what
// the renderer did with it. Built and run by scripts/render-bench/run.sh.
//
// Each scenario prints one line: `BENCH <json>`. Rates are per second of the
// measured window, summed over every pane.

import Darwin
import GhosttyKit
import UIKit

// MARK: - Options

private func benchError(_ message: String) -> Never {
    print("BENCH-ERROR \(message)")
    fflush(stdout)
    exit(1)
}

struct Options {
    var scenarios = Scenario.all
    var cursorEffect: String?
    var seconds: Double = 8
    var panes: Int = 1
    var flags: UInt32 = 0
    var opacity: Double = 1
    var improveTextContrast = false
    var blending = "native"
    var fontSize: Double = 13
    var label = ""
    /// Extra GhosttyKit config lines, such as "cursor-line = true".
    var config: [String] = []

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--scenarios":
                scenarios = (it.next() ?? "").split(separator: ",", omittingEmptySubsequences: false).map { name in
                    guard let scenario = Scenario.named(String(name)) else { benchError("unknown scenario '\(name)'") }
                    return scenario
                }
            case "--seconds": seconds = Double(it.next() ?? "") ?? seconds
            case "--panes": panes = max(1, Int(it.next() ?? "") ?? 1)
            case "--flags": flags = UInt32(it.next() ?? "") ?? 0
            case "--opacity": opacity = Double(it.next() ?? "") ?? 1
            case "--contrast": improveTextContrast = true
            case "--blending":
                guard let mode = it.next(), ["native", "linear", "linear-corrected"].contains(mode) else {
                    benchError("Expected native, linear or linear-corrected for --blending")
                }
                blending = mode
            case "--font-size": fontSize = Double(it.next() ?? "") ?? fontSize
            case "--label": label = it.next() ?? ""
            case "--cursor-effect":
                #if HAS_CURSOR_PASS_COUNTERS
                guard cursorEffect == nil else { benchError("Specify only one --cursor-effect") }
                guard let name = it.next(),
                      name != "aurora_template",
                      let path = Bundle.main.path(forResource: "cursor_\(name)", ofType: "glsl") else {
                    benchError("Expected a bundled cursor effect such as tesla_coil or aurora")
                }
                cursorEffect = name
                config.append("custom-shader = \(path)")
                #else
                benchError("--cursor-effect requires a GhosttyKit build with cursor pass counters")
                #endif
            case "--config": if let line = it.next() { config.append(line) }
            default: break
            }
        }
    }
}

// MARK: - Scenarios

/// Terminal output for one pane: `setup` paints the screen once, `tick`
/// returns the writes for step `n` (each element is its own write(2)).
struct Scenario: Sendable {
    let name: String
    /// Seconds between ticks; 0 means the scenario writes nothing after setup.
    let interval: Double
    let setup: @Sendable (_ rows: Int, _ cols: Int) -> String
    let tick: @Sendable (_ n: Int, _ rows: Int, _ cols: Int) -> [String]
    /// Pause between the writes of one tick, in microseconds.
    var chunkGapMicros: UInt32 = 0
    /// Write tick 0's output every tick, so the writer costs almost nothing
    /// and the terminal is what limits the rate.
    var repeatsFirstTick = false
    /// Drive the viewport through history at 120 Hz from the main thread, as
    /// a coasting scroll view does.
    var scrolls = false
    /// Time the queries a fling makes when a program has the mouse, instead of
    /// moving the viewport.
    var captured = false
    /// Scroll in flicks of this many seconds with equal rests between them.
    var flickSeconds = 0.0
    /// Wait this long after setup, for the terminal to compress its history.
    var restSeconds = 0.0
    /// Terminal output that must be presented before setup replaces it.
    var prelude: String? = nil

    static let esc = "\u{1b}"
    static let spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    static func at(_ row: Int, _ col: Int = 1) -> String { "\(esc)[\(row);\(col)H" }

    /// A screen that looks like an agent session: transcript above, a
    /// status row, a boxed prompt and a hint row at the bottom.
    static func agentScreen(rows: Int, cols: Int, cursorVisible: Bool) -> String {
        var out = "\(esc)[0m\(esc)[2J\(esc)[H"
        let words = ["let", "frame", "=", "swap_chain.nextFrame();", "//", "wait", "for", "a", "free", "surface",
                     "self.cells_rebuilt", "false;", "try", "frame.uniforms.sync(&.{self.uniforms});", "return"]
        let transcriptRows = max(0, rows - 7)
        for r in 0..<transcriptRows {
            var line = ""
            switch r % 9 {
            case 0: line = "\(esc)[1;38;5;141m●\(esc)[0m Read(src/renderer/generic.zig)"
            case 1: line = "  \(esc)[38;5;244m⎿  Read 4673 lines\(esc)[0m"
            case 8: line = ""
            default:
                var width = 0
                var i = r * 7
                line = "  \(esc)[38;5;244m\(String(format: "%4d", 2400 + r))\(esc)[0m  "
                while width < min(cols - 16, 96) {
                    let word = words[i % words.count]
                    let color = [39, 214, 114, 252, 203][i % 5]
                    line += "\(esc)[38;5;\(color)m\(word)\(esc)[0m "
                    width += word.count + 1
                    i += 1
                }
            }
            out += at(r + 1) + line
        }
        let boxWidth = max(10, cols - 2)
        let bar = String(repeating: "─", count: boxWidth - 2)
        out += at(rows - 5) + "\(esc)[38;5;208m✻\(esc)[0m Thinking… \(esc)[38;5;244m(0s · esc to interrupt)\(esc)[0m"
        out += at(rows - 3) + "\(esc)[38;5;244m╭\(bar)╮\(esc)[0m"
        out += at(rows - 2) + "\(esc)[38;5;244m│\(esc)[0m > " + at(rows - 2, boxWidth) + "\(esc)[38;5;244m│\(esc)[0m"
        out += at(rows - 1) + "\(esc)[38;5;244m╰\(bar)╯\(esc)[0m"
        out += at(rows) + "\(esc)[38;5;244m  ? for shortcuts\(esc)[0m"
        out += at(rows - 2, 5)
        out += cursorVisible ? "\(esc)[?25h" : "\(esc)[?25l"
        return out
    }

    static func statusRow(_ n: Int, hz: Double, rows: Int) -> String {
        let seconds = Int(Double(n) / hz)
        let tokens = String(format: "%.1f", 1.2 + Double(n) * 0.013)
        return at(rows - 5) + "\(esc)[2K\(esc)[38;5;208m\(spinner[n % spinner.count])\(esc)[0m Thinking… "
            + "\(esc)[38;5;244m(\(seconds)s · ↑ \(tokens)k tokens · esc to interrupt)\(esc)[0m"
    }

    /// The bottom block the way a retained-mode TUI repaints it: every row
    /// erased and rewritten each tick, although only the status row differs.
    static func bottomBlock(_ n: Int, hz: Double, rows: Int, cols: Int) -> [String] {
        let boxWidth = max(10, cols - 2)
        let bar = String(repeating: "─", count: boxWidth - 2)
        return [
            statusRow(n, hz: hz, rows: rows) + at(rows - 4) + "\(esc)[2K",
            at(rows - 3) + "\(esc)[2K\(esc)[38;5;244m╭\(bar)╮\(esc)[0m"
                + at(rows - 2) + "\(esc)[2K\(esc)[38;5;244m│\(esc)[0m > " + at(rows - 2, boxWidth) + "\(esc)[38;5;244m│\(esc)[0m",
            at(rows - 1) + "\(esc)[2K\(esc)[38;5;244m╰\(bar)╯\(esc)[0m"
                + at(rows) + "\(esc)[2K\(esc)[38;5;244m  ? for shortcuts\(esc)[0m" + at(rows - 2, 5),
        ]
    }

    /// History for the scroll scenarios: agent output, build logs and diffs.
    static func history(rows: Int, cols: Int) -> String {
        var out = "\(esc)[0m\(esc)[2J\(at(rows))\(esc)[?25l"
        for n in 0..<6000 {
            let line: String
            switch n % 8 {
            case 0: line = "\(esc)[1;38;5;141m●\(esc)[0m Read(src/renderer/generic.zig) \(n)"
            case 1: line = "  \(esc)[38;5;244m⎿  Read \(n) lines\(esc)[0m"
            case 2, 3: line = "\(esc)[48;5;22m + \(esc)[38;5;81mlet\(esc)[39m value\(n) = \(esc)[38;5;221m\"text \(n)\"\(esc)[39m; return value != nil\(esc)[0m"
            case 4: line = "\(esc)[48;5;52m - \(esc)[38;5;81mvar\(esc)[39m value\(n) = compute(\(n), using: .default)\(esc)[0m"
            case 5: line = ""
            default: line = String("[\(n)] CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift (in target rootshell)".prefix(max(8, cols - 1)))
            }
            out += "\r\n" + line
        }
        return out
    }

    static let all: [Scenario] = [
        // Scrolling through history with nothing arriving.
        Scenario(name: "scroll", interval: 0,
                 setup: { history(rows: $0, cols: $1) },
                 tick: { _, _, _ in [] }, scrolls: true),
        // Flicks through history that has been compressed, with rests long
        // enough for compression to start again between them.
        Scenario(name: "scroll-flicks", interval: 0,
                 setup: { history(rows: $0, cols: $1) },
                 tick: { _, _, _ in [] }, scrolls: true, flickSeconds: 0.4, restSeconds: 4),
        // Scrolling while an agent repaints its status block in small writes.
        Scenario(name: "scroll-agent", interval: 0.016,
                 setup: { history(rows: $0, cols: $1) },
                 tick: { n, rows, cols in bottomBlock(n, hz: 60, rows: rows, cols: cols) },
                 chunkGapMicros: 2000, scrolls: true),
        // Scrolling while a build log pours in.
        Scenario(name: "scroll-flood", interval: 0.002,
                 setup: { history(rows: $0, cols: $1) },
                 tick: { n, _, cols in
                     [(0..<6).map { "\r\n[\(n * 6 + $0)] " + String("CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift".prefix(max(8, cols - 12))) }.joined()]
                 }, scrolls: true),
        // Scrolling while output arrives as fast as the terminal takes it.
        Scenario(name: "scroll-throughput", interval: 0.000_001,
                 setup: { history(rows: $0, cols: $1) },
                 tick: { n, _, cols in
                     [(0..<64).map { "\r\n[\(n * 64 + $0)] " + String("CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift".prefix(max(8, cols - 12))) }.joined()]
                 },
                 repeatsFirstTick: true, scrolls: true),
        // A fling in a full-screen program that has the mouse, under the same
        // unpaced output.
        Scenario(name: "scroll-captured", interval: 0.000_001,
                 setup: { rows, cols in "\(esc)[?1049h\(esc)[?1002h\(esc)[?1006h" + agentScreen(rows: rows, cols: cols, cursorVisible: false) },
                 tick: { n, _, cols in
                     [(0..<64).map { "\r\n[\(n * 64 + $0)] " + String("CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift".prefix(max(8, cols - 12))) }.joined()]
                 },
                 repeatsFirstTick: true, scrolls: true, captured: true),
        // Nothing arrives. Cursor visible and blinking.
        Scenario(name: "idle", interval: 0,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { _, _, _ in [] }),
        // Nothing arrives and the program hid the cursor, as agent TUIs do.
        Scenario(name: "idle-hidden", interval: 0,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { _, _, _ in [] }),
        // One status row rewritten at 12.5 Hz.
        Scenario(name: "spinner", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, _ in [statusRow(n, hz: 12.5, rows: rows)] }),
        // The status row rewritten every 4 ms: small damage at display rate.
        Scenario(name: "spinner-fast", interval: 0.004,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, _ in [statusRow(n, hz: 250, rows: rows)] }),
        // The same, inside synchronized output (mode 2026).
        Scenario(name: "spinner-sync", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, _ in ["\(esc)[?2026h" + statusRow(n, hz: 12.5, rows: rows) + "\(esc)[?2026l"] }),
        // Six bottom rows erased and rewritten each tick; one really changes.
        Scenario(name: "redraw-block", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, cols in [bottomBlock(n, hz: 12.5, rows: rows, cols: cols).joined()] }),
        // That repaint arriving as three writes 2 ms apart, no mode 2026.
        Scenario(name: "redraw-chunked", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, cols in bottomBlock(n, hz: 12.5, rows: rows, cols: cols) },
                 chunkGapMicros: 2000),
        // A highlight sweeping across the status text at 20 Hz.
        Scenario(name: "shimmer", interval: 0.05,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, _ in
                     let text = Array("Thinking… (esc to interrupt)")
                     let head = n % (text.count + 6)
                     var line = at(rows - 5) + "\(esc)[2K\(esc)[38;5;208m\(spinner[(n / 2) % spinner.count])\(esc)[0m "
                     for (i, ch) in text.enumerated() {
                         let d = abs(i - head)
                         line += "\(esc)[38;5;\(d == 0 ? 231 : d == 1 ? 252 : d == 2 ? 248 : 244)m\(ch)"
                     }
                     return [line + "\(esc)[0m"]
                 }),
        // A spinner row and a far-away clock row: two separate dirty strips.
        Scenario(name: "two-rows", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, cols in
                     [statusRow(n, hz: 12.5, rows: rows)
                         + at(1, max(1, cols - 12)) + "\(esc)[38;5;244m\(String(format: "%02d:%02d.%d", n / 750, (n / 12) % 60, n % 10))\(esc)[0m"]
                 }),
        // A shell prompt echoing a typed character every 120 ms.
        Scenario(name: "typing", interval: 0.12,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { n, rows, cols in
                     let limit = max(8, min(cols - 10, 48))
                     let k = n % limit
                     if k == 0 { return [at(rows - 2, 5) + "\(esc)[\(limit)X"] }
                     return [String(UnicodeScalar(UInt8(97 + (n % 26))))]
                 }),
        // One status row changing once a second under a blinking cursor.
        Scenario(name: "clock", interval: 1.0,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { n, rows, _ in ["\(esc)7" + statusRow(n, hz: 1, rows: rows) + "\(esc)8"] }),
        // Window title animated at 10 Hz; no cell changes.
        Scenario(name: "title-spinner", interval: 0.1,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, _, _ in ["\(esc)]0;\(spinner[n % spinner.count]) Working\u{07}"] }),
        // Tokens appended every 30 ms; a new line scrolls the screen.
        Scenario(name: "stream", interval: 0.03,
                 setup: { rows, _ in "\(esc)[0m\(esc)[2J\(at(rows))\(esc)[?25l" },
                 tick: { n, _, cols in
                     let words = ["the", "renderer", "keeps", "five", "surfaces", "and", "redraws", "each", "one", "fully"]
                     let perLine = max(4, min(cols - 8, 100) / 7)
                     return [(n % perLine == 0 ? "\r\n" : "") + words[n % words.count] + " "]
                 }),
        // Output as fast as a build log: full screens of scrolling text.
        Scenario(name: "flood", interval: 0.002,
                 setup: { rows, _ in "\(esc)[0m\(esc)[2J\(at(rows))\(esc)[?25l" },
                 tick: { n, _, cols in
                     var out = ""
                     for i in 0..<6 {
                         let line = "[\(n * 6 + i)] CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift (in target rootshell)"
                         out += "\r\n\(esc)[38;5;\(39 + (n + i) % 6)m" + String(line.prefix(max(8, cols - 1))) + "\(esc)[0m"
                     }
                     return [out]
                 }),
        // Output with no pacing at all: how fast the terminal drains it.
        Scenario(name: "throughput", interval: 0.000_001,
                 setup: { rows, _ in "\(esc)[0m\(esc)[2J\(at(rows))\(esc)[?25l" },
                 tick: { n, _, cols in
                     var out = ""
                     for i in 0..<64 {
                         let line = "[\(n * 64 + i)] CompileSwift normal arm64 rootshell/UI/Terminal/TerminalView.swift (in target rootshell)"
                         out += "\r\n\(esc)[38;5;\(39 + (n + i) % 6)m" + String(line.prefix(max(8, cols - 1))) + "\(esc)[0m"
                     }
                     return [out]
                 },
                 repeatsFirstTick: true),
        // A Kitty graphics image on screen while the status row spins.
        Scenario(name: "kitty-image", interval: 0.08,
                 setup: { rows, cols in
                     agentScreen(rows: rows, cols: cols, cursorVisible: false) + at(3, 6) + kittyImage(columns: 24, rows: 8, z: 0)
                 },
                 tick: { n, rows, _ in [statusRow(n, hz: 12.5, rows: rows)] }),
        // Images placed, moved under the text and deleted while it spins.
        Scenario(name: "kitty-toggle", interval: 0.08,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: false) },
                 tick: { n, rows, _ in
                     var out = statusRow(n, hz: 12.5, rows: rows)
                     switch n % 30 {
                     case 5: out += at(3, 6) + kittyImage(columns: 24, rows: 8, z: 0)
                     case 12: out += at(6, 20) + kittyImage(columns: 30, rows: 6, z: -1)
                     case 20: out += "\(esc)_Ga=d,d=A\(esc)\\"
                     default: break
                     }
                     return [out]
                 }),
        // Short typing steps, axial jumps, diagonals and a pause to let
        // even Tesla's 800 ms animation finish. No cell contents change.
        Scenario(name: "cursor-moves", interval: 0.15,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { n, rows, cols in
                     let x = max(1, cols / 4), y = max(1, rows / 4)
                     switch n % 16 {
                     case 0: return [at(y, x)]
                     case 1: return [at(y, x + 1)]
                     case 2: return [at(y, 3 * x)]
                     case 3: return [at(3 * y, 3 * x)]
                     case 4: return [at(1, 1)]
                     case 5: return [at(rows, cols)]
                     case 6: return [at(2 * y, 2 * x)]
                     case 7: return [at(2 * y, x)]
                     case 8: return [at(3 * y, 2 * x)]
                     default: return []
                     }
                 }),
        // Helix paints its own cursor with reverse video and leaves the
        // terminal cursor hidden, even after positioning it on each update.
        Scenario(name: "cursor-hidden", interval: 0.05,
                 setup: { _, _ in "\(esc)[?1049h\(esc)[2J\(esc)[?25l" },
                 tick: { n, rows, _ in
                     let lines = max(1, rows - 2)
                     let line = 1 + n % lines
                     let clear = at(1 + (n + lines - 1) % lines) + " "
                     return [clear + at(line) + "\(esc)[7mx\(esc)[0m" + at(rows) + "NOR \(n)" + at(line) + "\(esc)[?25l"]
                 },
                 prelude: at(3, 20) + "\(esc)[2 q\(esc)[?25h"),
        // A cursor resting on letters, for looking at cursor settings.
        Scenario(name: "cursor", interval: 0,
                 setup: { rows, cols in
                     let line = "\(esc)[38;5;244m~/src/rootshell\(esc)[0m \(esc)[38;5;141m❯\(esc)[0m git Wjg commit -m \"cursor\""
                     return "\(esc)[2J" + at(2) + line + at(3) + line + at(4) + line + at(3, 23)
                 },
                 tick: { _, _, _ in [] }),
        // Random writes, styles, scrolls, cursor shapes, wide and tall
        // glyphs, color changes, screen switches and images. Meant for
        // verify mode (--flags 16): every frame must match a full redraw.
        Scenario(name: "torture", interval: 0.03,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { n, rows, cols in [torture(n, rows: rows, cols: cols)] }),
        // The torture steps that only touch a few rows, so most frames
        // take the dirty-row path.
        Scenario(name: "torture-rows", interval: 0.03,
                 setup: { agentScreen(rows: $0, cols: $1, cursorVisible: true) },
                 tick: { n, rows, cols in [torture(n, rows: rows, cols: cols, rowLocal: true)] }),
    ]

    /// A small RGBA gradient sent with the Kitty graphics protocol and
    /// placed at the cursor, scaled to `columns` by `rows` cells.
    static func kittyImage(columns: Int, rows: Int, z: Int) -> String {
        var pixels = [UInt8]()
        for y in 0..<16 {
            for x in 0..<16 {
                pixels += [UInt8(x * 16), UInt8(y * 16), UInt8(255 - x * 8 - y * 8), (x + y) % 5 == 0 ? 120 : 255]
            }
        }
        let payload = Data(pixels).base64EncodedString()
        return "\(esc)_Ga=T,f=32,s=16,v=16,c=\(columns),r=\(rows),z=\(z),C=1,q=2;\(payload)\(esc)\\"
    }

    /// One step of the torture scenario. Deterministic in `n`.
    static func torture(_ n: Int, rows: Int, cols: Int, rowLocal: Bool = false) -> String {
        var state = UInt64(truncatingIfNeeded: n) &* 0x9E37_79B9_7F4A_7C15 &+ 0xD1B5_4A32_D192_ED03
        func next(_ bound: Int) -> Int {
            state ^= state >> 12; state ^= state << 25; state ^= state >> 27
            return Int((state &* 0x2545_F491_4F6C_DD1D) >> 33) % max(1, bound)
        }
        let samples = [
            "plain ascii text", "ｗｉｄｅ 漢字 かな", "emoji 🙂🚀👩‍💻🇨🇦", "z̸͂͝a̷̐l̶̎g̷̈́o̴͝ t̷͠ȇ̴x̵̛t̷̾",
            "╔══╦══╗ ┃ ▛▜ ▙▟ █▓▒░", "   ", "é ñ ü ø å", "→ ⇒ ∑ ∫ √ ≠",
            "({[<>]}) |/\\ _-=+", "ﷺ ﷽", "g̃ ȩ̂ ö̤", "ｊ y p q , ;",
        ]
        var out = ""
        let local = [0, 1, 2, 3, 4, 5, 14, 15, 20, 21, 22, 29, 30, 31]
        for _ in 0..<(1 + next(4)) {
            switch rowLocal ? local[next(local.count)] : next(34) {
            case 0...13:
                // Styled text somewhere on screen.
                let styles = ["0", "1", "3", "4", "4:3", "9", "53", "7", "2", "21", "1;4:3;9;53"]
                out += at(1 + next(rows), 1 + next(cols))
                out += "\(esc)[\(styles[next(styles.count)]);38;5;\(next(256));48;5;\(next(256))m"
                out += samples[next(samples.count)] + "\(esc)[0m"
            case 14: out += at(1 + next(rows)) + "\(esc)[2K"
            case 15: out += at(1 + next(rows), 1 + next(cols)) + "\(esc)[\(1 + next(20))X"
            case 16: out += at(1 + next(rows)) + "\(esc)[\(1 + next(3))L"
            case 17: out += at(1 + next(rows)) + "\(esc)[\(1 + next(3))M"
            case 18:
                // Scroll inside a region, then restore the full region.
                let top = 1 + next(rows - 2)
                let bottom = min(rows, top + 2 + next(10))
                out += "\(esc)[\(top);\(bottom)r" + (next(2) == 0 ? "\(esc)[\(1 + next(3))S" : "\(esc)[\(1 + next(3))T") + "\(esc)[r"
            case 19: out += at(rows) + "\r\n" + samples[next(samples.count)]
            case 20: out += "\(esc)[\(next(7)) q"
            case 21: out += next(2) == 0 ? "\(esc)[?25l" : "\(esc)[?25h"
            case 22: out += at(1 + next(rows), 1 + next(cols))
            case 23: out += "\(esc)]11;#\(String(format: "%02x%02x%02x", 20 + next(40), 20 + next(40), 30 + next(60)))\u{07}"
            case 24: out += "\(esc)]4;\(next(16));#\(String(format: "%02x%02x%02x", next(256), next(256), next(256)))\u{07}"
            case 25: out += next(2) == 0 ? "\(esc)[?5h" : "\(esc)[?5l"
            case 26: out += next(2) == 0 ? "\(esc)[?1049h" : "\(esc)[?1049l"
            case 27: out += at(1 + next(rows), 1 + next(cols)) + kittyImage(columns: 4 + next(20), rows: 2 + next(6), z: next(2) == 0 ? 0 : -1)
            case 28: out += "\(esc)_Ga=d,d=A\(esc)\\"
            case 29: out += "\(esc)]12;#\(String(format: "%02x%02x%02x", next(256), next(256), next(256)))\u{07}"
            case 30: out += "\(esc)[?2026h" + at(1 + next(rows)) + samples[next(samples.count)] + "\(esc)[?2026l"
            case 31: out += at(1 + next(rows), 1 + next(cols)) + "\(esc)]8;;https://example.com\(esc)\\link text\(esc)]8;;\(esc)\\"
            case 32: out += "\(esc)[\(1 + next(4))S"
            default: out += "\(esc)[2J"
            }
        }
        return out
    }

    static func named(_ name: String) -> Scenario? { all.first { $0.name == name } }
}

// MARK: - Process counters

struct ProcessSample {
    var cpuSeconds: Double = 0
    var gpuSeconds: Double = 0
    var energyJoules: Double = 0
    var wakeups: UInt64 = 0

    @_silgen_name("proc_pid_rusage")
    private static func proc_pid_rusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutableRawPointer) -> Int32

    static func now() -> ProcessSample {
        var sample = ProcessSample()

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        sample.cpuSeconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6

        var info = rusage_info_v6()
        if withUnsafeMutablePointer(to: &info, { proc_pid_rusage(getpid(), 6, $0) }) == 0 {
            sample.energyJoules = Double(info.ri_energy_nj) / 1e9
            sample.wakeups = info.ri_pkg_idle_wkups + info.ri_interrupt_wkups
        }

        var power = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &power) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            sample.gpuSeconds = Double(power.gpu_energy.task_gpu_utilisation) / 1e9
        }
        return sample
    }
}

// MARK: - Surface view

final class BenchSurfaceView: UIView {
    private(set) var surface: ghostty_surface_t?
    private(set) var slaveFd: Int32 = -1
    private let app: ghostty_app_t
    private let startsFocused: Bool

    init(app: ghostty_app_t, focused: Bool) {
        self.app = app
        self.startsFocused = focused
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        contentScaleFactor = scale
        if surface == nil { createSurface(scale: scale) }
        for sublayer in layer.sublayers ?? [] {
            sublayer.frame = bounds
            sublayer.contentsScale = scale
        }
        guard let surface else { return }
        ghostty_surface_set_content_scale(surface, scale, scale)
        ghostty_surface_set_size(surface, UInt32(bounds.width * scale), UInt32(bounds.height * scale))
    }

    private func createSurface(scale: CGFloat) {
        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_IOS
        cfg.platform = ghostty_platform_u(ios: ghostty_platform_ios_s(uiview: Unmanaged.passUnretained(self).toOpaque()))
        cfg.userdata = nil
        cfg.scale_factor = scale
        cfg.use_external_io = true
        guard let created = ghostty_surface_new(app, &cfg) else { fatalError("ghostty_surface_new failed") }
        surface = created
        slaveFd = ghostty_surface_get_slave_fd(created)
        ghostty_surface_set_occlusion(created, true)
        ghostty_surface_set_focus(created, startsFocused)
    }

    func write(_ text: String) { Self.write(text, to: slaveFd) }

    /// Writes all of `text`, waiting whenever the pty is full. Returns the
    /// bytes written.
    @discardableResult
    nonisolated static func write(_ text: String, to fd: Int32) -> Int {
        guard fd >= 0 else { return 0 }
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if n > 0 {
                offset += n
            } else if n < 0, errno == EAGAIN || errno == EINTR {
                var waiter = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                poll(&waiter, 1, 100)
            } else {
                break
            }
        }
        return offset
    }

    var grid: (rows: Int, cols: Int) {
        guard let surface else { return (24, 80) }
        let size = ghostty_surface_size(surface)
        return (Int(size.rows), Int(size.columns))
    }

    func stats() -> ghostty_render_stats_s {
        var out = ghostty_render_stats_s()
        if let surface { ghostty_surface_render_stats(surface, &out) }
        return out
    }
}

/// Moves the viewport every 8.33 ms on the main thread and records what each
/// step cost it, and whether a new frame reached the layer since the last step.
@MainActor
final class ScrollDriver {
    private let panes: [BenchSurfaceView]
    private let cellHeight: Double
    private let flickSteps: Int
    private let captured: Bool
    private var tick = 0
    private var wasResting = false
    private var timer: DispatchSourceTimer?
    private var lastContents: [ObjectIdentifier?]
    private var position = 0.0
    private var direction = 1.0
    private(set) var stepMicros: [Double] = []
    private(set) var stale = 0

    init(panes: [BenchSurfaceView], scenario: Scenario) {
        self.panes = panes
        flickSteps = Int(scenario.flickSeconds * 120)
        captured = scenario.captured
        lastContents = panes.map { _ in nil }
        cellHeight = panes.first?.surface.map { Double(ghostty_surface_size($0).cell_height_px) } ?? 30
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(8_333_333), leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.step() } }
        timer.resume()
        self.timer = timer
    }

    func stop() { timer?.cancel(); timer = nil }

    private func readTopRows(_ surface: ghostty_surface_t) {
        var selection = ghostty_selection_s()
        selection.top_left = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: 0)
        selection.bottom_right = ghostty_point_s(
            tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
            x: UInt32(ghostty_surface_size(surface).columns) - 1, y: 3)
        selection.rectangle = false
        var text = ghostty_text_s()
        if ghostty_surface_read_text(surface, selection, &text) { ghostty_surface_free_text(surface, &text) }
    }

    /// Drops the warm-up, so the numbers cover the measured window only.
    func resetMeasurements() {
        stepMicros.removeAll(keepingCapacity: true)
        stale = 0
    }

    private func step() {
        tick += 1
        if flickSteps > 0, (tick / flickSteps) % 2 == 1 { wasResting = true; return }
        // About 3000 pt/s on a 2x display, bouncing inside the history.
        position += direction * 50
        let limit = 5000 * cellHeight
        if position > limit { direction = -1 }
        if position < cellHeight * 100 { direction = 1 }
        let row = Int(position / cellHeight)
        let offset = position - Double(row) * cellHeight
        for (i, pane) in panes.enumerated() {
            let contents = pane.layer.sublayers?.first?.contents.map { ObjectIdentifier($0 as AnyObject) }
            if !captured, !wasResting, contents == lastContents[i] { stale += 1 }
            lastContents[i] = contents
            guard let surface = pane.surface else { continue }
            let start = DispatchTime.now().uptimeNanoseconds
            if captured {
                // What TerminalView.sendNativeScrollEvent asks synchronously.
                _ = ghostty_surface_mouse_captured(surface)
                ghostty_surface_mouse_pos(surface, 100, 100 + Double(tick % 2) * 4, GHOSTTY_MODS_NONE)
                _ = ghostty_surface_is_alternate_active(surface)
                // The multiplexer scroll indicator reads the top rows at 30 Hz.
                if tick % 4 == 0 { readTopRows(surface) }
            } else {
                ghostty_surface_scroll_to_row_smooth(surface, UInt(row), offset)
            }
            stepMicros.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1000)
        }
        wasResting = false
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

// MARK: - Runner

final class BenchViewController: UIViewController {
    private let options: Options
    private let app: ghostty_app_t
    private var panes: [BenchSurfaceView] = []

    init(options: Options, app: ghostty_app_t) {
        self.options = options
        self.app = app
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.12, green: 0.12, blue: 0.18, alpha: 1)
        for i in 0..<options.panes {
            let pane = BenchSurfaceView(app: app, focused: i == 0)
            panes.append(pane)
            view.addSubview(pane)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Side by side, then a second row once there are more than three.
        let area = view.bounds.inset(by: view.safeAreaInsets)
        let perRow = panes.count <= 3 ? panes.count : Int((Double(panes.count) / 2).rounded(.up))
        let rowCount = Int((Double(panes.count) / Double(perRow)).rounded(.up))
        for (i, pane) in panes.enumerated() {
            let w = area.width / CGFloat(perRow), h = area.height / CGFloat(rowCount)
            pane.frame = CGRect(x: area.minX + CGFloat(i % perRow) * w, y: area.minY + CGFloat(i / perRow) * h,
                                width: w - 1, height: h - 1).integral
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ghostty_app_set_focus(app, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            Task { @MainActor in
                for scenario in options.scenarios {
                    await run(scenario)
                }
                if let effect = options.cursorEffect, options.flags & 16 != 0, !verifiedCursor {
                    benchError("No verified framebuffer-fetch draws for \(effect). Use --catalyst and --scenarios cursor-moves")
                }
                print("BENCH-DONE")
                fflush(stdout)
                exit(0)
            }
        }
    }

    private var verifiedCursor = false

    private func sumStats() -> [String: UInt64] {
        var total: [String: UInt64] = [:]
        for pane in panes {
            let s = pane.stats()
            let fields: [(String, UInt64)] = [
                ("updates", s.updates), ("draws", s.draws), ("frames", s.frames),
                ("frames_partial", s.frames_partial), ("frames_skipped", s.frames_skipped),
                ("rows_drawn", s.rows_drawn), ("pixels_drawn", s.pixels_drawn), ("gpu_ns", s.gpu_ns),
                ("link_ticks", s.link_ticks), ("link_starts", s.link_starts),
                ("wakes_coalesced", s.wakes_coalesced),
                ("verify_frames", s.verify_frames), ("verify_mismatches", s.verify_mismatches),
            ]
            for (key, value) in fields { total[key, default: 0] += value }
            #if HAS_CURSOR_PASS_COUNTERS
            if let surface = pane.surface {
                var fetch: UInt64 = 0, texture: UInt64 = 0
                ghostty_surface_cursor_passes(surface, &fetch, &texture)
                total["cursor_fetch_passes", default: 0] += fetch
                total["cursor_texture_passes", default: 0] += texture
            }
            #endif
            if s.verify_mismatches > 0 {
                total["verify_bad_x"] = s.verify_bad_x
                total["verify_bad_y"] = s.verify_bad_y
                total["verify_bad_rows"] = s.verify_bad_rows
            }
        }
        return total
    }

    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    private func run(_ scenario: Scenario) async {
        // A full reset first, so a scenario never inherits modes, an
        // alternate screen or images from the one before it.
        var reset = "\u{1b}c"
        if let prelude = scenario.prelude {
            for pane in panes { pane.write(reset + prelude) }
            await sleep(0.3)
            reset = ""
        }
        for pane in panes {
            let (rows, cols) = pane.grid
            pane.write(reset + scenario.setup(rows, cols))
        }
        await sleep(1.2 + scenario.restSeconds)
        let scroller = scenario.scrolls ? ScrollDriver(panes: panes, scenario: scenario) : nil
        scroller?.start()
        if scroller != nil { await sleep(0.3) }

        let stop = StopFlag()
        let fds = panes.map(\.slaveFd)
        let grids = panes.map(\.grid)

        scroller?.resetMeasurements()
        let statsBefore = sumStats()
        let processBefore = ProcessSample.now()
        let started = DispatchTime.now()

        let writer: Task<(ticks: Int, bytes: Int), Never>? = scenario.interval <= 0 ? nil : Task.detached(priority: .userInitiated) {
            var n = 0
            var bytes = 0
            let fixed = scenario.repeatsFirstTick ? grids.map { scenario.tick(0, $0.rows, $0.cols) } : []
            let start = DispatchTime.now().uptimeNanoseconds
            while !stop.isSet {
                for (index, (fd, grid)) in zip(fds, grids).enumerated() {
                    let chunks = fixed.isEmpty ? scenario.tick(n, grid.rows, grid.cols) : fixed[index]
                    for (i, chunk) in chunks.enumerated() {
                        if i > 0, scenario.chunkGapMicros > 0 { usleep(scenario.chunkGapMicros) }
                        bytes += BenchSurfaceView.write(chunk, to: fd)
                    }
                }
                n += 1
                // Absolute deadlines, so a slow tick doesn't stretch the cadence.
                let due = start + UInt64(Double(n) * scenario.interval * 1e9)
                let now = DispatchTime.now().uptimeNanoseconds
                if due > now { usleep(UInt32((due - now) / 1000)) }
            }
            return (n, bytes)
        }

        await sleep(options.seconds)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
        let statsAfter = sumStats()
        let processAfter = ProcessSample.now()
        scroller?.stop()
        stop.set()
        let written = await writer?.value ?? (ticks: 0, bytes: 0)
        let ticksWritten = written.ticks

        // Let the last frame land, then see what stayed busy afterwards.
        await sleep(1.0)
        let statsSettled = sumStats()

        var result: [String: Any] = [
            "scenario": scenario.name,
            "label": options.label,
            "panes": panes.count,
            "flags": options.flags,
            "improve_text_contrast": options.improveTextContrast,
            "blending": options.blending,
            "seconds": (elapsed * 100).rounded() / 100,
            "grid": "\(grids[0].cols)x\(grids[0].rows)",
            "ticks_per_s": Double(ticksWritten) / elapsed,
            "mb_per_s": (Double(written.bytes) / elapsed / 1e6 * 100).rounded() / 100,
        ]
        func rate(_ key: String) -> Double {
            Double(statsAfter[key, default: 0] &- statsBefore[key, default: 0]) / elapsed
        }
        for key in ["updates", "draws", "frames", "frames_partial", "frames_skipped", "link_ticks", "link_starts", "wakes_coalesced"] {
            result[key + "_per_s"] = (rate(key) * 10).rounded() / 10
        }
        result["mpix_per_s"] = (rate("pixels_drawn") / 1e6 * 100).rounded() / 100
        result["rows_per_s"] = rate("rows_drawn").rounded()
        result["gpu_ms_per_s"] = (rate("gpu_ns") / 1e6 * 100).rounded() / 100
        result["cpu_ms_per_s"] = ((processAfter.cpuSeconds - processBefore.cpuSeconds) / elapsed * 1000 * 10).rounded() / 10
        result["task_gpu_ms_per_s"] = ((processAfter.gpuSeconds - processBefore.gpuSeconds) / elapsed * 1000 * 100).rounded() / 100
        result["energy_mw"] = ((processAfter.energyJoules - processBefore.energyJoules) / elapsed * 1000 * 10).rounded() / 10
        result["wakeups_per_s"] = (Double(processAfter.wakeups &- processBefore.wakeups) / elapsed).rounded()
        let verified = statsSettled["verify_frames", default: 0] &- statsBefore["verify_frames", default: 0]
        result["verify_frames"] = verified
        #if HAS_CURSOR_PASS_COUNTERS
        let fetch = statsAfter["cursor_fetch_passes", default: 0] &- statsBefore["cursor_fetch_passes", default: 0]
        let texture = statsAfter["cursor_texture_passes", default: 0] &- statsBefore["cursor_texture_passes", default: 0]
        result["cursor_fetch_passes"] = fetch
        result["cursor_texture_passes"] = texture
        if let effect = options.cursorEffect {
            result["cursor_effect"] = effect
            if scenario.name == "cursor-moves", fetch == 0 && texture == 0 {
                benchError("\(effect) produced no cursor draws in cursor-moves")
            }
            if scenario.name == "cursor-hidden", fetch != 0 || texture != 0 {
                benchError("\(effect) drew a hidden cursor (\(fetch) fetch, \(texture) texture)")
            }
            if fetch > 0 && verified > 0 { verifiedCursor = true }
        }
        #endif
        result["verify_mismatches"] = statsSettled["verify_mismatches", default: 0] &- statsBefore["verify_mismatches", default: 0]
        result["tail_link_ticks"] = statsSettled["link_ticks", default: 0] &- statsAfter["link_ticks", default: 0]
        result["tail_frames"] = statsSettled["frames", default: 0] &- statsAfter["frames", default: 0]
        if let scroller, !scroller.stepMicros.isEmpty {
            let sorted = scroller.stepMicros.sorted()
            func percentile(_ p: Double) -> Double { (sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 10).rounded() / 10 }
            result["scroll_steps"] = sorted.count
            // Captured steps do not move the viewport, so none owes a frame.
            if !scenario.captured { result["scroll_stale_steps"] = scroller.stale }
            result["scroll_us_p50"] = percentile(0.5)
            result["scroll_us_p99"] = percentile(0.99)
            result["scroll_us_max"] = percentile(1)
            result["scroll_over_2ms"] = sorted.filter { $0 > 2000 }.count
        }
        if let x = statsSettled["verify_bad_x"], let y = statsSettled["verify_bad_y"], let rows = statsSettled["verify_bad_rows"] {
            result["verify_bad"] = "x=\(x) y=\(y) rows=\(rows)"
        }

        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            benchError("Could not encode results for \(scenario.name)")
        }
        print("BENCH \(line)")
        fflush(stdout)
    }
}

// MARK: - App

final class BenchGhostty {
    static var app: ghostty_app_t?
    static var options = Options(arguments: CommandLine.arguments)

    static func start() {
        guard app == nil else { return }
        if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
            fatalError("ghostty_init failed")
        }
        ghostty_render_debug_set_flags(options.flags)

        var configText = """
        font-size = \(options.fontSize)
        alpha-blending = \(options.blending)
        background = 1e1e2e
        foreground = cdd6f4
        background-opacity = \(options.opacity)
        window-padding-x = 4
        window-padding-y = 4
        """
        let contrastKey = "improve-text-contrast"
        if options.improveTextContrast {
            configText += "\n\(contrastKey) = true\n"
        }
        for line in options.config { configText += "\n\(line)" }
        configText += "\n"
        let configPath = NSTemporaryDirectory() + "render-bench.conf"
        try? configText.write(toFile: configPath, atomically: true, encoding: .utf8)
        guard let config = ghostty_config_new() else { fatalError("ghostty_config_new failed") }
        configPath.withCString { ghostty_config_load_file(config, $0) }
        ghostty_config_finalize(config)
        if options.improveTextContrast {
            var enabled = false
            guard ghostty_config_get(config, &enabled, contrastKey, UInt(contrastKey.utf8.count)), enabled else {
                fatalError("This framework did not enable text contrast")
            }
        }

        var runtime = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in
                DispatchQueue.main.async { if let app = BenchGhostty.app { ghostty_app_tick(app) } }
            },
            action_cb: { _, _, _ in false },
            read_clipboard_cb: { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNSUPPORTED },
            confirm_read_clipboard_cb: { _, _, _, _ in },
            write_clipboard_cb: { _, _, _, _, _ in },
            close_surface_cb: { _, _ in }
        )
        guard let created = ghostty_app_new(&runtime, config) else { fatalError("ghostty_app_new failed") }
        app = created
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        BenchGhostty.start()
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = BenchViewController(options: BenchGhostty.options, app: BenchGhostty.app!)
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
