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
import rootshellVNC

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

    var tabPreview: ExternalPreviewState? {
        guard isPresenting, tabsModel?.fullScreenPaneID == nil else { return nil }
        return tabsModel?.selectedTab?.externalPreview
    }

    @ObservationIgnored weak var overview: ExternalOverviewView?

    /// Never crop a terminal or another pane out of the device's split layout.
    var presentedBrowser: BrowserPaneView? {
        guard isPresenting, let tab = tabsModel?.selectedTab,
              tab.splitTree.paneCount == 1 else { return nil }
        return tab.focusedPane as? BrowserPaneView
    }

    /// Where the presented remote screen's HUD bar sits on the device, at
    /// the device's own size, while the screen itself is scaled to fit.
    let hudSlot = VNCHUDSlot()

    /// The remote screen whose HUD bar is in `hudSlot`: the one taken full
    /// screen, or else the selected tab's focused pane.
    var presentedRemote: (any RemoteScreenPane)? {
        guard isPresenting, let tabsModel, let tab = tabsModel.selectedTab else { return nil }
        if let id = tabsModel.fullScreenPaneID {
            return tab.splitTree.first { $0.uuid == id } as? any RemoteScreenPane
        }
        return tab.focusedPane as? any RemoteScreenPane
    }

    @ObservationIgnored private weak var hudOwner: (any RemoteScreenPane)?

    /// Hands the slot to the presented remote screen. Remote screens in the
    /// window that don't hold it hide their bars while presenting.
    func syncRemoteHUD() {
        let owner = presentedRemote
        guard owner !== hudOwner else { return }
        hudOwner?.hudSlot = nil
        owner?.hudSlot = hudSlot
        hudOwner = owner
    }

    func attach(windowId: String, tabsModel: TabsModel) {
        if let old = self.windowId, old != windowId {
            Self.contentScales[old] = nil
            Self.screens[old] = nil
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

    /// Window id to its display while presenting.
    private static var screens: [String: Screen] = [:]

    /// Display pixels per point of a view in this window while it presents:
    /// the stage's content scale, or for a view shown whole and fitted (a
    /// remote screen taken full screen) that fit at the display's scale.
    static func mirroredPixelDensity(forWindow windowId: String, viewSize: CGSize, fitsWhole: Bool) -> CGFloat? {
        guard let scale = contentScales[windowId] else { return nil }
        guard fitsWhole, let screen = screens[windowId], viewSize.width > 0, viewSize.height > 0 else { return scale }
        return min(screen.size.width / viewSize.width, screen.size.height / viewSize.height) * screen.scale
    }

    private func applyContentScale() {
        guard let windowId else { return }
        let scale = screen.map { $0.scale * CGFloat(zoom) }
        guard Self.contentScales[windowId] != scale || Self.screens[windowId] != screen else { return }
        Self.screens[windowId] = screen
        Self.contentScales[windowId] = scale
        for tab in tabsModel?.tabs ?? [] {
            for terminal in tab.splitTree.terminalLeaves {
                terminal.refreshContentScale()
            }
            for pane in tab.splitTree {
                (pane as? RemoteScreenPane)?.refreshDisplayLayout()
            }
        }
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        AlwaysOnDisplayManager.shared.holdsForExternalDisplay = !Self.contentScales.isEmpty
        #endif
    }
}
