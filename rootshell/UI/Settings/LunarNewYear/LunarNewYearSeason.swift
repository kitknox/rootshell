//
//  LunarNewYearSeason.swift
//  rootshell
//
//  When the Settings logo hangs its lanterns: from Lunar New Year's Eve
//  through the fourteenth day of the first month, then the Lantern
//  Festival on the fifteenth. Read from the Chinese calendar, so every
//  year lands on its own dates.
//

import Foundation

nonisolated enum LunarNewYearSeason {
    enum Occasion: Equatable, Sendable {
        /// New Year's Eve through the fourteenth day.
        case springFestival(ZodiacSign)
        /// The fifteenth day: the first full moon of the year.
        case lanternFestival(ZodiacSign)

        var sign: ZodiacSign {
            switch self {
            case .springFestival(let sign), .lanternFestival(let sign): sign
            }
        }
    }

    static func occasion(on date: Date = Date(), timeZone: TimeZone = .current) -> Occasion? {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = timeZone
        let today = chinese.dateComponents([.year, .month, .day, .isLeapMonth], from: date)
        if today.month == 1, today.isLeapMonth == false, let day = today.day, let year = today.year {
            if day <= 14 { return .springFestival(ZodiacSign(cycleYear: year)) }
            if day == 15 { return .lanternFestival(ZodiacSign(cycleYear: year)) }
            return nil
        }
        // New Year's Eve is whichever day comes right before the first day of the first month.
        guard let tomorrow = chinese.date(byAdding: .day, value: 1, to: date) else { return nil }
        let next = chinese.dateComponents([.year, .month, .day, .isLeapMonth], from: tomorrow)
        if next.month == 1, next.day == 1, next.isLeapMonth == false, let year = next.year {
            return .springFestival(ZodiacSign(cycleYear: year))
        }
        return nil
    }
}

/// The animal each lunar year belongs to.
nonisolated enum ZodiacSign: Int, CaseIterable, Sendable {
    case rat, ox, tiger, rabbit, dragon, snake, horse, goat, monkey, rooster, dog, pig

    /// `year` is the Chinese calendar's year in its sixty-year cycle, which starts on a Rat year.
    init(cycleYear year: Int) {
        self = ZodiacSign(rawValue: ((year - 1) % 12 + 12) % 12) ?? .rat
    }
}
