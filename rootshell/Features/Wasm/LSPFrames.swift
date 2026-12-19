#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os

/// Incremental framing shared by the in-app language services and Vim transport.
nonisolated struct LSPFrames {
    private var pending = Data()
    static let limit = 8 * 1024 * 1024

    static func encode(_ message: [String: Any]) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: message)
        guard payload.count <= limit else { throw ToolError("LSP payload too large") }
        return Data("Content-Length: \(payload.count)\r\n\r\n".utf8) + payload
    }

    mutating func append(_ data: Data) throws -> [[String: Any]] {
        pending.append(data)
        var packets = [[String: Any]]()
        while let separator = pending.range(of: Data("\r\n\r\n".utf8)) {
            let header = String(decoding: pending[..<separator.lowerBound], as: UTF8.self)
            guard let line = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let length = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)),
                  (1...Self.limit).contains(length) else { throw ToolError("Invalid LSP header") }
            let end = separator.upperBound + length
            guard end <= pending.endIndex else { break }
            guard let object = try JSONSerialization.jsonObject(with: pending[separator.upperBound..<end]) as? [String: Any]
                else { throw ToolError("Invalid LSP packet") }
            packets.append(object)
            pending.removeSubrange(..<end)
        }
        guard pending.count <= Self.limit + 8192 else { throw ToolError("Oversized LSP frame") }
        return packets
    }
}
#endif
