import Foundation

nonisolated extension Dictionary {
    /// Keeps the first value for a repeated key, where
    /// `uniqueKeysWithValues` would trap. Peer-reported ids can repeat.
    init<S: Sequence>(firstWins pairs: S) where S.Element == (Key, Value) {
        self.init(pairs, uniquingKeysWith: { first, _ in first })
    }
}
