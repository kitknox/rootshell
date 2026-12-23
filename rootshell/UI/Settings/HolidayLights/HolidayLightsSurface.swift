//
//  HolidayLightsSurface.swift
//  rootshell
//
//  Puts the relit strand on screen. The view decides what to bake and when to
//  run; HolidayLightsPlayer draws the frames on the shared effect thread.
//

import Metal
import QuartzCore
import RootshellEffects
import SwiftUI
import Synchronization
import UIKit
import os

private nonisolated let logger = Logger(subsystem: "com.rootshell", category: "HolidayLights")

struct HolidayLightsSurface: UIViewRepresentable {
    /// The logo's artwork in the asset catalog.
    let logo: String
    let row: Color
    let onLight: Bool
    let playback: HolidayLightsPlayer.Playback

    func makeUIView(context: Context) -> HolidayLightsSurfaceView { HolidayLightsSurfaceView() }

    func updateUIView(_ view: HolidayLightsSurfaceView, context: Context) {
        let row = row.resolve(in: context.environment)
        view.update(logo: logo, row: SIMD3(row.linearRed, row.linearGreen, row.linearBlue), onLight: onLight, playback: playback)
    }

    static func dismantleUIView(_ view: HolidayLightsSurfaceView, coordinator: ()) { view.tearDown() }
}

final class HolidayLightsSurfaceView: UIView {
    private struct Recipe: Equatable {
        var logo: String
        var look: HolidayLightsLook
    }

    private let player: HolidayLightsPlayer
    private let metalLayer: CAMetalLayer
    private var wanted = Recipe(logo: "", look: HolidayLightsLook(pixels: 0, row: .zero, onLight: false))
    private var baked: Recipe?
    private var baking: Task<Void, Never>?

