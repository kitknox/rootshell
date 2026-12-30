import XCTest

final class KeyMacroTests: XCTestCase {
    private typealias Step = SequenceStep

    private func key(_ key: Step.SpecialKey, _ modifiers: Set<Step.KeyModifier> = []) -> Step.KeyCombo {
        Step.KeyCombo(modifiers: modifiers, key: .special(key))
    }

    // MARK: Nested keys and repeats

    func testRepeatsAndNestedKeysAreSpelledOut() throws {
        let inner = UUID()
        let keys: [UUID: [Step]] = [inner: [.text("x"), .wait(milliseconds: 100)]]
        let steps: [Step] = [.repeated(.keyCombo(key(.arrowUp)), times: 2), .repeated(.run(inner), times: 2)]
        XCTAssertEqual(try KeyMacro.flatten(steps) { keys[$0] }, [
            .keyCombo(key(.arrowUp)), .keyCombo(key(.arrowUp)),
            .text("x"), .wait(milliseconds: 100), .text("x"), .wait(milliseconds: 100),
        ])
    }

    func testAKeyThatRunsItselfIsCaughtAtAnyDepth() {
        let a = UUID(), b = UUID()
        let keys: [UUID: [Step]] = [a: [.run(b)], b: [.text("b"), .run(a)]]
        XCTAssertThrowsError(try KeyMacro.flatten([.run(a)]) { keys[$0] }) { XCTAssertEqual($0 as? KeyMacro.Problem, .runsItself) }
        // In the editor, the key being edited is already running.
        XCTAssertThrowsError(try KeyMacro.flatten([.run(b)], within: [a]) { keys[$0] }) {
            XCTAssertEqual($0 as? KeyMacro.Problem, .runsItself)
        }
        // Twice in a row is not a cycle.
        XCTAssertEqual(try KeyMacro.flatten([.run(b), .run(b)]) { _ in [.text("b")] }.count, 2)
    }

    func testADeletedKeyStopsTheWholeMacro() {
        XCTAssertThrowsError(try KeyMacro.flatten([.text("rm "), .run(UUID())]) { _ in nil }) {
            XCTAssertEqual($0 as? KeyMacro.Problem, .missingKey)
        }
    }

    func testGrowthIsBounded() {
        // Each key runs the next one twice, and the last sends nothing.
        let ids = (0..<40).map { _ in UUID() }
        func sequence(_ id: UUID) -> [Step]? {
            let index = ids.firstIndex(of: id)!
            return index + 1 < ids.count ? [.run(ids[index + 1]), .run(ids[index + 1])] : []
        }
        XCTAssertThrowsError(try KeyMacro.flatten([.run(ids[0])], sequence: sequence)) {
            XCTAssertEqual($0 as? KeyMacro.Problem, .tooLong)
        }
        let nested = Step.repeated(.repeated(.text("x"), times: 100), times: 100)
        XCTAssertThrowsError(try KeyMacro.flatten([nested]) { _ in nil }) { XCTAssertEqual($0 as? KeyMacro.Problem, .tooLong) }
    }

    func testNestedKeysAreFoundAtAnyDepth() {
        let a = UUID(), b = UUID(), c = UUID(), gone = UUID(), unrelated = UUID()
        // b runs c inside repeats, and c runs both a deleted key and a again.
        let keys: [UUID: [Step]] = [
            a: [.text("a"), .run(b)], b: [.repeated(.repeated(.run(c), times: 2), times: 3)],
            c: [.run(gone), .run(a)], unrelated: [.run(b)],
        ]
        XCTAssertEqual(KeyMacro.withNestedKeys([a]) { keys[$0] }, [a, b, c, gone])
        XCTAssertEqual(KeyMacro.withNestedKeys([]) { keys[$0] }, [])
    }

    func testRepeatCountsFromElsewhereAreClamped() throws {
        XCTAssertEqual(try KeyMacro.flatten([.repeated(.text("x"), times: -4)]) { _ in nil }.count, 1)
        XCTAssertEqual(try KeyMacro.flatten([.repeated(.text("x"), times: .max)]) { _ in nil }.count, 100)
    }

    // MARK: Values

    func testQuestionsWithOnePromptShareAnAnswer() throws {
        let branch = Step.Question(prompt: "Branch", initial: "main")
        let steps: [Step] = [.text("git switch "), .ask(branch), .text(" && git pull origin "), .ask(branch)]
        XCTAssertEqual(KeyMacro.questions(in: steps), [branch])
        XCTAssertEqual(try KeyMacro.outputs(for: steps, answers: ["Branch": "dev"]) { nil },
                       [.text("git switch "), .text("dev"), .text(" && git pull origin "), .text("dev")])
    }

