//
//  ConnectionPane.swift
//  rootshell
//
//  What tabs, the session census and prompts need from a non-terminal pane
//  that carries a connection: Screen Sharing, KVM and browser panes.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import UIKit

@MainActor
protocol ClientOwnedPane: SplitPaneView {}

@MainActor
protocol ConnectionPane: ClientOwnedPane {
    var windowId: String { get }
    var sourceProfileID: UUID? { get }
    var userOverrideTitle: String? { get set }
    /// Fallback title and overlay subtitle.
    var paneDisplayName: String { get }
    var connectionConfig: ConnectionConfig { get }
    var connectionInfo: ConnectionInfo? { get }
    /// Emits the current title, then every change.
    var displayTitlePublisher: AnyPublisher<String, Never> { get }
    /// What the window saves for this pane; nil keeps it out of restore.
    var persistableConnectionConfig: ConnectionConfig? { get }
}

extension ConnectionPane {
    /// What the window saves for this pane; nil keeps it out of restore.
    var persistableConnectionConfig: ConnectionConfig? { connectionConfig }
}