    init() {
        let layer = CAMetalLayer()
        metalLayer = layer
        player = HolidayLightsPlayer(layer: layer)
        super.init(frame: .zero)
        layer.pixelFormat = HolidayLightsGPU.drawableFormat
        layer.colorspace = HolidayLightsGPU.colorSpace
        layer.framebufferOnly = true
        layer.isOpaque = false
        self.layer.addSublayer(layer)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        player.readHeadroom = { [weak self] in self?.reportHeadroom() }
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: HolidayLightsSurfaceView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(logo: String, row: SIMD3<Float>, onLight: Bool, playback: HolidayLightsPlayer.Playback) {
        wanted.logo = logo
        wanted.look.row = row
        wanted.look.onLight = onLight
        if metalLayer.wantsExtendedDynamicRangeContent != playback.extendedRange {
            metalLayer.wantsExtendedDynamicRangeContent = playback.extendedRange
        }
        player.post { $0.playback = playback }
        bakeIfNeeded()
    }

    func tearDown() {
        baking?.cancel()
        player.stop()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        CATransaction.commit()
        wanted.look.pixels = Int((bounds.width * traitCollection.displayScale).rounded())
        bakeIfNeeded()
    }

    /// The last picture keeps playing until its replacement is ready.
    private func bakeIfNeeded() {
        guard wanted != baked, wanted.look.pixels > 0, let logo = UIImage(named: wanted.logo)?.cgImage else { return }
        let recipe = wanted
        baked = recipe
        baking?.cancel()
        baking = Task { [player] in
            guard let picture = await HolidayLightsPicture.baked(logo: logo, look: recipe.look), !Task.isCancelled else { return }
            player.post { $0.picture = picture }
        }
    }

    private func reportHeadroom() {
        #if !os(visionOS)
        guard let screen = window?.windowScene?.screen else { return }
        let headroom = Float(screen.currentEDRHeadroom)
        player.post { $0.headroom = headroom }
        #endif
    }
}

private extension HolidayLightsPicture {
    /// Compiles and bakes away from the main thread.
    nonisolated static func baked(logo: CGImage, look: HolidayLightsLook) async -> HolidayLightsPicture? {
        await Task.detached(priority: .userInitiated) {
            guard let gpu = HolidayLightsGPU.shared else { return nil }
            let (done, finish) = AsyncStream.makeStream(of: Bool.self)
            guard let picture = HolidayLightsPicture(gpu: gpu, string: .strand, logo: logo, look: look, finished: { ok in
                finish.yield(ok)
                finish.finish()
            }) else { return nil }
            for await ok in done where ok { return picture }
            logger.error("Holiday lights failed to bake")
            return nil
        }.value
    }
}

private extension HolidayLightString {
    nonisolated static let strand = make()
}

private extension HolidayLightsGPU {
    nonisolated static let shared: HolidayLightsGPU? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        do {
            return try HolidayLightsGPU(device: device, library: library)
        } catch {
            logger.error("Holiday lights unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()
}

/// Draws on EffectRenderThread, so a busy main thread never stalls the show.
/// Everything but `state` is confined to that thread.
nonisolated final class HolidayLightsPlayer: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    struct Playback: Equatable, Sendable {
        var running = false
        /// A full, unchanging strand for Reduce Motion and Dim Flashing Lights.
        var steady = false
        var framesPerSecond: Float = 30
        var extendedRange = true
    }

    struct State {
        var playback = Playback()
        var picture: HolidayLightsPicture?
        /// Peak white over SDR white the display can show right now.
        var headroom: Float = 1
    }

    /// Set before any frame is drawn. Called on the main actor about once a second.
    @MainActor var readHeadroom: (() -> Void)?

    private static let fadeIn = 0.3
    /// Lamps brighter than this glare on a dark sheet.
    private static let peak: Float = 2.4

    private let layer: CAMetalLayer
    private let thread = EffectRenderThread.shared
    private let state = Mutex(State())
    private let inFlight = DispatchSemaphore(value: 3)
    private var current = State()
    private var link: CAMetalDisplayLink?
    private var filaments = HolidayFilaments(count: HolidayLightString.strand.lamps.count)
    private var opened: CFTimeInterval?
    private var last: CFTimeInterval?
    private var lastHeadroomRead: CFTimeInterval = 0
    private var headroom: Float = 1
    private var drawn: Frame?

    /// What decides a frame's pixels. A program that is holding still draws nothing.
    private struct Frame: Equatable {
        var light: [SIMD3<Float>]
        var headroom: Float
        var presence: Float
        var picture: ObjectIdentifier
    }

    @MainActor init(layer: CAMetalLayer) {
        self.layer = layer
        super.init()
    }

    /// Applies a main-thread change and has the render thread pick it up.
    func post(_ change: (inout State) -> Void) {
        state.withLock { change(&$0) }
        thread.perform { [self] in sync() }
    }

    func stop() {
        thread.perform { [self] in
            link?.invalidate()
            link = nil
            current = State()
        }
        state.withLock { $0 = State() }
    }

    private func sync() {
        let next = state.withLock { $0 }
        if let picture = next.picture, picture !== current.picture {
            // The drawable is always the picture's size; the layer scales it while a new one bakes.
            let side = picture.look.pixels
            layer.device = picture.device
            layer.drawableSize = CGSize(width: side, height: side)
        }
        current = next
        guard current.picture != nil else { return }
        if link == nil {
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.delegate = self
            link.add(to: thread.runLoop, forMode: .default)
            self.link = link
        }
        let fps = current.playback.framesPerSecond
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        link?.isPaused = !current.playback.running
        if !current.playback.running { last = nil; drawn = nil }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        autoreleasepool { draw(update.drawable) }
    }

    private func draw(_ drawable: CAMetalDrawable) {
        guard current.playback.running, let picture = current.picture,
              drawable.texture.width == picture.look.pixels else { return }
        let now = CACurrentMediaTime()
        let opened = opened ?? now
        self.opened = opened
        let passed = min(0.1, now - (last ?? now))
        last = now

        if current.playback.extendedRange, now - lastHeadroomRead > 1 {
            lastHeadroomRead = now
            Task { @MainActor [weak self] in self?.readHeadroom?() }
        }
        let available = current.playback.extendedRange ? min(Self.peak, max(1, current.headroom)) : 1
        headroom += (available - headroom) * Float(1 - exp(-passed * 5))
        if abs(available - headroom) < 0.01 || current.playback.steady { headroom = available }

        let lamps = HolidayLightString.strand.lamps
        let presence: Double
        if current.playback.steady {
            presence = 1
            filaments.settle(toward: lamps.map { _ in HolidayLightsShow.resting }, over: .infinity)
        } else {
            presence = min(1, (now - opened) / Self.fadeIn)
            // Reopening Settings joins the same show, once the string has switched on.
            let levels = HolidayLightsShow.levels(at: Date().timeIntervalSinceReferenceDate, lamps: lamps)
            let power = zip(levels, lamps).map { $0 * HolidayLightsShow.strike(at: now - opened, lamp: $1) }
            filaments.settle(toward: power, over: passed)
        }

        let frame = Frame(light: filaments.light, headroom: headroom, presence: Float(presence), picture: ObjectIdentifier(picture))
        if frame != drawn {
            // Drop the frame rather than queue behind the GPU.
            guard inFlight.wait(timeout: .now()) == .success else { return }
            guard let command = picture.queue.makeCommandBuffer() else { inFlight.signal(); return }
            picture.draw(command, into: drawable.texture, levels: frame.light, headroom: frame.headroom, presence: frame.presence)
            command.addCompletedHandler { [inFlight] _ in inFlight.signal() }
            command.present(drawable)
            command.commit()
            drawn = frame
        }
        // A steady strand is one frame; `sync` asks for another when something changes.
        if current.playback.steady { link?.isPaused = true }
    }
}
