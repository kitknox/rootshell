//
//  RexGatewayWatch.swift
//  rootshell
//
//  Notices when the SSH connection carrying a Rex connection has gone silent
//  and has it dialed again. Only for a plain SSH pane: tssh outlasts an
//  outage by itself, and nothing dials what the local shell started. The
//  judgement is `RexLinkWatch`'s; this gives it eyes and hands.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

@MainActor
final class RexGatewayWatch {
    private weak var controller: RexController?
    private var link = RexLinkWatch(at: .now)
    private weak var watched: CitadelSSHSession?
    private var task: Task<Void, Never>?

    init(controller: RexController) {
        self.controller = controller
        task = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.isWaiting == true ? .milliseconds(500) : .seconds(2))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                if last.duration(to: now) > .seconds(7) { self.link.wasSuspended(at: now) }
                last = now
                self.look(at: now)
            }
        }
    }

    deinit { task?.cancel() }

    func stop() { task?.cancel() }

    private var isWaiting: Bool { link.awaitsSSH || controller?.waitingSince != nil }

    /// The session to watch, with nothing left over from another one.
    private func session(at now: ContinuousClock.Instant) -> CitadelSSHSession? {
        let session = controller?.carrier
        if watched !== session {
            watched = session
            link.startOver(at: now)
        }
        return session?.isEstablished == true ? session : nil
    }

    /// Something happened that connections often do not survive.
    func check(_ occasion: RexLinkPolicy.Occasion) {
        let now = ContinuousClock.now
        guard let session = session(at: now), link.check(occasion, at: now) else { return }
        ask(session)
        controller?.channel?.probe()
    }

    private func ask(_ session: CitadelSSHSession) {
        let asked = ContinuousClock.now
        link.asked(at: asked)
        session.askForSignOfLife { [weak self] in self?.link.answered(askedAt: asked, at: .now) }
    }

    private func look(at now: ContinuousClock.Instant) {
        guard let controller, let session = session(at: now) else {
            link.startOver(at: now)
            return
        }
        guard !Ghostty.isAppBackgroundedAtomic else {
            link.wasSuspended(at: now)
            return
        }
        let channel = controller.channel
        let steps = link.look(.init(
            now: now, waitingSince: controller.waitingSince, isStream: !controller.isConnecting,
            streamHeard: channel?.lastHeard, sshHeard: session.lastReceived,
            roundTrip: [session.roundTrip, channel?.roundTrip].compactMap { $0 }.max()))
        for step in steps {
            switch step {
            case .ask:
                ask(session)
            case .showWaiting:
                if controller.isActive { controller.link.suspect(.unanswered) }
            case .hideWaiting:
                // Without a connection the pill tells of its return instead.
                if controller.isActive { controller.link.confirm() }
            case .reopenStream:
                RexController.logger.warning("rex stream does not answer, the ssh connection does")
                channel?.abort()
            case .redial:
                RexController.logger.warning("no answer over ssh, dialing again")
                // False with auto-reconnect off.
                guard !session.reconnect() else { break }
                link.abandoned(at: now)
                controller.gatewayWentSilent()
            case .resume:
                controller.gatewayAnswered()
            }
        }
    }
}
