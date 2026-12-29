import Foundation
import Observation
import UIKit

nonisolated extension TerminalTouchKeyboardModel {
    /// Letter-page arrangements. Raw values are persisted. A Latin layout keeps
    /// all 26 ASCII letters for shell commands. A layout in another script has
    /// none of them: its chords reach their QWERTY keys through
    /// `PositionalKeyMap`, and commands are typed on a Latin layout. The number
    /// and symbol pages are shared.
    enum Layout: String, CaseIterable, Sendable {
        case us
        case englishQWERTZ = "english-qwertz"
        case croatian, danish, dutch, estonian, finnish, french, german, hungarian
        case italian, latvian, lithuanian, norwegian, polish
        case brazilianPortuguese = "portuguese-brazil"
        case portuguese = "portuguese-portugal"
        case romanian, slovenian, spanish, swedish, turkish, ukrainian

        var displayName: String {
            switch self {
            case .us: String(localized: "English (US)", comment: "Terminal keyboard layout")
            case .englishQWERTZ: String(localized: "English (QWERTZ)", comment: "Terminal keyboard layout")
            case .croatian: String(localized: "Croatian (QWERTZ)", comment: "Terminal keyboard layout")
            case .danish: String(localized: "Danish", comment: "Terminal keyboard layout")
            case .dutch: String(localized: "Dutch", comment: "Terminal keyboard layout")
            case .estonian: String(localized: "Estonian", comment: "Terminal keyboard layout")
            case .finnish: String(localized: "Finnish", comment: "Terminal keyboard layout")
            case .french: String(localized: "French (AZERTY)", comment: "Terminal keyboard layout")
            case .german: String(localized: "German (QWERTZ)", comment: "Terminal keyboard layout")
            case .hungarian: String(localized: "Hungarian (QWERTZ)", comment: "Terminal keyboard layout")
            case .italian: String(localized: "Italian", comment: "Terminal keyboard layout")
            case .latvian: String(localized: "Latvian", comment: "Terminal keyboard layout")
            case .lithuanian: String(localized: "Lithuanian", comment: "Terminal keyboard layout")
            case .norwegian: String(localized: "Norwegian", comment: "Terminal keyboard layout")
            case .polish: String(localized: "Polish", comment: "Terminal keyboard layout")
            case .brazilianPortuguese: String(localized: "Portuguese (Brazil)", comment: "Terminal keyboard layout")
            case .portuguese: String(localized: "Portuguese (Portugal)", comment: "Terminal keyboard layout")
            case .romanian: String(localized: "Romanian", comment: "Terminal keyboard layout")
            case .slovenian: String(localized: "Slovenian (QWERTZ)", comment: "Terminal keyboard layout")
            case .spanish: String(localized: "Spanish", comment: "Terminal keyboard layout")
            case .swedish: String(localized: "Swedish", comment: "Terminal keyboard layout")
            case .turkish: String(localized: "Turkish (Q)", comment: "Terminal keyboard layout")
            case .ukrainian: String(localized: "Ukrainian", comment: "Terminal keyboard layout")
            }
        }

        /// The three typing rows; the third sits between Shift and Delete.
        var letterRows: [String] {
            switch self {
            case .us, .dutch, .estonian, .italian, .latvian, .lithuanian, .polish,
                 .brazilianPortuguese, .portuguese, .romanian:
                ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
            case .englishQWERTZ, .croatian, .hungarian, .slovenian: ["qwertzuiop", "asdfghjkl", "yxcvbnm"]
            case .german: ["qwertzuiopü", "asdfghjklöä", "yxcvbnm"]
            case .french: ["azertyuiop", "qsdfghjklm", "wxcvbn'"]
            case .spanish: ["qwertyuiop", "asdfghjklñ", "zxcvbnm"]
            case .swedish, .finnish: ["qwertyuiopå", "asdfghjklöä", "zxcvbnm"]
            case .danish: ["qwertyuiopå", "asdfghjklæø", "zxcvbnm"]
            case .norwegian: ["qwertyuiopå", "asdfghjkløæ", "zxcvbnm"]
            case .turkish: ["qwertyuıopğü", "asdfghjklşi", "zxcvbnmöç"]
            // Compact rows, 11 keys wide: ї, ґ and the apostrophe are on long-press.
            case .ukrainian: ["йцукенгшщзх", "фівапролджє", "ячсмитьбю"]
            }
        }

        /// Where a letter key sits; nil for text no letter row has.
        func position(of text: String) -> LetterPosition? {
            for (row, letters) in letterRows.enumerated() {
                if let index = letters.firstIndex(where: { String($0) == text }) {
                    return LetterPosition(row: row, column: letters.distance(from: letters.startIndex, to: index))
                }
            }
            return nil
        }

        /// Whether the letter rows carry the ASCII alphabet.
        var isLatin: Bool { Self.asciiLetters.isSubset(of: letterRows.joined()) }

        private static let asciiLetters = Set("abcdefghijklmnopqrstuvwxyz")

        /// The language VoiceOver reads the letters in. Latin letters are left
        /// to the system voice.
        var accessibilityLanguage: String? { isLatin ? nil : languageIdentifier }

        /// Suggestions and writing assistance are English only. Letter prediction
        /// reads the dictionaries `predictionLanguageCandidates` names.
        var usesEnglishTextModels: Bool { self == .us || self == .englishQWERTZ }

        /// The language code tagged on Space ("DE", "FR"); US English shows none.
        var spaceBadge: String? {
            switch self {
            case .us: nil
            // Apple's own tag; "UK" would read as a country.
            case .ukrainian: "УК"
            default: languageIdentifier.prefix(2).uppercased()
            }
        }

        /// The page key's title for the way back to the letters, in the
        /// layout's script as Apple's keyboards have it.
        var lettersKeyTitle: String { self == .ukrainian ? "АБВ" : "ABC" }

        /// What VoiceOver calls a long-press variant that it would read like
        /// another one; nil reads the variant itself. The two apostrophes look
        /// and sound alike, and only one of them is the shell's quote.
        func variantAccessibilityName(_ variant: String) -> String? {
            guard self == .ukrainian else { return nil }
            switch variant {
            case "\u{2BC}": return String(localized: "Ukrainian apostrophe", comment: "Terminal keyboard: VoiceOver name of the long-press variant ʼ (U+02BC)")
            case "'": return String(localized: "ASCII single quote", comment: "Terminal keyboard: VoiceOver name of the long-press variant ' (U+0027)")
            default: return nil
            }
        }

        private var languageIdentifier: String {
            switch self {
            case .us, .englishQWERTZ: "en"
            case .croatian: "hr"
            case .danish: "da"
            case .dutch: "nl"
            case .estonian: "et"
            case .finnish: "fi"
            case .french: "fr"
            case .german: "de"
            case .hungarian: "hu"
            case .italian: "it"
            case .latvian: "lv"
            case .lithuanian: "lt"
            case .norwegian: "nb"
            case .polish: "pl"
            case .brazilianPortuguese: "pt_BR"
            case .portuguese: "pt_PT"
            case .romanian: "ro"
            case .slovenian: "sl"
            case .spanish: "es"
            case .swedish: "sv"
            case .turkish: "tr"
            case .ukrainian: "uk"
            }
        }

        /// The system spelling dictionaries Letter Prediction asks for on this
        /// layout: its own language's, then English on a Latin layout, where
        /// commands and English words are typed too. `available` is UIKit's
        /// list, in the user's order of preference; a regional layout takes its
        /// own region ahead of that order. A language missing from the list is
        /// still asked for by name: UIKit completes Croatian without listing it.
        func predictionLanguageCandidates(available: [String]) -> [[String]] {
            func parts(_ identifier: String) -> [String] {
                identifier.lowercased().split { $0 == "_" || $0 == "-" }.map(String.init)
            }
            func candidates(_ identifier: String) -> [String] {
                let wanted = parts(identifier)
                var matches = available.filter { parts($0).first == wanted.first }
                if wanted.count > 1, let exact = matches.firstIndex(where: { parts($0) == wanted }) {
                    let preferred = matches.remove(at: exact)
                    matches.insert(preferred, at: 0)
                }
                return matches
            }
            var own = candidates(languageIdentifier)
            if self == .norwegian { own += candidates("no") }
            if own.isEmpty { own = [languageIdentifier] }
            let english = candidates("en")
            guard isLatin, !usesEnglishTextModels, !english.isEmpty else { return [own] }
            return [own, english]
        }

        /// What a dictionary can do for this layout, found by asking it: UIKit
        /// lists languages it has no words for, and some whose checker passes
        /// any string. `completions` and `isMisspelled` are that dictionary's
        /// answers; nil when it completes nothing.
        func predictionDictionary(language: String, completions: (String) -> [String],
                                  isMisspelled: (String) -> Bool) -> PredictionDictionary? {
            let rows = letterRows.map { lowercased($0).filter(\.isLetter) }
            // A dictionary with words completes some letter of the home row.
            guard rows[1].contains(where: { letter in
                !LetterPrior(prefix: String(letter), completions: completions(String(letter)), layout: self).isEmpty
            }) else { return nil }
            // The bottom row twice is no word: a checker that passes it cannot tell a finished one.
            return PredictionDictionary(language: language, spells: isMisspelled(rows[2] + rows[2]))
        }

        /// Lowercase letters each layout types: its rows and their long-press
        /// variants. English keeps to ASCII, as prediction always has there.
        private static let predictionLetters: [Layout: Set<Character>] = Dictionary(
            uniqueKeysWithValues: allCases.map { layout in
                guard layout.languageIdentifier != "en" else { return (layout, asciiLetters) }
                let variants = (tables[layout] ?? [:]).values.joined()
                return (layout, Set(layout.lowercased(layout.letterRows.joined() + variants).filter(\.isLetter)))
            })

        /// The row key each long-press letter is held on: "ї" on "і".
        private static let predictionKeys: [Layout: [Character: String]] = Dictionary(
            uniqueKeysWithValues: allCases.map { layout in
                let rows = Set(layout.lowercased(layout.letterRows.joined()))
                var keys: [Character: String] = [:]
                for (key, variants) in (tables[layout] ?? [:]).sorted(by: { $0.key < $1.key })
                where key.count == 1 && rows.contains(Character(key)) {
                    for letter in layout.lowercased(variants)
                    where letter.isLetter && !rows.contains(letter) && keys[letter] == nil {
                        keys[letter] = key
                    }
                }
                return (layout, keys)
            })

        /// A word lowercased the way this layout types it; nil when it holds
        /// anything the layout cannot type.
        func predictionWord(_ word: String) -> String? {
            let lower = lowercased(word)
            guard let letters = Self.predictionLetters[self], lower.allSatisfy(letters.contains) else { return nil }
            return lower
        }

        /// The word so far, as a dictionary is asked to complete it. A
        /// caseless first letter, the Ukrainian apostrophe, starts no word.
        func predictionPrefix(_ token: String) -> String? {
            guard token.first?.isCased == true else { return nil }
            return predictionWord(token)
        }

        /// The key a finger goes to for a letter: its own, or the one it is held on.
        func predictionKey(for letter: Character) -> String {
            Self.predictionKeys[self]?[letter] ?? String(letter)
        }

        private var locale: Locale? { self == .turkish ? Locale(identifier: "tr") : nil }

        private func lowercased(_ text: String) -> String {
            locale.map { text.lowercased(with: $0) } ?? text.lowercased()
        }

        /// One character in, one out: ß becomes ẞ, never "SS".
        func shifted(_ text: String) -> String {
            let upper = locale.map { text.uppercased(with: $0) } ?? text.uppercased()
            if upper.count == text.count { return upper }
            return text == "ß" ? "ẞ" : text
        }

        /// Text payload for a Shift chord. Non-letters stay nil and keep US key semantics.
        func shiftedLetter(_ text: String) -> Character? {
            guard text.count == 1, text.first?.isLetter == true else { return nil }
            return shifted(text).first
        }

        /// Apple's long-press list for this language, base key included, in Apple's order.
        func variants(for text: String, shifted isShifted: Bool) -> [String]? {
            let table = Self.tables[self == .englishQWERTZ ? .us : self] ?? [:]
            let list: [String]
            if isShifted, let upper = table[shifted(text)] {
                list = upper.split(separator: " ").map(String.init)
            } else if let lower = table[text] ?? Self.common[text] {
                list = lower.split(separator: " ").map { isShifted ? shifted(String($0)) : String($0) }
            } else { return nil }
            var seen = Set<String>()
            return list.filter { seen.insert($0).inserted }
        }

        /// The layouts the layout key steps through, in order, for the stored
        /// raw values. This layout is always one of them, and so is a Latin
        /// one, since another script cannot type a command. A raw value this
        /// build does not know (a newer build's, arriving by sync) is skipped.
        func enabledLayouts(_ stored: [String]) -> [Layout] {
            var seen = Set<Layout>()
            var layouts = stored.compactMap(Layout.init(rawValue:)).filter { seen.insert($0).inserted }
            if !layouts.contains(self) { layouts.insert(self, at: 0) }
            if !layouts.contains(where: \.isLatin) { layouts.append(.us) }
            return layouts
        }

        /// The layout to show where only Latin letters belong: this one, or the
        /// first Latin one the layout key steps through.
        func latinLayout(_ stored: [String]) -> Layout {
            isLatin ? self : enabledLayouts(stored).first(where: \.isLatin) ?? .us
        }

        /// The layout a keyboard shows when this one is the default and its tab
        /// or window chose `choice` with the layout key. The choice holds while
        /// it is one of the enabled layouts; without one, or once Settings
        /// takes it out of them, the default shows.
        func shown(choice: Layout?, stored: [String]) -> Layout {
            guard let choice, enabledLayouts(stored).contains(choice) else { return self }
            return choice
        }

        /// The layout after this one, wrapping.
        func next(in layouts: [Layout]) -> Layout {
            guard let index = layouts.firstIndex(of: self) else { return layouts.first ?? self }
            return layouts[(index + 1) % layouts.count]
        }

        /// The raw values to store for `layouts`. Raw values this build does
        /// not know keep their places, for the build that wrote them. One
        /// layout stores as none while none is stored, so the list goes on
        /// following the current layout. A list that named layouts keeps the
        /// one that is left: emptied, it would lose its line in the config file.
        static func storedLayouts(_ layouts: [Layout], keeping stored: [String]) -> [String] {
            let namedLayouts = stored.contains { Layout(rawValue: $0) != nil }
            var remaining = (layouts.count > 1 || namedLayouts ? layouts : [])[...]
            var list: [String] = []
            for value in stored {
                if Layout(rawValue: value) == nil {
                    list.append(value)
                } else if let layout = remaining.popFirst() {
                    list.append(layout.rawValue)
                }
            }
            return list + remaining.map(\.rawValue)
        }

        /// What choosing a layout changes in Settings.
        struct Choice: Equatable {
            /// The layout the choice is about.
            var layout: Layout
            /// The default layout to save; nil leaves the setting as it is.
            var saved: Layout?
            /// The list to save; nil leaves the setting as it is.
            var savedLayouts: [String]?
        }

        /// Makes `layout` the default in place of this one. Settings does this;
        /// the layout key only changes what its own keyboard shows. The layout
        /// joins the ones the layout key steps through when there are any, or
        /// when it is in another script and needs this one to return to; one
        /// Latin layout swapped for another stays a single layout. The list is
        /// written only when the new default alone would not lead to the same
        /// layouts. A setting the config file locks is not written: with the
        /// default locked nothing is saved, and neither is a default a locked
        /// list would not lead back from, so the layouts the key steps through
        /// stay as they were, and the key with them.
        func choosing(_ layout: Layout, stored: [String], layoutLocked: Bool = false,
                      layoutsLocked: Bool = false) -> Choice {
            var choice = Choice(layout: layout)
            guard layout != self, !layoutLocked else { return choice }
            var layouts = enabledLayouts(stored)
            if !layouts.contains(layout) {
                if layouts.count == 1, layout.isLatin { layouts = [layout] } else { layouts.append(layout) }
            }
            let alone = layout.enabledLayouts(stored)
            if alone != layouts {
                if !layoutsLocked {
                    choice.savedLayouts = Self.storedLayouts(layouts, keeping: stored)
                } else if !Set(layouts).isSubset(of: alone) {
                    return choice
                }
            }
            choice.saved = layout
            return choice
        }

        /// Brings in a layout from outside the enabled ones, for the keyboard's
        /// own list of every layout: what `choosing` does, or a place after the
        /// enabled ones when the config file locks the default. Nil for a
        /// layout that is enabled already, and when the file leaves no way to
        /// enable it.
        func enabling(_ layout: Layout, stored: [String], layoutLocked: Bool = false,
                      layoutsLocked: Bool = false) -> Choice? {
            let layouts = enabledLayouts(stored)
            guard !layouts.contains(layout) else { return nil }
            guard layoutLocked else {
                let choice = choosing(layout, stored: stored, layoutsLocked: layoutsLocked)
                return choice.saved == nil ? nil : choice
            }
            guard !layoutsLocked else { return nil }
            return Choice(layout: layout, savedLayouts: Self.storedLayouts(layouts + [layout], keeping: stored))
        }

        /// The raw values to store with `layout` added to the layouts the layout
        /// key steps through, after the rest.
        func adding(_ layout: Layout, stored: [String]) -> [String] {
            let layouts = enabledLayouts(stored)
            return layouts.contains(layout) ? stored : Self.storedLayouts(layouts + [layout], keeping: stored)
        }

        /// Whether `layout` can leave them. One layout always stays, and so does
        /// a Latin one.
        func canRemove(_ layout: Layout, stored: [String]) -> Bool {
            let layouts = enabledLayouts(stored)
            guard layouts.count > 1, layouts.contains(layout) else { return false }
            return !layout.isLatin || layouts.filter(\.isLatin).count > 1
        }

        /// Takes `layout` out of them; nil when it has to stay. Removing this
        /// layout makes the one that takes its place current.
        func removing(_ layout: Layout, stored: [String]) -> Choice? {
            guard canRemove(layout, stored: stored) else { return nil }
            var layouts = enabledLayouts(stored)
            guard let index = layouts.firstIndex(of: layout) else { return nil }
            layouts.remove(at: index)
            let current = layout == self ? layouts[min(index, layouts.count - 1)] : self
            let list = Self.storedLayouts(layouts, keeping: stored)
            return Choice(layout: current, saved: current == self ? nil : current,
                          savedLayouts: list == stored ? nil : list)
        }

        // Transcribed from the iOS 26.5 keyboard data (Keyboard-default.plist and
        // each language's Keyboard-<lang>.plist). Capitals are listed only where
        // Apple's order differs from the lowercase list.
        private static let common: [String: String] = [
            "!": "¡ !", "\"": "” “ „ » « \"", "$": "$ € £ ¥ ₩ ₽", "%": "‰ %", "&": "§ &", "'": "’ ‘ ` '",
            "-": "– — • -", ".": "… .", "/": "\\ /", "0": "° 0", "?": "¿ ?"
        ]
        private static let tables: [Layout: [String: String]] = [
            .us: [
                "$": "$ ¢", "I": "I Ì Í Î Ï Ǐ Ĩ Ī İ Į", "S": "S ẞ Ś Š Ş Ș", "a": "a à á â ä ǎ æ ã å ā ă ą",
                "c": "c ç ć č ċ", "d": "d ď ð", "e": "e è é ê ë ě ẽ ē ė ę", "g": "g ğ ġ", "h": "h ħ",
                "i": "i ì í î ï ǐ ĩ ī ı į", "k": "k ķ", "l": "l ł ļ ľ", "n": "n ñ ń ņ ň", "o": "o ò ó ô ö ǒ œ ø õ ō ő",
                "r": "r ř", "s": "s ß ş ș ś š", "t": "t ț ť þ", "u": "u ù ú û ü ǔ ũ ū ű ů ų", "w": "w ŵ",
                "y": "y ý ŷ ÿ", "z": "z ź ž ż"
            ],
            .croatian: [
                "S": "Š S Ś", "c": "č ć c ç", "d": "đ d", "s": "š s ß ś", "z": "ž z ź ż"
            ],
            .danish: [
                "\"": "“ „ ” « » \"", "S": "S Ś Š", "a": "æ å á a ä à â ã ā", "d": "ð d", "e": "é e ë", "i": "í i ï",
                "l": "l ł", "n": "n ñ ń", "o": "ø ó o ô ò õ œ ō ö", "s": "s ß ś š", "u": "ú u ü û ù ū", "y": "ý y ÿ",
                "æ": "æ ä", "ø": "ö ø"
            ],
            .dutch: [
                "a": "á ä â a à æ ã å ā", "c": "c ç", "e": "é ë ê e è ę ė ē", "i": "í ï i ì î į ī", "j": "j́ j",
                "n": "n ñ ń", "o": "ó ö ô o ò õ œ ø ō", "u": "ú ü û u ù ū"
            ],
            .estonian: [
                "S": "Š S Ś", "a": "ä a à á â æ ã å ā", "o": "õ ö o ô ò ó œ ø ō", "s": "š s ß ś", "u": "ü u û ù ú ū",
                "z": "ž z ź ż"
            ],
            .finnish: [
                "S": "Š S Ś Ŝ Ṣ Ș", "a": "ä å æ a à á â ã ā ạ", "c": "c ç č ĉ", "d": "d đ ð ḓ ď",
                "e": "e é è ë ê ẽ ē ẹ ė ǝ", "g": "g ǥ ǧ ģ", "i": "í i ì ï î ĩ ī ị", "k": "k ǩ ḵ ķ", "l": "l ł",
                "n": "n ñ ň ṋ ṉ ŋ", "o": "ö ø o ô ò ó õ ō ọ ȯ ő œ", "s": "š s ß ś ŝ ṣ ș", "t": "t ŧ ț ṱ ṯ þ",
                "u": "u ü ú ù û ũ ū ụ ů", "y": "y ÿ ý ỳ ŷ ỹ ȳ ẙ ẏ ɏ", "z": "ž z ź ż ʒ ǯ", "ä": "ä æ", "ö": "ö ø"
            ],
            .french: [
                "\"": "» « ” “ „ \"", ".": ". ·", "a": "à â ª a æ á ä ã å ā", "c": "ç c ć č", "e": "é è ê ë e ę ė ē",
                "i": "î ï i ì í į ī", "n": "n ñ ń", "o": "ô œ º o ö ò ó õ ø ō", "u": "û ù u ü ú ū", "y": "y ÿ"
            ],
            .german: [
                "\"": "„ “ ” « » \"", "'": "‚ ‹ › ‘ '", "-": "–", "a": "ä a à á â æ ã å ā", "c": "c ç ć č",
                "e": "é e è ê ë ė", "i": "i î ï í ī ì", "n": "n ñ ń", "o": "ö o ô ò ó õ œ ø ō", "s": "ß s ś š",
                "u": "ü u û ù ú ū", "y": "y ÿ"
            ],
            .hungarian: [
                "a": "á a à â ä æ ã å ā", "e": "é e è ê ë ę ė ē", "i": "í i î ï ì į ī", "o": "ö ő ó o ô ò õ œ ø ō",
                "u": "ú ü ű u û ù ū"
            ],
            .italian: [
                "0": "0º 0ª 0", "1": "1º 1ª 1", "2": "2º 2ª 2", "3": "3º 3ª 3", "4": "4º 4ª 4", "5": "5º 5ª 5",
                "6": "6º 6ª 6", "7": "7º 7ª 7", "8": "8º 8ª 8", "9": "9º 9ª 9", "S": "S Ś Š",
                "a": "à a á ª â ä æ ã å ā", "c": "c ç ć č", "e": "è é e ə ê ë ę ė ē", "i": "ì i í î ï į ī",
                "o": "ò ó o º ô ö õ œ ø ō", "s": "ß s ś š", "u": "ù u ú û ü ū"
            ],
            .latvian: [
                "S": "Š S Ś", "a": "ā a à á â ä æ ã å", "c": "č c ç ć", "e": "ē e è é ê ë ę ė", "g": "ģ g",
                "i": "ī i î ï ì í į", "k": "ķ k", "l": "ļ l ł", "n": "ņ n ñ ń", "r": "r ŗ", "s": "š s ß ś",
                "u": "ū u û ü ù ú", "z": "ž z ź ż"
            ],
            .lithuanian: [
                "S": "Š S Ś", "a": "ą a à á â ä æ ã å ā", "c": "č c ç ć", "e": "ė ę e è é ê ë ē", "i": "į i î ï ì í ī",
                "s": "š s ß ś", "u": "ų ū u û ü ù ú", "z": "ž z ź ż"
            ],
            .norwegian: [
                "\"": "« » “ ” „ \"", "a": "æ å à a ä á â ã ā ạ", "c": "c č ç ĉ", "d": "d đ ð ḓ ď",
                "e": "é e è ê ë ę ė ẹ ē ẽ ǝ", "g": "g ǥ ǧ ģ", "i": "i ï í ì î ĩ ī ị", "k": "k ǩ ḵ ķ", "l": "l ł",
                "n": "n ñ ň ṋ ṉ ŋ", "o": "ø ô ò ó o ö õ œ ō ȯ ọ ő œ", "s": "s š ŝ ṣ ș", "t": "t ŧ ț ṱ ṯ þ",
                "u": "ü u û ù ú ū ũ ů ụ", "y": "y ÿ ý ỳ ŷ ỹ ȳ ẙ ẏ ɏ", "z": "z ž ʒ ǯ", "æ": "æ ä", "ø": "ø ö", "•": "° •"
            ],
            .polish: [
                "S": "Ś S Š", "a": "ą a à á â ä æ ã å ā", "c": "ć c ç č", "e": "ę e è é ê ë ė ē", "l": "ł l",
                "n": "ń n ñ", "o": "ó o ô ö ò õ œ ø ō", "s": "ś s ß š", "z": "ż ź z ž"
            ],
            .brazilianPortuguese: [
                "1": "1º 1ª 1", "2": "2º 2ª 2", "3": "3º 3ª 3", "4": "4º 4ª 4", "5": "5º 5ª 5", "6": "6º 6ª 6",
                "7": "7º 7ª 7", "8": "8º 8ª 8", "9": "9º 9ª 9", "a": "á ã à â a ª ä å æ", "c": "ç c",
                "e": "é ê e è ę ė ē ë", "i": "í i î ì ï į ī", "n": "n ñ", "o": "ó õ ô o ò º ö œ ø ō", "u": "ú u ü ù û ū"
            ],
            .portuguese: [
                "1": "1.º 1.ª 1", "2": "2.º 2.ª 2", "3": "3.º 3.ª 3", "4": "4.º 4.ª 4", "5": "5.º 5.ª 5",
                "6": "6.º 6.ª 6", "7": "7.º 7.ª 7", "8": "8.º 8.ª 8", "9": "9.º 9.ª 9", "a": "á ã à â a ª ä å æ",
                "c": "ç c č ć", "e": "é ê e è ę ė ē ë", "i": "í i î ì ï į ī", "n": "n ñ", "o": "ó õ ô o ò º ö œ ø ō",
                "u": "ú u ü ù û ū"
            ],
            .romanian: [
                "\"": "„ ” » « “ \"", "S": "Ș S Ś Š", "a": "ă â a à á ä æ ã å ā", "i": "î i ï ì í į ī",
                "s": "ș s ß ś š", "t": "ț t"
            ],
            .slovenian: [
                "S": "Š S Ś", "a": "á a à â ä æ å ā", "c": "č ć c ç", "d": "đ ď d", "e": "é ě e è ê ë ē",
                "i": "í i î ï ì ī", "l": "ľ ĺ l", "n": "ň n ñ", "o": "ó o ô ö ò ø ō", "r": "ř ŕ r", "s": "š s ß ś",
                "t": "ť t", "u": "ú u û ü ù ū", "y": "ý y ÿ", "z": "ž z ź ż"
            ],
            .spanish: [
                "0": "0º 0ª 0", "1": "1º 1ª 1", "2": "2º 2ª 2", "3": "3º 3ª 3", "4": "4º 4ª 4", "5": "5º 5ª 5",
                "6": "6º 6ª 6", "7": "7º 7ª 7", "8": "8º 8ª 8", "9": "9º 9ª 9", "a": "á a ª à ä â ã å ą æ ā",
                "c": "c ç ć č", "d": "d đ", "e": "é e è ë ê ę ė ē", "i": "í i ï ì î į ī", "n": "n ñ ń",
                "o": "ó o º ò ö ô õ ø œ ō", "s": "s š", "u": "ú ü u ù û ū"
            ],
            .swedish: [
                "S": "S Ś Š Ŝ Ṣ Ș", "a": "ä å a á à â ã ā ạ æ", "c": "c ç č ĉ", "d": "d đ ð ḓ ď",
                "e": "é e ë è ê ẽ ē ę ė ẹ ǝ", "g": "g ǥ ǧ ģ", "i": "i ï í ì î ĩ ī ị", "k": "k ǩ ḵ ķ", "l": "l ł",
                "n": "n ñ ň ṋ ṉ ŋ", "o": "ö œ o ó ò ô õ ō ø ȯ ọ ő", "s": "ß s ś š ŝ ṣ ș", "t": "t ŧ ț ṱ ṯ þ",
                "u": "ü u ú ù û ũ ū ů ụ", "y": "y ÿ ý ỳ ŷ ỹ ȳ ẙ ẏ ɏ", "z": "z ž ʒ ǯ", "ä": "æ ä", "ö": "ø ö"
            ],
            .turkish: [
                "S": "Ş S Ś Š", "a": "a â", "c": "ç c ć č", "g": "ğ g", "i": "ı i î ï ì í į ī",
                "o": "ö o ô œ ò ó õ ø ō", "s": "ş s ß ś š", "u": "ü u û ù ú ū", "İ": "I İ Î Ï Ì Í Į"
            ],
            // Not Apple's lists: these are the three the compact rows leave off.
            // The apostrophe is the letter U+02BC that Apple's Ukrainian
            // layouts type, then ASCII. є ends its row, which puts it under the
            // finger and ʼ beside it.
            .ukrainian: [
                "г": "ґ г", "і": "і ї", "є": "' ʼ є"
            ],
        ]
    }

    /// A layout chosen while a finger holds a modifier. It waits for that
    /// finger: until then the keys go on sending what they show.
    struct PendingLayout: Equatable, Sendable {
        private(set) var layout: Layout?

        /// The layout key's next step, from the layout that waits if one does.
        func next(after showing: Layout, in layouts: [Layout]) -> Layout {
            (layout ?? showing).next(in: layouts)
        }

        /// The layout to show now; nil when it waits, or is the one showing. It
        /// waits for a held modifier, and once one waits, for every finger: a
        /// letter still down was pressed on the layout it saw.
        mutating func request(_ layout: Layout, showing: Layout, holding: Bool, fingersDown: Bool) -> Layout? {
            let waits = holding || (self.layout != nil && fingersDown)
            let changes = layout != showing
            self.layout = waits && changes ? layout : nil
            return waits || !changes ? nil : layout
        }

        /// The layout that waited, once no finger is down.
        mutating func release(fingersDown: Bool) -> Layout? {
            guard !fingersDown, let layout else { return nil }
            self.layout = nil
            return layout
        }

        mutating func cancel() { layout = nil }
    }
}

