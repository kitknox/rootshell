//
//  InitialConnectRetry+AppErrors.swift
//  rootshell
//
//  Main-app-only extension layering app error types (SSHError, SSHJumpError,
//  TrzszError) onto the shared `isPermanentConnectError` base. Lives in the
//  main app target only — the VPN extension uses the shared base classifier
//  directly because it doesn't see these types.
//

import Foundation

extension InitialConnectRetry {

    /// A fresh attempt can request another PIN, consume another retry on the
    /// authenticator, or reopen a system sheet the user just cancelled.
    static func isPermanentCredentialFailure(_ error: Error) -> Bool {
        switch error {
        case is CancellationError, is SecurityKeyFailure, is AppleFIDO2Error, is YubiKeyError, is SecureEnclaveBiometricFailure:
            return true
        // A protected key may fail local authentication before the signer runs.
        case KeychainManager.KeychainError.authenticationCancelled,
             KeychainManager.KeychainError.authenticationFailed,
             ManagedCertificateError.reauthenticationRequired,
             SSHKeyManager.LoadError.authenticationCancelled,
             SSHKeyManager.LoadError.authenticationFailed,
             SSHKeyManager.LoadError.authenticationUnavailable,
             SSHKeyManager.LoadError.nativeSecurityKeyUnavailable:
            return true
        case SSHJumpError.jumpConnectionFailed(_, let underlying),
             SSHJumpError.targetConnectionFailed(_, let underlying):
            return isPermanentCredentialFailure(underlying)
        default:
            return false
        }
    }

    /// App-side classifier: shared base + app-only error types.
    /// Use as `isPermanent: InitialConnectRetry.isPermanentConnectErrorApp`.
    static func isPermanentConnectErrorApp(_ error: Error) -> Bool {
        if isPermanentConnectError(error) || isPermanentCredentialFailure(error) { return true }

        // App-side host-key-rejection error (separate from Citadel's InvalidHostKey)
        if error is HostKeyRejectedError { return true }

        // Legacy-encrypted key with no local passphrase — retry can't help;
        // the user must unlock the key once in Settings → SSH Keys.
        if case SSHKeyManager.LoadError.legacyKeyNeedsUnlock = error { return true }

        if let ssh = error as? SSHError, ssh.isAuthenticationRelated { return true }

        // The user cancelled the keyboard-interactive sheet; a retry would
        // just ask again.
        if error is KeyboardInteractiveCancelledError { return true }

        if let jump = error as? SSHJumpError {
            switch jump {
            case .authenticationFailed, .hostKeyRejected:
                return true
            case .jumpConnectionFailed(_, let underlying), .targetConnectionFailed(_, let underlying):
                return underlying is KeyboardInteractiveCancelledError
            default:
                return false
            }
        }

        // "Saved password not found" surfaces from buildAuthMethod before any
        // TCP connection is attempted — retry won't help.
        if let trzsz = error as? TrzszError,
           case .sshConnectionFailed(let reason) = trzsz,
           reason.localizedCaseInsensitiveContains("password not found") {
            return true
        }

        return false
    }
}
