import SwiftUI
import XCTest
@testable import rootshell

@MainActor
final class TabBarLayoutTests: XCTestCase {
    private func decision(_ style: TopTabStyle, width: CGFloat, withLogo: Bool = false) -> TabBarSizingPolicy.Decision {
        let items = (0..<4).map { index in
            TabBarSizingPolicy.Item(
                hasTmuxBadge: false, hasAgentLogo: withLogo && index == 2,
                hasAttentionBadge: false, hasThemeOverride: false, shortcut: nil
            )
        }
        return TabBarSizingPolicy.decision(
            availableWidth: width, items: items, style: style, usesCompactSpacing: true
        )
    }

    func testLedgerReservesCloseTarget() throws {
        #if os(visionOS)
        // An empty title isolates the fixed part of the actual row. Hiding
        // the close button on an inactive tab must not reflow the title.
        for selected in [true, false] {
            let tab = TabButton(
                id: UUID(), title: "", isSelected: selected, namespace: nil,
                onTap: {}, onClose: {}, style: .ledger
            )
            let renderer = ImageRenderer(content: tab.fixedSize())
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 20 + 4 + 44 + 6)
        }
        #else
        XCTAssertEqual(TabMetrics.ledgerCloseWidth, 28)
        #endif
    }

    func testCompactScrollingThresholds() {
        for style in TopTabStyle.allCases {
            #if os(visionOS)
            let minimum: CGFloat = style == .integrated ? 185 : 182
            #elseif targetEnvironment(macCatalyst)
            let minimum: CGFloat = 152
            #else
            let minimum: CGFloat = 160
            #endif
            let fit = decision(style, width: 4 * minimum)
            XCTAssertEqual(fit.mode, .equalWidth, style.rawValue)
            XCTAssertEqual(fit.equalTabWidth, minimum, style.rawValue)
            let overflow = decision(style, width: 4 * minimum - 1)
            XCTAssertEqual(overflow.mode, .scrolling, style.rawValue)
            XCTAssertEqual(overflow.scrollingTabWidth, minimum, style.rawValue)
        }
    }

    #if os(visionOS)
    func testWidestItemDeterminesCompactWidth() {
        // One logo adds 14pt plus 6pt spacing to the widest tab.
        for style in TopTabStyle.allCases {
            let result = decision(style, width: 732, withLogo: true)
            XCTAssertEqual(result.mode, .scrolling, style.rawValue)
            XCTAssertEqual(result.scrollingTabWidth, style == .integrated ? 205 : 202, style.rawValue)
        }
    }
    #endif
}
