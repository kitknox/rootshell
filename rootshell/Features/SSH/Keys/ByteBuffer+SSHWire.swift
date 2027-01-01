import Foundation
import NIOCore

/// SSH wire-format writers (RFC 4251 section 5).
extension ByteBuffer {
    /// Write an SSH string (4-byte length prefix + UTF-8 data)
    nonisolated mutating func writeSSHString(_ string: String) {
        let data = string.data(using: .utf8) ?? Data()
        writeInteger(UInt32(data.count))
        writeBytes(data)
    }

    /// Write an SSH buffer (4-byte length prefix + buffer data)
    nonisolated mutating func writeSSHBuffer(_ buffer: ByteBuffer) {
        var buf = buffer
        writeInteger(UInt32(buf.readableBytes))
        writeBuffer(&buf)
    }

    /// Write an SSH MPInt (multi-precision integer)
    /// Format: 4-byte length + data (with leading 0x00 if high bit is set for positive numbers)
    nonisolated mutating func writeSSHMPInt(_ data: Data) {
        var bytes = Array(data)

        // Remove leading zeros (except if it makes the number negative)
        while bytes.count > 1 && bytes[0] == 0 && (bytes[1] & 0x80) == 0 {
            bytes.removeFirst()
        }

        // Add leading zero if high bit is set (to indicate positive number)
        if !bytes.isEmpty && (bytes[0] & 0x80) != 0 {
            bytes.insert(0, at: 0)
        }

        // Write length and data
        writeInteger(UInt32(bytes.count))
        writeBytes(bytes)
    }
}
