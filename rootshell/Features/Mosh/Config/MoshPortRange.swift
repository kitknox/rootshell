import Foundation

/// A single mosh-server UDP port or an inclusive low:high pair.
/// Store the pair atomically in settings and in the profile JSON envelope.
nonisolated struct MoshPortRange: RawRepresentable, Codable, Hashable, Sendable {
    static let standard = MoshPortRange(60000...61000)
    let ports: ClosedRange<Int>

    private init(_ ports: ClosedRange<Int>) {
        self.ports = ports
    }

    init?(low: Int, high: Int) {
        guard low >= 1024, low <= high, high <= 65535 else { return nil }
        self.init(low...high)
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let first = parts.first, let last = parts.last,
              let low = Int(first), let high = Int(last) else { return nil }
        self.init(low: low, high: high)
    }

    /// Blank input inherits the default. Keep incomplete edits distinct from a reset.
    enum Input: Equatable {
        case inherit, invalid, range(MoshPortRange)

        init(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self = .inherit
            } else if let range = MoshPortRange(rawValue: trimmed) {
                self = .range(range)
            } else {
                self = .invalid
            }
        }
    }

    var rawValue: String {
        ports.lowerBound == ports.upperBound
            ? String(ports.lowerBound)
            : "\(ports.lowerBound):\(ports.upperBound)"
    }
}
