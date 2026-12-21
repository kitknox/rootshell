// Standalone macOS test. Run from the repository root:
// swiftc rootshell/Features/HTTPCapture/Views/CaptureJSONFormatter.swift \
//   scripts/tests/CaptureJSONFormatterTests.swift -o /tmp/pretty-tests && /tmp/pretty-tests
import Foundation

@main
struct CaptureJSONFormatterTests {
    static func main() async {
        func check(_ input: String, expected: String) async {
            let output = await CaptureJSONFormatter.pretty(Data(input.utf8))
            precondition(output == expected)
        }

        await check(#"{"z":[{},[ ],1.20e+2],"a":"雪\",["}"#, expected: #"""
        {
          "z": [
            {},
            [],
            1.20e+2
          ],
          "a": "雪\",["
        }
        """#)

        // Empty siblings must not accumulate nesting depth.
        let siblings = Array(repeating: "[]", count: 500)
        await check("[" + siblings.joined(separator: ",") + "]",
                    expected: "[\n  " + siblings.joined(separator: ",\n  ") + "\n]")

        let truncated = String(repeating: "[", count: 50_000)
        await check(truncated, expected: truncated)
        let nested = truncated + "0" + String(repeating: "]", count: 50_000)
        await check(nested, expected: nested)

        // Stay below the depth limit but exceed the output budget with indentation.
        let wide = String(repeating: "[", count: 100) + String(repeating: "0,", count: 25_000)
            + "0" + String(repeating: "]", count: 100)
        await check(wide, expected: wide)
    }
}
