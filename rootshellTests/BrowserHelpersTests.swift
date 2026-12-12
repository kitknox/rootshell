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
