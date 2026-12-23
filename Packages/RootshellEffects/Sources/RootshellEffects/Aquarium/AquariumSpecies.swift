// AquariumSpecies.swift
// rootshell
// Reef fish described the way a field guide would: body contours and fin
// outlines as fractions of standard length, snout to tail base.

import Foundation
import simd

nonisolated enum AquariumSpecies: Int, CaseIterable, Sendable {
    /// Ocellaris clownfish, blue tang, threadfin butterflyfish, emperor
    /// angelfish and blue-green chromis. The shaders use the same order.
    case clownfish, blueTang, butterflyfish, angelfish, chromis

    /// Scene units per model unit; a body is 1.8 model units long.
    var scale: Float {
        switch self {
        case .clownfish: return 0.47
        case .blueTang: return 0.62
        case .butterflyfish: return 0.56
        case .angelfish: return 0.76
        case .chromis: return 0.33
        }
    }
    /// Scene units per second at an easy pace.
    var cruisingSpeed: Float {
        switch self {
        case .clownfish: return 0.30
        case .blueTang: return 0.62
        case .butterflyfish: return 0.38
        case .angelfish: return 0.34
        case .chromis: return 0.55
        }
    }
}

nonisolated enum AquariumFin: Float { case none, caudal, dorsal, anal, pectoral, pelvic }

