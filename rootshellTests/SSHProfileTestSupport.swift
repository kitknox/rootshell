import Foundation

// The unhosted bundle has no SSH session, key inventory, browser or tssh transport.
enum SSHConnectionFailure { case refused }
struct KeyResolutionHint: Codable, Hashable, Sendable { var keyName: String }
struct BrowserProfileConfig: Codable, Hashable, Sendable { var homepageURL: URL? }
enum TrzszConfig { enum TransportMode { case preferred, quic, kcp } }
