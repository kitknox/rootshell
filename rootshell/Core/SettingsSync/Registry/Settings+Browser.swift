//
//  Settings+Browser.swift
//  rootshell
//
//  Browser defaults: the route and home page used without a profile, content
//  blocking, and privacy.
//

import Foundation

extension BrowserAppearanceMode: SettingValue {}

nonisolated extension Settings {
    enum Browser {
        static let appearanceMode = SettingKey(
            "browser.appearanceMode", default: BrowserAppearanceMode.theme, group: .connections,
            configKey: "browser-appearance-mode",
            title: String(localized: "Browser Appearance", comment: "Setting title"))
        static let homepage = SettingKey(
            "browser.homepage", default: "", group: .connections,
            configKey: "browser-homepage",
            title: String(localized: "Browser Home Page", comment: "Setting title"))
        /// JSON-encoded `BrowserRoute` for pages opened without a profile.
        static let defaultRoute = SettingKey<Data?>(
            "browser.defaultRoute", default: nil, group: .connections,
            title: String(localized: "Browser Route", comment: "Setting title"))
        static let searchTemplate = SettingKey(
            "browser.searchTemplate", default: BrowserAddressInput.defaultSearchTemplate, group: .connections,
            configKey: "browser-search-template",
            title: String(localized: "Browser Search Engine", comment: "Setting title"))
        static let searchSuggestions = SettingKey(
            "browser.searchSuggestions", default: true, group: .connections, policy: .deviceOnly,
            title: String(localized: "Online Search Suggestions", comment: "Browser setting"))
        static let blocksContent = SettingKey(
            "browser.blocksContent", default: true, group: .connections,
            configKey: "browser-content-blocking",
            title: String(localized: "Block Ads and Trackers", comment: "Setting title"))
        static let enabledBlocklists = SettingKey(
            "browser.enabledBlocklists", default: ["oisd-small"], group: .connections,
            title: String(localized: "Blocklists", comment: "Setting title"))
        /// Host rules (VPN routing syntax) blocked on top of the lists.
        static let blockRules = SettingKey(
            "browser.blockRules", default: [String](), group: .connections,
            configKey: "browser-block-hosts",
            title: String(localized: "Blocked Hosts", comment: "Setting title"))
        /// Host rules never blocked.
        static let allowRules = SettingKey(
            "browser.allowRules", default: [String](), group: .connections,
            configKey: "browser-allow-hosts",
            title: String(localized: "Allowed Hosts", comment: "Setting title"))
        static let blocksWebRTC = SettingKey(
            "browser.blocksWebRTC", default: true, group: .connections,
            configKey: "browser-block-webrtc",
            title: String(localized: "Block WebRTC on Routed Pages", comment: "Setting title"))
        /// "host:port=sha256" certificates trusted without a profile.
        static let certificateExceptions = SettingKey(
            "browser.certificateExceptions", default: [String](), group: .connections, policy: .deviceOnly,
            title: String(localized: "Trusted Certificates", comment: "Setting title"))
        /// `BrowserUserAgent.storageValue` for pages opened without a profile.
        static let userAgent = SettingKey(
            "browser.userAgent", default: "standard", group: .connections,
            configKey: "browser-user-agent",
            title: String(localized: "Browser User Agent", comment: "Setting title"))
        static let terminalLinksOpenInBrowser = SettingKey(
            "browser.terminalLinks", default: false, group: .connections,
            configKey: "browser-terminal-links",
            title: String(localized: "Open Terminal Links in rootshell Browser", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            appearanceMode.erased, homepage.erased, defaultRoute.erased, searchTemplate.erased, searchSuggestions.erased,
            blocksContent.erased,
            enabledBlocklists.erased, blockRules.erased, allowRules.erased, blocksWebRTC.erased,
            certificateExceptions.erased, terminalLinksOpenInBrowser.erased, userAgent.erased,
        ]
    }
}