nonisolated struct AquariumAnatomy: Sendable {
    /// Points are (distance from the snout, value).
    struct Curve: Sendable {
        private let points: [SIMD2<Float>]
        private let slopes: [Float]
        /// Interpolates over the square root of the distance, which rounds the snout.
        init(_ list: [SIMD2<Float>], rounded: Bool = true) {
            let p = rounded ? list.map { SIMD2($0.x.squareRoot(), $0.y) } : list
            points = p
            // Monotone cubic: smooth, with no bulge the points did not ask for.
            let secants = zip(p, p.dropFirst()).map { ($1.y - $0.y) / max($1.x - $0.x, 1e-5) }
            slopes = p.indices.map { i in
                if i == 0 { return secants[0] }
                if i == p.count - 1 { return secants[i - 1] }
                let a = secants[i - 1], b = secants[i]
                return a * b <= 0 ? 0 : 2 * a * b / (a + b)
            }
        }
        func callAsFunction(_ x: Float) -> Float {
            guard let last = points.last, x < last.x else { return points.last?.y ?? 0 }
            let i = max((points.firstIndex { $0.x > x } ?? 1) - 1, 0)
            let a = points[i], b = points[i + 1], h = b.x - a.x, t = max((x - a.x) / h, 0), t2 = t * t, t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slopes[i] + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * h * slopes[i + 1]
        }
    }
    struct MedianFin: Sendable {
        var span: ClosedRange<Float>    // along the back or belly
        var height: Curve
        var lean: ClosedRange<Float>    // degrees from straight back: last ray...first ray
    }

    var top, bottom, width: Curve
    var eye: SIMD3<Float>               // distance, height, radius
    var dorsal, anal: MedianFin
    var tail: Curve                     // ray length from upper to lower lobe
    var tailSpread: Float               // degrees
    var pectoral: SIMD4<Float>          // distance, height, length, spread in degrees
    var pelvic: SIMD2<Float>            // distance, length

    private static func fin(_ heights: [SIMD2<Float>]) -> Curve { Curve(heights, rounded: false) }

    init(_ species: AquariumSpecies) {
        switch species {
        case .clownfish:
            top = Curve([[0, 0], [0.006, 0.034], [0.025, 0.074], [0.06, 0.115], [0.12, 0.157], [0.20, 0.191], [0.31, 0.212], [0.43, 0.212], [0.55, 0.194], [0.67, 0.160], [0.78, 0.122], [0.87, 0.096], [0.94, 0.088], [1, 0.093]])
            bottom = Curve([[0, 0], [0.006, 0.036], [0.025, 0.066], [0.06, 0.096], [0.12, 0.133], [0.20, 0.168], [0.31, 0.196], [0.43, 0.202], [0.55, 0.188], [0.67, 0.153], [0.78, 0.115], [0.87, 0.092], [0.94, 0.085], [1, 0.090]])
            width = Curve([[0, 0], [0.006, 0.030], [0.03, 0.062], [0.08, 0.092], [0.15, 0.113], [0.25, 0.124], [0.38, 0.122], [0.52, 0.105], [0.66, 0.077], [0.80, 0.047], [0.92, 0.025], [1, 0.012]])
            eye = [0.100, 0.052, 0.0285]
            dorsal = MedianFin(span: 0.25...0.90, height: Self.fin([[0, 0.015], [0.08, 0.066], [0.25, 0.082], [0.42, 0.074], [0.52, 0.066], [0.66, 0.100], [0.80, 0.122], [0.92, 0.100], [1, 0.035]]), lean: 24...68)
            anal = MedianFin(span: 0.60...0.90, height: Self.fin([[0, 0.025], [0.18, 0.085], [0.50, 0.116], [0.80, 0.110], [1, 0.040]]), lean: 24...62)
            tail = Self.fin([[0, 0.185], [0.15, 0.220], [0.5, 0.245], [0.85, 0.220], [1, 0.185]])
            tailSpread = 27
            pectoral = [0.285, -0.045, 0.215, 104]
            pelvic = [0.300, 0.155]
        case .blueTang:
            top = Curve([[0, 0], [0.006, 0.018], [0.022, 0.030], [0.045, 0.056], [0.08, 0.112], [0.13, 0.170], [0.20, 0.215], [0.30, 0.242], [0.41, 0.248], [0.52, 0.237], [0.64, 0.204], [0.76, 0.150], [0.87, 0.086], [0.94, 0.053], [1, 0.055]])
            bottom = Curve([[0, 0], [0.006, 0.019], [0.022, 0.030], [0.05, 0.050], [0.10, 0.090], [0.17, 0.142], [0.26, 0.192], [0.37, 0.223], [0.48, 0.229], [0.60, 0.208], [0.72, 0.162], [0.84, 0.098], [0.93, 0.053], [1, 0.053]])
            width = Curve([[0, 0], [0.006, 0.015], [0.03, 0.031], [0.08, 0.056], [0.16, 0.082], [0.28, 0.097], [0.43, 0.094], [0.60, 0.075], [0.75, 0.049], [0.88, 0.028], [1, 0.012]])
            eye = [0.132, 0.092, 0.0215]
            dorsal = MedianFin(span: 0.17...0.93, height: Self.fin([[0, 0.010], [0.06, 0.050], [0.20, 0.072], [0.60, 0.083], [0.86, 0.088], [0.95, 0.066], [1, 0.018]]), lean: 20...64)
            anal = MedianFin(span: 0.50...0.93, height: Self.fin([[0, 0.015], [0.12, 0.060], [0.50, 0.074], [0.84, 0.080], [0.95, 0.060], [1, 0.018]]), lean: 20...60)
            tail = Self.fin([[0, 0.262], [0.10, 0.232], [0.30, 0.190], [0.50, 0.178], [0.70, 0.190], [0.90, 0.232], [1, 0.262]])
            tailSpread = 25
            pectoral = [0.270, -0.020, 0.205, 62]
            pelvic = [0.300, 0.105]
        case .butterflyfish:
            top = Curve([[0, 0], [0.006, 0.013], [0.03, 0.023], [0.06, 0.038], [0.095, 0.080], [0.14, 0.156], [0.20, 0.226], [0.29, 0.284], [0.41, 0.318], [0.53, 0.318], [0.65, 0.284], [0.77, 0.206], [0.88, 0.102], [0.95, 0.060], [1, 0.060]])
            bottom = Curve([[0, 0], [0.006, 0.013], [0.03, 0.022], [0.065, 0.036], [0.11, 0.078], [0.17, 0.142], [0.26, 0.210], [0.38, 0.258], [0.51, 0.272], [0.64, 0.250], [0.77, 0.180], [0.88, 0.094], [0.95, 0.058], [1, 0.058]])
            width = Curve([[0, 0], [0.01, 0.015], [0.04, 0.027], [0.08, 0.039], [0.14, 0.057], [0.24, 0.077], [0.38, 0.084], [0.54, 0.072], [0.70, 0.048], [0.85, 0.026], [1, 0.011]])
            eye = [0.160, 0.066, 0.0235]
            dorsal = MedianFin(span: 0.27...0.93, height: Self.fin([[0, 0.012], [0.08, 0.070], [0.30, 0.098], [0.55, 0.112], [0.74, 0.140], [0.80, 0.215], [0.86, 0.138], [0.95, 0.090], [1, 0.020]]), lean: 14...68)
            anal = MedianFin(span: 0.56...0.92, height: Self.fin([[0, 0.020], [0.15, 0.080], [0.45, 0.110], [0.78, 0.132], [0.93, 0.090], [1, 0.022]]), lean: 14...62)
            tail = Self.fin([[0, 0.170], [0.15, 0.186], [0.5, 0.184], [0.85, 0.186], [1, 0.170]])
            tailSpread = 23
            pectoral = [0.300, -0.030, 0.165, 70]
            pelvic = [0.320, 0.165]
        case .angelfish:
            top = Curve([[0, 0], [0.005, 0.022], [0.018, 0.038], [0.040, 0.082], [0.075, 0.148], [0.13, 0.208], [0.21, 0.252], [0.32, 0.281], [0.44, 0.290], [0.56, 0.278], [0.68, 0.240], [0.79, 0.174], [0.88, 0.102], [0.94, 0.072], [1, 0.072]])
            bottom = Curve([[0, 0], [0.005, 0.022], [0.018, 0.036], [0.045, 0.074], [0.09, 0.132], [0.15, 0.182], [0.24, 0.228], [0.35, 0.257], [0.47, 0.266], [0.59, 0.252], [0.70, 0.215], [0.80, 0.154], [0.88, 0.096], [0.94, 0.070], [1, 0.070]])
            width = Curve([[0, 0], [0.01, 0.028], [0.04, 0.050], [0.09, 0.070], [0.18, 0.090], [0.30, 0.098], [0.45, 0.092], [0.60, 0.074], [0.76, 0.048], [0.88, 0.028], [1, 0.012]])
            eye = [0.138, 0.096, 0.0215]
            dorsal = MedianFin(span: 0.25...0.92, height: Self.fin([[0, 0.010], [0.12, 0.048], [0.45, 0.076], [0.70, 0.120], [0.86, 0.168], [0.95, 0.120], [1, 0.030]]), lean: 8...62)
            anal = MedianFin(span: 0.55...0.92, height: Self.fin([[0, 0.020], [0.20, 0.080], [0.55, 0.125], [0.84, 0.150], [0.95, 0.105], [1, 0.030]]), lean: 8...58)
            tail = Self.fin([[0, 0.165], [0.15, 0.190], [0.5, 0.204], [0.85, 0.190], [1, 0.165]])
            tailSpread = 23
            pectoral = [0.285, -0.045, 0.200, 72]
            pelvic = [0.300, 0.190]
        case .chromis:
            top = Curve([[0, 0], [0.006, 0.026], [0.03, 0.058], [0.07, 0.096], [0.13, 0.138], [0.22, 0.176], [0.34, 0.197], [0.46, 0.195], [0.59, 0.171], [0.72, 0.129], [0.84, 0.084], [0.93, 0.057], [1, 0.058]])
            bottom = Curve([[0, 0], [0.01, 0.024], [0.04, 0.055], [0.09, 0.093], [0.16, 0.133], [0.26, 0.173], [0.38, 0.194], [0.50, 0.190], [0.63, 0.161], [0.76, 0.115], [0.87, 0.072], [0.94, 0.054], [1, 0.053]])
            width = Curve([[0, 0], [0.01, 0.026], [0.04, 0.046], [0.09, 0.064], [0.18, 0.082], [0.30, 0.088], [0.45, 0.080], [0.60, 0.062], [0.76, 0.040], [0.88, 0.024], [1, 0.010]])
            eye = [0.104, 0.040, 0.0345]
            dorsal = MedianFin(span: 0.25...0.84, height: Self.fin([[0, 0.015], [0.08, 0.075], [0.30, 0.098], [0.60, 0.090], [0.78, 0.112], [0.92, 0.070], [1, 0.015]]), lean: 18...66)
            anal = MedianFin(span: 0.54...0.84, height: Self.fin([[0, 0.020], [0.15, 0.070], [0.50, 0.098], [0.80, 0.090], [1, 0.015]]), lean: 18...62)
            tail = Self.fin([[0, 0.310], [0.10, 0.262], [0.30, 0.160], [0.50, 0.112], [0.70, 0.160], [0.90, 0.262], [1, 0.310]])
            tailSpread = 28
            pectoral = [0.275, -0.020, 0.170, 60]
            pelvic = [0.300, 0.140]
        }
    }
}

