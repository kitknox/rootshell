//
//  HolidayLightsSeason.swift
//  rootshell
//
//  When the Settings logo wears its lights: from the day after US
//  Thanksgiving through Christmas Day.
//

import Foundation

nonisolated enum HolidayLightsSeason {
    static func isActive(on date: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        // Gregorian whatever the user's calendar, so the month numbers hold.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return false }
        switch month {
        case 11: return day > thanksgivingDay(year: year, calendar: calendar)
        case 12: return day <= 25
        default: return false
        }
    }

    /// The fourth Thursday of November.
    static func thanksgivingDay(year: Int, calendar: Calendar) -> Int {
        guard let first = calendar.date(from: DateComponents(year: year, month: 11, day: 1)) else { return 28 }
        // Sunday is 1, Thursday is 5.
        let weekday = calendar.component(.weekday, from: first)
        return 1 + (5 - weekday + 7) % 7 + 21
    }
}
