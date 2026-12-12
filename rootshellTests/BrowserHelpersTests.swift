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

    // MARK: - Appearance

    func testBrowserAppearanceFollowsTheSelectedSource() {
        for system in [true, false] {
            let theme = !system
            XCTAssertEqual(BrowserAppearanceMode.theme.isDark(themeIsDark: theme, systemIsDark: system), theme)
            XCTAssertEqual(BrowserAppearanceMode.system.isDark(themeIsDark: theme, systemIsDark: system), system)
            XCTAssertEqual(BrowserAppearanceMode.theme.isDark(themeIsDark: nil, systemIsDark: system), system)
        }
    }

    func testForcedBrowserAppearanceIgnoresThemeAndSystem() {
        XCTAssertFalse(BrowserAppearanceMode.light.isDark(themeIsDark: true, systemIsDark: true))
        XCTAssertTrue(BrowserAppearanceMode.dark.isDark(themeIsDark: false, systemIsDark: false))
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

    func testKeyboardSelectionSurvivesNewResultsAndClearsOnEdit() {
        func row(_ id: String) -> BrowserSuggestion {
            BrowserSuggestion(id: id, title: id, subtitle: "", symbol: "", url: URL(string: "https://example.org/\(id)")!)
        }
        var selection = BrowserSuggestionSelection()
        selection.update([row("typed"), row("local")])
        selection.move(down: true)
        XCTAssertEqual(selection.selected, row("local"))
        selection.update([row("typed"), row("online"), row("local")])
        XCTAssertEqual(selection.selected, row("local"))
        selection.move(down: false)
        XCTAssertEqual(selection.selected, row("online"))
        selection.update([row("typed"), row("local")])
        XCTAssertNil(selection.selected)
        selection.move(down: false)
        XCTAssertEqual(selection.selected, row("local"))
        selection.clearSelection()
        XCTAssertNil(selection.selected)
    }

    func testAddressCompletionOnlyOffersMatchingOrigins() {
        let pages = [URL(string: "https://docs.example.org/secret?key=abc")!,
                     URL(string: "http://nas.local:8080/admin")!,
                     URL(string: "https://name:pass@user.example.org")!,
                     URL(string: "https://secure.local")!]
        XCTAssertEqual(BrowserAddressBar.completion(for: "Doc", candidates: pages)?.text, "Docs.example.org")
        XCTAssertEqual(BrowserAddressBar.completion(for: "na", candidates: pages)?.text, "nas.local:8080")
        for prefix in ["d", "us", "sec", "docs.", "example", "two words", ""] {
            XCTAssertNil(BrowserAddressBar.completion(for: prefix, candidates: pages))
        }
    }

    func testSuggestionRequestIdentityIgnoresSurroundingWhitespace() {
        let session = NSObject()
        let other = NSObject()
        func request(_ text: String, in owner: NSObject) -> BrowserSearch.Request {
            BrowserSearch.Request(session: ObjectIdentifier(owner),
                                  search: BrowserSearch(text, defaultTemplate: BrowserAddressInput.defaultSearchTemplate))
        }
        let initial = request("swift", in: session)
        XCTAssertEqual(initial, request("swift ", in: session))
        XCTAssertEqual(initial, request("  swift  ", in: session))
        XCTAssertNotEqual(initial, request("swift ui", in: session))
        XCTAssertNotEqual(initial, request("@bing swift", in: session))
        XCTAssertNotEqual(initial, request("swift", in: other))
    }

    func testLocalWWWCompletionRetainsOnlyTheOriginalOrigin() throws {
        let pages = [URL(string: "https://www.youtube.com:8443/watch?v=1#time")!]
        let match = try XCTUnwrap(BrowserAddressBar.completion(for: "YouT", candidates: pages))
        XCTAssertEqual(match.text, "YouTube.com:8443")
        XCTAssertEqual(match.site.absoluteString, "https://www.youtube.com:8443")
        XCTAssertEqual(BrowserAddressBar.completion(for: "www.you", candidates: pages)?.text, "www.youtube.com:8443")
        var completion = BrowserInlineCompletion()
        completion.edited(from: "You", to: "YouT")
        XCTAssertTrue(completion.offer(match.text, for: "YouT", site: match.site))
        XCTAssertEqual(completion.destination(for: match.text), match.site)
    }

    func testSiteDeduplicationMatchesOnlyEquivalentRootPages() {
        let site = URL(string: "https://www.youtube.com")!
        for page in ["https://www.youtube.com", "https://www.youtube.com/", "https://WWW.YouTube.com:443/"] {
            XCTAssertTrue(BrowserAddressBar.isRootPage(URL(string: page)!, of: site), page)
        }
        for page in ["https://youtube.com/", "http://www.youtube.com/", "https://www.youtube.com:8443/",
                     "https://www.youtube.com/watch", "https://www.youtube.com/?q=swift", "https://www.youtube.com/#time"] {
            XCTAssertFalse(BrowserAddressBar.isRootPage(URL(string: page)!, of: site), page)
        }
    }

    func testSearchProvidersPreserveQueryAsOneValue() throws {
        XCTAssertEqual(BrowserAddressInput.defaultSearchTemplate, "https://www.google.com/search?q=%s")
        let query = "C++ & #swift = 50%? café / 東京"
        for provider in BrowserSearchProvider.allCases {
            let url = try XCTUnwrap(BrowserAddressInput.url(from: "  \(query) ", searchTemplate: provider.rawValue))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertNil(components.fragment)
            XCTAssertFalse(url.absoluteString.contains("+"))
            XCTAssertEqual(components.queryItems?.filter { $0.name == "q" }.map(\.value), [query])
        }
        XCTAssertEqual(BrowserSearch.url(for: "a+b&c", template: "https://s.test/find/%s?tab=web")?.absoluteString,
                       "https://s.test/find/a%2Bb%26c?tab=web")
        XCTAssertNil(BrowserSearch.url(for: "text", template: "file:///tmp/%s"))
    }

    func testOneOffProviderOverridesOnlyInteractiveSearch() {
        let template = BrowserAddressInput.defaultSearchTemplate
        XCTAssertEqual(BrowserAddressInput.url(from: "@ChatGPT test", searchTemplate: template)?.absoluteString,
                       "https://chatgpt.com/?q=test&hints=search")
        XCTAssertEqual(BrowserAddressInput.url(from: "@claude   explain https://example.com", searchTemplate: template)?.absoluteString,
                       "https://claude.ai/new?q=explain%20https%3A%2F%2Fexample.com")
        XCTAssertEqual(BrowserAddressInput.url(from: "@duckduckgo example.org", searchTemplate: template)?.absoluteString,
                       "https://duckduckgo.com/?q=example.org")
        XCTAssertNil(BrowserAddressInput.url(from: "@claude ", searchTemplate: template))
        XCTAssertNil(BrowserAddressInput.url(from: "@google example.org"))
        XCTAssertEqual(BrowserAddressInput.url(from: "test", searchTemplate: template)?.host(), "www.google.com")
        XCTAssertEqual(BrowserAddressInput.url(from: "localhost:8080?x=1", searchTemplate: template)?.absoluteString,
                       "http://localhost:8080?x=1")
        XCTAssertEqual(BrowserAddressInput.url(from: "nas.local#status", searchTemplate: template)?.absoluteString,
                       "http://nas.local#status")
    }

    func testOnlineSuggestionsOnlyUseEligibleProviderAndText() {
        let template = BrowserAddressInput.defaultSearchTemplate
        for text in ["ab", "123", "localhost", "example.com", "root@server", "http://intranet",
                     "192.168.1", "~/code", "secret=value", "@claude hello", "@chatgpt hello"] {
            XCTAssertNil(BrowserSearch(text, defaultTemplate: template).suggestionURL, text)
        }
        XCTAssertEqual(BrowserSearch("swift ui", defaultTemplate: template).suggestionURL?.host(),
                       "suggestqueries.google.com")
        XCTAssertEqual(BrowserSearch("@duckduckgo swift", defaultTemplate: template).suggestionURL?.host(),
                       "duckduckgo.com")
        XCTAssertNil(BrowserSearch("swift", defaultTemplate: "https://s.test/?q=%s").suggestionURL)
    }

    func testSuggestionResponsesAreBoundedAndTreatedAsSearchText() {
        let search = BrowserSearch("swift", defaultTemplate: BrowserAddressInput.defaultSearchTemplate)
        let data = Data(#"["swift",["Swift"," Swift UI ","swift ui","","example.org","a","b","c","d"],[],{}]"#.utf8)
        XCTAssertEqual(search.suggestions(from: data).phrases, ["Swift UI", "example.org", "a", "b", "c"])
        XCTAssertEqual(BrowserSearch.url(for: "example.org", template: search.template)?.host(), "www.google.com")
        XCTAssertTrue(search.suggestions(from: Data("not JSON".utf8)).phrases.isEmpty)
        XCTAssertTrue(search.suggestions(from: Data("[]".utf8)).phrases.isEmpty)
    }

    func testGoogleAndDuckDuckGoWebsiteResultsWithoutHistory() throws {
        let examples: [(BrowserSearchProvider, String)] = [
            (.google, #"["yout",["youtube","https://www.youtube.com/","youtube tv"],[],[],{"google:suggesttype":["QUERY","NAVIGATION","QUERY"]}]"#),
            (.duckDuckGo, #"[{"phrase":"youtube","isNav":false},{"phrase":"www.youtube.com","isNav":true},{"phrase":"youtube tv"}]"#)
        ]
        for (engine, response) in examples {
            let search = BrowserSearch("yout", defaultTemplate: engine.rawValue)
            let result = search.suggestions(from: Data(response.utf8))
            let site = try XCTUnwrap(result.site)
            XCTAssertEqual(site.absoluteString, "https://www.youtube.com")
            XCTAssertEqual(result.phrases, ["youtube", "youtube tv"])
            XCTAssertEqual(BrowserAddressBar.siteCompletion(for: "YouT", site: site), "YouTube.com")
            XCTAssertEqual(BrowserAddressBar.siteCompletion(for: "www.you", site: site), "www.youtube.com")
            XCTAssertNil(BrowserAddressBar.siteCompletion(for: "you tube", site: site))
            XCTAssertNil(result.domainLookup)
        }
    }

    func testPhraseOnlyProvidersResolveDomainsThroughTheSameEngine() throws {
        let examples: [(BrowserSearchProvider, String, String)] = [
            (.duckDuckGo, #"[{"phrase":"github"}]"#, #"[{"phrase":"github.com"}]"#),
            (.bing, #"{"AS":{"Results":[{"Suggests":[{"Txt":"github"}]}]}}"#,
                    #"{"AS":{"Results":[{"Suggests":[{"Txt":"github.com"}]}]}}"#),
            (.kagi, #"["gith",["github"]]"#, #"["github.",["https://github.com/"]]"#),
            (.startpage, #"["gith",["gith","github"]]"#, #"["github.",["github.com","github.com login"]]"#)
        ]
        for (engine, response, domains) in examples {
            let search = BrowserSearch("gith", defaultTemplate: engine.rawValue)
            let result = search.suggestions(from: Data(response.utf8))
            XCTAssertEqual(result.phrases, ["github"])
            XCTAssertNil(result.site)
            let followUp = try XCTUnwrap(result.domainLookup)
            XCTAssertEqual(followUp.query, "github.")
            XCTAssertEqual(try XCTUnwrap(followUp.suggestionURL).host(), search.suggestionURL?.host())
            let resolved = followUp.suggestions(from: Data(domains.utf8))
            XCTAssertEqual(resolved.site?.absoluteString, "https://github.com")
            XCTAssertNil(resolved.domainLookup)
        }
    }

    func testWebsiteMatchesRejectUnrelatedOrUnsafeTargets() {
        let search = BrowserSearch("git", defaultTemplate: BrowserSearchProvider.duckDuckGo.rawValue)
        for value in ["other.com", "git.example/path", "git.com/login", "git.com?key=value",
                      "git.com@other.com", "git.com:443", "git.local", "git.internal", "git..com",
                      "git.com#fragment", "git.com login", "git.123", "https://http://git.com"] {
            let response = Data(#"[{"phrase":"\#(value)","isNav":true}]"#.utf8)
            XCTAssertNil(search.suggestions(from: response).site, value)
        }
        let result = search.suggestions(from: Data(#"[{"phrase":"github.com","isNav":false}]"#.utf8))
        XCTAssertNil(result.site)
        XCTAssertEqual(result.phrases, ["github.com"])
        let domain = BrowserSearch("github.", defaultTemplate: BrowserSearchProvider.kagi.rawValue)
        XCTAssertNil(domain.suggestions(from: Data(#"["github.",["github.login","github.other.com"]]"#.utf8)).site)
    }

    func testUntypedWebsiteLookupHandlesWhitespaceAndWWWPrefix() {
        let template = BrowserSearchProvider.kagi.rawValue
        let search = BrowserSearch("gith", defaultTemplate: template)
        let result = search.suggestions(from: Data(#"["gith",["  GitHub  "]]"#.utf8))
        XCTAssertEqual(result.domainLookup?.query, "github.")
        let dotted = BrowserSearch("www.github.", defaultTemplate: template)
        let site = dotted.suggestions(from: Data(#"["www.github.",["www.github.com"]]"#.utf8)).site
        XCTAssertEqual(site?.absoluteString, "https://www.github.com")
    }

    func testLateWebsiteCompletionDoesNotReplaceAnEditOrDeletion() {
        var completion = BrowserInlineCompletion()
        let site = URL(string: "https://www.youtube.com")!
        completion.edited(from: "yo", to: "you")
        completion.edited(from: "you", to: "yout")
        XCTAssertFalse(completion.offer("youtube.com", for: "you", site: site))
        XCTAssertTrue(completion.offer("youtube.com", for: "yout", site: site))
        XCTAssertEqual(completion.destination(for: "youtube.com"), site)
        XCTAssertNil(completion.destination(for: "youtube.com/watch"))
        completion.edited(from: "yout", to: "yout")
        XCTAssertFalse(completion.offer("youtube.com", for: "yout", site: site))
        XCTAssertNil(completion.destination(for: "youtube.com"))
        completion.edited(from: "yout", to: "you")
        XCTAssertFalse(completion.offer("youtube.com", for: "you", site: site))
    }

    func testPrivateTabsAndLocalResultsSuppressEveryOnlineEngine() {
        for engine in BrowserSearchProvider.allCases {
            let search = BrowserSearch("gith", defaultTemplate: engine.rawValue)
            XCTAssertFalse(search.canRequestSuggestions(enabled: true, isPrivate: true, hasLocalMatch: false))
            XCTAssertFalse(search.canRequestSuggestions(enabled: false, isPrivate: false, hasLocalMatch: false))
            XCTAssertFalse(search.canRequestSuggestions(enabled: true, isPrivate: false, hasLocalMatch: true))
            XCTAssertEqual(search.canRequestSuggestions(enabled: true, isPrivate: false, hasLocalMatch: false),
                           engine != .chatGPT && engine != .claude)
        }
    }

    func testPastSearchesAreScopedToSelectedEngine() {
        let search = BrowserSearch("swift", defaultTemplate: BrowserAddressInput.defaultSearchTemplate)
        XCTAssertEqual(search.previousQuery(in: URL(string: "https://www.google.com/search?q=Swift+C%2B%2B&lang=en")!), "Swift C++")
        XCTAssertEqual(search.previousQuery(in: URL(string: "https://WWW.Google.COM/search?q=swift+ui")!), "swift ui")
        XCTAssertNil(search.previousQuery(in: URL(string: "https://other.test/search?q=swift")!))
        XCTAssertNil(search.previousQuery(in: URL(string: "https://www.google.com/maps?q=swift")!))
        XCTAssertNil(search.previousQuery(in: URL(string: "https://www.google.com/search?q=other")!))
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
