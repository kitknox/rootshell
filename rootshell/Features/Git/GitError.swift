#if !targetEnvironment(macCatalyst)

import Foundation

/// Wraps a libgit2 C API call, throwing a descriptive error on failure.
func lg2Check(_ error: Int32, _ message: String, extra: String? = nil) throws {
    guard error < 0 else { return }
    let lg2err = git_error_last()
    let detail: String
    if let lg2err, let msg = lg2err.pointee.message {
        detail = String(cString: msg)
    } else {
        detail = "unknown error"
    }
    throw GitError.libgit2(code: error, message: message, detail: detail, extra: extra)
}

/// Request to open an editor for composing a commit message.
struct GitEditorRequest: Sendable {
    let filePath: String
    let workingDirectory: String
    let passthroughArgs: [String]  // flags to forward (e.g., ["--allow-empty"])
    /// The file already holds a message (amend, merge, -c), so nothing should replace it.
    var hasInitialMessage = false
}

/// Errors from git command execution.
enum GitError: LocalizedError {
    case libgit2(code: Int32, message: String, detail: String, extra: String?)
    case invalidArguments(String)
    case notARepository
    case cancelled
    case editorNeeded(request: GitEditorRequest)
    /// Bad command line: `error: <message>`, exit 129.
    case usage(String)
    /// Refused operation: `error: <message>`, exit 1.
    case failed(String)
    /// `error: <message>` with the exit status git documents for it.
    case status(Int32, String)
    /// A message git prints without a prefix, and its exit status.
    case message(Int32, String)

    var errorDescription: String? {
        switch self {
        case .libgit2(_, let message, let detail, let extra):
            var desc = "\(message): \(detail)"
            if let extra { desc += " (\(extra))" }
            return desc
        case .invalidArguments(let msg), .usage(let msg), .failed(let msg), .status(_, let msg),
             .message(_, let msg):
            return msg
        case .notARepository:
            return "not a git repository (or any parent up to mount point /)"
        case .cancelled:
            return "operation cancelled"
        case .editorNeeded:
            return "editor needed for commit message"
        }
    }

    var styledDescription: String {
        // A bare usage error prints only the usage text.
        if case .usage(let text) = self, text.isEmpty { return "" }
        let msg = (errorDescription ?? "unknown error").replacingOccurrences(of: "\n", with: "\r\n")
        if case .message = self { return msg + "\r\n" }
        let label: String
        switch self {
        case .usage, .failed, .status: label = "error: "
        default: label = "fatal: "
        }
        return "\(GitStyle.fg(GitStyle.errorColor, label))\(msg)\r\n"
    }

    /// Exit status git uses for this kind of failure.
    var exitCode: Int32 {
        switch self {
        case .usage: return 129
        case .failed: return 1
        case .status(let code, _), .message(let code, _): return code
        case .cancelled: return 130
        default: return 128
        }
    }
}

#endif
