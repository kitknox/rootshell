//
//  CursorStageScript.swift
//  rootshell
//
//  The little terminals the cursor effect gallery performs in: their text,
//  where the cursor goes and when, and the clock that plays them.
//

import Foundation

nonisolated struct CursorStageCell: Equatable, Sendable {
    var row: Int
    var col: Int
}

nonisolated enum CursorStageInk: Equatable, Sendable {
    case foreground, dim
    case palette(Int)
}

nonisolated struct CursorStageRun: Sendable {
    let row: Int
    let col: Int
    let text: String
    let ink: CursorStageInk
}

nonisolated struct CursorStageStep: Sendable {
    /// Seconds into the loop.
    let at: Double
    let cell: CursorStageCell
    /// What the status line's command area shows for this move.
    var keys = ""
    var insert = false
    /// Typed characters showing from this step on.
    var typed = 0
}

nonisolated struct CursorStageScript: Sendable {
    let rows: Int
    let minColumns: Int
    let runs: [CursorStageRun]
    /// Text the script types, revealed by each step's `typed` count.
    var typing: CursorStageRun?
    let steps: [CursorStageStep]
    let loop: Double
    /// A vim-style mode line on the last row, with line numbers in `gutter` columns.
    var statusLine = false
    var gutter = 0
    var fileName = ""
}

// MARK: - Scripts

extension CursorStageScript {
    /// A vim session editing a config that names the effect being shown.
    static func editor(style: String, effect: String) -> CursorStageScript {
        let gutter = 4
        let body: [[(String, CursorStageInk)]] = [
            [("# rootshell", .dim)],
            [("cursor-style", .palette(4)), ("  = ", .foreground), (style, .palette(2))],
            [("cursor-effect", .palette(4)), (" = ", .foreground), (effect, .palette(2))],
            [],
            [("[window]", .palette(5))],
            [("padding", .palette(4)), (" = ", .foreground), ("8", .palette(3))],
            [("opacity", .palette(4)), (" = ", .foreground), ("0.96", .palette(3))],
        ]
        var runs: [CursorStageRun] = []
        var lengths: [Int] = []
        for (row, line) in body.enumerated() {
            runs.append(CursorStageRun(row: row, col: 0, text: String(format: "%3d", row + 1), ink: .dim))
            var col = gutter
            for (text, ink) in line {
                runs.append(CursorStageRun(row: row, col: col, text: text, ink: ink))
                col += text.count
            }
            lengths.append(col - gutter)
        }

        // Normal mode rests on the last character; insert mode goes past it.
        func end(_ row: Int) -> Int { gutter + max(lengths[row] - 1, 0) }
        let typed = "  # soft"
        let typeRow = 6, typeStart = gutter + lengths[typeRow]
        var steps: [CursorStageStep] = [
            CursorStageStep(at: 0.0, cell: CursorStageCell(row: 2, col: end(2)), keys: "$"),
            CursorStageStep(at: 1.5, cell: CursorStageCell(row: 2, col: gutter), keys: "0"),
            CursorStageStep(at: 3.0, cell: CursorStageCell(row: 6, col: gutter), keys: "4j"),
            CursorStageStep(at: 4.3, cell: CursorStageCell(row: typeRow, col: typeStart), keys: "A", insert: true),
        ]
        for index in typed.indices {
            let count = typed.distance(from: typed.startIndex, to: index) + 1
            steps.append(CursorStageStep(at: 4.75 + Double(count - 1) * 0.09,
                                         cell: CursorStageCell(row: typeRow, col: typeStart + count),
                                         insert: true, typed: count))
        }
        steps += [
            CursorStageStep(at: 5.9, cell: CursorStageCell(row: typeRow, col: typeStart + typed.count - 1),
                            typed: typed.count),
            CursorStageStep(at: 7.1, cell: CursorStageCell(row: 0, col: gutter), keys: "gg", typed: typed.count),
            CursorStageStep(at: 8.5, cell: CursorStageCell(row: 4, col: gutter), keys: "5G", typed: typed.count),
            CursorStageStep(at: 9.9, cell: CursorStageCell(row: typeRow, col: typeStart - 1), keys: "u"),
        ]
        return CursorStageScript(
            rows: body.count + 1, minColumns: gutter + 30, runs: runs,
            typing: CursorStageRun(row: typeRow, col: typeStart, text: typed, ink: .dim),
            steps: steps, loop: 11.2, statusLine: true, gutter: gutter, fileName: "config"
        )
    }

    /// A shell session with the cursor working its way along a command.
    static func prompt(style: String, effect: String) -> CursorStageScript {
        let body: [[(String, CursorStageInk)]] = [
            [("~", .palette(4)), (" ❯ ", .palette(2)), ("cat config", .foreground)],
            [("cursor-style", .palette(4)), ("  = ", .foreground), (style, .palette(2))],
            [("cursor-effect", .palette(4)), (" = ", .foreground), (effect, .palette(2))],
            [],
            [("~", .palette(4)), (" ❯ ", .palette(2)), ("ls", .foreground)],
            [("docs/  src/", .palette(4)), ("  notes.md", .foreground)],
            [("~", .palette(4)), (" ❯ ", .palette(2))],
        ]
        var runs: [CursorStageRun] = []
        for (row, line) in body.enumerated() {
            var col = 0
            for (text, ink) in line {
                runs.append(CursorStageRun(row: row, col: col, text: text, ink: ink))
                col += text.count
            }
        }
        let typed = "git log --oneline"
        let row = body.count - 1, start = 4
        var steps = [CursorStageStep(at: 0, cell: CursorStageCell(row: row, col: start))]
        for count in 1...typed.count {
            steps.append(CursorStageStep(at: 1.2 + Double(count) * 0.09, cell: CursorStageCell(row: row, col: start + count),
                                         typed: count))
        }
        let end = start + typed.count
        for (at, col) in [(4.0, start), (5.4, start + 8), (6.8, end)] {
            steps.append(CursorStageStep(at: at, cell: CursorStageCell(row: row, col: col), typed: typed.count))
        }
        return CursorStageScript(
            rows: body.count, minColumns: 34, runs: runs,
            typing: CursorStageRun(row: row, col: start, text: typed, ink: .foreground), steps: steps, loop: 8.4)
    }

