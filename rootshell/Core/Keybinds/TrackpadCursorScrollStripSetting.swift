//
//  TrackpadCursorScrollStripSetting.swift
//  rootshell
//
//  Width of the trackpad cursor's one-finger scroll strip (#846), stored as
//  points along the pane's right edge. 0 means Off.
//

import CoreGraphics
import Foundation

enum TrackpadCursorScrollStripSetting {
    /// The strip never takes more than this share of a narrow pane.
    static let maximumPaneShare: CGFloat = 0.4

    struct Option: Identifiable {
        let label: String
        let value: Double
        var id: Double { value }
    }

    static let options: [Option] = [
        Option(label: String(localized: "Off", comment: "Trackpad cursor scroll strip: disabled"), value: 0),
        Option(label: String(localized: "Narrow", comment: "Trackpad cursor scroll strip width"), value: 32),
        Option(label: String(localized: "Medium", comment: "Trackpad cursor scroll strip width"), value: 44),
        Option(label: String(localized: "Wide", comment: "Trackpad cursor scroll strip width"), value: 64),
    ]

    nonisolated static func storedWidth() -> Double {
        SettingsStore.shared.value(Settings.Gestures.trackpadCursorScrollStripWidth)
    }

    /// The strip's width in a pane this wide; 0 when off.
    static func width(inPaneOfWidth paneWidth: CGFloat) -> CGFloat {
        let stored = CGFloat(storedWidth())
        guard stored > 0, paneWidth > 0 else { return 0 }
        return min(stored, paneWidth * maximumPaneShare)
    }
}