    func testValues() throws {
        let now = Date(timeIntervalSince1970: 1_767_225_845)
        let utc = TimeZone(identifier: "UTC")!
        func value(_ variable: Step.Variable) throws -> KeyMacro.Output? {
            try KeyMacro.outputs(for: [.insert(variable)], now: now, timeZone: utc) { "a\nb" }.first
        }
        XCTAssertEqual(try value(.date), .text("2026-01-01"))
        XCTAssertEqual(try value(.time), .text("00:04:05"))
        XCTAssertEqual(try value(.timestamp), .text("20260101-000405"))
        XCTAssertEqual(try value(.unixTime), .text("1767225845"))
        // Lines on the clipboard must not run one by one.
        XCTAssertEqual(try value(.clipboard), .paste("a\nb"))
    }

    func testAnEmptyClipboardStopsTheMacro() {
        for clipboard in [nil, ""] as [String?] {
            XCTAssertThrowsError(try KeyMacro.outputs(for: [.text("rm -r "), .insert(.clipboard)]) { clipboard }) {
                XCTAssertEqual($0 as? KeyMacro.Problem, .emptyClipboard)
            }
        }
        XCTAssertNoThrow(try KeyMacro.outputs(for: [.text("ls")]) { XCTFail("read the clipboard for nothing"); return nil })
    }

    // MARK: Keys and text

    func testLineBreaksInTextAreReturns() {
        XCTAssertEqual(Step.text("a\nb\r\nc").terminalData(), Data("a\rb\rc".utf8))
    }

    func testFunctionKeyBytes() {
        func bytes(_ special: Step.SpecialKey, _ modifiers: Set<Step.KeyModifier> = []) -> String {
            String(decoding: key(special, modifiers).terminalData(), as: UTF8.self)
        }
        XCTAssertEqual(bytes(.f1), "\u{1B}OP")
        XCTAssertEqual(bytes(.f4, [.shift]), "\u{1B}[1;2S")
        XCTAssertEqual(bytes(.f5), "\u{1B}[15~")
        XCTAssertEqual(bytes(.f6), "\u{1B}[17~")
        XCTAssertEqual(bytes(.f10), "\u{1B}[21~")
        XCTAssertEqual(bytes(.f11), "\u{1B}[23~")
        XCTAssertEqual(bytes(.f12, [.ctrl]), "\u{1B}[24;5~")
        XCTAssertEqual(bytes(.insert), "\u{1B}[2~")
        XCTAssertEqual(Step.ComboKey.special(.f12).input, "F12")
        XCTAssertNil(Step.SpecialKey.insert.functionNumber)
    }

    // MARK: Abbreviations

    func testAnAbbreviationStandsOnItsOwn() {
        func match(_ document: String) -> String? { KeyMacro.abbreviation(endingIn: document, among: ["gst", ";d"]) }
        XCTAssertEqual(match("gst"), "gst")
        XCTAssertEqual(match("cd x; gst"), "gst")
        XCTAssertEqual(match("echo ;d"), ";d")
        XCTAssertNil(match("xgst"))
        XCTAssertNil(match("gst "))
        XCTAssertNil(match(""))
        XCTAssertTrue(KeyMacro.isUsableAbbreviation(";d"))
        for text in ["d", "a b", "é1", String(repeating: "a", count: 33)] { XCTAssertFalse(KeyMacro.isUsableAbbreviation(text)) }
    }

    // MARK: Storage

    func testStepsSurviveStorage() throws {
        let steps: [Step] = [
            .text("a"), .paste("b\nc"), .insert(.uuid), .ask(Step.Question(prompt: "Host", isSecret: true)),
            .wait(milliseconds: 250), .run(UUID()), .repeated(.keyCombo(key(.f5, [.ctrl])), times: 3),
        ]
        XCTAssertEqual(try JSONDecoder().decode([Step].self, from: JSONEncoder().encode(steps)), steps)
    }

    func testStepsSavedBeforeMacrosStillLoad() throws {
        let saved = #"[{"text":{"_0":"ls"}},{"keyCombo":{"_0":{"modifiers":["ctrl"],"key":{"type":"letter","value":"b"}}}}]"#
        XCTAssertEqual(try JSONDecoder().decode([Step].self, from: Data(saved.utf8)),
                       [.text("ls"), .keyCombo(Step.KeyCombo(modifiers: [.ctrl], key: .letter("b")))])
    }

    func testOlderBuildsGetAllOfASequenceOrNone() {
        let basic: [Step] = [.text("ls"), .keyCombo(key(.returnKey))]
        XCTAssertEqual(Step.forOlderBuilds(basic), basic)
        for new in [.wait(milliseconds: 100), .keyCombo(key(.f1)), .repeated(.text("x"), times: 2)] as [Step] {
            XCTAssertEqual(Step.forOlderBuilds(basic + [new]), [])
        }
    }
}
