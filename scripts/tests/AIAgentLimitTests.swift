// Standalone Catalyst test. The logic-only XCTest target doesn't include the AI tools.
// Run from the repository root with bash:
// agent=rootshell/Features/AIAgent
// xcrun swiftc -target "$(uname -m)-apple-ios18.0-macabi" \
//   -F "$(xcrun --show-sdk-path)/System/iOSSupport/System/Library/Frameworks" \
//   "$agent/Core/AIAgentFileTools.swift" \
//   "$agent"/Web/{WebBrowserManager,WebContentExtractor,WebFetchResult,WebSearchParser}.swift \
//   scripts/tests/AIAgentLimitTests.swift -o /tmp/agent-tests && /tmp/agent-tests
import Foundation

// Keep the standalone test independent of the session executor.
struct CommandExecutionResult {
    let output: String
    let exitCode: Int?
    let duration: TimeInterval
}

@main
struct AIAgentLimitTests {
    @MainActor
    static func main() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "one\ntwo\nthree".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let root = file.deletingLastPathComponent().path

        func read(_ offset: Int?, _ limit: Int?) -> CommandExecutionResult {
            AIAgentFileToolHandler.readFile(
                path: file.lastPathComponent, offset: offset, limit: limit,
                workingDirectory: root, sandboxRoot: root
            )
        }

        for count in [Int.min, -1, 0] {
            precondition(read(2, count).exitCode == 1)
            do {
                _ = try await WebBrowserManager.shared.search(query: "test", maxResults: count)
                preconditionFailure("Expected a validation error for max_results=\(count)")
            } catch WebBrowserError.invalidMaxResults {
                let message = WebSearchParser.formatError(.invalidMaxResults)
                precondition(message == "Error: max_results must be an integer from 1 to 10.")
            }
        }

        precondition(read(nil, nil).output == "1\tone\n2\ttwo\n3\tthree\n")
        precondition(read(.min, 1).output == "[Showing lines 1-1 of 3 total]\n1\tone\n")
        precondition(read(2, .max).output == "[Showing lines 2-3 of 3 total]\n2\ttwo\n3\tthree\n")
        precondition(read(.max, .max).exitCode == 1)
        print("AI tool limit tests passed")
    }
}
