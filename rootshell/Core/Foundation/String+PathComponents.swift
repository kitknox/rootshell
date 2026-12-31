import Foundation

nonisolated extension String {
    /// Split on the slash bytes the kernel sees, keeping empty parts. Splitting a String goes by
    /// grapheme cluster, where a neighboring scalar can hide a slash. Use this on untrusted paths.
    var slashSeparatedComponents: [String] {
        utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
    }
}
