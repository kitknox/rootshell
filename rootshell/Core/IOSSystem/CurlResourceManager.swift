import Foundation
import os

/// Manages curl resources (CA certificates) for the local shell
/// Keeps the user's home directory copy of the bundled cacert.pem CA certificate bundle current
/// Note: Curl TLS is only needed on iOS/iPadOS - Mac Catalyst uses system certificates
@MainActor
final class CurlResourceManager {
    static let shared = CurlResourceManager()

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "CurlResourceManager")

    private init() {}

    private var bundledCA: URL? {
        Bundle.main.url(forResource: "cacert", withExtension: "pem", subdirectory: "curl")
    }

    /// Sets up curl resources
    /// This copies the bundled cacert.pem to ~/.curl/cacert.pem for TLS/HTTPS support
    func setupResources() {
        #if targetEnvironment(macCatalyst)
        // Mac Catalyst uses system certificates - skip setup
        Self.logger.debug("Skipping curl resource setup on Mac Catalyst")
        return
        #else

        guard let cacertSource = bundledCA else {
            Self.logger.warning("cacert.pem not found in bundle")
            return
        }

        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            Self.logger.error("Failed to get Documents directory")
            return
        }

        let curlDir = documentsURL.appendingPathComponent(".curl")

        // Create .curl directory if needed
        if !fileManager.fileExists(atPath: curlDir.path) {
            do {
                try fileManager.createDirectory(at: curlDir, withIntermediateDirectories: true)
                Self.logger.info("Created .curl directory at \(curlDir.path)")
            } catch {
                Self.logger.error("Failed to create .curl directory: \(error.localizedDescription)")
                return
            }
        }

        // Refresh ~/.curl/cacert.pem whenever it differs from the bundle, so app updates carry CA distrusts
        let cacertDest = curlDir.appendingPathComponent("cacert.pem")
        if !fileManager.contentsEqual(atPath: cacertSource.path, andPath: cacertDest.path) {
            do {
                if fileManager.fileExists(atPath: cacertDest.path) {
                    try fileManager.removeItem(at: cacertDest)
                }
                try fileManager.copyItem(at: cacertSource, to: cacertDest)
                Self.logger.info("Copied cacert.pem to \(cacertDest.path)")
            } catch {
                Self.logger.error("Failed to copy cacert.pem: \(error.localizedDescription)")
            }
        }

        Self.logger.info("Curl resource setup complete")
        #endif
    }

    /// Use the signed resource as the session default even if the shell copy
    /// could not be refreshed. Explicit curl options and user exports still win.
    var cacertPath: String? {
        #if targetEnvironment(macCatalyst)
        return nil
        #else
        return bundledCA?.path
        #endif
    }
}
