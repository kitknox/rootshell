@testable import rootshell
import Foundation
import CryptoKit
import NIOCore
import NIOPosix
import NIOSSH
import NIOEmbedded
import YubiKit
import os
@preconcurrency import Citadel

// Run with test_security_key_auth.sh. No hardware, Keychain or SSH server required.
@main struct SecurityKeyAuthTests {
    @MainActor static func main() async throws {
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { fatalError("Authentication tests timed out") }
        try await testDeviceSelection()
        await testUSBDrain()
        try await testRetryPolicy()
        try await testLazyFallbacks()
    }

    static func testDeviceSelection() async throws {
        typealias USB = SecurityKeyUSBConnection
        let first = USB.Device(id: 101, label: "Identical keys")
        let second = USB.Device(id: 102, label: first.label)
        let never = AsyncStream<USB.Device>.makeStream()
        defer { never.continuation.finish() }

        do {
            _ = try await USB.choose(from: [], manual: never.stream) { _ in fatalError("No attached keys") }
            fatalError("Unexpected selection")
        } catch SecurityKeyFailure.unavailable {}
        let single = try await USB.choose(from: [first], manual: never.stream) { _ in
            fatalError("A single key needs no selection touch")
        }
        precondition(single == first)

        let touched = try await USB.choose(from: [first, second], manual: never.stream) { device in
            if device == first { try? await Task.sleep(for: .seconds(30)); return false }
            return true
        }
        precondition(touched == second)
        precondition(touched.match(in: [second, first], registryID: { $0.id }) == second)
        precondition(touched.match(in: [first], registryID: { $0.id }) == nil, "Never substitute another key")

        let manual = AsyncStream<USB.Device>.makeStream()
        manual.continuation.yield(USB.Device(id: 103, label: first.label))
        manual.continuation.yield(first)
        manual.continuation.finish()
        let picked = try await USB.choose(from: [first, second], manual: manual.stream) { _ in false }
        precondition(picked == first)

        let waiting = AsyncStream<USB.Device>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let selection = Task {
            try await USB.choose(from: [first, second], manual: waiting.stream) { _ in
                started.continuation.yield()
                try? await Task.sleep(for: .seconds(30))
                return true // A late touch must not override cancellation.
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        selection.cancel()
        do {
            _ = try await selection.value
            fatalError("Cancellation must not select a key")
        } catch is CancellationError {
        } catch SecurityKeyFailure.cancelled {}
        waiting.continuation.finish()
        started.continuation.finish()
        print("Passed USB selection, manual fallback, disconnection and cancellation checks")
    }

    static func testUSBDrain() async {
        let completed = AsyncStream<CTAP2.Status<Void>>.makeStream()
        completed.continuation.yield(.waitingForUser(cancel: { fatalError("Cancelled the winning key") }))
        completed.continuation.yield(.finished(()))
        completed.continuation.finish()
        let touched = await SecurityKeyUSBConnection.drainSelection(completed.stream)
        precondition(touched)

        // Manual choice cancels selection before the first keepalive.
        let statuses = AsyncThrowingStream<CTAP2.Status<Void>, Error>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let done = OSAllocatedUnfairLock(initialState: false)
        let reader = Task {
            let selected = await SecurityKeyUSBConnection.drainSelection(statuses.stream)
            done.withLock { $0 = true }
            return selected
        }
        reader.cancel()
        statuses.continuation.yield(.processing)
        statuses.continuation.yield(.waitingForUser(cancel: { cancelled.continuation.yield() }))
        var writes = cancelled.stream.makeAsyncIterator()
        _ = await writes.next()
        precondition(!done.withLock { $0 }, "HID closed before the cancel response")
        statuses.continuation.finish(throwing: CancellationError())
        let selected = await reader.value
        precondition(!selected)
        cancelled.continuation.finish()
        print("Passed cancellation before the first keepalive and final response drain")
    }

    @MainActor static func pamAttempt(
        on loop: EventLoop, offersPassword: Bool = false,
        onChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> SSHAuthAttempt {
        let config = SSHConfig(host: "pam.invalid", username: "test", password: "saved")
        let auth = try await SSHConnectionHelper.buildAuthMethod(for: config, onKeyboardInteractiveChallenge: onChallenge)
        func nextOffer() async throws -> NIOSSHUserAuthenticationOffer? {
            let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            loop.execute {
                auth.method.nextAuthenticationType(
                    availableMethods: offersPassword ? [.password, .keyboardInteractive] : .keyboardInteractive,
                    nextChallengePromise: promise
                )
            }
            return try await promise.futureResult.get()
        }
        guard case .some(.none) = try await nextOffer()?.offer else { fatalError("Missing none probe") }
        if offersPassword {
            guard case .password? = try await nextOffer()?.offer else { fatalError("Expected password first") }
            // Reject the password and advertise the same methods again.
        }
        guard case .keyboardInteractive? = try await nextOffer()?.offer else { fatalError("Expected PAM") }
        return auth
    }

    static func answer(_ prompt: String, using auth: SSHAuthAttempt, on loop: EventLoop) async throws -> [String] {
        let promise = loop.makePromise(of: [String].self)
        loop.execute {
            auth.method.respondToKeyboardInteractiveChallenge(
                name: "", instruction: "", prompts: [.init(prompt: prompt, echo: false)], responsePromise: promise
            )
        }
        return try await promise.futureResult.get()
    }

    @MainActor static func testPAMPassword(on loop: EventLoop) async throws {
        let headless = try await pamAttempt(on: loop)
        let responses = try await answer("Password: ", using: headless, on: loop)
        precondition(responses == ["saved"])
        let rejected = try await pamAttempt(on: loop, offersPassword: true)
        for (auth, prompt) in [(headless, "Verification code: "), (rejected, "Password: ")] {
            do {
                _ = try await answer(prompt, using: auth, on: loop)
                fatalError("Never automatically submit a password twice")
            } catch is KeyboardInteractiveCancelledError {}
        }

        let interactive = try await pamAttempt(on: loop) { challenge in
            precondition(challenge.prompts.count == 1 && challenge.prompts[0].label.contains("Verification"))
            return ["123456"]
        }
        let password = try await answer("Password: ", using: interactive, on: loop)
        let code = try await answer("Verification code: ", using: interactive, on: loop)
        precondition(password == ["saved"] && code == ["123456"])
        print("Passed PAM-only password, rejected password and second-factor checks")
    }

    @MainActor static func testAbandonedPrompt(on loop: EventLoop, closeChannel: Bool) async throws {
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).get()
        let events = AsyncStream<String>.makeStream()
        let auth = try await pamAttempt(on: loop) { _ in
            events.continuation.yield("presented")
            do { try await Task.sleep(for: .seconds(30)) } catch is CancellationError {
                events.continuation.yield("withdrawn")
            } catch { fatalError("Unexpected prompt failure") }
            return nil
        }
        auth.lifetime?.observe(channel)
        let attempt = Task {
            try await auth.duringHandshake {
                try await answer("Verification code: ", using: auth, on: loop)
            }
        }
        var iterator = events.stream.makeAsyncIterator()
        let presented = await iterator.next()
        precondition(presented == "presented")
        if closeChannel { _ = try await channel.finish() } else { attempt.cancel() }
        do {
            _ = try await attempt.value
            fatalError("Abandoned prompt should fail")
        } catch is CancellationError {}
        let withdrawn = await iterator.next()
        precondition(withdrawn == "withdrawn")
        if !closeChannel { _ = try await channel.finish() }
        print("Passed prompt withdrawal on " + (closeChannel ? "channel close" : "task cancellation"))
    }

    @MainActor static func testFallbackErrors(on loop: EventLoop) async throws {
        let missing = try await SSHConnectionHelper.loadFallback(keyID: UUID()) {
            throw SSHKeyManager.LoadError.keyNotFound
        }
        precondition(missing == nil)
        let failures: [Error] = [
            SSHKeyManager.LoadError.authenticationCancelled, KeychainManager.KeychainError.authenticationFailed,
            ManagedCertificateError.reauthenticationRequired(keyID: UUID(), keyName: "test", identity: nil, issuer: "test"),
            CancellationError()
        ]
        for failure in failures {
            let delegate = MultiKeyAuthDelegate(username: "test", candidates: [], fallbacks: [
                { try await SSHConnectionHelper.loadFallback(keyID: UUID()) { throw failure } },
                { fatalError("A failed prompt must not advance to another key") }
            ])
            let wrapped = KeyboardInteractiveAuthDelegate(
                username: "test", sessionName: "test", inner: delegate,
                onChallenge: { _ in fatalError("Unexpected OTP") }
            )
            let auth = SSHAuthenticationMethod.custom(wrapped)
            let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            loop.execute {
                auth.nextAuthenticationType(availableMethods: [.publicKey, .keyboardInteractive], nextChallengePromise: promise)
            }
            do {
                _ = try await promise.futureResult.get()
                fatalError("Unexpected fallback after a failed prompt")
            } catch {
                precondition(error.localizedDescription == failure.localizedDescription)
                precondition(InitialConnectRetry.isPermanentConnectErrorApp(error))
                precondition(ReconnectionManager.isPermanentFailure(error, treatAuthErrorsAsPermanent: false))
            }
        }
        print("Passed explicit failure propagation through Citadel and keyboard-interactive")
    }

    @MainActor static func testAbandonedUnlock(on loop: EventLoop, closeChannel: Bool) async throws {
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).get()
        let started = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let returned = AsyncStream<Bool>.makeStream()
        let delegate = MultiKeyAuthDelegate(username: "test", candidates: [], fallbacks: [
            {
                // Model a shared biometric prompt that ignores cancellation.
                await withCheckedContinuation { started.continuation.yield($0) }
                returned.continuation.yield(Task.isCancelled)
                if closeChannel {
                    // A successful late unlock must not become a signing offer.
                    return SSHAuthKeyCandidate(variant: .nioSSH(NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())))
                }
                return nil
            },
            { fatalError("Late completion advanced to another fallback") }
        ])
        let auth = SSHAuthAttempt(.custom(delegate), lifetime: delegate.lifetime)
        delegate.lifetime.observe(channel)
        let attempt = Task {
            try await auth.duringHandshake {
                let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
                loop.execute {
                    auth.method.nextAuthenticationType(availableMethods: .publicKey, nextChallengePromise: promise)
                }
                _ = try await promise.futureResult.get()
            }
        }
        var requests = started.stream.makeAsyncIterator()
        let resume = await requests.next()!
        if closeChannel { _ = try await channel.finish() } else { attempt.cancel() }
        do {
            try await attempt.value
            fatalError("Abandoned challenge should fail before unlock returns")
        } catch is CancellationError {}
        resume.resume()
        var results = returned.stream.makeAsyncIterator()
        let cancelled = await results.next()
        precondition(cancelled == true)
        try await loop.submit {}.get()
        if !closeChannel { _ = try await channel.finish() }
        print("Passed abandoned unlock on " + (closeChannel ? "channel close" : "task cancellation"))
    }

