import Foundation

/// The chat's quiet time lines, like an everyday messenger: a centred "Today 7:48 AM" before the first message, and again
/// wherever more than 15 minutes passed or the day changed. Pure, so the rule and its wording are tested in ClickyCore.
public enum ChatTimeLine {
    /// More than this between two messages starts a new time line.
    public static let gap: TimeInterval = 15 * 60

    /// Whether a message written at `date` gets a time line above it, given when the message before it was written.
    public static func showsTime(at date: Date, previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        if date.timeIntervalSince(previous) > gap { return true }
        return !calendar.isDate(date, inSameDayAs: previous)
    }

    /// The indexes of the messages (by their times, in order) that get a time line above them.
    public static func indexesWithTime(_ dates: [Date], calendar: Calendar = .current) -> Set<Int> {
        var result: Set<Int> = []
        for index in dates.indices where showsTime(at: dates[index], previous: index == 0 ? nil : dates[index - 1], calendar: calendar) {
            result.insert(index)
        }
        return result
    }

    /// "Today 7:48 AM", "Yesterday 6:02 PM", "Mon 12 Nov 9:15 AM", and with the year once it isn't this year's
    /// ("Fri 12 Dec 2025 9:15 AM").
    public static func label(for date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = formatter("h:mm a", calendar: calendar).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = formatter(sameYear ? "EEE d MMM" : "EEE d MMM yyyy", calendar: calendar).string(from: date)
        return "\(day) \(time)"
    }

    /// The exact time, for the tooltip on a message: "Mon 12 Nov 2026 9:15:04 AM".
    public static func exact(_ date: Date, calendar: Calendar = .current) -> String {
        formatter("EEE d MMM yyyy h:mm:ss a", calendar: calendar).string(from: date)
    }

    private static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        return formatter
    }
}

/// Where a run of messages starts: a change of author, a card between, or a time line. The first bubble of a run gets the
/// group chat's face and name; runs sit 14 pt apart, bubbles within one 4 pt.
public enum ChatRuns {
    public static func startsRun(author: String, previousAuthor: String?, previousWasCard: Bool, hasTimeLine: Bool) -> Bool {
        guard let previousAuthor else { return true }
        return hasTimeLine || previousWasCard || previousAuthor != author
    }
}
