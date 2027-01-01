#if !targetEnvironment(macCatalyst)

import Foundation

/// ios_system's less keeps forw()'s first_time flag across invocations. After
/// the first command it treats even a new file as a jump, prints "...skipping..."
/// and pads the first screen. Its quit() also moves to the last row even for -F.
/// Remove this framing before the shell detects cursor controls.
nonisolated struct GitPagerOutput {
    private enum Phase { case starting, firstScreen, paddedScreen, passthrough }
    private static let jump = Data("\r...skipping...\n".utf8)
    private static let clear = Data("\r\u{1b}[0J\u{1b}[".utf8)
    private var phase = Phase.starting
    private var previous: UInt8 = 0x0A
    private var pending = Data()

    mutating func consume(_ chunk: Data, final: Bool = false) -> Data {
        guard phase != .passthrough else { return chunk }
        var bytes = pending.isEmpty ? chunk : pending + chunk
        pending = Data()

        if phase == .starting {
            // less starts with CR. Leave the concurrent-tab bat fallback alone.
            guard bytes.first == 0x0D else {
                phase = .passthrough
                return bytes
            }
            if !final && bytes.count < Self.jump.count && Self.jump.starts(with: bytes) {
                pending = bytes
                return Data()
            }
            let jumped = bytes.starts(with: Self.jump)
            phase = jumped ? .paddedScreen : .firstScreen
            bytes = bytes.dropFirst(jumped ? Self.jump.count : 1)
        }

        var output = Data()
        for index in bytes.indices {
            let byte = bytes[index]
            if byte == 0x0D {
                // A short result ends in LF, or an SGR reset ('m') when the
                // line fills the width. A pager prompt ends in erase-line ('K').
                let tail = bytes[index...]
                if previous == 0x0A || previous == 0x6D,
                   tail.count <= Self.clear.count + 8,
                   Self.clear.starts(with: tail) || tail.starts(with: Self.clear) {
                    if !final {
                        pending = tail
                        return output
                    }
                    if Self.isExitSequence(tail) {
                        if previous != 0x0A { output.append(0x0A) }
                        return output
                    }
                }
                phase = .passthrough
                output.append(tail)
                return output
            }

            // With -R~, real lines (including empty ones) end in SGR reset
            // and LF. Only padding consists of a bare LF.
            if phase == .paddedScreen && previous == 0x0A && byte == 0x0A { continue }
            output.append(byte)
            previous = byte
        }
        return output
    }

    private static func isExitSequence(_ bytes: Data) -> Bool {
        // Clear below the cursor, then move to column 1 of the last row.
        guard bytes.starts(with: clear), bytes.suffix(3) == Data(";1H".utf8) else { return false }
        let row = bytes.dropFirst(clear.count).dropLast(3)
        return UInt16(String(decoding: row, as: UTF8.self)) != nil
    }
}

#endif