    @MainActor static func testRetryPolicy() async throws {
        let errors: [Error] = [
            SecurityKeyFailure.cancelled, SecurityKeyFailure.pinRejected(2), SecurityKeyFailure.blocked,
            SecurityKeyFailure.failed, SecurityKeyFailure.busy, SecurityKeyFailure.disconnected,
            SecurityKeyFailure.unavailable, SecurityKeyFailure.timeout, AppleFIDO2Error.domainAssociation,
            AppleFIDO2Error.cancelled, YubiKeyError.pinIncorrect(attemptsRemaining: 1),
            SSHKeyManager.LoadError.authenticationCancelled,
            SSHJumpError.targetConnectionFailed(host: "target", underlying:
                SSHJumpError.jumpConnectionFailed(host: "proxy", underlying: SecurityKeyFailure.pinRejected(1)))
        ]
        let policy = InitialConnectRetry.AttemptPolicy(timeout: .seconds(1), backoffBefore: .zero)
        let config = InitialConnectRetry.Config(attempts: Array(repeating: policy, count: 3))
        let classify = InitialConnectRetry.isPermanentConnectErrorApp
        for error in errors {
            var attempts = 0
            do {
                try await InitialConnectRetry.run(config: config, label: "test", isPermanent: classify) { _, _ -> Void in
                    attempts += 1
                    throw error
                }
                fatalError("unexpected success")
            } catch let actual {
                precondition(attempts == 1, "Retried \(error)")
                precondition(actual.localizedDescription == error.localizedDescription)
                precondition(ReconnectionManager.isPermanentFailure(actual, treatAuthErrorsAsPermanent: false))
            }
        }
        let attempts = try await InitialConnectRetry.run(config: config, label: "test", isPermanent: classify) { attempt, _ in
            if attempt < 3 { throw URLError(.timedOut) }
            return attempt
        }
        precondition(attempts == 3)
        print("Passed security key failure checks, jump host propagation and transient retry")
    }

