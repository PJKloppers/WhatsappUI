import Foundation

enum Fmt {
    /// "15:52" style time used on chat rows and bubbles.
    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// Chat-list timestamp: time today, "Yesterday", weekday this week, else date.
    static func chatStamp(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return time(date) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            let f = DateFormatter(); f.dateFormat = "EEEE"
            return f.string(from: date)
        }
        let f = DateFormatter(); f.dateFormat = "yyyy/MM/dd"
        return f.string(from: date)
    }

    /// Conversation date separator: "Today", "Yesterday", weekday, or "6/3/2026".
    static func daySeparator(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            let f = DateFormatter(); f.dateFormat = "EEEE"
            return f.string(from: date)
        }
        let f = DateFormatter(); f.dateFormat = "M/d/yyyy"
        return f.string(from: date)
    }

    /// Day key for grouping messages under date separators.
    static func dayKey(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    /// Event card stamp: "Wed, 12 Mar · 14:00" — weekday, date, and time.
    static func eventStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE, d MMM · HH:mm"
        return f.string(from: date)
    }

    /// Short month abbreviation ("MAR") for the event card's date chip.
    static func monthAbbrev(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM"
        return f.string(from: date).uppercased()
    }

    /// Day-of-month number ("12") for the event card's date chip.
    static func dayNumber(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "d"
        return f.string(from: date)
    }
}
