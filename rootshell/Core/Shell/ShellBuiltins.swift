#if !targetEnvironment(macCatalyst)

import Foundation

/// Built-in shell commands that must be handled by the interpreter
/// (they affect interpreter state or can't be delegated to ios_system).
///
/// Each builtin is a function: `(args, environment, interpreter) throws -> Int32`
nonisolated enum ShellBuiltins {
    typealias Builtin = ([String], ShellEnvironment, ShellInterpreter) throws -> Int32

    /// Look up a builtin by command name. Returns nil if not a builtin.
    static func lookup(_ name: String) -> Builtin? {
        switch name {
        case "true":       return builtinTrue
        case "false":      return builtinFalse
        case ":":          return builtinColon
        case "echo":       return builtinEcho
        case "printf":     return builtinPrintf
        case "test":       return builtinTest
        case "[":          return builtinBracket
        case "export":     return builtinExport
        case "unset":      return builtinUnset
        case "local":      return builtinLocal
        case "return":     return builtinReturn
        case "break":      return builtinBreak
        case "continue":   return builtinContinue
        case "exit":       return builtinExit
        case "shift":      return builtinShift
        case "set":        return builtinSet
        case "read":       return builtinRead
        case "sleep":      return builtinSleep
        case "trap":       return builtinTrap
        case "eval":       return builtinEval
        case "source", ".": return builtinSource
        case "type":       return builtinType
        case "let":        return builtinLet
        case "cd":         return builtinCd
        case "pwd":        return builtinPwd
        case "jobs":       return builtinJobs
        case "wait":       return builtinWait
        case "clear":      return builtinClear
        default:           return nil
        }
    }

    /// Builtins that must go through the shell interpreter because ios_system
    /// doesn't provide them. Commands like `cd`, `echo`, `export` are handled by
    /// ios_system natively, so they're excluded.
    private static let interpreterOnlyBuiltins: Set<String> = [
        "sleep", "printf", "test", "[", "read", "true", "false", ":",
        "local", "return", "break", "continue", "shift", "set",
        "trap", "eval", "type", "let", "jobs", "wait", "clear"
    ]

    /// Check if a command name is a builtin that only works through the interpreter
    /// (not available via ios_system).
    static func isInterpreterOnly(_ name: String) -> Bool {
        interpreterOnlyBuiltins.contains(name)
    }

    // MARK: - Simple Builtins

    static func builtinTrue(_: [String], _ env: ShellEnvironment, _: ShellInterpreter) -> Int32 { 0 }
    static func builtinFalse(_: [String], _ env: ShellEnvironment, _: ShellInterpreter) -> Int32 { 1 }
    static func builtinColon(_: [String], _ env: ShellEnvironment, _: ShellInterpreter) -> Int32 { 0 }

    // MARK: - clear

    /// Keeps scrollback, like Ctrl-L. `reset` is the command that drops it.
    static let clearScreenSequence = "\u{1b}[2J\u{1b}[H"

    static func builtinClear(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) -> Int32 {
        // -x asks to keep scrollback, which is already the behavior.
        guard args.allSatisfy({ $0 == "-x" }) else {
            interp.writeErrorLine("usage: clear [-x]")
            return 1
        }
        interp.writeString(clearScreenSequence)
        return 0
    }

    // MARK: - echo

    static func builtinEcho(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) -> Int32 {
        var newline = true
        var interpretEscapes = false
        var startIdx = 0

        // Parse flags
        while startIdx < args.count {
            let arg = args[startIdx]
            if arg == "-n" {
                newline = false
                startIdx += 1
            } else if arg == "-e" {
                interpretEscapes = true
                startIdx += 1
            } else if arg == "-E" {
                interpretEscapes = false
                startIdx += 1
            } else if arg == "-ne" || arg == "-en" {
                newline = false
                interpretEscapes = true
                startIdx += 1
            } else {
                break
            }
        }

        let output = args[startIdx...].joined(separator: " ")

        guard interpretEscapes else {
            if newline { interp.writeLine(output) } else { interp.writeString(output) }
            return 0
        }

        var (bytes, stopped) = processEscapesWithStop(output)
        if newline && !stopped { bytes.append(0x0A) }
        interp.writeData(bytes)
        return 0
    }

    /// Process C-style escape sequences in a string (index-based so octal/hex
    /// sequences can be scanned with lookahead). Returns raw bytes, since
    /// `\NNN` and `\xHH` each name one byte, and whether a `\c` was seen.
    static func processEscapesWithStop(_ s: String) -> (Data, Bool) {
        let chars = Array(s)
        var result = Data()
        var i = 0
        while i < chars.count {
            guard chars[i] == "\\", i + 1 < chars.count else {
                result.append(contentsOf: chars[i].utf8)
                i += 1
                continue
            }
            let next = chars[i + 1]
            i += 2
            switch next {
            case "n":  result.append(0x0A)
            case "t":  result.append(0x09)
            case "r":  result.append(0x0D)
            case "\\": result.append(0x5C)
            case "a":  result.append(0x07) // bell
            case "b":  result.append(0x08) // backspace
            case "f":  result.append(0x0C) // form feed
            case "v":  result.append(0x0B) // vertical tab
            case "e":  result.append(0x1B) // escape
            case "c":  return (result, true) // stop all further output
            case "0":
                // Octal: \0NNN (up to 3 digits)
                let value = readEscapeDigits(chars, &i, radix: 8, limit: 3) ?? 0
                result.append(UInt8(truncatingIfNeeded: value))
            case "x":
                // Hex: \xHH (up to 2 digits)
                if let value = readEscapeDigits(chars, &i, radix: 16, limit: 2) {
                    result.append(UInt8(value))
                } else {
                    result.append(contentsOf: "\\x".utf8)
                }
            default:
                result.append(0x5C)
                result.append(contentsOf: next.utf8)
            }
        }
        return (result, false)
    }

    // MARK: - printf

    static func builtinPrintf(_ args: [String], _ env: ShellEnvironment,
                               _ interp: ShellInterpreter) throws -> Int32 {
        guard let format = args.first else {
            interp.writeErrorLine("printf: usage: printf format [arguments]")
            return 1
        }

        let fmtArgs = Array(args.dropFirst())
        // Stops at a chunk boundary on Ctrl-C, a closed pipe or a full capture.
        try formatPrintf(format, args: fmtArgs) {
            interp.writeData($0)
            try interp.checkCancelled()
        }
        return 0
    }

    /// printf with `%[flags][width][.precision]conversion` support for
    /// s c b d i u o x X e E f g G %. POSIX format reuse: the format string
    /// repeats until all arguments are consumed. Output streams to `emit` in
    /// chunks so repeated huge fields never pile up in memory. Output is raw
    /// bytes: `\342\234\273` must reach the terminal as one UTF-8 character.
    private static func formatPrintf(_ format: String, args: [String],
                                     emit: (Data) throws -> Void) rethrows {
        var result = Data()
        var argIdx = 0

        repeat {
            let consumedBefore = argIdx
            try formatPrintfOnce(format, args: args, argIdx: &argIdx, into: &result, emit: emit)
            // Reuse the format only while it consumes arguments (guards
            // against infinite loops on argument-free formats).
            if argIdx == consumedBefore { break }
        } while argIdx < args.count

        if !result.isEmpty { try emit(result) }
    }

    private static func formatPrintfOnce(_ format: String, args: [String],
                                         argIdx: inout Int, into result: inout Data,
                                         emit: (Data) throws -> Void) rethrows {
        let chars = Array(format)
        var i = 0

        func nextArg() -> String {
            defer { argIdx += 1 }
            return argIdx < args.count ? args[argIdx] : ""
        }

        while i < chars.count {
            if result.count >= printfFieldLimit {
                try emit(result)
                result = Data()
            }
            let c = chars[i]

            if c == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                switch next {
                case "n": result.append(0x0A); i += 2
                case "t": result.append(0x09); i += 2
                case "r": result.append(0x0D); i += 2
                case "\\": result.append(0x5C); i += 2
                case "a": result.append(0x07); i += 2
                case "b": result.append(0x08); i += 2
                case "f": result.append(0x0C); i += 2
                case "v": result.append(0x0B); i += 2
                case "e": result.append(0x1B); i += 2
                case "x":
                    i += 2
                    if let value = readEscapeDigits(chars, &i, radix: 16, limit: 2) {
                        result.append(UInt8(value))
                    } else {
                        result.append(contentsOf: "\\x".utf8)
                    }
                default:
                    i += 1
                    // printf octal is \NNN (no leading 0 required); one byte.
                    if let value = readEscapeDigits(chars, &i, radix: 8, limit: 3) {
                        result.append(UInt8(truncatingIfNeeded: value))
                    } else {
                        result.append(0x5C)
                        result.append(contentsOf: next.utf8)
                        i += 1
                    }
                }
                continue
            }

            guard c == "%" else {
                result.append(contentsOf: c.utf8)
                i += 1
                continue
            }
            i += 1
            guard i < chars.count else {
                result.append(0x25)
                break
            }

            if chars[i] == "%" {
                result.append(0x25)
                i += 1
                continue
            }

            // flags
            var flagMinus = false, flagZero = false, flagPlus = false, flagSpace = false, flagHash = false
            var parsingFlags = true
            while parsingFlags, i < chars.count {
                switch chars[i] {
                case "-": flagMinus = true; i += 1
                case "0": flagZero = true; i += 1
                case "+": flagPlus = true; i += 1
                case " ": flagSpace = true; i += 1
                case "#": flagHash = true; i += 1
                default: parsingFlags = false
                }
            }

            // width
            var width = 0
            var hasWidth = false
            if i < chars.count, chars[i] == "*" {
                // A negative `*` width left-aligns, as in C.
                let w = Int(nextArg()) ?? 0
                if w < 0 { flagMinus = true }
                width = Int(min(w.magnitude, UInt(printfFieldLimit)))
                hasWidth = true
                i += 1
            } else if let w = readPrintfDigits(chars, &i) {
                width = w
                hasWidth = true
            }

            // precision
            var precision: Int?
            if i < chars.count, chars[i] == "." {
                i += 1
                if i < chars.count, chars[i] == "*" {
                    // A negative `*` precision counts as omitted, as in C.
                    let p = Int(nextArg()) ?? 0
                    precision = p < 0 ? nil : min(p, printfFieldLimit)
                    i += 1
                } else {
                    precision = readPrintfDigits(chars, &i) ?? 0
                }
            }

            guard i < chars.count else {
                result.append(0x25)
                break
            }
            let conv = chars[i]
            i += 1

            // Assemble a C format spec with the parsed pieces, converting the
            // shell argument to the right Swift type. User strings are never
            // passed as the format itself.
            var spec = "%"
            if flagMinus { spec += "-" }
            if flagPlus { spec += "+" }
            if flagSpace { spec += " " }
            if flagHash { spec += "#" }
            if flagZero { spec += "0" }
            if hasWidth { spec += String(width) }
            if let precision { spec += ".\(precision)" }

            let text: String
            switch conv {
            case "s":
                var s = nextArg()
                if let precision, precision < s.count { s = String(s.prefix(precision)) }
                text = pad(s, width: hasWidth ? width : 0, leftAlign: flagMinus)
            case "c":
                let s = nextArg()
                text = pad(s.isEmpty ? "" : String(s.first!),
                           width: hasWidth ? width : 0, leftAlign: flagMinus)
            case "b":
                // %b: escapes in the argument; bytes, so pad by byte count.
                let (processed, _) = processEscapesWithStop(nextArg())
                let fill = Data(repeating: 0x20, count: max(0, (hasWidth ? width : 0) - processed.count))
                if !flagMinus { result.append(fill) }
                result.append(processed)
                if flagMinus { result.append(fill) }
                continue
            case "d", "i":
                text = String(format: spec + "ld", parseInt(nextArg()))
            case "u":
                text = String(format: spec + "lu", UInt(bitPattern: Int(parseInt(nextArg()))))
            case "o":
                text = String(format: spec + "lo", parseInt(nextArg()))
            case "x":
                text = String(format: spec + "lx", parseInt(nextArg()))
            case "X":
                text = String(format: spec + "lX", parseInt(nextArg()))
            case "e", "E", "f", "F", "g", "G":
                text = String(format: spec + String(conv), Double(nextArg()) ?? 0)
            default:
                // Unknown conversion: emit verbatim
                text = spec + String(conv)
            }
            result.append(contentsOf: text.utf8)
        }
    }

    /// Reads up to `limit` ASCII digits in `radix` at `i`; nil when none.
    /// ASCII only: `Character` ranges admit digits with combining marks.
    private static func readEscapeDigits(_ chars: [Character], _ i: inout Int,
                                         radix: Int, limit: Int) -> Int? {
        var value: Int?
        for _ in 0..<limit {
            guard i < chars.count, chars[i].isASCII,
                  let digit = chars[i].hexDigitValue, digit < radix else { break }
            value = (value ?? 0) * radix + digit
            i += 1
        }
        return value
    }

    /// Caps printf widths and precisions so a huge field can't exhaust memory.
    private static let printfFieldLimit = 1 << 20

    /// Reads ASCII digits at `i`, saturating at `printfFieldLimit`; nil when
    /// none are there.
    private static func readPrintfDigits(_ chars: [Character], _ i: inout Int) -> Int? {
        var value: Int?
        while i < chars.count, let ascii = chars[i].asciiValue, (48...57).contains(ascii) {
            value = min((value ?? 0) * 10 + Int(ascii - 48), printfFieldLimit)
            i += 1
        }
        return value
    }

    private static func parseInt(_ s: String) -> Int {
        // Accept leading quotes for char codes ('A → 65) per POSIX
        if s.hasPrefix("'") || s.hasPrefix("\""), s.count >= 2 {
            return Int(Array(s.unicodeScalars)[1].value)
        }
        if s.hasPrefix("0x") || s.hasPrefix("0X") {
            return Int(s.dropFirst(2), radix: 16) ?? 0
        }
        if s.hasPrefix("0"), s.count > 1, s.dropFirst().allSatisfy({ ("0"..."7").contains($0) }) {
            return Int(s.dropFirst(), radix: 8) ?? 0
        }
        return Int(s) ?? 0
    }

    private static func pad(_ s: String, width: Int, leftAlign: Bool) -> String {
        guard width > s.count else { return s }
        let padding = String(repeating: " ", count: width - s.count)
        return leftAlign ? s + padding : padding + s
    }

    // MARK: - test / [

    static func builtinTest(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) throws -> Int32 {
        try interp.checkCancelled()
        return try evaluateTestExpression(args, in: env) ? 0 : 1
    }

    static func builtinBracket(_ args: [String], _ env: ShellEnvironment,
                                _ interp: ShellInterpreter) throws -> Int32 {
        try interp.checkCancelled()
        // Remove trailing ] if present
        var testArgs = args
        if testArgs.last == "]" {
            testArgs.removeLast()
        }
        return try evaluateTestExpression(testArgs, in: env) ? 0 : 1
    }

    /// Evaluate a `test` expression. Also reused by the `[[ ]]` evaluator for
    /// unary and non-pattern binary operators.
    static func evaluateTestExpression(_ args: [String], in env: ShellEnvironment) throws -> Bool {
        try evaluateTest(args[...], in: env)
    }

    /// Takes slices so the `-o`/`-a` recursion never copies the argument list.
    private static func evaluateTest(_ expr: ArraySlice<String>, in env: ShellEnvironment) throws -> Bool {
        try ShellStack.check("test expression")

        // Unary: ! EXPR, where each `!` negates the whole rest. A run of
        // them is consumed here rather than one recursion per `!`.
        var expr = expr
        var negated = false
        while expr.first == "!" {
            expr = expr.dropFirst()
            negated.toggle()
        }
        if negated { return try !evaluateTest(expr, in: env) }
        if expr.isEmpty { return false }

        // Single arg: true if non-empty
        if expr.count == 1 {
            return !expr[expr.startIndex].isEmpty
        }

        // Binary with logical operators: EXPR -a EXPR, EXPR -o EXPR
        if let idx = expr.firstIndex(of: "-o") {
            let left = try evaluateTest(expr[..<idx], in: env)
            let right = try evaluateTest(expr[(idx + 1)...], in: env)
            return left || right
        }
        if let idx = expr.firstIndex(of: "-a") {
            let left = try evaluateTest(expr[..<idx], in: env)
            let right = try evaluateTest(expr[(idx + 1)...], in: env)
            return left && right
        }

        // Leaf: at most three operands, so the copy is small.
        let args = Array(expr)

        // Two args: unary operators
        if args.count == 2 {
            let op = args[0]
            if op == "-z" { return args[1].isEmpty }
            if op == "-n" { return !args[1].isEmpty }
            let operand = env.resolveFileOperand(args[1])

            switch op {
            case "-e": return FileManager.default.fileExists(atPath: operand)
            case "-f":
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: operand, isDirectory: &isDir) && !isDir.boolValue
            case "-d":
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: operand, isDirectory: &isDir) && isDir.boolValue
            case "-r": return FileManager.default.isReadableFile(atPath: operand)
            case "-w": return FileManager.default.isWritableFile(atPath: operand)
            case "-x": return FileManager.default.isExecutableFile(atPath: operand)
            case "-s":
                if let attrs = try? FileManager.default.attributesOfItem(atPath: operand),
                   let size = attrs[.size] as? Int64 {
                    return size > 0
                }
                return false
            case "-L", "-h":
                // Symbolic link test
                if let attrs = try? FileManager.default.attributesOfItem(atPath: operand),
                   let type = attrs[.type] as? FileAttributeType {
                    return type == .typeSymbolicLink
                }
                return false
            default:
                return false
            }
        }

        // Three args: binary operators
        if args.count == 3 {
            let left = args[0]
            let op = args[1]
            let right = args[2]

            switch op {
            // String comparisons
            case "=", "==": return left == right
            case "!=": return left != right

            // Integer comparisons
            case "-eq": return (Int(left) ?? 0) == (Int(right) ?? 0)
            case "-ne": return (Int(left) ?? 0) != (Int(right) ?? 0)
            case "-lt": return (Int(left) ?? 0) < (Int(right) ?? 0)
            case "-gt": return (Int(left) ?? 0) > (Int(right) ?? 0)
            case "-le": return (Int(left) ?? 0) <= (Int(right) ?? 0)
            case "-ge": return (Int(left) ?? 0) >= (Int(right) ?? 0)

            // File comparisons
            case "-nt": return fileNewer(env.resolveFileOperand(left), than: env.resolveFileOperand(right))
            case "-ot": return fileNewer(env.resolveFileOperand(right), than: env.resolveFileOperand(left))

            default: return false
            }
        }

        return false
    }

    private static func fileNewer(_ a: String, than b: String) -> Bool {
        guard let aAttrs = try? FileManager.default.attributesOfItem(atPath: a),
              let bAttrs = try? FileManager.default.attributesOfItem(atPath: b),
              let aDate = aAttrs[.modificationDate] as? Date,
              let bDate = bAttrs[.modificationDate] as? Date else {
            return false
        }
        return aDate > bDate
    }

    // MARK: - export

    static func builtinExport(_ args: [String], _ env: ShellEnvironment,
                               _ interp: ShellInterpreter) -> Int32 {
        for arg in args {
            if arg == "-p" {
                let exported = env.snapshotExportedState()
                for name in exported.names.sorted() {
                    let value = exported.values[name] ?? env.getVariable(name) ?? ""
                    let escaped = value.replacingOccurrences(of: "\"", with: "\\\"")
                    interp.writeLine("export \(name)=\"\(escaped)\"")
                }
                continue
            }
            if let eqIdx = arg.firstIndex(of: "=") {
                let name = String(arg[arg.startIndex..<eqIdx])
                let value = String(arg[arg.index(after: eqIdx)...])
                env.exportVariable(name, value: value)
            } else {
                // Export existing variable
                env.exportVariable(arg)
            }
        }
        return 0
    }

    // MARK: - unset

    static func builtinUnset(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) -> Int32 {
        var unsetFunctions = false
        var names: [String] = []

        for arg in args {
            if arg == "-f" {
                unsetFunctions = true
            } else if arg == "-v" {
                unsetFunctions = false
            } else {
                names.append(arg)
            }
        }

        for name in names {
            if unsetFunctions {
                env.unsetFunction(name)
            } else {
                env.unsetVariable(name)
            }
        }
        return 0
    }

    // MARK: - local

    static func builtinLocal(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) -> Int32 {
        for arg in args {
            if let eqIdx = arg.firstIndex(of: "=") {
                let name = String(arg[arg.startIndex..<eqIdx])
                let value = String(arg[arg.index(after: eqIdx)...])
                env.declareLocal(name, value: value)
            } else {
                env.declareLocal(arg, value: nil)
            }
        }
        return 0
    }

    // MARK: - Control Flow Builtins

    static func builtinReturn(_ args: [String], _ env: ShellEnvironment,
                               _ interp: ShellInterpreter) throws -> Int32 {
        let code = args.first.flatMap { Int32($0) } ?? env.getLastExitCode()
        throw ShellError.returnSignal(code)
    }

    static func builtinBreak(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) throws -> Int32 {
        let levels = args.first.flatMap { Int($0) } ?? 1
        throw ShellError.breakSignal(max(1, levels))
    }

    static func builtinContinue(_ args: [String], _ env: ShellEnvironment,
                                 _ interp: ShellInterpreter) throws -> Int32 {
        let levels = args.first.flatMap { Int($0) } ?? 1
        throw ShellError.continueSignal(max(1, levels))
    }

    static func builtinExit(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) throws -> Int32 {
        let code = args.first.flatMap { Int32($0) } ?? env.getLastExitCode()
        throw ShellError.exitSignal(code)
    }

    // MARK: - shift

    static func builtinShift(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) -> Int32 {
        let n = args.first.flatMap { Int($0) } ?? 1
        guard n >= 0 else {
            interp.writeErrorLine("shift: \(args[0]): shift count out of range")
            return 1
        }
        env.shiftParams(n)
        return 0
    }

    // MARK: - set

    static func builtinSet(_ args: [String], _ env: ShellEnvironment,
                            _ interp: ShellInterpreter) -> Int32 {
        if args.isEmpty {
            // `set` with no args: print shell variables
            for (name, value) in env.snapshotVariables().sorted(by: { $0.key < $1.key }) {
                interp.writeLine("\(name)=\(value)")
            }
            return 0
        }

        var i = 0
        while i < args.count {
            let arg = args[i]

            // `set -- arg1 arg2 ...`: remaining args become positional params
            if arg == "--" {
                env.setPositionalParams(Array(args[(i + 1)...]), scriptName: env.getScriptName())
                return 0
            }

            guard (arg.hasPrefix("-") || arg.hasPrefix("+")), arg.count >= 2 else {
                // First non-option argument: it and the rest become positionals
                env.setPositionalParams(Array(args[i...]), scriptName: env.getScriptName())
                return 0
            }

            let enable = arg.hasPrefix("-")

            // A final o consumes the next word even in a flag bundle
            // (e.g. set -euo pipefail).
            let namedOption = arg.hasSuffix("o")
            for flag in arg.dropFirst().dropLast(namedOption ? 1 : 0) {
                switch flag {
                case "e": env.updateOptions { $0.errexit = enable }
                case "u": env.updateOptions { $0.nounset = enable }
                case "x": env.updateOptions { $0.xtrace = enable }
                // Recognized POSIX options we don't implement — accept
                // silently so `set -f` etc. don't abort real scripts.
                case "a", "b", "C", "f", "h", "m", "n", "v":
                    break
                default:
                    interp.writeErrorLine("sh: set: \(arg.hasPrefix("-") ? "-" : "+")\(flag): invalid option")
                    return 2
                }
            }
            if namedOption {
                i += 1
                guard i < args.count else {
                    // `set -o` alone: list option states
                    let opts = env.options
                    interp.writeLine("errexit        \(opts.errexit ? "on" : "off")")
                    interp.writeLine("nounset        \(opts.nounset ? "on" : "off")")
                    interp.writeLine("xtrace         \(opts.xtrace ? "on" : "off")")
                    interp.writeLine("pipefail       \(opts.pipefail ? "on" : "off")")
                    return 0
                }
                switch args[i] {
                case "errexit":  env.updateOptions { $0.errexit = enable }
                case "nounset":  env.updateOptions { $0.nounset = enable }
                case "xtrace":   env.updateOptions { $0.xtrace = enable }
                case "pipefail": env.updateOptions { $0.pipefail = enable }
                default:
                    interp.writeErrorLine("sh: set: \(args[i]): invalid option name")
                    return 2
                }
            }
            i += 1
        }
        return 0
    }

    // MARK: - read

    static func builtinRead(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) throws -> Int32 {
        try interp.checkCancelled()

        var prompt: String?
        var silent = false
        var varNames: [String] = []
        var i = 0

        // Parse options
        while i < args.count {
            let arg = args[i]
            if arg == "-p" && i + 1 < args.count {
                i += 1
                prompt = args[i]
            } else if arg == "-s" {
                silent = true
            } else if arg == "-r" {
                // Raw mode (don't interpret backslashes) — default for us
            } else if arg.hasPrefix("-") {
                // Skip unknown options
            } else {
                varNames.append(arg)
            }
            i += 1
        }

        // Default variable name is REPLY
        if varNames.isEmpty {
            varNames = ["REPLY"]
        }

        // Read a line from the terminal (pass silent flag for echo suppression)
        guard let line = interp.readLine(prompt, silent) else {
            // EOF or cancelled
            return 1
        }

        // Split line and assign to variables
        if varNames.count == 1 {
            env.setVariable(varNames[0], value: line)
        } else {
            let words = line.split(separator: " ", maxSplits: varNames.count - 1,
                                   omittingEmptySubsequences: false)
            for (idx, name) in varNames.enumerated() {
                if idx < words.count {
                    env.setVariable(name, value: String(words[idx]))
                } else {
                    env.setVariable(name, value: "")
                }
            }
        }

        return 0
    }

    // MARK: - sleep

    /// Interruptible sleep command. Checks cancellation every 100ms.
    /// Supports decimal seconds: `sleep 0.5`, `sleep 2.5`
    static func builtinSleep(_ args: [String], _ env: ShellEnvironment,
                              _ interp: ShellInterpreter) throws -> Int32 {
        guard let arg = args.first else {
            interp.writeErrorLine("sleep: missing operand")
            return 1
        }

        guard let seconds = Double(arg), seconds >= 0 else {
            interp.writeErrorLine("sleep: invalid time interval '\(arg)'")
            return 1
        }

        // `inf` and huge values sleep until interrupted.
        let ms = seconds * 1000
        let totalMs = ms < Double(Int.max) ? Int(ms) : Int.max
        var elapsed = 0
        let checkInterval = 100 // ms

        while elapsed < totalMs {
            try interp.checkCancelled()
            let remaining = min(checkInterval, totalMs - elapsed)
            Thread.sleep(forTimeInterval: Double(remaining) / 1000.0)
            elapsed += remaining
        }

        return 0
    }

    // MARK: - trap

    static func builtinTrap(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) throws -> Int32 {
        if args.isEmpty {
            // List registered traps
            let names: [TrapRegistry.Signal: String] = [.int: "INT", .exit: "EXIT", .err: "ERR"]
            for name in interp.trapRegistry.snapshot().keys.compactMap({ names[$0] }).sorted() {
                interp.writeLine("trap -- (handler) \(name)")
            }
            return 0
        }

        if args.count == 1 {
            // `trap ''` — clear all traps? Or single signal name to reset?
            return 0
        }

        let action = args[0]
        let signals = Array(args.dropFirst())

        for sigName in signals {
            guard let sig = TrapRegistry.parseSignal(sigName) else {
                interp.writeErrorLine("trap: \(sigName): invalid signal specification")
                continue
            }

            if action.isEmpty || action == "-" {
                // Reset to default
                interp.trapRegistry.register(signal: sig, action: nil)
            } else {
                // Parse the action as a shell command
                let tokenizer = ShellTokenizer(source: action)
                let parser = ShellParser(tokenizer: tokenizer)
                if let cmd = try? parser.parse() {
                    interp.trapRegistry.register(signal: sig, action: cmd)
                }
            }
        }

        return 0
    }

    // MARK: - eval

    static func builtinEval(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) throws -> Int32 {
        let command = args.joined(separator: " ")
        guard !command.isEmpty else { return 0 }

        // Parse inside the guard: the parser recurses too.
        return try env.withNesting("eval", kind: "eval") {
            let ast = try ShellParser(tokenizer: ShellTokenizer(source: command)).parse()
            return try interp.execute(ast)
        }
    }

    // MARK: - source / .

    static func builtinSource(_ args: [String], _ env: ShellEnvironment,
                               _ interp: ShellInterpreter) throws -> Int32 {
        guard let path = args.first else {
            interp.writeErrorLine("source: filename argument required")
            return 1
        }

        let resolvedPath = env.resolvePath(path)

        guard interp.canOpenFile(resolvedPath),
              let content = try? String(contentsOfFile: resolvedPath, encoding: .utf8) else {
            interp.writeErrorLine("source: \(path): No such file or directory")
            return 1
        }

        // Source runs in the current environment (not a subshell). Parse
        // inside the guard: the parser recurses too.
        return try env.withNesting("source", kind: "source") {
            let ast = try ShellParser(tokenizer: ShellTokenizer(source: content)).parse()
            return try interp.execute(ast)
        }
    }

    // MARK: - type

    static func builtinType(_ args: [String], _ env: ShellEnvironment,
                             _ interp: ShellInterpreter) -> Int32 {
        var exitCode: Int32 = 0

        for name in args {
            if lookup(name) != nil {
                interp.writeLine("\(name) is a shell builtin")
            } else if env.getFunction(name) != nil {
                interp.writeLine("\(name) is a function")
            } else if ios_executable(name) != 0 {
                interp.writeLine("\(name) is an external command")
            } else {
                interp.writeErrorLine("type: \(name): not found")
                exitCode = 1
            }
        }

        return exitCode
    }

    // MARK: - let

    static func builtinLet(_ args: [String], _ env: ShellEnvironment,
                            _ interp: ShellInterpreter) throws -> Int32 {
        var result: Int64 = 0
        for arg in args {
            result = try ShellArithmeticEvaluator.evaluate(arg, environment: env)
        }
        return result == 0 ? 1 : 0
    }

    // MARK: - cd

    static func builtinCd(_ args: [String], _ env: ShellEnvironment,
                           _ interp: ShellInterpreter) -> Int32 {
        let target: String
        if let dir = args.first {
            if dir == "-" {
                target = env.getVariable("OLDPWD") ?? ""
            } else {
                target = dir
            }
        } else {
            target = env.getVariable("HOME") ?? ""
        }

        guard !target.isEmpty else { return 0 }

        // Save old directory
        let oldPwd = env.getVariable("PWD") ?? ""

        // Pipeline stages and background jobs share the tab's real ios_system
        // session — a chdir there would leak into the foreground shell (and
        // race it). Isolated contexts do a logical cd: PWD variable only.
        if env.isIsolatedContext {
            let resolved = env.resolvePath(target)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir),
                  isDir.boolValue else {
                interp.writeErrorLine("cd: \(target): No such file or directory")
                return 1
            }
            env.setVariable("PWD", value: resolved)
            env.setVariable("OLDPWD", value: oldPwd)
            return 0
        }

        // Select the session's logical directory without calling Darwin.chdir.
        let sessionPtr = IOSSystemSessionKey.key(for: env.sessionID)
        ios_switchSession(sessionPtr)
        guard let resolved = realpath(env.resolveFileOperand(target), nil) else {
            interp.writeErrorLine("cd: \(target): \(String(cString: strerror(errno)))")
            return 1
        }
        defer { free(resolved) }
        let path = String(cString: resolved)
        ios_setDirectoryURL(URL(fileURLWithPath: path))
        guard ios_getLogicalPWD(sessionPtr) as String? == path else {
            interp.writeErrorLine("cd: \(target): cannot enter directory")
            return 1
        }
        env.exportVariable("PWD", value: path)
        env.exportVariable("OLDPWD", value: oldPwd)
        return 0
    }

    // MARK: - pwd

    static func builtinPwd(_ args: [String], _ env: ShellEnvironment,
                            _ interp: ShellInterpreter) -> Int32 {
        // Isolated contexts track cwd logically in PWD (see builtinCd)
        if env.isIsolatedContext, let pwd = env.getVariable("PWD") {
            interp.writeLine(pwd)
            return 0
        }
        let sessionPtr = IOSSystemSessionKey.key(for: env.sessionID)
        if let pwd = ios_getLogicalPWD(sessionPtr) {
            interp.writeLine(pwd as String)
        } else if let pwd = env.getVariable("PWD") {
            interp.writeLine(pwd)
        }
        return 0
    }
}

#endif