    /// A short shell session the gallery tiles loop through.
    static let shell: CursorStageScript = {
        let runs = [
            CursorStageRun(row: 0, col: 0, text: "$", ink: .palette(2)),
            CursorStageRun(row: 0, col: 2, text: "ls", ink: .foreground),
            CursorStageRun(row: 1, col: 0, text: "docs/", ink: .palette(4)),
            CursorStageRun(row: 1, col: 7, text: "src/", ink: .palette(4)),
            CursorStageRun(row: 1, col: 13, text: "notes.md", ink: .foreground),
            CursorStageRun(row: 2, col: 0, text: "$", ink: .palette(2)),
            CursorStageRun(row: 2, col: 2, text: "cat notes.md", ink: .foreground),
            CursorStageRun(row: 3, col: 0, text: "hello, world", ink: .palette(3)),
            CursorStageRun(row: 4, col: 0, text: "$", ink: .palette(2)),
        ]
        let cells = [(0, 2), (3, 13), (3, 0), (1, 15), (4, 15), (4, 2)]
        let steps = cells.enumerated().map { index, cell in
            CursorStageStep(at: Double(index) * 1.6, cell: CursorStageCell(row: cell.0, col: cell.1))
        }
        return CursorStageScript(rows: 5, minColumns: 20, runs: runs, steps: steps, loop: 9.6)
    }()
}

// MARK: - Playback

/// Where the cursor is at one moment of a script.
nonisolated struct CursorStageFrame: Equatable, Sendable {
    var cell: CursorStageCell
    var previous: CursorStageCell
    /// Stage time of the move into `cell`.
    var change: Double
    var keys = ""
    var insert = false
    var typed = 0
}

/// A script placed on the stage clock, plus a tap's detour off it.
nonisolated struct CursorStagePath: Sendable {
    struct Detour: Sendable {
        var from: CursorStageCell
        var to: CursorStageCell
        var at: Double
        var typed: Int
    }

    var script: CursorStageScript
    /// Stage time of the script's first step.
    var start = 0.0
    /// Where the cursor sits before the first step; the loop's last cell by default.
    var lead: CursorStageCell?
    var detour: Detour?

    /// How long the command area keeps a move's keys.
    static let keysHold = 1.0
    /// How long a tapped cell holds before the script resumes from it.
    static let detourHold = 2.6

    func frame(at time: Double) -> CursorStageFrame {
        if time < start {
            if let detour, time >= detour.at {
                return CursorStageFrame(cell: detour.to, previous: detour.from, change: detour.at, typed: detour.typed)
            }
            return scriptFrame(at: 0)
        }
        return scriptFrame(at: time - start)
    }

    private func scriptFrame(at elapsed: Double) -> CursorStageFrame {
        let steps = script.steps
        let lap = floor(elapsed / script.loop)
        let local = elapsed - lap * script.loop
        let index = steps.lastIndex { $0.at <= local } ?? 0
        let step = steps[index]
        let previous: CursorStageCell
        if index > 0 {
            previous = steps[index - 1].cell
        } else if lap == 0, let lead {
            previous = lead
        } else {
            previous = steps[steps.count - 1].cell
        }
        let change = start + lap * script.loop + step.at
        let keys = elapsed - (lap * script.loop + step.at) < Self.keysHold ? step.keys : ""
        return CursorStageFrame(cell: step.cell, previous: previous, change: change,
                                keys: keys, insert: step.insert, typed: step.typed)
    }

    /// The first stage time after `time` when something on stage changes.
    func nextEvent(after time: Double) -> Double {
        if time < start {
            if let detour, time < detour.at { return detour.at }
            return start
        }
        let elapsed = time - start
        let lap = floor(elapsed / script.loop)
        var best = Double.infinity
        for offset in [0.0, 1.0] {
            let base = start + (lap + offset) * script.loop
            for step in script.steps {
                for event in [base + step.at, step.keys.isEmpty ? .infinity : base + step.at + Self.keysHold]
                where event > time + 1e-6 {
                    best = min(best, event)
                }
            }
        }
        return best
    }

    /// The latest move at or before `time`, which sets whether frames run densely.
    func lastMove(atOrBefore time: Double) -> Double {
        frame(at: time).change
    }
}

/// Stage seconds from wall time, with slow motion that never jumps.
nonisolated struct CursorStageClock: Equatable, Sendable {
    var anchor: Date
    var base: Double
    var speed: Double

    init(now: Date = .now, base: Double = 0, speed: Double = 1) {
        anchor = now
        self.base = base
        self.speed = speed
    }

    func time(at date: Date) -> Double {
        base + date.timeIntervalSince(anchor) * speed
    }

    func date(at time: Double) -> Date {
        anchor.addingTimeInterval((time - base) / max(speed, 0.001))
    }

    mutating func setSpeed(_ newSpeed: Double, now: Date = .now) {
        base = time(at: now)
        anchor = now
        speed = newSpeed
    }
}
