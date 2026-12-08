//
//  ExternalDisplayPresentation.swift
//  rootshell
//
//  Presenter mode for one window. While its scene accessory is on a connected
//  display or AirPlay receiver, the window's terminals lay out at that
//  display's size and render at its pixel density. They stay in the device
//  scene, scaled to fit, so typing, touch and selection work unchanged; the
//  accessory scene shows a live mirror of their frames.
//

import UIKit

@MainActor
@Observable
final class ExternalDisplayPresentation {
    struct Screen: Equatable {
        var size: CGSize
        var scale: CGFloat
    }

    /// Steps that divide common panel sizes into whole points, so the mirror
    /// maps renderer pixels one to one.
    private static let zoomSteps: [Double] = [1, 1.25, 1.5, 2, 2.5, 3]

    /// The display while this window's accessory content is on it.
    private(set) var screen: Screen?

    @ObservationIgnored private var windowId: String?
    @ObservationIgnored private weak var tabsModel: TabsModel?

    var isPresenting: Bool { screen != nil }

    /// How many native pixels a point spans beyond the display's own scale,
    /// as a Retina scale would: about 1440 points across, never below native.
    /// Text size itself is the terminal's font size, as everywhere else.
    private var zoom: Double {
        guard let screen else { return 1 }
        let target = max(1, Double(screen.size.width) / 1440)
        return Self.zoomSteps.min { abs($0 - target) < abs($1 - target) } ?? 1
    }

    /// The size the window's terminals lay out at while presenting.
    var stageSize: CGSize? {
        screen.map { CGSize(width: $0.size.width / zoom, height: $0.size.height / zoom) }
    }

    /// Where the bar's font size buttons act, as the keyboard shortcuts do.
    var focusedTerminal: Ghostty.TerminalView? { tabsModel?.selectedTab?.focusedTerminal }

    func attach(windowId: String, tabsModel: TabsModel) {
        if let old = self.windowId, old != windowId {
            Self.contentScales[old] = nil
        }
        self.windowId = windowId
        self.tabsModel = tabsModel
        applyContentScale()
    }

    /// The accessory content's measured screen, and whether SwiftUI shows it.
    /// Disabling the accessory hides its scene without taking the view out of
    /// its window, so the size alone can outlive the presentation.
    @ObservationIgnored private var measuredScreen: Screen?
    @ObservationIgnored private var isShown = false

    func update(measuredScreen newScreen: Screen?) {
        measuredScreen = newScreen
        refreshScreen()
    }

    func setShown(_ shown: Bool) {
        isShown = shown
        refreshScreen()
    }

    private func refreshScreen() {
        let newScreen = isShown ? measuredScreen : nil
        guard newScreen != screen else { return }
        screen = newScreen
        applyContentScale()
    }

    // MARK: - Terminal content scale

    /// Window id to the scale its terminals render at while presenting.
    private static var contentScales: [String: CGFloat] = [:]

    static func contentScale(forWindow windowId: String) -> CGFloat? {
        contentScales[windowId]
    }

    private func applyContentScale() {
        guard let windowId else { return }
        let scale = screen.map { $0.scale * CGFloat(zoom) }
        guard Self.contentScales[windowId] != scale else { return }
        Self.contentScales[windowId] = scale
        for tab in tabsModel?.tabs ?? [] {
            for terminal in tab.splitTree.terminalLeaves {
                terminal.refreshContentScale()
            }
        }
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        AlwaysOnDisplayManager.shared.holdsForExternalDisplay = !Self.contentScales.isEmpty
        #endif
    }
}
