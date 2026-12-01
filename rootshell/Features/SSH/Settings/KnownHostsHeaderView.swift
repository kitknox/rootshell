//
//  KnownHostsHeaderView.swift
//  rootshell
//
//  Animated header for Settings → Known Hosts: a passport page with an entry
//  stamp for each trusted host, shaped by its key type and inked in the hue
//  its sessions are tinted with.
//

import SwiftUI

struct KnownHostsHeaderView: View {
    let hosts: [KnownHost]
    let dnsMode: HostKeyDNSVerification
    /// Bumped by the owner (host trusted, refresh finished) to stamp the page again.
    let replayTrigger: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment
    @State private var stampStart: Date?
    @State private var sealStart: Date?
    @State private var width: CGFloat = 0
    @State private var labelWidth: CGFloat = 0

    /// Newest entries the page can ever show; older ones are under these.
    private static let maxStamps = 12

    /// Same sizing as the SSH keys and saved passwords headers.
    private var artHeight: CGFloat {
        if verticalSizeClass == .compact { return 72 }
        guard width > 0 else { return 92 }
        return min(max(width * 0.22, 84), 116)
    }

    private var stamps: [PassportStamp] {
        hosts.sorted { $0.firstSeen > $1.firstSeen }
            .prefix(Self.maxStamps)
            .reversed()
            .map { PassportStamp(host: $0) }
    }

    private var palette: PassportPalette {
        let surface = sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
        let accent = sheetThemeColors?.accentColor ?? Color.accentColor
        return PassportPalette(
            surface: surface.resolve(in: environment),
            accent: accent.resolve(in: environment),
            isLight: colorScheme == .light
        )
    }

    var body: some View {
        let unit = Double(artHeight) * 0.5
        let palette = palette
        let stamps = stamps
        let seal = dnsMode
        label
            .frame(maxWidth: width > 0 ? max(width * 0.42, 130) : 180, alignment: .trailing)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0 }
            .padding(.vertical, 12)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, minHeight: artHeight, alignment: .trailing)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                        paused: (stampStart == nil && sealStart == nil) || scenePhase != .active)) { timeline in
                    let now = timeline.date
                    let stampAge = stampStart.map { now.timeIntervalSince($0) } ?? .infinity
                    let sealAge = sealStart.map { now.timeIntervalSince($0) } ?? .infinity
                    let labelWidth = Double(labelWidth)
                    Canvas { context, size in
                        PassportRenderer(
                            size: size,
                            stampAreaWidth: max(size.width - labelWidth - 28, size.width * 0.4),
                            unit: unit,
                            stamps: stamps,
                            stampAge: stampAge,
                            seal: seal,
                            sealAge: sealAge,
                            palette: palette
                        ).draw(in: &context)
                    }
                }
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { play() }
            .onChange(of: replayTrigger) { _, _ in play() }
            .onChange(of: dnsMode) { _, mode in
                guard mode != .off, !reduceMotion else { return }
                sealStart = .now
            }
            .onAppear { play() }
            .task(id: stampStart) {
                guard let start = stampStart else { return }
                let length = Double(min(hosts.count, Self.maxStamps)) * PassportRenderer.stampInterval
                    + PassportRenderer.thumpLength
                guard await Self.wait(until: start.addingTimeInterval(length)) else { return }
                stampStart = nil
            }
            .task(id: sealStart) {
                guard let start = sealStart else { return }
                guard await Self.wait(until: start.addingTimeInterval(PassportRenderer.thumpLength)) else { return }
                sealStart = nil
            }
            .accessibilityElement(children: .combine)
    }

    private var label: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Group {
                if hosts.isEmpty {
                    Text("No known hosts", comment: "Known hosts header, empty state title")
                } else {
                    // Inflected so English agrees with no catalog work; translations
                    // carry their own plural variations under this key.
                    Text("^[\(hosts.count) host](inflect: true)", comment: "Known hosts header: number of trusted SSH hosts")
                }
            }
            .font(.headline)
            .foregroundStyle(.primary)
            Group {
                if let newest = hosts.max(by: { $0.firstSeen < $1.firstSeen }) {
                    Text("Latest entry: \(newest.displayName)", comment: "Known hosts header subtitle: the most recently trusted host")
                } else {
                    Text("Trust a host the next time you connect", comment: "Known hosts header, empty state")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
        }
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        // Still scales, but stops before the banner outgrows a header; the host
        // rows below carry the same information at full size.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func play() {
        guard !reduceMotion, stampStart == nil else { return }
        stampStart = .now
        // The DNS seal lands once the first few entries are down.
        if dnsMode != .off { sealStart = .now.addingTimeInterval(0.5) }
    }

    /// False when the task was cancelled.
    private static func wait(until date: Date) async -> Bool {
        do {
            try await Task.sleep(for: .seconds(max(date.timeIntervalSinceNow, 0) + 0.1))
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Stamp

private nonisolated struct PassportStamp: Sendable {
    enum Outline: Sendable { case ring, hexagon, box, octagon }

    let outline: Outline
    let kind: String
    let place: String
    let date: String
    let hue: Double
    /// Offsets in stamp units and degrees, so a host's stamp sits the same way every time.
    let jitter: CGPoint
    let rotation: Double
    let wear: Double

    init(host: KnownHost) {
        let style = Self.style(for: host.keyType)
        outline = style.outline
        kind = style.kind
        place = Self.place(for: host.hostname)
        date = host.firstSeen.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)).uppercased()
        hue = HostTint.hue(for: host.fingerprint)

        // Placement comes from the fingerprint bytes HostTint doesn't use for hue.
        let bytes = Array(host.fingerprint.utf8)
        func byte(_ i: Int) -> Double {
            guard !bytes.isEmpty else { return 0.5 }
            return Double(bytes[(i * 7 + 3) % bytes.count] ^ bytes[(i * 13 + 5) % bytes.count]) / 255
        }
        jitter = CGPoint(x: (byte(1) - 0.5) * 0.22, y: (byte(2) - 0.5) * 0.22)
        rotation = (byte(3) - 0.5) * 28
        wear = byte(4)
    }

    static func ink(hue: Double, isLight: Bool) -> Color {
        Color(hue: hue, saturation: isLight ? 0.7 : 0.5, brightness: isLight ? 0.55 : 0.92)
    }

    /// Outline by algorithm family; the label is the same short name the row badge shows.
    private static func style(for keyType: String) -> (outline: Outline, kind: String) {
        guard let type = SSHKey.KeyType(hostKeyType: keyType) else {
            return (.octagon, SSHKey.KeyType.label(forUnknownHostKeyType: keyType))
        }
        switch type {
        case .ed25519: return (.ring, type.shortName)
        case .rsa: return (.box, type.shortName)
        case .ecdsaP256, .ecdsaP384, .ecdsaP521: return (.hexagon, type.shortName)
        default: return (.octagon, type.shortName)
        }
    }

    /// The first DNS label, or the whole address for an IP literal.
    private static func place(for hostname: String) -> String {
        let isAddress = hostname.contains(":") || hostname.allSatisfy { $0.isNumber || $0 == "." }
        let label = isAddress ? hostname : (hostname.split(separator: ".").first.map(String.init) ?? hostname)
        return label.uppercased()
    }
}

