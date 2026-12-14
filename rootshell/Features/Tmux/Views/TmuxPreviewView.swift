//
//  TmuxPreviewView.swift
//  rootshell
//
//  Lightweight read-only Ghostty surface for rendering tmux pane previews.
//

import UIKit
import SwiftUI
import GhosttyKit
import os

extension Ghostty {

    /// A minimal UIView hosting a read-only Ghostty surface for previewing tmux pane content.
    /// No keyboard input, gestures, sessions, or scrollback — just renders ANSI text.
    class TmuxPreviewView: UIView, PreviewRenderingParticipant {

        private nonisolated static let logger = Logger(
            subsystem: "com.rootshell",
            category: "TmuxPreviewView"
        )

        private weak var ghosttyApp: Ghostty.App?
        private var surface: ghostty_surface_t?
        private var slaveFd: Int32 = -1
        private var responseFd: Int32 = -1
        private var parserGrid = TerminalPreviewGrid()
        private var hasSized = false
        private var renderingSuspended = false
        private var needsRendererResume = false
        private var cleanedUp = false

        private var canRender: Bool {
            !cleanedUp && !renderingSuspended && !Ghostty.isSecureDrawProhibitedAtomic
        }

        override class var layerClass: AnyClass { CAMetalLayer.self }

        // SwiftUI thumbnails shrink a larger virtual terminal after rendering.
        // Match the final pixel density, keeping at least one pixel per point
        // so the font grid remains usable even on a non-Retina display.
        private let presentationScale: CGFloat

