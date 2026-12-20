// Standalone macOS test. Run from the repository root with bash:
// capture=rootshell/Features/HTTPCapture
// swiftc rootshell/Core/Networking/Geo/IPAddressExtractor.swift \
//   "$capture"/Model/Capture{Models,BodyDecoder}.swift "$capture"/Export/CaptureExporters.swift \
//   scripts/tests/CaptureHARTests.swift -o /tmp/har-tests && /tmp/har-tests
import Foundation

@main
struct CaptureHARTests {
    static func main() throws {
        let meta = CaptureSessionMeta(id: "test", name: "Test", createdAt: Date())
        var tx = CaptureTransaction(id: "1", kind: .http, started: Date())
        tx.url = "https://alice:s3cr3t@example.org/search?q=a%26b&access_token=tok_123&%61pi_key=key-secret&TOKEN=duplicate&token=second-secret"
        let redirect = "/next?code=code-secret&token=tok_456&page=2#access_token=fragment-secret"
        let names = ["Authorization", "Proxy-Authorization", "Cookie", "Set-Cookie", "Cookie2",
                     "Set-Cookie2", "X-API-Key", "X-Auth-Token", "X-CSRF-Token", "X-XSRF-Token",
                     "x-amz-sso_bearer_token"]
        let credentials = names.map { [$0, "sk-live-123"] }
        tx.requestHeaders = CaptureHeader.list(credentials + [["Referer", tx.url], ["Accept", "text/html"]])
        tx.responseHeaders = CaptureHeader.list(credentials + [["Location", redirect]])

        func export(_ sanitize: Bool) throws -> String {
            let data = try CaptureHAR.build(meta: meta, transactions: [tx], bodies: [:], sanitize: sanitize)
            return String(decoding: data, as: UTF8.self)
        }

        let full = try export(false)
        let clean = try export(true)
        let secrets = ["alice", "s3cr3t", "tok_123", "key-secret", "duplicate", "second-secret", "code-secret",
                       "tok_456", "fragment-secret", "sk-live-123"]
        precondition(full.contains(tx.url) && full.contains(redirect) && secrets.allSatisfy(full.contains))
        let leaked = secrets.filter(clean.contains)
        guard leaked.isEmpty else {
            print("Unexpected values in sanitized HAR", leaked)
            exit(1)
        }

        let har = try JSONSerialization.jsonObject(with: Data(clean.utf8)) as! [String: Any]
        let log = har["log"] as! [String: Any]
        let entry = (log["entries"] as! [[String: Any]])[0]
        let request = entry["request"] as! [String: Any]
        let response = entry["response"] as! [String: Any]
        let query = request["queryString"] as! [[String: String]]
        precondition(query.map { $0["value"]! } == ["a&b", "REDACTED", "REDACTED", "REDACTED", "REDACTED"])
        let url = request["url"] as! String
        precondition(url.hasPrefix("https://example.org/search?q=a%26b&access_token=REDACTED"))
        let headers = request["headers"] as! [[String: String]]
        precondition(headers == [["name": "Referer", "value": url], ["name": "Accept", "value": "text/html"]])
        let location = "/next?code=REDACTED&token=REDACTED&page=2"
        precondition(response["redirectURL"] as? String == location)
        precondition(response["headers"] as! [[String: String]] == [["name": "Location", "value": location]])
        tx.responseHeaders = CaptureHeader.list([
            ["lOcAtIoN", "//alice:s3cr3t@example.org/path?API_KEY=key-secret"],
            ["Content-Location", "https://alice:s3cr3t@[invalid/path?token=tok_123"],
        ])
        let alternate = try export(true)
        precondition(alternate.contains("//example.org/path?API_KEY=REDACTED"))
        precondition(!secrets.contains(where: alternate.contains))
        print("CaptureHAR tests passed")
    }
}
