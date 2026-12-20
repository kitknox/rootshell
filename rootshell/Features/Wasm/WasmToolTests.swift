#if DEBUG && ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os
#if canImport(Merry)
import Merry
#endif

/// Opt-in device or simulator smoke test through the same process API as Merry.
nonisolated enum WasmToolTests {
    static func run() async {
        let root = URL.documentsDirectory.appending(path: "devtools-test-\(UUID())")
        let log = URL.cachesDirectory.appending(path: "devtools-test.log")
        let shell = LocalShellProcess(workspace: root.path)
        let messages = OSAllocatedUnfairLock(initialState: Data())
        @Sendable func report(_ line: String) {
            messages.withLock { bytes in
                bytes.append(Data((line + "\n").utf8))
                try? bytes.write(to: log, options: .atomic)
            }
        }
        @Sendable func command(_ args: [String], input: Data? = nil, expected: Int32 = 0, contains: String? = nil) async throws {
            report("$ " + args.joined(separator: " "))
            let output = OSAllocatedUnfairLock(initialState: Data())
            let started = ContinuousClock.now
            let code = try await shell.run(argv: args, cwd: nil, stdin: input,
                stdout: { data in output.withLock { $0.append(data) } },
                stderr: { data in output.withLock { $0.append(data) } })
            let text = output.withLock { String(decoding: $0, as: UTF8.self) }
            report("[\(code), \(started.duration(to: .now))] \(text.prefix(1400))")
            guard code == expected, contains.map({ text.contains($0) }) ?? true else {
                throw ToolError("Unexpected result from \(args[0])")
            }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_EDITOR"] == "1" {
                try await command(["toolchain", "install", "editor"])
                try await WasmToolchainManager.shared.checkIntegrityRejection(.editor)
                try "pub const count: u32 = 42;".write(to: root.appending(path: "other.zig"), atomically: true, encoding: .utf8)
                for (name, text) in [("zig", "const x = ;"), ("shell", "if true; then"), ("lua", "local x ="),
                                     ("ruby", "def hi("), ("html", "<a href=\""), ("css", "p {color: ;}"),
                                     ("json", "{,}"), ("jsonc", "{,}"), ("yaml", "a: ["), ("toml", "a = [")] {
                    try testLSP(root: root, source: root.appending(path: "main." + name), report: report,
                                language: name, invalidText: text)
                }
                report("PASS")
                return
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_FOUNDATION"] == "1" {
                try await command(["toolchain", "update", "swift"])
                let example = """
                import Foundation
                struct Entry: Codable { let id: UUID; let date: Date; let site: URL }
                let value = Entry(id: UUID(), date: Date(), site: URL(string: "https://example.org")!)
                let raw = try JSONEncoder().encode(value)
                print(try JSONDecoder().decode(Entry.self, from: raw))
                """
                try example.write(to: root.appending(path: "main.swift"), atomically: true, encoding: .utf8)
                try await command(["swiftc", "-typecheck", "main.swift"])
                try await command(["swiftc", "main.swift", "-o", "foundation.wasm"])
                let bytes = try Data(contentsOf: root.appending(path: "foundation.wasm"), options: .mappedIfSafe)
                guard bytes.count > 1024, bytes.starts(with: [0,97,115,109]) else { throw ToolError("Bad output") }
                report("Verified Foundation artifact (\(bytes.count) bytes)")
                try "import SwiftUI\nstruct MyView: View { var body: some View { Text(\"Hi\") } }"
                    .write(to: root.appending(path: "UI.swift"), atomically: true, encoding: .utf8)
                try await command(["swiftc", "-parse", "UI.swift"])
                try await command(["swiftc", "-typecheck", "UI.swift"], expected: 1, contains: "SwiftUI")
                report("PASS")
                return
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_INSTALL_ALL"] == "1" {
                try await command(["toolchain", "install", "--all"])
                try await command(["toolchain", "install", "all"], contains: "\(WasmTool.allCases.count) already current")
                try await command(["toolchain", "install", "--all", "go"], expected: 1)
                try await command(["toolchain", "remove", "--all"], expected: 1)
                for tool in WasmTool.allCases { _ = try await WasmToolchainManager.shared.info(tool) }
                report("PASS")
                return
            }
            if ![WasmTool.esbuild, .typescript].allSatisfy(\.installed) {
                try await command(["toolchain", "install", "esbuild", "typescript"])
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_TOOL_UPDATE"] == "1" {
                let before = try Data(contentsOf: WasmTool.esbuild.file)
                try await command(["toolchain", "update", "esbuild"], expected: 1)
                guard try Data(contentsOf: WasmTool.esbuild.file) == before else {
                    throw ToolError("Failed update replaced the working package")
                }
                try await command(["esbuild", "--version"], contains: "0.28.2")
                try await command(["toolchain", "update", "esbuild"])
                report("Kept installed bytes through truncated update and recovered on retry")
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_FALLBACK"] == "1" {
                try await command(["toolchain", "available"], contains: "llvm")
                try await command(["toolchain", "update", "esbuild"])
                report("Production catalog and package reachable")
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_LANGUAGES"] == "1" {
                for (name, file, check, compile, good, bad) in [
                    ("go", "main.go", ["go", "check"], ["go", "build"], "package main\nimport \"fmt\"\nfunc main() { fmt.Println(42) }", "package main\nvar bad int = \"str\""),
                    ("rust", "main.rs", ["rustc", "--emit=metadata"], ["rustc"], "fn main() { println!(\"hello\"); }", "fn main() { let bad: u32 = \"str\"; }"),
                    ("swift", "main.swift", ["swiftc", "-typecheck"], ["swiftc"], "print(\"hello\")", "let bad: Int = \"str\"")
                ] {
                    do {
                        report("Testing " + name)
                        try await command(["toolchain", "install", name])
                        if name == "go" {
                            let module = root.appending(path: "example")
                            try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
                            try "module local.test/app\n".write(to: module.appending(path: "go.mod"), atomically: true, encoding: .utf8)
                            try "package example; const shared = 42".write(to: module.appending(path: "shared.go"), atomically: true, encoding: .utf8)
                            let source = module.appending(path: "server.go")
                            try "package example; import \"net/http\"; var code = http.StatusOK + shared".write(to: source, atomically: true, encoding: .utf8)
                            try await command(["go", "check", "example/server.go"])
                        }
                        let url = root.appending(path: file)
                        try good.write(to: url, atomically: true, encoding: .utf8)
                        try await command(check + [file])
                        let artifact = name + ".wasm"
                        try await command(compile + [file, "-o", artifact])
                        let data = try Data(contentsOf: root.appending(path: artifact))
                        guard data.count > 16 && data.starts(with: [0,97,115,109]) else { throw ToolError("Bad artifact") }
                        report("Verified \(artifact) (\(data.count) bytes)")
                        try bad.write(to: url, atomically: true, encoding: .utf8)
                        try await command(check + [file], expected: 1, contains: file + ":")
                        try FileManager.default.removeItem(at: url)
                    } catch { report("FAILED \(name) \(error)") }
                }
                if !messages.withLock({ String(decoding: $0, as: UTF8.self).contains("FAILED") }) { report("PASS") }
                return
            }
            if ProcessInfo.processInfo.environment["ROOTSHELL_TEST_COMPILERS"] == "1" {
                for (package, driver, file, program, artifact) in [
                    ("llvm", ["clang"], "hello.c", "#include <stdio.h>\nint main(void){puts(\"hello\");}", "c.wasm"),
                    ("llvm", ["clang++"], "hello.cpp", "#include <vector>\nint main(){std::vector<int> v{2, 4};return v[0];}", "cpp.wasm"),
                    ("python", ["py_compile"], "hello.py", "raise Exception('must never run')\n", "hello.pyc"),
                    ("go", ["go", "build"], "hello.go", "package main\nimport \"fmt\"\nfunc main(){fmt.Println(\"hi\")}\n", "go.wasm")
                ] {
                    do {
                        if WasmTool(rawValue: package)?.installed != true {
                            try await command(["toolchain", "install", package])
                        }
                        try program.write(to: root.appending(path: file), atomically: true, encoding: .utf8)
                        try await command(driver + [file, "-o", artifact])
                        let data = try Data(contentsOf: root.appending(path: artifact))
                        let magic: [UInt8] = package == "python" ? [0x52, 0x0e, 13, 10] : [0, 97, 115, 109]
                        guard data.count > 16 && data.starts(with: magic) else { throw ToolError("Bad artifact header") }
                        report("Verified \(artifact) (\(data.count) bytes)")
                    } catch { report("FAILED compiler \(file) \(error)") }
                }
                guard !messages.withLock({ String(decoding: $0, as: UTF8.self).contains("FAILED compiler") }) else {
                    throw ToolError("Compiler smoke tests failed")
                }
            }
            try await WasmToolchainManager.shared.checkIntegrityRejection(.esbuild)
            report("Rejected modified archive and signature")
            try await command(["sh", "-c", "command -v esbuild tsc"])
            #if canImport(Merry)
            let merry = MerryProcessRunner(workspace: root.path)
            let captured = OSAllocatedUnfairLock(initialState: Data())
            let request = ProcessRequest(requestID: UUID().uuidString, summary: "Transpile TypeScript",
                                         argv: ["esbuild", "--loader=ts"], stdinText: "let x: number = 42")
            let output = try await merry.run(request, stdout: { data in captured.withLock { $0.append(data) } },
                                             stderr: { _ in })
            guard output.status == .exited(code: 0),
                  captured.withLock({ String(decoding: $0, as: UTF8.self).contains("x = 42") }) else {
                throw ToolError("Merry process request failed")
            }
            report("Merry compiler request passed")
            #endif
            await WasmToolHost.shared.discardWarmRuntime()
            try await command(["toolchain", "install", "unknown"], expected: 1, contains: "Unknown tool")
            try await command(["esbuild", "--version"], contains: "0.28.2")
            try await command(["esbuild", "--version"], contains: "0.28.2")
            try await command(["sh", "-c", "printf 'let y: number = 3' | esbuild --loader=ts"], contains: "y = 3")
            let source = root.appending(path: "sample file.ts")
            try "export const x: number = 5".write(to: source, atomically: true, encoding: .utf8)
            try await command(["esbuild", "sample file.ts", "--bundle", "--outfile=out.js"])
            guard try String(contentsOf: root.appending(path: "out.js"), encoding: .utf8).contains("5") else {
                throw ToolError("Missing output")
            }
            try FileManager.default.createSymbolicLink(at: root.appending(path: "outside.ts"),
                                                      withDestinationURL: WasmTool.esbuild.file)
            try await command(["esbuild", "outside.ts", "--outfile=blocked.js"], expected: 1)
            try await command(["tsc", "--version"])
            try await command(["tsc", "--noEmit", "sample file.ts"])
            try "const x: number = 'bad'".write(to: source, atomically: true, encoding: .utf8)
            try await command(["tsc", "--noEmit", "sample file.ts"], expected: 2, contains: "TS2322")
            let cancelled = Task {
                try await shell.run(argv: ["tsc", "--noEmit", "sample file.ts"], cwd: nil, stdin: nil,
                                    stdout: { _ in }, stderr: { _ in })
            }
            try await Task.sleep(for: .milliseconds(150))
            cancelled.cancel()
            do {
                _ = try await cancelled.value
                throw ToolError("Cancelled command returned normally")
            } catch is CancellationError { report("Cancelled TypeScript check") }
            async let left: Void = command(["esbuild", "--version"], contains: "0.28.2")
            async let right: Void = command(["tsc", "--version"], contains: "7.1.2")
            _ = try await (left, right)
            report("Concurrent compiler runs passed")
            try testLSP(root: root, source: source, report: report)
            report("PASS")
        } catch { report("FAIL \(error.localizedDescription)\n\(EditorServices.report)") }
    }
    private static func testLSP(root: URL, source: URL, report: @Sendable (String) -> Void,
                                language: String = "typescript", invalidText: String? = nil) throws {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ToolError("socketpair") }
        let peer = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        defer { try? peer.close() }
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        var noPipe: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout.size(ofValue: noPipe)))
        guard startEditorServer(language == "jsonc" ? "json" : language, workspace: root, descriptor: pair[1]) else {
            throw ToolError("Editor bridge rejected workspace")
        }
        func send(_ method: String, _ params: [String: Any], id: Int? = nil) throws {
            var request: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { request["id"] = id }
            let data = try JSONSerialization.data(withJSONObject: request)
            try peer.write(contentsOf: Data("Content-Length: \(data.count)\r\n\r\n".utf8) + data)
        }
        var buffer = Data()
        func receive(_ id: Int) throws -> String {
            while buffer.count < 1024 * 1024 {
                if let header = buffer.range(of: Data("\r\n\r\n".utf8)),
                   let length = Int(String(decoding: buffer[..<header.lowerBound], as: UTF8.self)
                    .split(separator: "\r\n")[0].dropFirst("Content-Length: ".count)),
                   buffer.endIndex - header.upperBound >= length {
                    let body = buffer[header.upperBound..<(header.upperBound + length)]
                    let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                    buffer = Data(buffer.dropFirst(header.upperBound + length))
                    if let requestID = json?["id"], json?["method"] as? String == "client/registerCapability" {
                        let response = try JSONSerialization.data(withJSONObject: [
                            "jsonrpc": "2.0", "id": requestID, "result": NSNull()
                        ])
                        try peer.write(contentsOf: Data("Content-Length: \(response.count)\r\n\r\n".utf8) + response)
                        continue
                    }
                    if id == 0, json?["method"] as? String == "textDocument/publishDiagnostics",
                       let params = json?["params"] as? [String: Any], let errors = params["diagnostics"] as? [Any] {
                        return String(errors.count)
                    }
                    if json?["id"] as? Int == id { return String(decoding: body, as: UTF8.self) }
                    continue
                }
                var bytes = [UInt8](repeating: 0, count: 16384)
                let n = recv(pair[0], &bytes, 16384, 0)
                guard n > 0 else { throw ToolError("LSP stopped or timed out on request \(id)") }
                buffer.append(contentsOf: bytes.prefix(n))
            }
            throw ToolError("LSP response too large")
        }
        report("Starting \(language) LSP")
        try send("initialize", ["processId": NSNull(), "rootUri": root.absoluteString,
                                "capabilities": ["textDocument": ["diagnostic": [String: Bool](), "publishDiagnostics": [:]]]], id: 1)
        guard try receive(1).contains("capabilities") else { throw ToolError("LSP initialize") }
        report("LSP initialized")
        try send("initialized", [:])
        if let invalidText {
            try send("textDocument/didOpen", ["textDocument": ["uri": source.absoluteString, "version": 1,
                 "languageId": language, "text": invalidText]])
            guard try receive(0) != "0" else { throw ToolError("Missing diagnostic") }
            let valid = language == "zig" ? "const n = @import(\"other.zig\").count;" : language.hasPrefix("json") ? "{}" : ""
            try send("textDocument/didChange", ["textDocument": ["uri": source.absoluteString, "version": 2],
                                                 "contentChanges": [["text": valid]]])
            guard try receive(0) == "0" else { throw ToolError("Stale diagnostic") }
            if language == "zig" {
                try send("textDocument/hover", ["textDocument": ["uri": source.absoluteString],
                                                 "position": ["line": 0, "character": 33]], id: 2)
                guard try receive(2).contains("u32") else { throw ToolError("Missing Zig import hover") }
            }
            return
        }
        try send("textDocument/didOpen", ["textDocument": ["uri": source.absoluteString, "version": 1,
             "languageId": "typescript", "text": "const bad: string = 5;"]])
        try send("textDocument/diagnostic", ["textDocument": ["uri": source.absoluteString]], id: 2)
        let diagnostics = try receive(2)
        report(String(diagnostics.prefix(450)))
        guard diagnostics.contains("2322") else { throw ToolError("Missing live diagnostic") }
        try send("shutdown", [:], id: 3)
        _ = try receive(3)
        try send("exit", [:])
    }

}
#endif