// MARK: - Palette

private nonisolated struct PassportPalette: Sendable {
    let paper: Color
    let guilloche: Color
    let spine: Color
    let placeholder: Color
    let sealInk: Color
    let sealText: Color
    let isLight: Bool

    init(surface: Color.Resolved, accent: Color.Resolved, isLight: Bool) {
        self.isLight = isLight
        let surface = surface.opaque
        let paper: Color.Resolved
        if isLight {
            paper = surface.mixed(with: Color.Resolved(red: 0.98, green: 0.94, blue: 0.84), 0.55).mixed(with: accent, 0.04)
            spine = Color(paper.mixed(with: .black, 0.08))
            sealInk = Color(accent.opaque.mixed(with: .black, 0.15))
        } else {
            paper = surface.mixed(with: Color.Resolved(red: 0.36, green: 0.31, blue: 0.24), 0.32).mixed(with: accent, 0.05)
            spine = Color(paper.mixed(with: .black, 0.3))
            sealInk = Color(accent.opaque.mixed(with: .white, 0.1))
        }
        self.paper = Color(paper)
        guilloche = Color(paper.mixed(with: accent, isLight ? 0.2 : 0.22))
        placeholder = Color(paper.mixed(with: isLight ? .black : .white, 0.22))
        sealText = Color(paper)
    }
}

nonisolated private extension Color.Resolved {
    static let black = Color.Resolved(red: 0, green: 0, blue: 0)
    static let white = Color.Resolved(red: 1, green: 1, blue: 1)

    var opaque: Color.Resolved { Color.Resolved(red: red, green: green, blue: blue) }

    func mixed(with other: Color.Resolved, _ amount: Float) -> Color.Resolved {
        Color.Resolved(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount
        )
    }
}

// MARK: - Renderer

