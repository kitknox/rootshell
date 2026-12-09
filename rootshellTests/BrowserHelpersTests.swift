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

    func testTypedAddresses() {
        XCTAssertEqual(BrowserAddressInput.url(from: "localhost:3000", allowsSearch: false)?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(BrowserAddressInput.url(from: "192.168.1.10", allowsSearch: false)?.absoluteString, "http://192.168.1.10")
        XCTAssertEqual(BrowserAddressInput.url(from: "nas.local/admin", allowsSearch: false)?.absoluteString, "http://nas.local/admin")
        XCTAssertEqual(BrowserAddressInput.url(from: "example.com", allowsSearch: false)?.absoluteString, "https://example.com")
        XCTAssertEqual(BrowserAddressInput.url(from: "https://grafana.ts.net/d/1", allowsSearch: false)?.absoluteString, "https://grafana.ts.net/d/1")
        XCTAssertNil(BrowserAddressInput.url(from: "two words", allowsSearch: false))
        XCTAssertEqual(BrowserAddressInput.url(from: "two words", allowsSearch: true, searchTemplate: "https://s.test/?q=%s")?.absoluteString,
                       "https://s.test/?q=two%20words")
        XCTAssertNil(BrowserAddressInput.url(from: "ftp://example.com", allowsSearch: false))
    }

    func testLoopbackLiteralOnly() {
        XCTAssertTrue(BrowserAddressInput.isIPv4Loopback("127.0.0.1"))
        XCTAssertFalse(BrowserAddressInput.isIPv4Loopback("localhost"))
        XCTAssertFalse(BrowserAddressInput.isIPv4Loopback("10.0.0.1"))
    }

    // MARK: - Destination policy

    func testPrivateDestinationsByName() {
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "192.168.1.1"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "100.101.102.103"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "[fd7a:115c:a1e0::1]"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "::1"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "localhost"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "nas"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "printer.local"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "box.tail1234.ts.net"), true)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "8.8.8.8"), false)
        XCTAssertEqual(BrowserDestinationPolicy.staticVerdict(forHost: "2606:4700::1111"), false)
        XCTAssertNil(BrowserDestinationPolicy.staticVerdict(forHost: "example.com"))
    }

    func testIPClassRanges() {
        XCTAssertEqual(IPAddressClass.parse("::ffff:10.0.0.1"), .v4(10, 0, 0, 1))
        XCTAssertTrue(IPAddressClass.isPrivate(.v4(172, 20, 0, 1)))
        XCTAssertFalse(IPAddressClass.isPrivate(.v4(172, 32, 0, 1)))
        XCTAssertTrue(IPAddressClass.isTailscale(.v4(100, 64, 0, 1)))
        XCTAssertFalse(IPAddressClass.isTailscale(.v4(100, 128, 0, 1)))
    }
}