nonisolated struct AquariumMesh: Sendable {
    var vertices: [AquariumVertex] = []
    var indices: [UInt32] = []
    /// Translucent fins follow the solid body and eyes.
    var solidCount = 0

    fileprivate mutating func lattice(columns: Int, rows: Int, make: (Float, Float) -> AquariumVertex) {
        let base = UInt32(vertices.count), stride = UInt32(rows + 1)
        for c in 0...columns {
            for r in 0...rows { vertices.append(make(Float(c) / Float(columns), Float(r) / Float(rows))) }
        }
        for c in 0..<UInt32(columns) {
            for r in 0..<UInt32(rows) {
                let a = base + c * stride + r, b = a + stride
                indices.append(contentsOf: [a, b, a + 1, a + 1, b, b + 1])
            }
        }
        smooth(from: Int(base), columns: columns, rows: rows)
    }
    /// Normals from the finished lattice, so they follow every bump of it.
    private mutating func smooth(from base: Int, columns: Int, rows: Int) {
        let stride = rows + 1
        func at(_ c: Int, _ r: Int) -> SIMD3<Float> {
            vertices[base + min(max(c, 0), columns) * stride + min(max(r, 0), rows)].position.xyz
        }
        for c in 0...columns {
            for r in 0...rows {
                let n = simd_cross(at(c + 1, r) - at(c - 1, r), at(c, r + 1) - at(c, r - 1))
                let i = base + c * stride + r
                let previous = vertices[i].normal
                var normal = aqNormalize(n, fallback: aqNormalize(previous.xyz))
                if simd_dot(normal, previous.xyz) < 0 { normal = -normal }
                vertices[i].normal = SIMD4(normal, previous.w)
            }
        }
    }
}