/// Pure function of the stamp and seal ages; nothing is kept between frames.
private nonisolated struct PassportRenderer {
    static let stampInterval = 0.16
    static let thumpLength = 0.3

    let size: CGSize
    let stampAreaWidth: Double
    /// Stamp width in points.
    let unit: Double
    let stamps: [PassportStamp]
    let stampAge: Double
    let seal: HostKeyDNSVerification
    let sealAge: Double
    let palette: PassportPalette

    private var w: Double { size.width }
    private var h: Double { size.height }
    private var left: Double { 10 }

    func draw(in context: inout GraphicsContext) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.paper))
        drawGuilloche(in: &context)
        context.fill(Path(CGRect(x: 0, y: 0, width: 4, height: h)), with: .color(palette.spine))

        let slots = slots()
        let shown = stamps.suffix(slots.count)
        if shown.isEmpty, let first = slots.first {
            drawPlaceholder(at: first, in: &context)
        }
        for (index, stamp) in shown.enumerated() {
            let age = stampAge - Double(index) * Self.stampInterval
            guard age > 0 else { continue }
            let slot = slots[index]
            let center = CGPoint(x: slot.x + stamp.jitter.x * unit, y: slot.y + stamp.jitter.y * unit)
            var stampContext = context
            thump(&stampContext, at: center, rotation: stamp.rotation, age: age)
            drawStamp(stamp, in: &stampContext)
        }
        drawSeal(in: &context)
    }

    /// The DNS seal's column beside the label, kept clear in every mode so a
    /// mode change never moves an entry.
    private var sealColumn: Double { unit * 0.85 }

    /// Two staggered rows across the stamp area; the newest entry lands nearest the label.
    private func slots() -> [CGPoint] {
        let pitch = unit * 0.92
        let rows: [Double] = h >= unit * 1.6 ? [h * 0.33, h * 0.68] : [h * 0.5]
        let right = stampAreaWidth - sealColumn - unit * 0.4
        var result: [CGPoint] = []
        var column = 0
        while true {
            let base = left + unit * 0.55 + Double(column) * pitch
            guard base <= right else { break }
            for (row, y) in rows.enumerated() {
                let x = base + (row == 1 ? pitch * 0.5 : 0)
                if x <= right { result.append(CGPoint(x: x, y: y)) }
            }
            column += 1
        }
        return result
    }

    /// Stamps come down oversized and settle, so each one reads as pressed in.
    private func thump(_ context: inout GraphicsContext, at center: CGPoint, rotation: Double, age: Double) {
        let p = min(age / Self.thumpLength, 1)
        let scale = 1 + 0.55 * (1 - p) * (1 - p)
        context.opacity = min(1, p * 2.5) * 0.9
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: .degrees(rotation))
        context.scaleBy(x: scale, y: scale)
    }

    private func drawGuilloche(in context: inout GraphicsContext) {
        let amplitude = unit * 0.09
        let wavelength = unit * 0.7
        for line in 0..<6 {
            let baseY = h * (0.1 + 0.16 * Double(line))
            for phase in [0.0, Double.pi] {
                var path = Path()
                var x = 0.0
                path.move(to: CGPoint(x: 0, y: baseY + sin(phase) * amplitude))
                while x < w {
                    x += 3
                    path.addLine(to: CGPoint(x: x, y: baseY + sin(x / wavelength * 2 * .pi + phase + Double(line)) * amplitude))
                }
                context.stroke(path, with: .color(palette.guilloche), lineWidth: 0.6)
            }
        }
    }

    private func drawPlaceholder(at center: CGPoint, in context: inout GraphicsContext) {
        let r = unit * 0.42
        let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        context.stroke(circle, with: .color(palette.placeholder), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
    }

    private func drawStamp(_ stamp: PassportStamp, in context: inout GraphicsContext) {
        let ink = PassportStamp.ink(hue: stamp.hue, isLight: palette.isLight)
        let r = unit * 0.46
        // Long dashes with hairline gaps read as a worn rubber edge.
        let worn = StrokeStyle(lineWidth: unit * 0.045,
                               dash: [unit * (0.9 + stamp.wear * 0.6), unit * 0.035],
                               dashPhase: unit * stamp.wear)
        let outer: Path
        let inner: Path
        let textWidth: Double
        switch stamp.outline {
        case .ring:
            outer = Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
            inner = Path(ellipseIn: CGRect(x: -r * 0.8, y: -r * 0.8, width: r * 1.6, height: r * 1.6))
            textWidth = r * 1.45
        case .hexagon:
            outer = polygon(sides: 6, radius: r, rotation: -.pi / 2)
            inner = polygon(sides: 6, radius: r * 0.8, rotation: -.pi / 2)
            textWidth = r * 1.35
        case .octagon:
            outer = polygon(sides: 8, radius: r, rotation: .pi / 8)
            inner = polygon(sides: 8, radius: r * 0.8, rotation: .pi / 8)
            textWidth = r * 1.4
        case .box:
            let box = CGRect(x: -r * 1.12, y: -r * 0.78, width: r * 2.24, height: r * 1.56)
            outer = Path(roundedRect: box, cornerRadius: r * 0.14)
            inner = Path(roundedRect: box.insetBy(dx: r * 0.14, dy: r * 0.14), cornerRadius: r * 0.08)
            textWidth = r * 1.85
        }
        context.stroke(outer, with: .color(ink), style: worn)
        context.stroke(inner, with: .color(ink), lineWidth: unit * 0.02)

        let lineGap = stamp.outline == .box ? r * 0.36 : r * 0.38
        drawText(stamp.kind, size: unit * 0.12, weight: .bold, y: -lineGap, maxWidth: textWidth * 0.8, ink: ink, in: &context)
        drawText(stamp.place, size: unit * 0.15, weight: .heavy, y: 0, maxWidth: textWidth, ink: ink, in: &context)
        drawText(stamp.date, size: unit * 0.1, weight: .semibold, y: lineGap, maxWidth: textWidth * 0.8, ink: ink, in: &context)
    }

    /// Off: nothing. Show in Prompt: an SSHFP check stamp. Trust: a DNSSEC seal.
    private func drawSeal(in context: inout GraphicsContext) {
        guard seal != .off, sealAge > 0 else { return }
        let center = CGPoint(x: stampAreaWidth - sealColumn * 0.5, y: h * 0.5)
        var sealContext = context
        thump(&sealContext, at: center, rotation: -9, age: sealAge)
        let r = unit * 0.36
        switch seal {
        case .off:
            return
        case .ask:
            let box = CGRect(x: -r * 1.1, y: -r * 0.5, width: r * 2.2, height: r * 1.0)
            sealContext.stroke(Path(roundedRect: box, cornerRadius: r * 0.2), with: .color(palette.sealInk),
                               style: StrokeStyle(lineWidth: unit * 0.035, dash: [unit * 0.09, unit * 0.05]))
            drawText("SSHFP", size: unit * 0.15, weight: .heavy, y: 0, maxWidth: r * 1.9, ink: palette.sealInk, in: &sealContext)
        case .trust:
            // Scalloped rim, like a pressed wax seal.
            var rosette = Path()
            let points = 32
            for i in 0..<points {
                let angle = Double(i) / Double(points) * 2 * .pi
                let radius = i.isMultiple(of: 2) ? r : r * 0.88
                let point = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
                if i == 0 { rosette.move(to: point) } else { rosette.addLine(to: point) }
            }
            rosette.closeSubpath()
            sealContext.fill(rosette, with: .color(palette.sealInk))
            var check = Path()
            check.move(to: CGPoint(x: -r * 0.32, y: -r * 0.2))
            check.addLine(to: CGPoint(x: -r * 0.08, y: r * 0.02))
            check.addLine(to: CGPoint(x: r * 0.34, y: -r * 0.42))
            sealContext.stroke(check, with: .color(palette.sealText),
                               style: StrokeStyle(lineWidth: unit * 0.04, lineCap: .round, lineJoin: .round))
            drawText("DNSSEC", size: unit * 0.1, weight: .heavy, y: r * 0.4, maxWidth: r * 1.5, ink: palette.sealText, in: &sealContext)
        }
    }

    private func polygon(sides: Int, radius: Double, rotation: Double) -> Path {
        var path = Path()
        for i in 0..<sides {
            let angle = rotation + Double(i) / Double(sides) * 2 * .pi
            let point = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    /// Centered on (0, y), shrunk to fit long hostnames and addresses.
    private func drawText(_ string: String, size: Double, weight: Font.Weight, y: Double,
                          maxWidth: Double, ink: Color, in context: inout GraphicsContext) {
        let text = Text(verbatim: string)
            .font(.system(size: size, weight: weight, design: .rounded))
            .foregroundStyle(ink)
        let resolved = context.resolve(text)
        let measured = resolved.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
        guard measured.width > maxWidth, measured.width > 0 else {
            context.draw(resolved, at: CGPoint(x: 0, y: y))
            return
        }
        var fitted = context
        let scale = maxWidth / measured.width
        fitted.translateBy(x: 0, y: y)
        fitted.scaleBy(x: scale, y: scale)
        fitted.draw(resolved, at: .zero)
    }
}
