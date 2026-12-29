#if !targetEnvironment(macCatalyst)
import XCTest
import GhosttyKit
@testable import rootshell

/// Font and theme names come from imported files and are written into
/// line-based config files. A line break in one must never add a setting.
final class ConfigLineTests: XCTestCase {
    /// Each payload tries to add `font-size = 40` after the name.
    private let injected: [String] = [
        "Menlo\nfont-size = 40",
        "Menlo\r\nfont-size = 40",
        "Menlo\rfont-size = 40",
        "Menlo\u{85}font-size = 40",
        "Menlo\u{2028}font-size = 40",
        "Menlo\u{2029}font-size = 40",
        "Menlo\u{0B}font-size = 40",
        "Menlo\u{0C}font-size = 40",
        "Menlo\tfont-size = 40",
        "Menlo\u{0}font-size = 40",
        "Menlo\u{7F}font-size = 40",
        "Menlo\u{1B}font-size = 40",
    ]

    func testRejectsControlAndLineBreakCharacters() {
        for value in injected {
            XCTAssertFalse(ConfigLine.isWritable(value), value.debugDescription)
            XCTAssertNil(ConfigLine.make("font-family", value), value.debugDescription)
        }
    }

    func testAcceptsOrdinaryNames() {
        for name in ["FiraCode Nerd Font Mono", "JetBrains Mono NL", "Medium Italic",
                     "Noto Sans Mono CJK JP", "思源黑体", "Cafe\u{301}", "Catppuccin Mocha (Custom)"] {
            XCTAssertEqual(ConfigLine.make("font-family", name), "font-family = \(name)")
        }
    }

    /// Loads `lines` into the bundled Ghostty library and returns font-size.
    private func ghosttyFontSize(_ lines: [String]) throws -> Float {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("config-line-\(UUID().uuidString).conf")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let cfg = try XCTUnwrap(ghostty_config_new())
        defer { ghostty_config_free(cfg) }
        ghostty_config_load_file(cfg, file.path)
        ghostty_config_finalize(cfg)
        var size: Float = 0
        XCTAssertTrue(ghostty_config_get(cfg, &size, "font-size", UInt("font-size".utf8.count)))
        return size
    }

    /// Witness: written as plain interpolation, a line feed adds a setting.
    func testGhosttyReadsLineAfterLineFeed() throws {
        XCTAssertEqual(try ghosttyFontSize(["font-size = 13", "font-family = Menlo\nfont-size = 40"]), 40)
        XCTAssertEqual(try ghosttyFontSize(["font-size = 13", "font-family = Menlo\r\nfont-size = 40"]), 40)
    }

    func testConfigLinesNeverAddSettings() throws {
        for value in injected {
            let lines = ["font-size = 13"] + [ConfigLine.make("font-family", value), ConfigLine.make("theme", value),
                                              ConfigLine.make("font-style", value)].compactMap { $0 }
            XCTAssertEqual(try ghosttyFontSize(lines), 13, value.debugDescription)
        }
    }

    func testConfigFileWriteBackRefusesLineBreaks() throws {
        let family = try XCTUnwrap(SettingsRegistry.shared.definition(forConfigKey: "font-family"))
        let theme = try XCTUnwrap(SettingsRegistry.shared.definition(forConfigKey: "theme"))
        for value in injected {
            XCTAssertNil(ConfigOverlayCodec.encode(.string(value), for: family), value.debugDescription)
            XCTAssertNil(ConfigOverlayCodec.encode(.string(value), for: theme), value.debugDescription)
            XCTAssertNil(ConfigOverlayCodec.encode(.stringArray(["Menlo", value]), for: family), value.debugDescription)
        }
        XCTAssertEqual(ConfigOverlayCodec.encode(.string("JetBrains Mono"), for: family), ["JetBrains Mono"])
    }
}
#endif