/// UIKit requires main-actor access. Share probes across keyboards and Settings,
/// leaving time for input and rendering between cold dictionary loads.
@MainActor
@Observable
final class PredictionDictionaryCache {
    typealias Layout = TerminalTouchKeyboardModel.Layout
    typealias DictionaryInfo = TerminalTouchKeyboardModel.PredictionDictionary
    private var results: [Layout: [DictionaryInfo]] = [:]
    @ObservationIgnored private var retryAfter: [Layout: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var pending: [Layout: Task<[DictionaryInfo]?, Never>] = [:]

    /// Settings observes the last completed result, even when a retry is due.
    func isMissing(_ layout: Layout) -> Bool {
        results[layout]?.isEmpty == true
    }

    func reset() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        results.removeAll()
        retryAfter.removeAll()
    }

    func cached(_ layout: Layout, now: ContinuousClock.Instant = .now) -> [DictionaryInfo]? {
        if let deadline = retryAfter[layout], now >= deadline { return nil }
        return results[layout]
    }

    /// nil means discovery was interrupted. Only a completed probe can report no words.
    func load(_ layout: Layout, available: [String], retryMissing: Bool = false,
              probe: @escaping @MainActor (String) -> DictionaryInfo?) async -> [DictionaryInfo]? {
        guard !Task.isCancelled else { return nil }
        if let task = pending[layout] { return await task.value }
        if let found = cached(layout), !found.isEmpty || !retryMissing { return found }
        let task = Task<[DictionaryInfo]?, Never> { @MainActor in
            var found: [DictionaryInfo] = []
            for candidates in layout.predictionLanguageCandidates(available: available) {
                for language in candidates {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return nil }
                    if let dictionary = probe(language) {
                        found.append(dictionary)
                        break
                    }
                }
                // English supplements a working local dictionary only.
                if found.isEmpty { break }
            }
            guard !Task.isCancelled else { return nil }
            results[layout] = found
            retryAfter[layout] = found.isEmpty ? .now + .seconds(30) : nil
            pending[layout] = nil
            return found
        }
        pending[layout] = task
        return await task.value
    }
}

