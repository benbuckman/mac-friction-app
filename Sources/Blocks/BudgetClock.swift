import Foundation

/// The days and weeks the escape budget counts in. A day starts at 4:00 a.m., so a block that
/// runs past midnight doesn't get a fresh day's snoozes. A week starts at 4:00 a.m. Monday, to
/// give Monday-to-Sunday weeks. See DESIGN.md.
enum BudgetClock {
    static let dayStartHour = 4

    /// The start of the budget day that contains `date`.
    static func dayStart(containing date: Date, calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: date)
        let fourAM = calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: midnight) ?? midnight
        if date >= fourAM { return fourAM }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight
        return calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: yesterday) ?? yesterday
    }

    /// The start of the budget week, 4:00 a.m. Monday, that contains `date`.
    static func weekStart(containing date: Date, calendar: Calendar = .current) -> Date {
        let day = dayStart(containing: date, calendar: calendar)
        // In the Gregorian calendar, weekday 1 is Sunday and 2 is Monday.
        let weekday = calendar.component(.weekday, from: day)
        let daysSinceMonday = (weekday + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -daysSinceMonday, to: calendar.startOfDay(for: day)) ?? day
        return calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: monday) ?? monday
    }
}
