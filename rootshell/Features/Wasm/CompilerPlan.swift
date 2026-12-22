#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation

/// Each step instantiates a pinned module. No shell commands are built from compiler output.
nonisolated struct CompilerPlan {
    static let swiftLibraries = [
        "-lFoundation", "-lFoundationEssentials", "-lFoundationInternationalization",
        "-l_FoundationCollections", "-l_FoundationICU", "-l_FoundationCShims",
        "-lCoreFoundation", "-lFoundationXML", "-l_CFXMLInterface", "-lxml2",
        "-lswiftSynchronization", "-lswiftObservation", "-lswiftWASILibc", "-lswiftRegexBuilder",
        "-lswiftDistributed", "-lXCTest", "-lwasi-emulated-getpid"
    ]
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
            case .swift: steps = [["swift-frontend", "-version"]]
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
            if mode == "check" {
                guard output == nil else { throw ToolError("go check does not write an artifact") }
                steps = [["go-check"] + sources]
                return
            }
            let archive = ".rootshell-\(UUID()).a"
            scratch = [root.appending(path: archive)]
            let config = ["-importcfg", "/usr/go/importcfg"]
            let compile = ["compile", "-p", "main", "-pack"] + config + ["-o", archive] + sources
            let link = ["link"] + config + ["-o", output ?? "main.wasm", archive]
            steps = [compile, link]
        case .rust:
            var options = ["--sysroot=/usr", "--target=wasm32-wasip1", "-Ccodegen-units=1", "--color=never", "--error-format=short"]
            var edition = "--edition=2024"
            var files = [String]()
            var check = false
            var listsInputs = false
            var library = false
            for arg in args {
                switch arg {
                case "--edition=2015", "--edition=2018", "--edition=2021", "--edition=2024": edition = arg
                case "--emit=metadata": check = true
                case "--emit=metadata,dep-info": check = true; listsInputs = true
                case "--crate-type=lib", "--crate-type=rlib": options.append("--crate-type=rlib"); library = true
                case "-O", "-g", "--test": options.append(arg)
                default:
                    try validate(arg)
                    guard arg.hasSuffix(".rs") else { throw ToolError("Expected a Rust crate root") }
                    files.append(arg)
                }
            }
            guard files.count == 1 else { throw ToolError("Use rustc [--emit=metadata] FILE.rs [-o OUTPUT]") }
            guard !listsInputs || output == nil else { throw ToolError("--emit=metadata,dep-info does not write an artifact") }
            let stem = (files[0] as NSString).lastPathComponent.dropLast(3)
            var result = output ?? (library ? "lib\(stem).rlib" : "\(stem).wasm")
            if check {
                if !listsInputs { options.append("--emit=metadata") }
                if output == nil {
                    result = ".rootshell-\(UUID()).rmeta"
                    scratch.append(root.appending(path: result))
                }
            }
            // The list of files the compiler read goes to stdout.
            let destination = listsInputs ? ["--emit=metadata=\(result),dep-info=-"] : ["-o", result]
            steps = [["rustc"] + options + [edition, files[0]] + destination]
        case .swift:
            let runtime = "/usr/swift/lib/swift_static"
            let libc = "/usr/wasi-sysroot/lib/wasm32-wasip1"
            let cache = "/__swift_modules"
            var options = ["-target", "wasm32-unknown-wasip1", "-disable-objc-interop",
                           "-sdk", "/usr/wasi-sysroot", "-resource-dir", runtime, "-use-static-resource-dir",
                           "-module-cache-path", cache, "-no-color-diagnostics", "-empty-abi-descriptor", "-module-name", "main"]
            var files = [String]()
            var mode = "-c"
            var link = true
            var primary: String?
            var iterator = args.makeIterator()
            while let arg = iterator.next() {
                switch arg {
                case "-swift-version":
                    guard let version = iterator.next(), ["4", "4.2", "5", "6"].contains(version) else {
                        throw ToolError("Expected -swift-version 4, 4.2, 5 or 6")
                    }
                    options += [arg, version]
                case "-module-name", "-package-name":
                    guard let name = iterator.next(), !name.isEmpty, name == SwiftModule.identifier(name) else {
                        throw ToolError("Expected an identifier after \(arg)")
                    }
                    // The last -module-name wins.
                    options += [arg, name]
                case "-primary-file":
                    guard let file = iterator.next(), file.hasSuffix(".swift"), primary == nil else { throw ToolError("Expected one primary file") }
                    try validate(file)
                    primary = file
                    files.append(file)
                case "-typecheck", "-parse", "-c", "-emit-object":
                    mode = arg == "-emit-object" ? "-c" : arg
                    link = false
                case "-O", "-Osize", "-Onone", "-parse-as-library", "-warnings-as-errors": options.append(arg)
                default:
                    try validate(arg)
                    guard arg.hasSuffix(".swift") else { throw ToolError("Expected a Swift source file") }
                    files.append(arg)
                }
            }
            guard !files.isEmpty, Set(files).count == files.count,
                  output == nil || link || (mode == "-c" && files.count == 1) else {
                throw ToolError("Use swiftc [-typecheck | -parse | -c] FILE.swift... [-o OUTPUT]")
            }
            guard primary == nil || mode == "-typecheck" else { throw ToolError("-primary-file requires -typecheck") }
            if mode != "-c" {
                let inputs = primary.map { file in ["-primary-file", file] + files.filter { $0 != file } } ?? files
                steps = [["swift-frontend", "-frontend", mode] + inputs + options]
                return
            }
            var actions = [[String]](), objects = [String]()
            for file in files {
                let object = link ? ".rootshell-\(UUID()).o" : output ?? (file as NSString).deletingPathExtension + ".o"
                if link { scratch.append(root.appending(path: object)) }
                let input = ["swift-frontend", "-frontend", "-c", "-primary-file", file] + files.filter { $0 != file }
                actions.append(input + options + ["-o", object])
                objects.append(object)
            }
            if link {
                let libraries = ["-lswiftSwiftOnoneSupport", "-lswiftCore", "-lswift_Concurrency",
                                 "-lswift_StringProcessing", "-lswift_RegexParser", "-ldl", "-lc++", "-lc++abi",
                                 "-lm", "-lwasi-emulated-mman", "-lwasi-emulated-signal", "-lwasi-emulated-process-clocks"]
                let ld = ["wasm-ld", "-m", "wasm32", "-L" + runtime + "/wasi", "-L" + libc,
                          libc + "/crt1-command.o", runtime + "/wasi/wasm32/swiftrt.o"]
                let flags = ["--threads=1", "--global-base=4096", "--table-base=4096", "-z",
                             "stack-size=131072", "-lc", runtime + "/clang/lib/wasip1/libclang_rt.builtins-wasm32.a"]
                actions.append(ld + objects + libraries + flags + ["-o", output ?? "main.wasm"])
            }
            steps = actions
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