@MainActor
extension TerminalTouchKeyboardModel.Layout {
    private static let dictionaries = PredictionDictionaryCache()
    private static let dictionaryChecker = UITextChecker()
    private static let forgetsDictionariesWhenAway: any NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { dictionaries.reset() } }

    var predictionDictionaryMissing: Bool { Self.dictionaries.isMissing(self) }

    var cachedPredictionDictionaries: [TerminalTouchKeyboardModel.PredictionDictionary]? {
        Self.dictionaries.cached(self)
    }

    @discardableResult
    func loadPredictionDictionaries(retryMissing: Bool = false) async -> [TerminalTouchKeyboardModel.PredictionDictionary]? {
        guard UIApplication.shared.applicationState == .active else { return nil }
        _ = Self.forgetsDictionariesWhenAway
        return await Self.dictionaries.load(self, available: UITextChecker.availableLanguages, retryMissing: retryMissing) { language in
            let checker = Self.dictionaryChecker
            return predictionDictionary(language: language, completions: { prefix in
                checker.completions(forPartialWordRange: NSRange(location: 0, length: prefix.utf16.count),
                                    in: prefix, language: language) ?? []
            }, isMisspelled: { word in
                checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: word.utf16.count),
                                              startingAt: 0, wrap: false, language: language).location != NSNotFound
            })
        }
    }
}

nonisolated extension UIKeyboardType {
    /// Whether a field of this type is for Latin text: an address, or one that
    /// asks for ASCII. Another script's layout would type nothing it accepts.
    var takesLatinLettersOnly: Bool {
        switch self {
        case .URL, .emailAddress, .asciiCapable, .numbersAndPunctuation: true
        default: false
        }
    }

    /// The same for a field that also says what it holds. One that names no
    /// keyboard is judged by that: an address or an account name is Latin
    /// text. A keyboard it did name stands, so a search field that takes
    /// addresses too keeps the user's script.
    func takesLatinLettersOnly(holding content: UITextContentType?) -> Bool {
        if takesLatinLettersOnly { return true }
        guard self == .default, let content else { return false }
        return content == .URL || content == .emailAddress || content == .username
    }
}