    @MainActor static func testLazyFallbacks() async throws {
        let key = SSHAuthKeyCandidate(variant: .nioSSH(NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())))
        var loads = [Int]()
        let delegate = MultiKeyAuthDelegate(username: "test", candidates: [key], fallbacks: [
            { loads.append(1); return nil },
            { loads.append(2); return key },
            { loads.append(3); return key }
        ])
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let loop = group.next()
        func offer(_ methods: NIOSSHAvailableUserAuthenticationMethods) async throws -> Bool {
            let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            loop.execute { [bits = methods.rawValue] in
                delegate.nextAuthenticationType(availableMethods: .init(rawValue: bits), nextChallengePromise: promise)
            }
            return try await promise.futureResult.get() != nil
        }
        let first = try await offer(.publicKey)
        precondition(first && loads.isEmpty)
        let noKey = try await offer(.keyboardInteractive)
        precondition(!noKey && loads.isEmpty)
        let second = try await offer(.publicKey)
        precondition(second && loads == [1, 2])
        let third = try await offer(.publicKey)
        precondition(third && loads == [1, 2, 3])
        let end = try await offer(.publicKey)
        precondition(!end && loads == [1, 2, 3])
        try await testPAMPassword(on: loop)
        try await testAbandonedPrompt(on: loop, closeChannel: false)
        try await testAbandonedPrompt(on: loop, closeChannel: true)
        try await testFallbackErrors(on: loop)
        try await testAbandonedUnlock(on: loop, closeChannel: false)
        try await testAbandonedUnlock(on: loop, closeChannel: true)
        try await group.shutdownGracefully()
        print("Passed lazy unlock, missing fallback, key order, non-public-key and exhaustion checks")
    }
}
