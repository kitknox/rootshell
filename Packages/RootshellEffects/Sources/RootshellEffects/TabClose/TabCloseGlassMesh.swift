import Foundation
import simd

/// Coordinates are in units of the shorter screen edge so a bevel or a splinter
/// has the same proportions in a portrait terminal and a wide preview.
nonisolated struct TabCloseGlassMesh {
    struct Vertex {
        var position: SIMD4<Float> // texture UV, physical depth, distance to fracture
        var facet: SIMD4<Float>    // surface normal, bevel/edge material
        var body: SIMD4<Float>     // rigid body's center UV, random phase, body index
    }

    struct Plate {
        let center: SIMD2<Float>
        let corners: [SIMD2<Float>]
        let thickness: Float
        let phase: Float
    }

    private(set) var plates = [Plate]()
    private typealias Point = SIMD2<Float>
    private(set) var vertices = [Vertex]()
    let extent: SIMD2<Float>
    /// Where the pane was struck, in texture coordinates.
    let impact: SIMD2<Float>
    private var state: UInt32

    init(width: Int, height: Int, seed: Float) {
        extent = Point(Float(width), Float(height)) / Float(min(width, height))
        state = seed.bitPattern ^ 0x9e3779b9
        // The blow lands in the upper middle, somewhere new on each close.
        var roll = seed.bitPattern ^ 0x51ed270b
        func next() -> Float {
            roll = roll &* 1664525 &+ 1013904223
            return Float(roll >> 8) / 16777216
        }
        _ = next()
        self.impact = Point(0.24 + 0.52*next(), 0.24 + 0.36*next())
        // Each close also picks its own fracture character, so a break differs
        // in kind and not only in per-crack jitter.
        let spokeDensity = 3.2 + 2.2*next()
        let ringStep = 0.80 + 0.55*next()
        let forkChance = 0.18 + 0.42*next()
        let meander = 0.36 + 0.44*next() // under 1 so neighbors never cross

        let impact = self.impact * extent
        let corners = [Point.zero, Point(extent.x, 0), extent, Point(0, extent.y)]
        var rim = [Point]()
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % 4]
            let count = max(3, Int(ceil(simd_distance(a, b) * spokeDensity)))
            for j in 0..<count {
                let offset = j == 0 ? 0 : (random() - 0.5) * 0.78
                rim.append(a + (b - a) * ((Float(j) + offset) / Float(count)))
            }
        }

        // A fracture changes direction as the stress front travels. Store each
        // primary crack once. Shards on its two sides may have different cross
        // cracks, but always share exactly the same broken edge.
        let cracks = rim.indices.map { i in
            let ray = simd_normalize(rim[i]-impact)
            let before = simd_normalize(rim[(i+rim.count-1) % rim.count]-impact)
            let after = simd_normalize(rim[(i+1) % rim.count]-impact)
            let gap = acos(min(1, max(-1, max(simd_dot(ray,before),simd_dot(ray,after)))))
            return makeCrack(from: impact, to: rim[i], sectorWidth: gap, meander: meander)
        }
        for i in cracks.indices {
            let a = cracks[i]
            let b = cracks[(i + 1) % cracks.count]
            var left: Float = 0
            var right: Float = 0
            var distance: Float = 0
            while distance < 1 {
                let next = min(1, distance + (0.05 + distance * 0.46) * ringStep * (0.70 + random() * 0.95))
                let skew = (random() - 0.5) * min((next - distance) * 0.68, (1 - next) * 0.75)
                let leftEnd = next + skew, rightEnd = next - skew
                var polygon = a.edge(from: left, to: leftEnd)
                var returnEdge = b.edge(from: right, to: rightEnd)
                if distance == 0 { returnEdge.removeFirst() }
                polygon.append(contentsOf: returnEdge.reversed())
                // Fork a proportion of the outer plates. A clipping line cuts
                // both pieces identically even where it hits a primary kink.
                if distance > 0.09, random() < forkChance {
                    let from = a.at(left + (leftEnd - left) * (0.24 + 0.48 * random()))
                    let to = b.at(right + (rightEnd - right) * (0.18 + 0.66 * random()))
                    let halves = Self.split(polygon, from: from, to: to)
                    addPlate(halves.0)
                    addPlate(halves.1)
                } else {
                    addPlate(polygon)
                }
                left = leftEnd
                right = rightEnd
                distance = next
            }
        }
    }

    private struct Crack {
        let points: [Point]
        let stops: [Float]

        func at(_ t: Float) -> Point {
            guard let upper = stops.firstIndex(where: { $0 >= t }), upper > 0 else {
                return t <= 0 ? points[0] : points[points.count - 1]
            }
            let lower = upper - 1
            let f = (t - stops[lower]) / (stops[upper] - stops[lower])
            return points[lower] + f * (points[upper] - points[lower])
        }

        func edge(from start: Float, to end: Float) -> [Point] {
            var edge = [at(start)]
            for i in stops.indices where stops[i] > start && stops[i] < end {
                edge.append(points[i])
            }
            edge.append(at(end))
            return edge
        }
    }

    private mutating func makeCrack(from start: Point, to end: Point, sectorWidth: Float, meander: Float) -> Crack {
        let stops: [Float] = [0, 0.07, 0.18, 0.36, 0.61, 0.83, 1]
        let direction = end - start
        let side = Point(-direction.y, direction.x)
        let points = stops.map { t -> Point in
            let width = min(t,1-t) * sectorWidth
            let drift = (random() - 0.5) * meander * width
            return start + t*direction + drift*side
        }
        return Crack(points: points, stops: stops)
    }

    private static func split(_ polygon: [Point], from start: Point, to end: Point) -> ([Point], [Point]) {
        var left: [Point] = [], right: [Point] = []
        let direction = end - start
        let n = Point(-direction.y, direction.x)
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let da = simd_dot(n, a-start), db = simd_dot(n, b-start)
            if da >= 0 { left.append(a) }
            if da <= 0 { right.append(a) }
            if da*db < 0 {
                let cut = a + (da / (da - db))*(b-a)
                left.append(cut)
                right.append(cut)
            }
        }
        return (left, right)
    }

    private mutating func random() -> Float {
        state = state &* 1664525 &+ 1013904223
        return Float(state >> 8) / 16777216
    }

    private static func ear(in polygon: [Point]) -> Int? {
        func turn(_ a: Point, _ b: Point, _ c: Point) -> Float {
            let u = b-a, v = c-a
            return u.x*v.y-u.y*v.x
        }
        for i in polygon.indices {
            let j = (i+polygon.count-1) % polygon.count, k = (i+1) % polygon.count
            let a = polygon[j], b = polygon[i], c = polygon[k]
            guard turn(a,b,c) > 0.00000001 else { continue }
            let occupied = polygon.indices.contains { n in
                guard n != i, n != j, n != k else { return false }
                let p = polygon[n]
                return turn(a,b,p) >= 0 && turn(b,c,p) >= 0 && turn(c,a,p) >= 0
            }
            if !occupied { return i }
        }
        return nil
    }

    private mutating func addPlate(_ points: [Point]) {
        guard points.count >= 3 else { return }
        // Area weighting keeps the fan center independent of how many kinks
        // happen to lie on one side of this piece.
        var twiceArea: Float = 0
        var moment = Point.zero
        for i in points.indices {
            let a = points[i], b = points[(i+1) % points.count]
            let cross = a.x*b.y - b.x*a.y
            twiceArea += cross
            moment += (a+b)*cross
        }
        guard twiceArea > 0.0000001 else { return }
        let center = moment / (3*twiceArea)
        let centerUV = center / extent
        let phase = random()
        let thickness = 0.0065 + 0.0045 * random()
        let body = SIMD4(centerUV.x, centerUV.y, phase, Float(plates.count))
        let normals = points.indices.map { i -> Point in
            let edge = points[(i + 1) % points.count] - points[i]
            return simd_normalize(Point(edge.y, -edge.x))
        }
        let clearance = points.indices.map { simd_dot(points[$0] - center, normals[$0]) }.min() ?? 0
        if clearance <= 0.000001, points.count > 3 {
            // A returning crack can leave a concave plate whose centroid is
            // outside one edge. Split off a convex ear instead of losing the
            // fragment or letting its bevel fold over itself.
            if let i = Self.ear(in: points) {
                let j = (i+points.count-1) % points.count, k = (i+1) % points.count
                addPlate([points[j],points[i],points[k]])
                var remainder = points
                remainder.remove(at: i)
                addPlate(remainder)
                return
            }
        }
        plates.append(Plate(center: center - extent * 0.5, corners: points.map { $0 - center },
                            thickness: thickness, phase: phase))
        let bevel = max(0, min(thickness * 0.48, clearance * 0.25))
        let inset = points.indices.map { i -> Point in
            let prev = normals[(i + points.count - 1) % points.count]
            let miter = (prev + normals[i]) / max(0.001, 1 + simd_dot(prev, normals[i]))
            return points[i] - miter * bevel
        }

        func vertex(_ p: Point, _ z: Float, _ n: SIMD3<Float>, _ edge: Float, _ cut: Float) -> Vertex {
            let uv = p / extent
            return Vertex(position: SIMD4(uv.x, uv.y, z, edge), facet: SIMD4(n, cut), body: body)
        }
        let front = SIMD3<Float>(0, 0, 1), back = -front
        for i in points.indices {
            let j = (i + 1) % points.count
            let side = SIMD3(normals[i], 0)
            let lip = simd_normalize(side + front)
            let a = vertex(inset[i], 0, front, bevel, 0)
            let b = vertex(inset[j], 0, front, bevel, 0)
            vertices += [vertex(center, 0, front, clearance, 0), a, b]
            let la = vertex(inset[i], 0, lip, bevel, 0.6)
            let lb = vertex(inset[j], 0, lip, bevel, 0.6)
            let ra = vertex(points[i], -bevel, lip, 0, 0.6)
            let rb = vertex(points[j], -bevel, lip, 0, 0.6)
            vertices += [la, ra, rb, la, rb, lb]
            let sa = vertex(points[i], -bevel, side, 0, 1)
            let sb = vertex(points[j], -bevel, side, 0, 1)
            let ba = vertex(points[i], -thickness, side, 0, 1)
            let bb = vertex(points[j], -thickness, side, 0, 1)
            vertices += [sa, ba, bb, sa, bb, sb]
            vertices += [vertex(center, -thickness, back, clearance, 0),
                         vertex(points[j], -thickness, back, 0, 0),
                         vertex(points[i], -thickness, back, 0, 0)]
        }
    }
}
