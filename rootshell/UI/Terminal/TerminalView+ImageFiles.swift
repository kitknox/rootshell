//
//  TerminalView+ImageFiles.swift
//  rootshell
//
//  Whether programs in a pane may show images by naming a file, a temporary
//  file or shared memory on this device (Kitty graphics t=f, t=t, t=s). The
//  terminal's answer tells a program which files exist here, so a remote host
//  may not by default.
//

import Combine
import Foundation
import GhosttyKit

extension Ghostty.TerminalView {
    func setupImageFileAccess() {
        let observer = NotificationCenter.default.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshImageFileAccess() }
        }
        cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
    }

    /// A pane counts by where its programs run; anything not known to be this
    /// device is remote. A local shell a remote host has printed in needs both
    /// settings: a command it left queued or unfinished can still take effect.
    var allowsImageFiles: Bool {
        let store = SettingsStore.shared
        let remote = store.value(Settings.Terminal.imageFilesRemote)
        guard ClipboardReadConsent.source(for: self) == .local,
              let owner = TerminalConnectionOwner.resolve(for: self),
              !owner.hostsRemoteSession else { return remote }
        guard store.value(Settings.Terminal.imageFilesLocal) else { return false }
        return remote || !owner.hasShownRemoteOutput
    }

    /// Apply the setting for where this pane's programs run now.
    func refreshImageFileAccess() {
        // tmux control mode panes only ever take image data inline.
        guard let surface, !isTmuxPane else { return }
        let allowed = allowsImageFiles
        guard allowed != appliedImageFileAccess else { return }
        appliedImageFileAccess = allowed
        ghostty_surface_set_allow_image_files(surface, allowed)
    }
}