        init(ghosttyApp: Ghostty.App, presentationScale: CGFloat = 1) {
            self.presentationScale = presentationScale
            self.ghosttyApp = ghosttyApp
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isOpaque = false
            registerForTraitChanges([UITraitDisplayScale.self]) { (view: TmuxPreviewView, _: UITraitCollection) in
                view.updateRenderScale()
            }
            PreviewRenderingLifecycle.register(self)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        private func updateRenderScale() {
            let scale = max(1, traitCollection.displayScale * presentationScale)
            guard contentScaleFactor != scale else { return }
            contentScaleFactor = scale
            setNeedsLayout()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A Metal-backed UIView can still be at 1x when Ghostty reads
            // its initial scale. Resolve it before creating the surface.
            if window != nil { updateRenderScale() }
            if window != nil && surface == nil {
                createSurface()
            } else if window != nil && needsRendererResume {
                resumePreviewRendering()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard canRender else { return }

            // Sync Ghostty's IOSurfaceLayer sublayer frames to match our bounds
            if let sublayers = layer.sublayers {
                for sublayer in sublayers {
                    if sublayer.frame != bounds {
                        sublayer.frame = bounds
                    }
                    if sublayer.contentsScale != contentScaleFactor {
                        sublayer.contentsScale = contentScaleFactor
                    }
                    // Previews composite at ~0.25x; bilinear crawls on glyph stems.
                    if sublayer.minificationFilter != .trilinear {
                        sublayer.minificationFilter = .trilinear
                    }
                }
            }

            guard let surface = surface else { return }
            let size = bounds.size
            guard size.width > 0 && size.height > 0 else { return }

            let scale = contentScaleFactor
            let scaledWidth = size.width * scale
            let scaledHeight = size.height * scale
            guard scaledWidth.isFinite, scaledHeight.isFinite,
                  scaledWidth <= CGFloat(UInt32.max), scaledHeight <= CGFloat(UInt32.max) else {
                Self.logger.error("Ignoring invalid preview size \(scaledWidth)x\(scaledHeight)")
                return
            }
            let fbWidth = UInt32(scaledWidth)
            let fbHeight = UInt32(scaledHeight)

            ghostty_surface_set_content_scale(surface, scale, scale)
            ghostty_surface_set_size(surface, fbWidth, fbHeight)
            hasSized = true
            if let grid = gridSize { parserGrid.resize(cols: grid.columns, rows: grid.rows) }
            flushPendingWrites()
        }

        private func createSurface() {
            guard canRender else { return }
            guard let app = ghosttyApp?.app else {
                Self.logger.error("Cannot create preview surface: app pointer is nil")
                return
            }

            var cfg = ghostty_surface_config_new()
            cfg.platform_tag = GHOSTTY_PLATFORM_IOS
            cfg.platform = ghostty_platform_u(ios: ghostty_platform_ios_s(
                uiview: Unmanaged.passUnretained(self).toOpaque()
            ))
            // No callback userdata: callbacks must never act for a preview, and an
            // unretained self could dangle while the free is queued.
            cfg.userdata = nil
            cfg.scale_factor = contentScaleFactor
            cfg.use_external_io = true

            guard let newSurface = ghostty_surface_new(app, &cfg) else {
                Self.logger.error("Failed to create preview surface")
                return
            }

            self.surface = newSurface
            self.slaveFd = ghostty_surface_get_slave_fd(newSurface)
            self.responseFd = ghostty_surface_response_read_fd(newSurface)
            if responseFd >= 0 {
                let flags = fcntl(responseFd, F_GETFL)
                if flags < 0 || fcntl(responseFd, F_SETFL, flags | O_NONBLOCK) < 0 { responseFd = -1 }
            }
            ghosttyApp?.registerSurface(newSurface)
        }

        func suspendPreviewRendering() {
            guard !cleanedUp, !renderingSuspended else { return }
            renderingSuspended = true
            guard let surface else { return }
            needsRendererResume = true
            ghostty_surface_set_occlusion(surface, false)
            let drained = ghostty_surface_drain_renderer_to_idle(surface, 100_000_000)
            LifecycleDebugLogger.shared.checkpoint("SECURE.preview.pause", ms: nil, [
                ("surface", UInt(bitPattern: surface)), ("drained", drained),
            ])
            if !drained {
                LifecycleDebugLogger.shared.criticalCheckpoint("SECURE.preview.drain.timeout", [
                    ("surface", UInt(bitPattern: surface)),
                ])
            }
        }

        func resumePreviewRendering() {
            guard !cleanedUp, !Ghostty.isSecureDrawProhibitedAtomic else { return }
            renderingSuspended = false
            guard window != nil else { return }
            if surface == nil { createSurface() }
            setNeedsLayout()
            layoutIfNeeded()
            if needsRendererResume, let surface {
                needsRendererResume = false
                ghostty_surface_set_occlusion(surface, true)
            }
            flushPendingWrites()
            scheduleDraw()
        }

        /// Cell size in points once the surface has been sized; nil before.
        var cellSize: CGSize? {
            guard let surface, hasSized else { return nil }
            let size = ghostty_surface_size(surface)
            guard size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
            let scale = max(contentScaleFactor, 1)
            return CGSize(width: CGFloat(size.cell_width_px) / scale, height: CGFloat(size.cell_height_px) / scale)
        }

        /// The latest grid requested by the UI, including padding/rounding.
        /// The parser can lag behind it; confirmParserGrid acknowledges that
        /// the IO thread has actually applied the requested dimensions.
        var gridSize: (columns: Int, rows: Int)? {
            guard let surface, hasSized else { return nil }
            let size = ghostty_surface_size(surface)
            guard size.columns > 0, size.rows > 0 else { return nil }
            return (Int(size.columns), Int(size.rows))
        }

        /// `gridSize` reflects the UI resize immediately. A CSI reply proves
        /// that the IO thread has applied it before a captured frame is parsed.
        func confirmParserGrid() -> Bool {
            guard canRender, hasSized, responseFd >= 0, let grid = gridSize else { return false }
            parserGrid.resize(cols: grid.columns, rows: grid.rows)
            var buffer = [UInt8](repeating: 0, count: 1024)
            for _ in 0..<8 {
                let count = read(responseFd, &buffer, buffer.count)
                guard count > 0 else { break }
                parserGrid.consume(Data(buffer.prefix(count)))
            }
            if parserGrid.isReady { return true }
            // Never replace an unfinished frame with a query. The probe and
            // reply stay entirely inside this preview's private Ghostty pipes.
            if flushPendingWrites(), let query = parserGrid.probe(at: CACurrentMediaTime()) {
                writeToSurface(query)
            }
            return false
        }

        /// Write ANSI text content to the surface for rendering.
        func writeContent(_ ansiText: String) {
            // Clear screen + home cursor so stale content from a previous session is erased
            let clearPrefix = "\u{1b}[2J\u{1b}[H"
            // Terminal expects \r\n for proper line positioning; tmux capture-pane outputs \n only
            writeToSurface((clearPrefix + ansiText).replacingOccurrences(of: "\n", with: "\r\n"))
        }

        /// Replace the whole screen atomically (synchronized output), leaving
        /// the cursor at `cursor` or hidden. For live previews that repaint
        /// on every change: no intermediate blank frame is ever shown.
        func writeFrame(_ ansiText: String, cursor: (x: Int, y: Int, visible: Bool)?) {
            var text = "\u{1b}[?2026h\u{1b}[?25l\u{1b}[0m\u{1b}[H\u{1b}[2J"
            text += ansiText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
            text += "\u{1b}[0m"
            if let cursor, cursor.visible {
                text += "\u{1b}[\(cursor.y + 1);\(cursor.x + 1)H\u{1b}[?25h"
            }
            text += "\u{1b}[?2026l"
            writeToSurface(text)
        }

        /// A frame is far larger than the pipe to the emulator: a coloured
        /// full screen runs to tens of KB against a pipe buffer of 16-64 KB,
        /// so `write` returns short and the rest MUST follow later. Dropping
        /// the remainder used to cut a frame mid-sequence — inside the
        /// synchronized-update wrapper that means the screen never repaints
        /// again, which is a preview that flashes once and then stays blank.
        private var pending = Data()
        /// A frame was cut short: the next one must abort its leftovers.
        private var pendingIsPartial = false
        private var drawScheduled = false
        private var flushScheduled = false

        private func writeToSurface(_ normalized: String) {
            guard !cleanedUp else { return }
            var text = ""
            if pendingIsPartial {
                // CAN abandons any half-written control sequence, then leave
                // synchronized output so this frame can paint.
                text = "\u{18}\u{1b}[?2026l"
            }
            text += normalized
            guard let data = text.data(using: .utf8), !data.isEmpty else { return }
            // A newer frame supersedes whatever is still queued: the preview
            // wants the latest screen, not every screen.
            pending = data
            // Keep the emulator's partial-sequence state until bytes actually
            // reach it. Several frames can replace each other during lock;
            // each replacement still needs CAN if the old frame was truncated.
            flushPendingWrites()
        }

        /// Push as much of the queued frame as the pipe accepts. Callers on a
        /// display link call this every tick, so a frame too large for one
        /// write completes over the next few. Returns true when nothing is left.
        @discardableResult
        func flushPendingWrites() -> Bool {
            // Retain the latest frame (including an unfinished ANSI sequence)
            // without feeding the emulator or re-arming timers during lock.
            guard canRender, hasSized, slaveFd >= 0, surface != nil else { return pending.isEmpty }
            guard !pending.isEmpty else { return true }
            var written = 0
            pending.withUnsafeBytes { buffer in
                guard let ptr = buffer.baseAddress else { return }
                while written < buffer.count {
                    let n = write(slaveFd, ptr.advanced(by: written), buffer.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
            if written > 0 {
                pending.removeFirst(written)
                pendingIsPartial = !pending.isEmpty
                // Tick the app to process the written data through the terminal
                // emulator, then draw the surface to render it to the Metal layer.
                ghosttyApp?.appTick()
                scheduleDraw()
            }
            // Not every caller is on a display link, and the pipe drains on
            // the emulator's own thread: come back for the rest either way.
            if !pending.isEmpty { scheduleFlush() }
            return pending.isEmpty
        }

        private func scheduleFlush() {
            guard !flushScheduled else { return }
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                guard let self else { return }
                self.flushScheduled = false
                self.flushPendingWrites()
            }
        }

        private func scheduleDraw() {
            guard !drawScheduled else { return }
            drawScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.drawScheduled = false
                guard self.canRender, let surface = self.surface,
                      self.ghosttyApp?.isInBackground != true,
                      !Ghostty.isSecureDrawProhibitedAtomic else { return }
                self.ghosttyApp?.appTick()
                ghostty_surface_draw(surface)
            }
        }

        func cleanup() {
            // A SwiftUI dismantle can precede the lifecycle participant sweep.
            // Stop presentation before queued destruction relinquishes ownership.
            if Ghostty.isSecureDrawProhibitedAtomic { suspendPreviewRendering() }
            cleanedUp = true
            pending.removeAll()
            pendingIsPartial = false
            guard let surface = self.surface else { return }
            ghosttyApp?.unregisterSurface(surface)
            self.surface = nil
            self.slaveFd = -1
            self.responseFd = -1
            self.parserGrid = TerminalPreviewGrid()

            TerminalView.ghosttyAPIQueue.async {
                ghostty_surface_free(surface)
            }
        }

        deinit {
            // cleanup() should be called explicitly before deallocation,
            // but guard against leaks if it wasn't
            if surface != nil {
                Self.logger.warning("TmuxPreviewView deallocated without cleanup()")
            }
        }
    }
}

// MARK: - SwiftUI Wrapper

struct TmuxPreviewContainer: UIViewRepresentable {
    let content: String
    let presentationScale: CGFloat
    @EnvironmentObject var ghosttyApp: Ghostty.App

    func makeUIView(context: Context) -> Ghostty.TmuxPreviewView {
        Ghostty.TmuxPreviewView(ghosttyApp: ghosttyApp, presentationScale: presentationScale)
    }

    func updateUIView(_ uiView: Ghostty.TmuxPreviewView, context: Context) {
        uiView.backgroundColor = GlyphOnlySurfaceFill.color ?? .clear
        // Only write when the content actually changes (handles SwiftUI view reuse)
        guard context.coordinator.writtenContent != content else { return }
        context.coordinator.writtenContent = content

        // Delay to allow didMoveToWindow + layoutSubviews to fire first,
        // so the surface exists and has been sized before we write content.
        let contentToWrite = content
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            // Verify content hasn't changed again before the delayed write fires
            guard context.coordinator.writtenContent == contentToWrite else { return }
            uiView.writeContent(contentToWrite)
        }
    }

    static func dismantleUIView(_ uiView: Ghostty.TmuxPreviewView, coordinator: Coordinator) {
        uiView.cleanup()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        var writtenContent: String?
    }
}
