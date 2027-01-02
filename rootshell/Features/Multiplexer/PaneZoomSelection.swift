import CoreGraphics
import Foundation

/// A frozen, display-ordered mapping. Numbers are picker labels, not mutable
/// server pane indices. Fixed-width labels avoid ambiguity for 10+ panes.
struct PaneZoomSelection<PaneID: Hashable> {
    enum Result: Equatable {
        case pending
        case selected(PaneID)
        case cancelled
    }

    let paneIDs: [PaneID]
    let labels: [String]
    private(set) var prefix = ""
    private(set) var result: Result = .pending

    init?(paneIDs: [PaneID], excludingPaneID: PaneID? = nil) {
        guard paneIDs.count > 1, Set(paneIDs).count == paneIDs.count else { return nil }
        if let excludingPaneID, !paneIDs.contains(excludingPaneID) { return nil }
        let candidates = paneIDs.filter { $0 != excludingPaneID }
        self.paneIDs = candidates
        let width = String(candidates.count).count
        labels = (1...candidates.count).map {
            let number = String($0)
            return String(repeating: "0", count: width - number.count) + number
        }
    }

    mutating func consume(_ text: String, modified: Bool = false) -> Result {
        guard result == .pending else { return result }
        guard !modified, text.utf8.count == 1,
              let byte = text.utf8.first, (48...57).contains(byte) else {
            result = .cancelled
            return result
        }
        prefix += text
        if let index = labels.firstIndex(of: prefix) {
            result = .selected(paneIDs[index])
        } else if !labels.contains(where: { $0.hasPrefix(prefix) }) {
            result = .cancelled
        }
        return result
    }
}

/// Where a pane swipe goes and when letting go commits it.
enum PaneSwipeMotion {
    /// The pane after (or before) `index` in keyboard order, around the ends.
    static func target(from index: Int, count: Int, forward: Bool) -> Int? {
        guard count > 1, (0..<count).contains(index) else { return nil }
        return (index + (forward ? 1 : count - 1)) % count
    }

    /// Finger travel that carries the focus highlight all the way across.
    static func travel(width: CGFloat) -> CGFloat {
        min(max(width * 0.5, 140), 280)
    }

    /// How far along the highlight is. `sign` is the swipe's direction, so
    /// dragging back past the start holds it at the current pane.
    static func progress(translation: CGFloat, sign: CGFloat, width: CGFloat) -> CGFloat {
        min(max(translation * sign / travel(width: width), 0), 1)
    }

    /// `frame`, a pane's in a host `size` big, drawn inside `map`: finite, not
    /// empty and never outside, however thin or far off the pane is.
    static func miniature(of frame: CGRect, in size: CGSize, map: CGRect) -> CGRect {
        func span(_ start: CGFloat, _ length: CGFloat, of total: CGFloat, from origin: CGFloat, over extent: CGFloat)
            -> (start: CGFloat, length: CGFloat) {
            guard start.isFinite, length.isFinite, total > 0 else { return (origin, extent) }
            let scale = extent / total, gap: CGFloat = 1.5
            let length = min(max(length * scale - gap * 2, 4), extent)
            return (min(max(origin + start * scale + gap, origin), origin + extent - length), length)
        }
        let x = span(frame.origin.x, frame.size.width, of: size.width, from: map.minX, over: map.width)
        let y = span(frame.origin.y, frame.size.height, of: size.height, from: map.minY, over: map.height)
        return CGRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }

    /// Past halfway or a flick commits; a flick back always cancels.
    static func commits(progress: CGFloat, velocity: CGFloat, sign: CGFloat) -> Bool {
        let along = velocity * sign
        if along < -500 { return false }
        return progress >= 0.5 || (progress > 0 && along > 500)
    }
}

/// When letting go commits a slide to another tab.
enum AppTabSwipeMotion {
    static func threshold(width: CGFloat) -> CGFloat {
        max(120, min(width * 0.45, 260))
    }

    /// `distance` and `velocity` are along the swipe's direction.
    static func commits(distance: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        distance >= threshold(width: width) || velocity > 900
    }
}

/// An even division of the tab, so swipes can act by where they start.
struct TerminalSwipeGrid: Hashable, Codable {
    static let limits = 1...4

    var rows = 1
    var columns = 1

    /// Row by row from the top left. Empty while the tab is undivided.
    var areas: [TerminalSwipeArea] {
        guard rows * columns > 1 else { return [] }
        return (0..<rows).flatMap { row in
            (0..<columns).map { TerminalSwipeArea(grid: self, row: row, column: $0) }
        }
    }
}

/// One cell of a swipe grid.
struct TerminalSwipeArea: Hashable, Codable {
    let grid: TerminalSwipeGrid
    let row: Int
    let column: Int

    func frame(in bounds: CGRect) -> CGRect {
        let width = bounds.width / CGFloat(grid.columns), height = bounds.height / CGFloat(grid.rows)
        return CGRect(x: bounds.minX + CGFloat(column) * width, y: bounds.minY + CGFloat(row) * height,
                      width: width, height: height)
    }

    /// The hue it has until a color is picked, well apart from the areas beside it.
    var hue: CGFloat {
        (0.08 + CGFloat(row * grid.columns + column) * 0.618).truncatingRemainder(dividingBy: 1)
    }
}

extension TerminalSwipeArea {
    /// The area at `point`, or the nearest one if it is outside `bounds`.
    init(at point: CGPoint, in bounds: CGRect, grid: TerminalSwipeGrid) {
        func index(_ offset: CGFloat, _ length: CGFloat, _ count: Int) -> Int {
            guard length > 0 else { return 0 }
            return Int(min(max(offset / length * CGFloat(count), 0), CGFloat(count - 1)))
        }
        self.init(grid: grid, row: index(point.y - bounds.minY, bounds.height, grid.rows),
                  column: index(point.x - bounds.minX, bounds.width, grid.columns))
    }
}

/// The originating pane supplies the drag distance and commit threshold.
/// Both tabs must settle across the entire container, even from a narrow split.
enum TabSwipePhase: Equatable {
    case tracking, committed, cancelled

    func offsets(translation: CGFloat, left: Bool, containerWidth: CGFloat, gap: CGFloat)
        -> (source: CGFloat, target: CGFloat) {
        let travel = max(containerWidth, 1) + gap
        let sign: CGFloat = left ? -1 : 1
        let distance: CGFloat = switch self {
        case .tracking: min(max(translation * sign, 0), travel)
        case .committed: travel
        case .cancelled: 0
        }
        return (sign * distance, sign * (distance - travel))
    }
}
