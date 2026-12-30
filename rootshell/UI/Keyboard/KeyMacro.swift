//
//  KeyMacro.swift
//  rootshell
//
//  Turns a sequence into the exact things to send: nested keys and repeats
//  spelled out, answers and values filled in. Everything that can go wrong
//  does so here, before the first byte is sent.
//

import Foundation

nonisolated enum KeyMacro {
    enum Output: Equatable, Sendable {
        case combo(SequenceStep.KeyCombo)
        case text(String)
        case paste(String)
        case wait(milliseconds: Int)
    }

    enum Problem: Error, Equatable {
        case missingKey, runsItself, tooLong, emptyClipboard
    }

    /// Bounds a chain of keys that repeat one another.
    static let maxSteps = 2000

    /// The steps with no `run` or `repeated` left. `keys` are the custom keys
    /// already being spelled out, so one that comes round again is caught.
    static func flatten(_ steps: [SequenceStep], within keys: Set<UUID> = [],
                        sequence: (UUID) -> [SequenceStep]?) throws(Problem) -> [SequenceStep] {
        var budget = maxSteps
        return try flatten(steps, within: keys, budget: &budget, sequence: sequence)
    }

    private static func flatten(_ steps: [SequenceStep], within keys: Set<UUID>, budget: inout Int,
                                sequence: (UUID) -> [SequenceStep]?) throws(Problem) -> [SequenceStep] {
        var result: [SequenceStep] = []
        for step in steps {
            // Counts visits too: keys that run each other twice grow without sending anything.
            budget -= 1
            guard budget >= 0 else { throw .tooLong }
            switch step {
            case .run(let id):
                guard !keys.contains(id) else { throw .runsItself }
                guard let nested = sequence(id) else { throw .missingKey }
                result += try flatten(nested, within: keys.union([id]), budget: &budget, sequence: sequence)
            case .repeated(let step, let times):
                let once = try flatten([step], within: keys, budget: &budget, sequence: sequence)
                let times = SequenceStep.repeatRange.clamp(times)
                guard result.count + once.count * times <= maxSteps else { throw .tooLong }
                for _ in 0..<times { result += once }
            default:
                result.append(step)
            }
            guard result.count <= maxSteps else { throw .tooLong }
        }
        return result
    }

    /// `keys` and every custom key they run, however deep. Unlike `flatten`, a
    /// missing key or a cycle is no obstacle.
    static func withNestedKeys(_ keys: Set<UUID>, sequence: (UUID) -> [SequenceStep]?) -> Set<UUID> {
        var found = keys
        var pending = Array(keys)
        while let key = pending.popLast() {
            for step in sequence(key) ?? [] {
                if let nested = step.ranKey, found.insert(nested).inserted { pending.append(nested) }
            }
        }
        return found
    }

    /// What to ask before running flattened steps, one question per prompt.
    static func questions(in steps: [SequenceStep]) -> [SequenceStep.Question] {
        var seen: Set<String> = []
        return steps.compactMap { step in
            guard case .ask(let question) = step, seen.insert(question.prompt).inserted else { return nil }
            return question
        }
    }

    /// `answers` are by prompt. `clipboard` is read once, and only if a step wants it.
    static func outputs(for steps: [SequenceStep], answers: [String: String] = [:], now: Date = .now,
                        timeZone: TimeZone = .current, clipboard: () -> String?) throws(Problem) -> [Output] {
        var pasted: String?
        var result: [Output] = []
        for step in steps {
            switch step {
            case .keyCombo(let combo): result.append(.combo(combo))
            case .text(let text): result.append(.text(text))
            case .paste(let text): result.append(.paste(text))
            case .wait(let milliseconds): result.append(.wait(milliseconds: SequenceStep.waitRange.clamp(milliseconds)))
            case .ask(let question): result.append(.text(answers[question.prompt] ?? question.initial))
            case .insert(.clipboard):
                if pasted == nil { pasted = clipboard() }
                // "rm -r " and a Return must not go out with nothing between them.
                guard let pasted, !pasted.isEmpty else { throw .emptyClipboard }
                result.append(.paste(pasted))
            case .insert(let variable): result.append(.text(value(of: variable, now: now, timeZone: timeZone)))
            case .run, .repeated: break
            }
        }
        return result
    }

    private static func value(of variable: SequenceStep.Variable, now: Date, timeZone: TimeZone) -> String {
        func formatted(_ format: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter.string(from: now)
        }
        switch variable {
        case .clipboard: return ""
        case .date: return formatted("yyyy-MM-dd")
        case .time: return formatted("HH:mm:ss")
        case .timestamp: return formatted("yyyyMMdd-HHmmss")
        case .unixTime: return String(Int(now.timeIntervalSince1970))
        case .uuid: return UUID().uuidString.lowercased()
        }
    }

    /// The abbreviation that ends `document`, on its own after a space or at the start.
    static func abbreviation(endingIn document: String, among abbreviations: Set<String>) -> String? {
        let word = String(document.reversed().prefix { !$0.isWhitespace }.reversed())
        return abbreviations.contains(word) ? word : nil
    }

    static let abbreviationRange = 2...32

    /// What a typed abbreviation can be: printable ASCII with no spaces, which
    /// every shell erases one character at a time.
    static func isUsableAbbreviation(_ text: String) -> Bool {
        abbreviationRange.contains(text.count) && text.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}

nonisolated extension ClosedRange {
    func clamp(_ value: Bound) -> Bound { Swift.min(upperBound, Swift.max(lowerBound, value)) }
}
