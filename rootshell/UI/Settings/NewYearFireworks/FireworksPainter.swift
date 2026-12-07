//
//  FireworksPainter.swift
//  rootshell
//
//  Draws one instant of the show behind the logo: the sky lit around each
//  burst, smoke drifting off, rockets climbing, then the stars and their
//  tails. The logo is cut out of all of it, so everything sits behind it,
//  and the light reaches its bezel (FireworksPainter+Logo.swift).
//

import SwiftUI

nonisolated struct FireworksPainter {
    /// A light surface behind the logo.
    let onLight: Bool

    /// One shell at the moment being drawn.
    struct Burst {
        let shell: FireworkShell
        /// Seconds since it burst; negative while the rocket is still climbing.
        let age: Double
        let stars: [FireworkShell.Star]
        /// How much light it is throwing, about 0 to 1.
        let light: Double
        /// The middle of its light, sinking and drifting with the stars.
        let center: CGPoint
    }

    func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let unit = size.width / FireworksStage.side
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: unit, y: unit)

        let bursts = FireworksShow.shells(at: time)
            .sorted { $0.burstTime < $1.burstTime }
            .map { snapshot($0, time: time) }
        guard !bursts.isEmpty else { return }

        var sky = context
        sky.blendMode = onLight ? .normal : .plusLighter
        // Lit air and smoke only read against a dark sheet; on a light one they look like stains.
        if !onLight {
            drawSkyGlow(sky, bursts)
            drawSmoke(sky, bursts)
        }
        for burst in bursts {
            drawRocket(sky, burst, time: time)
            if burst.age >= 0 {
                drawStars(sky, burst, time: time)
                drawFlash(sky, burst)
            }
        }

        // Everything so far is behind the logo.
        var cut = context
        cut.blendMode = .destinationOut
        cut.fill(FireworksStage.icon, with: .color(.black))

        drawLogoLight(context, bursts)
    }

    private func snapshot(_ shell: FireworkShell, time: Double) -> Burst {
        let age = time - shell.burstTime
        guard age >= 0 else {
            return Burst(shell: shell, age: age, stars: [], light: 0, center: shell.burst)
        }
        let stars = shell.stars()
        // A few stars stand in for the whole shell.
        var sum = 0.0, count = 0.0
        for index in stride(from: 0, to: stars.count, by: 3) {
            sum += Self.envelope(stars[index], age, recipe: shell.kind.recipe)
            count += 1
        }
        let burning = count > 0 ? sum / count : 0
        let flash = exp(-age / 0.09)
        let drop = shell.motion.offset(.zero, age)
        return Burst(shell: shell, age: age, stars: stars, light: min(1.2, flash + 0.5 * burning),
                     center: CGPoint(x: shell.burst.x + drop.dx, y: shell.burst.y + drop.dy * 0.6))
    }

    // MARK: - Sky

    /// The air around a burst lit up: a quick bloom at the break, then a glow while the stars burn.
    private func drawSkyGlow(_ context: GraphicsContext, _ bursts: [Burst]) {
        for burst in bursts where burst.light > 0.01 {
            let radius = burst.shell.radius * 1.8
            let color = burst.shell.primary.lit.mix(.white, 0.3)
            let strength = burst.light * 0.32
            context.fill(Path(ellipseIn: CGRect(x: burst.center.x - radius, y: burst.center.y - radius, width: radius * 2, height: radius * 2)),
                         with: .radialGradient(Self.falloff(color, strength), center: burst.center, startRadius: 0, endRadius: radius))
        }
    }

    /// Smoke left hanging where each shell broke, drifting off on the breeze and lit by
    /// every burst near it. It thins out by the time the shell's last spark is gone.
    private func drawSmoke(_ context: GraphicsContext, _ bursts: [Burst]) {
        for burst in bursts where burst.age > 0 {
            let shell = burst.shell
            let age = burst.age
            let remaining = shell.end - shell.burstTime - age
            let density = 0.06 * Self.smooth(age / 0.6) * Self.smooth(remaining / 1.6)
            guard density > 0.002 else { continue }
            for puff in 0..<3 {
                let spread = shell.radius * (0.22 + 0.5 * (1 - exp(-age / 1.3)))
                let center = CGPoint(x: shell.burst.x + (shell.noise(500 + puff) - 0.5) * shell.radius * 0.8 + FireworksStage.wind * age * 1.5,
                                     y: shell.burst.y + (shell.noise(510 + puff) - 0.5) * shell.radius * 0.6 - 2.2 * age + 6)
                let radius = spread * (0.75 + 0.5 * shell.noise(520 + puff))
                // Light from every burst, falling off with distance.
                var lit = PreviewRGB.black
                var amount = 0.0
                for other in bursts where other.light > 0.01 {
                    let distance = hypot(other.center.x - center.x, other.center.y - center.y)
                    let reach = other.shell.radius * 1.8
                    let share = other.light / (1 + (distance / reach) * (distance / reach) * 3)
                    lit = lit.mix(other.shell.primary.lit, share / max(0.001, amount + share))
                    amount += share
                }
                amount = min(1, amount)
                let haze = PreviewRGB(0.62, 0.64, 0.7)
                let color = haze.mix(lit, min(1, amount * 1.3))
                let alpha = density * (0.55 + 2.6 * amount) * (0.8 + 0.4 * shell.noise(530 + puff))
                context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                             with: .radialGradient(Self.falloff(color, alpha), center: center, startRadius: 0, endRadius: radius))
            }
        }
    }

    // MARK: - Rockets

    /// The climb: a hot head, a short tail, and sparks falling away behind it.
    private func drawRocket(_ context: GraphicsContext, _ burst: Burst, time: Double) {
        let shell = burst.shell
        let climbed = time - shell.launch
        // Sparks shed late in the climb are still falling after the break.
        guard climbed < shell.rise + 0.6 else { return }
        func at(_ t: Double) -> CGPoint {
            let u = min(1, max(0, t / shell.rise))
            // Slowing all the way to the top, with a slight weave.
            let climb = 2 * u - u * u
            let weave = sin(u * 9 + shell.noise(600) * 6) * 1.2 * (1 - u)
            return CGPoint(x: shell.origin.x + (shell.burst.x - shell.origin.x) * u + weave,
                           y: shell.origin.y + (shell.burst.y - shell.origin.y) * climb)
        }
        /// Comes out from behind the title instead of popping into being.
        func shown(_ point: CGPoint) -> Double { Self.smooth((shell.origin.y - point.y) / 40) }

        let gold = FireworkColor.gold.rgb(onLight: onLight)
        let ember = FireworkColor.amber.rgb(onLight: onLight)
        var sparks = Path(), hot = Path()
        let shed = 16
        for index in 0..<shed {
            let born = shell.rise * (Double(index) + shell.noise(610 + index)) / Double(shed)
            let age = climbed - born
            guard age > 0, age < 0.55 else { continue }
            let from = at(born)
            let fade = pow(1 - age / 0.55, 1.5) * shown(from)
            guard fade > 0.05, FireworksShow.noise(shell.seed &+ index, Int(time * 30)) > 0.3 else { continue }
            let point = CGPoint(x: from.x + (shell.noise(630 + index) - 0.5) * 14 * age + FireworksStage.wind * age,
                                y: from.y + 6 * age + 28 * age * age)
            let r = 0.35 + 0.35 * fade
            let disc = CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)
            if fade > 0.5 { hot.addEllipse(in: disc) } else { sparks.addEllipse(in: disc) }
        }
        context.fill(sparks, with: .color(ember.color(0.7)))
        context.fill(hot, with: .color(gold.mix(.white, onLight ? 0 : 0.4).color(0.9)))

        guard climbed < shell.rise else { return }
        let head = at(climbed)
        let alpha = shown(head)
        guard alpha > 0.01 else { return }
        var tail = Path()
        tail.move(to: head)
        for step in 1...5 {
            tail.addLine(to: at(max(0, climbed - 0.035 * Double(step))))
        }
        let start = at(max(0, climbed - 0.18))
        context.stroke(tail, with: .linearGradient(Gradient(colors: [gold.mix(.white, onLight ? 0 : 0.5).color(alpha * 0.9), ember.color(0)]),
                                                   startPoint: head, endPoint: start),
                       style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
        let r = 3.2
        context.fill(Path(ellipseIn: CGRect(x: head.x - r, y: head.y - r, width: r * 2, height: r * 2)),
                     with: .radialGradient(Self.falloff(gold, alpha * (onLight ? 0.35 : 0.5)), center: head, startRadius: 0, endRadius: r))
        let core = 0.75
        context.fill(Path(ellipseIn: CGRect(x: head.x - core, y: head.y - core, width: core * 2, height: core * 2)),
                     with: .color((onLight ? gold : .white).color(alpha)))
    }

    // MARK: - Stars

    /// The pop at the break: a white-hot flash and a ring of light thrown out with the stars.
    private func drawFlash(_ context: GraphicsContext, _ burst: Burst) {
        let age = burst.age
        guard age < 0.3 else { return }
        let point = burst.shell.burst
        let tint = burst.shell.primary.rgb(onLight: onLight)
        let fade = 1 - Self.smooth(age / 0.28)
        let reach = 6 + burst.shell.radius * 0.55 * Self.smooth(age / 0.12)
        context.fill(Path(ellipseIn: CGRect(x: point.x - reach, y: point.y - reach, width: reach * 2, height: reach * 2)),
                     with: .radialGradient(Self.falloff(tint.mix(.white, onLight ? 0.1 : 0.6), fade * (onLight ? 0.3 : 0.55)),
                                           center: point, startRadius: 0, endRadius: reach))
        let core = 1 + 2.2 * Self.smooth(age / 0.04)
        context.fill(Path(ellipseIn: CGRect(x: point.x - core, y: point.y - core, width: core * 2, height: core * 2)),
                     with: .radialGradient(Gradient(colors: [(onLight ? tint : .white).color(fade), tint.color(0)]),
                                           center: point, startRadius: 0, endRadius: core))
    }

    /// Brightness levels marks are sorted into, so each level draws as one path.
    private static let levels = 8

    private enum Mark: Int {
        case tail, thinTail, glow, aura, halo, core, fleck
    }

    /// What one star contributes is sorted by color, mark and brightness, then drawn in a few fills.
    private struct Batch {
        var paths: [Key: Path] = [:]

        struct Key: Hashable {
            let tone: Int
            let mark: Int
            let level: Int
        }

        mutating func add(_ tone: Int, _ mark: Mark, _ brightness: Double, _ build: (inout Path) -> Void) {
            let level = min(FireworksPainter.levels - 1, Int(brightness * Double(FireworksPainter.levels)))
            guard level > 0 || brightness > 0.04 else { return }
            build(&paths[Key(tone: tone, mark: mark.rawValue, level: level), default: Path()])
        }
    }

    /// Tones beyond the star colors.
    private static let fleckTone = 100
    private static let strobeTone = 101

    private func drawStars(_ context: GraphicsContext, _ burst: Burst, time: Double) {
        let shell = burst.shell
        let recipe = shell.kind.recipe
        let motion = shell.motion
        let age = burst.age
        var batch = Batch()

        func position(_ star: FireworkShell.Star, _ s: Double) -> CGPoint {
            let offset = motion.offset(star.velocity, s - star.birth)
            // Shed sparks fall away from the path the star took.
            let lag = age - s
            return CGPoint(x: star.start.x + offset.dx, y: star.start.y + offset.dy + 0.5 * recipe.droop * lag * lag)
        }
        func tone(_ star: FireworkShell.Star, _ s: Double) -> Int {
            let color = star.usesSecondary || s >= star.change ? shell.secondary : shell.primary
            return color.rawValue
        }

        for star in burst.stars {
            let nearness = 0.82 + 0.18 * (star.depth + 1) / 2
            // Tail: sampled back along the path, each piece as bright as the star was when it shed it.
            let newest = min(age, star.death)
            let oldest = max(star.birth, age - recipe.trail)
            if newest > oldest {
                let samples = max(1, Int((Double(recipe.trailSamples) * (newest - oldest) / recipe.trail).rounded(.up)))
                var previous = position(star, newest)
                for step in 1...samples {
                    let s = newest - (newest - oldest) * Double(step) / Double(samples)
                    let point = position(star, s)
                    let middle = (s + newest - (newest - oldest) * Double(step - 1) / Double(samples)) / 2
                    let behind = (age - middle) / recipe.trail
                    let brightness = min(1, Self.envelope(star, middle, recipe: recipe) * pow(max(0, 1 - behind), recipe.sparkTrail ? 0.9 : 1.5) * nearness * recipe.trailGain)
                    let color = recipe.sparkTrail
                        ? (behind > 0.4 ? FireworkColor.amber.rawValue : FireworkColor.gold.rawValue)
                        : tone(star, middle)
                    let segment = (previous, point)
                    batch.add(color, behind < 0.45 ? .tail : .thinTail, brightness) { path in
                        path.move(to: segment.0)
                        path.addLine(to: segment.1)
                    }
                    previous = point
                }
            }

            // Glitter: sparks along the tail that catch for a frame or two.
            if recipe.glitter {
                for fleck in 0..<3 {
                    let back = 0.12 + 0.88 * FireworksShow.noise(star.seed, 700 + fleck)
                    let s = age - back * recipe.trail
                    guard s > star.birth, s < star.death,
                          FireworksShow.noise(star.seed &* 13 &+ fleck, Int(time * 22)) > 0.66 else { continue }
                    let brightness = Self.envelope(star, s, recipe: recipe) * pow(1 - back, 0.7)
                    let point = position(star, s)
                    batch.add(Self.fleckTone, .fleck, brightness) { path in
                        path.addEllipse(in: CGRect(x: point.x - 0.55, y: point.y - 0.55, width: 1.1, height: 1.1))
                    }
                }
            }

            // Head.
            guard age >= star.birth, age <= star.death else { continue }
            let point = position(star, age)
            var brightness = Self.envelope(star, age, recipe: recipe) * nearness
            var color = tone(star, age)
            // A star shrinks as it burns down.
            var size = recipe.head * (0.9 + 0.2 * (star.depth + 1) / 2) * (0.55 + 0.45 * brightness)
            if let from = recipe.strobeFrom, age - star.birth > from * (star.death - star.birth) {
                // Strobing: dark, then a hard white flash.
                let phase = (time * 11 + FireworksShow.noise(star.seed, 800)).truncatingRemainder(dividingBy: 1)
                guard phase < 0.3 else { continue }
                brightness = (1 - Self.smooth((age - star.death + 0.3) / 0.3)) * nearness
                color = Self.strobeTone
                size *= 0.9
            }
            // Nested discs stand in for a soft falloff; one gradient per star would cost far more.
            batch.add(color, .glow, brightness) { $0.addEllipse(in: Self.disc(point, 3.8 * size)) }
            batch.add(color, .aura, brightness) { $0.addEllipse(in: Self.disc(point, 2.3 * size)) }
            batch.add(color, .halo, brightness) { $0.addEllipse(in: Self.disc(point, 1.4 * size)) }
            batch.add(color, .core, brightness) { $0.addEllipse(in: Self.disc(point, (onLight ? 0.85 : 0.72) * size)) }
        }

        let hot = exp(-age / 0.18)
        // Stars bunched at the break would pile their glow into a solid disc; the flash covers that moment.
        let bloom = 0.15 + 0.85 * Self.smooth((age - 0.04) / 0.3)
        // A fixed order, so overlapping marks layer the same way every frame on a light sheet.
        let ordered = batch.paths.sorted { ($0.key.mark, $0.key.level, $0.key.tone) < ($1.key.mark, $1.key.level, $1.key.tone) }
        for (key, path) in ordered {
            let level = (Double(key.level) + 0.5) / Double(Self.levels)
            let base = color(tone: key.tone)
            switch Mark(rawValue: key.mark)! {
            case .tail:
                context.stroke(path, with: .color(base.mix(.white, onLight ? 0 : 0.25).color(level * (onLight ? 1 : 0.85))),
                               style: StrokeStyle(lineWidth: recipe.trailWidth, lineCap: .round))
            case .thinTail:
                context.stroke(path, with: .color(base.color(level * (onLight ? 0.85 : 0.7))), style: StrokeStyle(lineWidth: max(0.5, recipe.trailWidth * 0.62), lineCap: .butt))
            case .glow:
                context.fill(path, with: .color(base.color(level * bloom * (onLight ? 0.035 : 0.055))))
            case .aura:
                context.fill(path, with: .color(base.color(level * bloom * (onLight ? 0.07 : 0.1))))
            case .halo:
                context.fill(path, with: .color(base.mix(.white, onLight ? 0 : 0.15).color(level * bloom * (onLight ? 0.3 : 0.26))))
            case .core:
                // White-hot just after the break, burning down to its color.
                let whiten = onLight ? 0.1 * hot : 0.45 + 0.4 * hot
                context.fill(path, with: .color(base.mix(onLight ? base : .white, whiten).color(level)))
            case .fleck:
                context.fill(path, with: .color(base.color(level)))
            }
        }
    }

    private func color(tone: Int) -> PreviewRGB {
        switch tone {
        case Self.fleckTone: onLight ? PreviewRGB(0.85, 0.6, 0.1) : PreviewRGB(1, 0.95, 0.8)
        case Self.strobeTone: onLight ? PreviewRGB(0.4, 0.46, 0.58) : PreviewRGB(0.96, 0.98, 1)
        default: FireworkColor(rawValue: tone)?.rgb(onLight: onLight) ?? .white
        }
    }

    /// How brightly a star burns `age` seconds after the burst: a quick catch,
    /// a slow fade, and a sputter before it goes out.
    static func envelope(_ star: FireworkShell.Star, _ age: Double, recipe: FireworkRecipe) -> Double {
        let local = age - star.birth
        let span = star.death - star.birth
        guard local >= 0, local <= span else { return 0 }
        if let from = recipe.strobeFrom, local > from * span { return 0 }
        var value = smooth(local / 0.05) * (1 - 0.3 * local / span) * smooth((span - local) / (0.22 * span))
        if local > 0.7 * span {
            value *= 0.55 + 0.45 * FireworksShow.noise(star.seed, Int(age * 26))
        }
        return value
    }

    // MARK: - Helpers

    /// A soft radial light: bright middle, long gentle tail.
    static func falloff(_ color: PreviewRGB, _ strength: Double) -> Gradient {
        Gradient(stops: [
            Gradient.Stop(color: color.color(strength), location: 0),
            Gradient.Stop(color: color.color(strength * 0.6), location: 0.18),
            Gradient.Stop(color: color.color(strength * 0.27), location: 0.42),
            Gradient.Stop(color: color.color(strength * 0.08), location: 0.7),
            Gradient.Stop(color: color.color(0), location: 1),
        ])
    }

    static func disc(_ point: CGPoint, _ radius: Double) -> CGRect {
        CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
    }

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}