nonisolated enum AquariumFishGeometry {
    /// Model units per standard length, and where the snout sits.
    static let length: Float = 1.8, snout: Float = 0.95
    private enum Part { static let skin: Float = 0, fin: Float = 1, eye: Float = 2 }

    static func build(_ species: AquariumSpecies) -> AquariumMesh {
        let anatomy = AquariumAnatomy(species)
        var mesh = AquariumMesh()
        for side: Float in [1, -1] { body(anatomy, side, &mesh) }
        for side: Float in [1, -1] { eye(anatomy, side, &mesh) }
        mesh.solidCount = mesh.indices.count
        tail(anatomy, &mesh)
        median(anatomy, anatomy.dorsal, up: true, &mesh)
        median(anatomy, anatomy.anal, up: false, &mesh)
        for side: Float in [1, -1] {
            pelvic(anatomy, side, &mesh)
            pectoral(anatomy, side, &mesh)
        }
        return mesh
    }

    /// A point on the flank: `q` runs snout to tail (square root of distance),
    /// `v` from the back to the belly.
    private static func flank(_ a: AquariumAnatomy, _ q: Float, _ v: Float, _ side: Float) -> SIMD3<Float> {
        let t = q * q, angle = v * .pi
        let up = cos(angle)
        let y = up > 0 ? up * a.top(q) : up * a.bottom(q)
        // Flat-sided fish: the cross-section sharpens toward back and belly behind the head.
        let keel = 1 + 0.40 * aqSmooth(0.15, 0.5, t)
        var z = a.width(q) * pow(max(sin(angle), 0), keel)
        // Cheek, socket, gill cover and lips.
        let eyeOffset = SIMD2(t - a.eye.x, y - a.eye.y) / a.eye.z
        let r = simd_length(eyeOffset)
        z += a.eye.z * (0.10 * exp(-r * r * 0.35) - 0.24 * exp(-r * r * 1.4))
        let gill = gillCover(a, t, y)
        z += 0.0055 * (1 - aqSmooth(-0.004, 0.004, gill)) * aqSmooth(-0.09, -0.01, gill) * aqSmooth(0, 0.5, sin(angle))
        // Lips stand slightly proud of a short slit.
        let mouth = mouthLine(t, y)
        z += (0.0035 * exp(-pow((mouth - 0.008) / 0.0045, 2)) - 0.006 * exp(-mouth * mouth / 0.000012)) * aqSmooth(0, 0.3, sin(angle))
        // Muscle over the shoulder where the pectoral fin is anchored.
        let shoulder = SIMD2(t - a.pectoral.x + 0.012, y - a.pectoral.y) / 0.045
        z += 0.006 * exp(-simd_length_squared(shoulder))
        // The scaled tail base ends in a curve, over the roots of the tail rays.
        let end = up / max(abs(up), 1e-4) * min(abs(up), 1)
        let along = t + 0.030 * (1 - end * end) * aqSmooth(0.90, 1, t)
        return SIMD3(snout - length * along, y * length, side * z * length)
    }
    /// Signed distance behind the rear edge of the gill cover.
    static func gillCover(_ a: AquariumAnatomy, _ t: Float, _ y: Float) -> Float {
        let c = SIMD2(a.eye.x + 0.045, a.eye.y - 0.055)
        let d = SIMD2(t - c.x, (y - c.y) * 0.80)
        return (d.x > 0.02 ? simd_length(d) : 1) - 0.108
    }
    static func mouthLine(_ t: Float, _ y: Float) -> Float {
        let end = SIMD2<Float>(0.021, -0.009), p = SIMD2(t, y + 0.005)
        let h = min(max(simd_dot(p, end) / simd_length_squared(end), 0), 1)
        return simd_length(p - end * h)
    }

    private static func body(_ a: AquariumAnatomy, _ side: Float, _ mesh: inout AquariumMesh) {
        let start = mesh.vertices.count
        let rows = 40
        mesh.lattice(columns: 76, rows: rows) { u, v in
            let q = max(u, 0.004), p = flank(a, q, v, side), t = q * q, angle = v * .pi
            let gill = gillCover(a, t, p.y / length)
            let flare = aqSmooth(-0.10, -0.005, gill) * (1 - aqSmooth(-0.005, 0.015, gill)) * sin(angle)
            return AquariumVertex(position: SIMD4(p, Part.skin), normal: SIMD4(0, cos(angle), side * sin(angle), flare),
                                  uv: SIMD4(u, v, 0, side), pivot: SIMD4(p, 0))
        }
        // The halves meet along the back and belly: share those normals.
        for i in start..<mesh.vertices.count where (i - start) % (rows + 1) == 0 || (i - start) % (rows + 1) == rows {
            let n = mesh.vertices[i].normal
            mesh.vertices[i].normal = SIMD4(aqNormalize(SIMD3(n.x, n.y, 0)), n.w)
        }
    }

    private static func eye(_ a: AquariumAnatomy, _ side: Float, _ mesh: inout AquariumMesh) {
        let q = a.eye.x.squareRoot()
        let up = a.eye.y / a.top(q)
        let surface = flank(a, q, acos(min(max(up, -1), 1)) / .pi, side)
        let radius = a.eye.z * length
        // Aim out and a little forward, following the narrowing head.
        let out = simd_normalize(SIMD3<Float>(0.16, 0.10, side))
        let x = simd_normalize(simd_cross(SIMD3(0, 1, 0), out)), y = simd_cross(out, x)
        let center = surface - out * radius * 0.50
        mesh.lattice(columns: 22, rows: 12) { u, v in
            let around = u * 2 * .pi, away = v * 1.75
            let flat = SIMD2(cos(around), sin(around)) * sin(away)
            let n = x * flat.x + y * flat.y + out * cos(away)
            let p = center + (x * flat.x + y * flat.y) * radius + out * cos(away) * radius * 0.80
            return AquariumVertex(position: SIMD4(p, Part.eye), normal: SIMD4(n, 0), uv: SIMD4(flat.x * side, flat.y, away, side),
                                  pivot: SIMD4(center, radius))
        }
    }

    /// One fin, ray by ray: `root` and `direction` for a ray, then its length.
    private static func fin(_ kind: AquariumFin, side: Float, columns: Int, rows: Int, sweep: Float,
                            ray: @escaping (Float) -> (root: SIMD3<Float>, direction: SIMD3<Float>, length: Float),
                            facing: SIMD3<Float>, _ mesh: inout AquariumMesh) {
        mesh.lattice(columns: columns, rows: rows) { s, r in
            let ray = ray(s)
            // Rays curve toward the tail as they reach out.
            let bend = simd_normalize(ray.direction + SIMD3(-sweep * r, 0, 0))
            // Membranes sag and cup; no fin is a flat card.
            let cup = facing * ray.length * length * r * r * (0.10 * sin(s * 5.1 + kind.rawValue) + 0.05 * sin(s * 11 + r * 2))
            let p = ray.root + bend * ray.length * length * r + cup
            return AquariumVertex(position: SIMD4(p, Part.fin), normal: SIMD4(facing, r), uv: SIMD4(s, r, kind.rawValue, side),
                                  pivot: SIMD4(ray.root, ray.length * length))
        }
    }

    private static func median(_ a: AquariumAnatomy, _ fin: AquariumAnatomy.MedianFin, up: Bool, _ mesh: inout AquariumMesh) {
        let sign: Float = up ? 1 : -1
        self.fin(up ? .dorsal : .anal, side: 0, columns: 44, rows: 9, sweep: 0.22, ray: { s in
            let t = fin.span.lowerBound + (fin.span.upperBound - fin.span.lowerBound) * s
            let q = t.squareRoot()
            let y = (up ? a.top(q) : a.bottom(q)) * 0.955
            let lean = (fin.lean.upperBound + (fin.lean.lowerBound - fin.lean.upperBound) * s) * .pi / 180
            return (SIMD3(snout - length * t, sign * y * length, 0), SIMD3(-cos(lean), sign * sin(lean), 0), fin.height(s) + 0.012)
        }, facing: SIMD3(0, 0, 1), &mesh)
    }

    private static func tail(_ a: AquariumAnatomy, _ mesh: inout AquariumMesh) {
        let half = a.top(1) * 0.94
        fin(.caudal, side: 0, columns: 36, rows: 12, sweep: 0.05, ray: { s in
            let across = 1 - 2 * s
            let angle = across * a.tailSpread * .pi / 180
            return (SIMD3(snout - length * 0.975, across * half * length, 0),
                    SIMD3(-cos(angle), sin(angle), 0), a.tail(s) + 0.02)
        }, facing: SIMD3(0, 0, 1), &mesh)
    }

    private static func pectoral(_ a: AquariumAnatomy, _ side: Float, _ mesh: inout AquariumMesh) {
        let t = a.pectoral.x, q = t.squareRoot(), spread = a.pectoral.w * .pi / 180
        fin(.pectoral, side: side, columns: 20, rows: 10, sweep: 0.12, ray: { s in
            let y = a.pectoral.y + (0.5 - s) * 0.050
            let up = y > 0 ? y / a.top(q) : y / a.bottom(q)
            let z = a.width(q) * pow(max(1 - up * up, 0).squareRoot(), 1.1) * 0.97
            let angle = (0.42 - s) * spread
            // A paddle: the middle rays are longest.
            let reach = a.pectoral.z * (0.62 + 0.38 * sin(.pi * min(max(s * 0.86 + 0.14, 0), 1)))
            return (SIMD3(snout - length * (t + 0.004 * s), y * length, side * z * length),
                    simd_normalize(SIMD3(-cos(angle), sin(angle) - 0.16, side * 0.42)), reach)
        }, facing: SIMD3(0.35, 0, side), &mesh)
    }

    private static func pelvic(_ a: AquariumAnatomy, _ side: Float, _ mesh: inout AquariumMesh) {
        let t = a.pelvic.x
        fin(.pelvic, side: side, columns: 12, rows: 8, sweep: 0.55, ray: { s in
            let at = t + s * 0.050
            let y = -a.bottom(at.squareRoot()) * 0.955
            let angle = (74 - 34 * s) * Float.pi / 180
            return (SIMD3(snout - length * at, y * length, side * 0.022 * length),
                    simd_normalize(SIMD3(-cos(angle), -sin(angle), side * 0.20)), a.pelvic.y * (1 - 0.52 * s))
        }, facing: SIMD3(0, 0, side), &mesh)
    }
}
