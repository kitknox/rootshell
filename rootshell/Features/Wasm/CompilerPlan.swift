#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation

/// Each step instantiates a pinned module. No shell commands are built from compiler output.
nonisolated struct CompilerPlan {
    let steps: [[String]]
    private var scratch: [URL] = []

    func clean() {
        for file in scratch { try? FileManager.default.removeItem(at: file) }
    }

    init(_ tool: WasmTool, _ argv: [String], _ root: URL) throws {
        let command = argv[0]
        var args = Array(argv.dropFirst())
        guard tool.commands.contains(command) else { throw ToolError("Unknown command") }
        if tool == .typescript || tool == .esbuild {
            steps = [args]
            return
        }
        if args == ["--version"] || args == ["version"] {
            switch tool {
            case .python: steps = [["python", "-I", "-S", "--version"]]
            case .go: steps = [["compile", "-V"]]
            default: steps = [[command, "--version"]]
            }
            return
        }

        var output: String?
        if let i = args.firstIndex(of: "-o") {
            guard i + 1 < args.count else { throw ToolError("Missing output filename") }
            output = args[i + 1]
            args.removeSubrange(i...i + 1)
        }
        func validate(_ path: String) throws {
            guard !path.isEmpty, !path.hasPrefix("-"), !path.hasPrefix("@"),
                  !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
                throw ToolError("Expected a project-relative filename")
            }
        }
        if let output { try validate(output) }
        switch tool {
        case .python:
            guard args.count == 1, command == "py_compile" || output == nil else {
                throw ToolError("Use python-check FILE.py or py_compile FILE.py [-o FILE.pyc]")
            }
            try validate(args[0])
            let destination = output ?? String(args[0].dropLast(args[0].hasSuffix(".py") ? 3 : 0)) + ".pyc"
            guard destination != args[0], destination.hasSuffix(".pyc") else { throw ToolError("Expected .pyc output") }
            // Neither source nor user options are evaluated by the interpreter.
            let driver = """
            import sys, marshal, importlib.util
            path = sys.argv[1]
            try:
                with open(path, 'rb') as f:
                    source = f.read()
                code = compile(source, path, 'exec', dont_inherit=True)
                if len(sys.argv) == 3:
                    header = importlib.util.MAGIC_NUMBER + (3).to_bytes(4, 'little') + importlib.util.source_hash(source)
                    with open(sys.argv[2], 'wb') as out:
                        out.write(header + marshal.dumps(code))
            except SyntaxError as e:
                print(f'{path}:{e.lineno or 1}:{e.offset or 1}: error: {e.msg}', file=sys.stderr)
                sys.exit(1)
            except (ValueError, OSError) as e:
                print(f'{path}:1:1: error: {e}', file=sys.stderr)
                sys.exit(1)
            """
            steps = [["python", "-I", "-S", "-B", "-c", driver, args[0]] + (command == "py_compile" ? [destination] : [])]
        case .go:
            guard let mode = args.first, ["build", "check"].contains(mode), args.count > 1 else {
                throw ToolError("Use go build [-o main.wasm] FILE.go... or go check FILE.go...")
            }
            let sources = Array(args.dropFirst())
            for source in sources {
                try validate(source)
                guard source.hasSuffix(".go") else { throw ToolError("Expected .go source files") }
            }
            let archive = ".rootshell-\(UUID()).a"
            scratch = [root.appending(path: archive)]
            let config = ["-importcfg", "/usr/go/importcfg"]
            let compile = ["compile", "-p", "main", "-pack"] + config + ["-o", archive] + sources
            let link = ["link"] + config + ["-o", output ?? "main.wasm", archive]
            steps = mode == "check" ? [compile] : [compile, link]
        case .llvm:
            let cpp = command == "clang++"
            // This wasi-libc++ sysroot does not provide the C++ exception runtime.
            var options = cpp ? ["-fno-exceptions"] : []
            var sources = [String]()
            var compileOnly = false
            var syntax = false
            for arg in args {
                switch arg {
                case "-fsyntax-only": syntax = true
                case "-c": compileOnly = true
                case "-g", "-Os", "-Oz", "-O0", "-O1", "-O2", "-O3", "-pedantic", "-fno-exceptions", "-fno-rtti":
                    options.append(arg)
                default:
                    if ["-std=", "-D", "-U", "-I", "-W"].contains(where: arg.hasPrefix), !arg.hasPrefix("-Wl,") {
                        options.append(arg)
                    } else {
                        try validate(arg)
                        sources.append(arg)
                    }
                }
            }
            guard !sources.isEmpty, !(compileOnly && sources.count > 1 && output != nil) else {
                throw ToolError("Use \(command) [-c | -fsyntax-only] FILE... [-o OUTPUT]")
            }
            if command == "wasm-ld" {
                guard sources.allSatisfy({ $0.hasSuffix(".o") || $0.hasSuffix(".a") }), options.isEmpty else {
                    throw ToolError("Use wasm-ld FILE.o... [-o OUTPUT]")
                }
                steps = [[command] + sources + ["-o", output ?? "a.wasm"]]
                return
            }
            var actions = [[String]]()
            var objects = [String]()
            for source in sources {
                if source.hasSuffix(".o") || source.hasSuffix(".a") { objects.append(source); continue }
                guard ["c", "cc", "cpp", "cxx", "C", "h", "hpp", "hh"].contains((source as NSString).pathExtension) else {
                    throw ToolError("Expected C or C++ source")
                }
                var invocation = [command] + options
                if syntax {
                    invocation += ["-fsyntax-only", source]
                } else {
                    let object = compileOnly ? (output ?? (source as NSString).deletingPathExtension + ".o") : ".rootshell-\(UUID()).o"
                    if !compileOnly { scratch.append(root.appending(path: object)) }
                    invocation += ["-c", source, "-o", object]
                    objects.append(object)
                }
                actions.append(invocation)
            }
            if !syntax && !compileOnly {
                let lib = "/usr/lib/wasm32-wasip1"
                let compilerRT = "/usr/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a"
                var link = ["wasm-ld", "-m", "wasm32", "-L" + lib, lib + "/crt1-command.o"] + objects
                if cpp { link += ["-lc++", "-lc++abi"] }
                actions.append(link + ["-lc", compilerRT, "-o", output ?? "a.wasm"])
            }
            guard !actions.isEmpty else { throw ToolError("Missing compiler input") }
            steps = actions
        default: throw ToolError("Unknown tool")
        }
    }
}
#endif
