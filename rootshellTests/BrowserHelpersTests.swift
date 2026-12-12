import Foundation
import XCTest

nonisolated final class BrowserHelpersTests: XCTestCase {
    // MARK: - HostBlocklist

    func testParsesHostsFileLines() {
        let list = HostBlocklist.parse("""
        # comment
        0.0.0.0 ads.example.com
        127.0.0.1 tracker.example.net # trailing
        0.0.0.0 0.0.0.0
        127.0.0.1 localhost
        """)
        XCTAssertEqual(list.domains, ["ads.example.com", "tracker.example.net"])
    }

    func testParsesPlainDomainsAndABPHostRules() {
        let list = HostBlocklist.parse("""
        ! title
        [Adblock Plus 2.0]
        plain.example.org
        ||abp.example.com^
        ||third.example.com^$third-party
        ||path.example.com^/ads
        ||opts.example.com^$script
        @@||allowed.example.com^
        example.com##.banner
        """)
        XCTAssertEqual(list.domains, ["plain.example.org", "abp.example.com", "third.example.com"])
    }

    func testMatchesParentDomains() {
        let list = HostBlocklist(domains: ["doubleclick.net", "ads.example.com"])
        XCTAssertEqual(list.match("ad.doubleclick.net"), "doubleclick.net")
        XCTAssertEqual(list.match("x.y.ads.example.com"), "ads.example.com")
        XCTAssertNil(list.match("example.com"))
        XCTAssertNil(list.match("notdoubleclick.net"))
    }

    // MARK: - HostRuleMatcher

    func testHostRulesMatchSuffixGlobAndCIDR() {
        XCTAssertTrue(HostRuleMatcher.matches(pattern: "example.com", host: "a.example.com"))
        XCTAssertFalse(HostRuleMatcher.matches(pattern: "example.com", host: "badexample.com"))
        XCTAssertTrue(HostRuleMatcher.matches(pattern: "*.ads.*", host: "x.ads.net"))
        XCTAssertTrue(HostRuleMatcher.matches(pattern: "10.0.0.0/8", host: "10.2.3.4"))
        XCTAssertFalse(HostRuleMatcher.matches(pattern: "10.0.0.0/8", host: "11.2.3.4"))
        XCTAssertFalse(HostRuleMatcher.matches(pattern: "# note", host: "note"))
    }

    // MARK: - Address bar

    func testTopBarProtectsTheAddressAsThePaneNarrows() {
        let floating = BrowserBarLayout(width: 220, atBottom: false)
        XCTAssertFalse(floating.showsRouteAndReload)
        XCTAssertFalse(floating.showsForwardAndShield)
        let split = BrowserBarLayout(width: 390, atBottom: false)
        XCTAssertTrue(split.showsRouteAndReload)
        XCTAssertFalse(split.showsForwardAndShield)
        let medium = BrowserBarLayout(width: 600, atBottom: false)
        XCTAssertTrue(medium.showsForwardAndShield)
        XCTAssertFalse(medium.showsRouteLabel)
        XCTAssertTrue(BrowserBarLayout(width: 820, atBottom: false).showsRouteLabel)
    }

    func testPhoneKeepsItsCompactRouteInBothOrientations() {
        XCTAssertEqual(BrowserBarLayout(width: 320, atBottom: true), .compact)
        XCTAssertEqual(BrowserBarLayout(width: 844, atBottom: true), .regular)
    }

    func testMovingTopInsetDoesNotReverseScrollDirection() {
        var scroll = BrowserBarScroll()
        scroll.reset(at: -60)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: -25, top: -60, wasCollapsed: false))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: -24, top: -60, wasCollapsed: false))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: -24, top: -32, wasCollapsed: true))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 80, top: -32, wasCollapsed: true))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 67, top: -32, wasCollapsed: true))
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 66, top: -32, wasCollapsed: true))
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 66, top: -60, wasCollapsed: false))
    }

    func testWheelTicksAccumulateOnlyWithinOneGesture() {
        var scroll = BrowserBarScroll()
        XCTAssertFalse(scroll.hasRecentWheelInput(at: 1))
        scroll.noteWheel(at: 50, time: 1)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 70, top: -60, wasCollapsed: false))
        scroll.noteWheel(at: 70, time: 1.1)
        XCTAssertTrue(scroll.hasRecentWheelInput(at: 1.2))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 90, top: -60, wasCollapsed: false))
        XCTAssertFalse(scroll.hasRecentWheelInput(at: 2))
        scroll.noteWheel(at: 40, time: 2)
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 38, top: -32, wasCollapsed: true))
    }

    func testTapKeepsBarOpenUntilTheNextDrag() {
        var scroll = BrowserBarScroll()
        scroll.reset(at: 0)
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 50, top: 0, wasCollapsed: false))
        scroll.ignoreCurrentGesture()
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 150, top: 0, wasCollapsed: false))
        scroll.reset(at: 150)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 185, top: 0, wasCollapsed: false))
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 186, top: 0, wasCollapsed: false))
    }

    func testTapIgnoresContinuedWheelMomentumUntilANewGesture() {
        var scroll = BrowserBarScroll()
        scroll.noteWheel(at: 50, time: 1)
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 120, top: -60, wasCollapsed: false))
        scroll.ignoreCurrentGesture()
        scroll.noteWheel(at: 120, time: 1.3)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 180, top: -60, wasCollapsed: false))
        scroll.noteWheel(at: 180, time: 1.6)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 240, top: -60, wasCollapsed: false))
        scroll.noteWheel(at: 240, time: 2.2)
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 276, top: -60, wasCollapsed: false))
    }

    func testNavigationDiscardsWheelMomentumAndOldAnchor() {
        var scroll = BrowserBarScroll()
        scroll.noteWheel(at: 50, time: 1)
        XCTAssertTrue(scroll.collapsed(afterScrollingTo: 120, top: -60, wasCollapsed: false))
        scroll.reset(at: 120)
        XCTAssertFalse(scroll.hasRecentWheelInput(at: 1.1))
        // WebKit restored a different page before the next wheel event.
        scroll.noteWheel(at: 800, time: 1.2)
        XCTAssertFalse(scroll.collapsed(afterScrollingTo: 801, top: -60, wasCollapsed: false))
    }

    // MARK: - Address input

    func testCompactAddressOmitsThePortAndPathButKeepsSubdomains() {
        let url = URL(string: "https://www.docs.example.org:8443/search?q=value")
        XCTAssertEqual(BrowserAddressBar.compactHost(url), "docs.example.org")
        XCTAssertEqual(BrowserAddressBar().text(for: url), "www.docs.example.org:8443")
        XCTAssertEqual(BrowserAddressBar.compactHost(URL(string: "http://localhost:3000/")), "localhost")
    }

    func testAddressDraftSurvivesPageUpdatesAndClearing() {
        let original = URL(string: "https://example.com/first?q=1")!
        let redirected = URL(string: "https://other.test:8443/next")!
        var address = BrowserAddressBar()
        XCTAssertEqual(address.text(for: original), "example.com")
        address.requestFocus()
        XCTAssertTrue(address.needsFocus)
        address.beginEditing(original)
        XCTAssertFalse(address.needsFocus)
        XCTAssertEqual(address.text(for: original), original.absoluteString)

        address.update("my draft")
        XCTAssertEqual(address.text(for: redirected), "my draft")
        address.update("")
        XCTAssertTrue(address.isEditing)
        XCTAssertEqual(address.text(for: redirected), "")
        address.endEditing()
        XCTAssertEqual(address.text(for: redirected), "other.test:8443")
    }

    func testOnlyAnInterruptedEditRequestsRestoration() {
        var address = BrowserAddressBar()
        address.beginEditing(nil)
        address.update("in progress")
        address.endEditing(interrupted: true)
        XCTAssertTrue(address.needsFocus)
        address.beginEditing(URL(string: "https://example.com"))
        XCTAssertEqual(address.draft, "in progress")
        XCTAssertFalse(address.needsFocus)

        address.endEditing()
        address.update("late callback")
        address.endEditing(interrupted: true)
        XCTAssertFalse(address.needsFocus)
        XCTAssertFalse(address.isEditing)
        XCTAssertEqual(address.text(for: nil), "")
    }

    func testCancelledFocusCannotReopenTheAddressBar() {
        var address = BrowserAddressBar()
        address.requestFocus()
        address.endEditing()
        XCTAssertFalse(address.needsFocus)
        XCTAssertFalse(address.isEditing)
    }

    func testTypedAddresses() {
        XCTAssertEqual(BrowserAddressInput.url(from: "localhost:3000")?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(BrowserAddressInput.url(from: "192.168.1.10")?.absoluteString, "http://192.168.1.10")
        XCTAssertEqual(BrowserAddressInput.url(from: "nas.local/admin")?.absoluteString, "http://nas.local/admin")
        XCTAssertEqual(BrowserAddressInput.url(from: "example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(BrowserAddressInput.url(from: "https://grafana.ts.net/d/1")?.absoluteString, "https://grafana.ts.net/d/1")
        XCTAssertNil(BrowserAddressInput.url(from: "two words"))
        XCTAssertNil(BrowserAddressInput.url(from: "ftp://example.com"))
    }

    func testSearchKeepsPublicAndLocalAddressesIntact() {
        let template = "https://s.test/?q=%s"
        XCTAssertEqual(BrowserAddressInput.url(from: "two words", searchTemplate: template)?.absoluteString,
                       "https://s.test/?q=two%20words")
        XCTAssertEqual(BrowserAddressInput.url(from: "example.com", searchTemplate: template)?.absoluteString,
                       "https://example.com")
        XCTAssertEqual(BrowserAddressInput.url(from: "https://8.8.8.8", searchTemplate: template)?.absoluteString,
                       "https://8.8.8.8")
        XCTAssertEqual(BrowserAddressInput.url(from: "localhost:3000", searchTemplate: template)?.absoluteString,
                       "http://localhost:3000")
        XCTAssertNil(BrowserAddressInput.url(from: "ftp://example.com", searchTemplate: template))
    }

    func testLoopbackLiteralOnly() {
        XCTAssertTrue(BrowserAddressInput.isIPv4Loopback("127.0.0.1"))
        XCTAssertFalse(BrowserAddressInput.isIPv4Loopback("localhost"))
        XCTAssertFalse(BrowserAddressInput.isIPv4Loopback("10.0.0.1"))
    }

    // MARK: - IP address classification

    func testIPClassRanges() {
        XCTAssertEqual(IPAddressClass.parse("::ffff:10.0.0.1"), .v4(10, 0, 0, 1))
        XCTAssertTrue(IPAddressClass.isLocal(.v4(172, 20, 0, 1), allowLAN: true))
        XCTAssertFalse(IPAddressClass.isLocal(.v4(172, 32, 0, 1), allowLAN: true))
        XCTAssertTrue(IPAddressClass.isTailscale(.v4(100, 64, 0, 1)))
        XCTAssertFalse(IPAddressClass.isTailscale(.v4(100, 128, 0, 1)))
    }
}
