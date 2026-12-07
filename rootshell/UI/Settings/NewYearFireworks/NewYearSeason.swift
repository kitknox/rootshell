//
//  NewYearSeason.swift
//  rootshell
//
//  When the Settings logo has fireworks behind it: New Year's Eve and
//  New Year's Day, local time.
//

import Foundation

nonisolated enum NewYearSeason {
    static func isActive(on date: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        // Gregorian whatever the user's calendar, so the month numbers hold.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        switch (parts.month, parts.day) {
        case (12, 31), (1, 1): return true
        default: return false
        }
    }
}
