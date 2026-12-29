import Foundation
import Testing

struct TabLayoutTests {
    private let a = TabSlot.local(UUID())
    private let b = TabSlot.local(UUID())

    private func key(_ window: String, _ server: String = "s") -> RemoteTabKey { .init(server: server, window: window) }
    private func slot(_ window: String) -> TabSlot { .remote(key(window)) }

    /// Puts the tabs back one at a time, as a server's reattach does.
    private func reattach(_ windows: [String], into layout: inout TabLayout, live: [TabSlot]) -> [TabSlot] {
        var live = live
        for window in windows {
            let index = layout.insertionIndex(for: key(window), among: live) ?? live.count
            live.insert(slot(window), at: index)
            layout.absorb(live: live)
        }
        return live
    }

    @Test func mixedOrderSurvivesADetach() {
        let order = [slot("1"), a, slot("2"), slot("3"), b, slot("4")]
        var layout = TabLayout(order: order)
        layout.absorb(live: [a, b])
        #expect(layout.order == order)
        #expect(reattach(["4", "2", "1", "3"], into: &layout, live: [a, b]) == order)
    }

    @Test func absentTabsFollowTheirNeighborWhenItMoves() {
        var layout = TabLayout(order: [a, slot("1"), slot("2"), b])
        layout.absorb(live: [b, a])
        #expect(layout.order == [b, a, slot("1"), slot("2")])
    }

    @Test func closedLocalTabLosesItsSlotButNotItsFollowers() {
        var layout = TabLayout(order: [a, slot("1"), b, slot("2")])
        layout.absorb(live: [a])
        #expect(layout.order == [a, slot("1"), slot("2")])
    }

    @Test func leadingAbsentTabsStayInFront() {
        var layout = TabLayout(order: [slot("1"), slot("2"), a])
        layout.absorb(live: [a, b])
        #expect(layout.order == [slot("1"), slot("2"), a, b])
    }

    @Test func aNewTabGoesAheadOfAbsentOnes() {
        // tmux closes its gateway tab on a detach, and a new one opens.
        let gateway = TabSlot.local(UUID())
        var layout = TabLayout(order: [a, slot("1"), slot("2"), b])
        layout.absorb(live: [a, gateway, b])
        #expect(layout.order == [a, gateway, slot("1"), slot("2"), b])
        #expect(reattach(["2", "1"], into: &layout, live: [a, gateway, b]) == layout.order)
    }

    @Test func absentSlotsAreBounded() {
        let many = (0..<(TabLayout.maxAbsent + 20)).map { slot("\($0)") }
        var layout = TabLayout(order: many + [a])
        layout.absorb(live: [a, b])
        #expect(layout.remoteKeys.count == TabLayout.maxAbsent)
        #expect(!layout.contains(key("0")))
        #expect(layout.order.suffix(2) == [a, b])
    }

    @Test func aSlotListedTwiceIsKeptOnce() throws {
        var layout = TabLayout(order: [a, slot("1"), slot("1"), b, slot("1")])
        layout.absorb(live: [b, a])
        #expect(layout.order == [b, a, slot("1")])
        layout.absorb(live: [slot("2"), slot("2"), a])
        #expect(layout.order == [slot("2"), a, slot("1")])
    }

    @Test func unknownTabHasNoPlace() {
        #expect(TabLayout(order: [a]).insertionIndex(for: key("1"), among: [a]) == nil)
    }

    @Test func aRestartedServerDoesNotMatch() {
        let layout = TabLayout(order: [.remote(key("@1", "host,100"))])
        #expect(layout.contains(key("@1", "host,100")))
        #expect(!layout.contains(key("@1", "host,200")))
    }

    @Test func forgettingClearsOrderGroupAndSelection() {
        var layout = TabLayout(order: [slot("1"), slot("2")])
        layout.setGroup("local", for: key("1"))
        layout.selected = key("1")
        layout.forget([key("1")])
        #expect(layout == TabLayout(order: [slot("2")]))
    }

    @Test func identifyKeepsThePlaceOnScreen() {
        let id = UUID()
        var layout = TabLayout(order: [a, .local(id), b])
        layout.identify(id, as: key("1"))
        #expect(layout.order == [a, slot("1"), b])
    }

    @Test func remapDropsTabsThatDidNotComeBack() {
        let kept = UUID(), renamed = UUID(), lost = UUID()
        let layout = TabLayout(order: [.local(lost), slot("1"), .local(kept)])
        #expect(layout.remapped(locals: [kept: renamed]).order == [slot("1"), .local(renamed)])
    }

    @Test func survivesCoding() throws {
        var layout = TabLayout(order: [a, slot("1")])
        layout.setGroup("host:example", for: key("1"))
        layout.selected = key("1")
        #expect(try JSONDecoder().decode(TabLayout.self, from: JSONEncoder().encode(layout)) == layout)
    }

    @Test func tabsFollowTheirGatewayToAnotherWindow() {
        var old = TabLayout(order: [a, slot("2"), slot("1"), .remote(key("9", "other"))])
        old.setHome(of: "s", true)
        old.setGroup("local", for: key("1"))
        var new = TabLayout(order: [b])
        TabLayout.moveHome(of: "s", from: &old, to: &new)
        #expect(new.order == [b, slot("2"), slot("1")])
        #expect(new.groups == [key("1"): "local"])
        #expect(new.isHome(of: "s") && !old.isHome(of: "s"))
        #expect(old.order == [a, .remote(key("9", "other"))])
    }

    // MARK: - Server order

    private func applying(_ moving: String, _ siblings: [String], _ server: [String]) -> [String] {
        applying([moving], siblings, server)
    }

    private func applying(_ moving: [String], _ siblings: [String], _ server: [String]) -> [String] {
        TabLayout.serverMoves(of: moving, among: siblings, in: server).reduce(server) { $1.applied(to: $0) }
    }

    @Test func severalTabsMoveTogether() {
        let server = ["A", "B", "C", "D"]
        for siblings in [["C", "A", "B", "D"], ["C", "D", "A", "B"], ["B", "C", "A", "D"]] {
            #expect(applying(["A", "B"], siblings, server) == siblings)
        }
        #expect(applying(["C", "D"], ["C", "D", "A", "B"], server) == ["C", "D", "A", "B"])
        // E is in another window.
        #expect(applying(["A", "B"], ["C", "A", "B"], ["A", "B", "E", "C"]) == ["E", "C", "A", "B"])
        #expect(TabLayout.serverMoves(of: ["A", "B"], among: server, in: server).isEmpty)
    }

    @Test func aWholeSessionMovesAsBefore() {
        #expect(applying("1", ["2", "1", "3"], ["1", "2", "3"]) == ["2", "1", "3"])
        #expect(applying("1", ["2", "3", "1"], ["1", "2", "3"]) == ["2", "3", "1"])
    }

    @Test func aPartOfASessionLeavesOtherWindowsAlone() {
        // This window shows 1 and 3; 2 and 4 are in another.
        #expect(applying("1", ["3", "1"], ["1", "2", "3", "4"]) == ["2", "3", "1", "4"])
        #expect(applying("3", ["3", "1"], ["1", "2", "3", "4"]) == ["3", "1", "2", "4"])
    }

    @Test func agreeingOrdersNeedNoMove() {
        #expect(TabLayout.serverMove(of: "3", among: ["1", "3"], in: ["1", "2", "3"]) == nil)
        #expect(TabLayout.serverMove(of: "9", among: ["9"], in: ["1"]) == nil)
    }
}
