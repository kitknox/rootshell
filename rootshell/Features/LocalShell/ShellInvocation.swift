#if !targetEnvironment(macCatalyst)

import Foundation

/// Parse a shell's own switches once, stopping at the script or command.
/// In particular, noexec must never fall through to normal execution.
nonisolated struct ShellInvocation: Sendable {
    enum Source: Sendable {
        case command(String)
        case file(String)
    }

    let source: Source
    let name: String
    let arguments: [String]
    private(set) var options = ShellOptions()
    private(set) var noExec = false

    /// A terminal is already an interactive shell. With no script to run,
    /// its compatibility flags are a no-op. Process requests stay strict.
    init?(_ argv: [String], forTerminal: Bool = false) throws {
        let shell = argv.first ?? "sh"
        var args = argv.dropFirst()
        var command = false
        while let arg = args.first, !command {
            if arg == "--" {
                args.removeFirst()
                break
            }
            guard arg.hasPrefix("-"), arg != "-" else { break }
            args.removeFirst()
            switch arg {
            case "--noprofile", "--norc", "--login":
                continue // Noninteractive sessions never run startup files.
            default:
                break
            }
            if forTerminal && arg.hasPrefix("--") && args.isEmpty { return nil }
            for flag in arg.dropFirst() {
                switch flag {
                case "l": break
                case "i", "s", "v":
                    guard forTerminal else { throw ShellError.unsupported("shell option -\(flag)") }
                case "c": command = true
                case "e": options.errexit = true
                case "u": options.nounset = true
                case "x": options.xtrace = true
                case "n": noExec = true
                case "o":
                    guard let option = args.popFirst() else { throw ShellError.ioError("-o requires an option name") }
                    switch option {
                    case "pipefail": options.pipefail = true
                    case "errexit": options.errexit = true
                    case "nounset": options.nounset = true
                    case "xtrace": options.xtrace = true
                    case "noexec": noExec = true
                    default: throw ShellError.unsupported("shell option -o \(option)")
                    }
                default:
                    if forTerminal && args.isEmpty && !command { return nil }
                    throw ShellError.unsupported("shell option \(arg)")
                }
            }
        }
        guard let operand = args.popFirst() else {
            if command { throw ShellError.ioError("-c requires a command") }
            return nil
        }
        if command {
            source = .command(operand)
            name = args.popFirst() ?? shell
        } else {
            source = .file(operand)
            name = operand
        }
        arguments = Array(args)
    }
}

#endif
