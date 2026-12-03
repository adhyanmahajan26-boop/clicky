import Foundation
import Testing
@testable import ClickyCore

@Suite struct ChatTimeLineTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func firstMessageAlwaysHasATimeLine() {
        #expect(ChatTimeLine.showsTime(at: date(2026, 12, 3, 7, 48), previous: nil, calendar: calendar))
    }

    @Test func fifteenMinutesOrLessStaysInTheSameStretch() {
        let first = date(2026, 12, 3, 7, 48)
        #expect(!ChatTimeLine.showsTime(at: first.addingTimeInterval(15 * 60), previous: first, calendar: calendar))
        #expect(ChatTimeLine.showsTime(at: first.addingTimeInterval(15 * 60 + 1), previous: first, calendar: calendar))
    }

    @Test func aNewDayStartsATimeLineEvenAMinuteLater() {
        #expect(ChatTimeLine.showsTime(at: date(2026, 12, 4, 0, 0), previous: date(2026, 12, 3, 23, 59), calendar: calendar))
    }

    @Test func indexesPickTheFirstAndEachGap() {
        let start = date(2026, 12, 3, 9, 0)
        let dates = [start, start.addingTimeInterval(60), start.addingTimeInterval(20 * 60), start.addingTimeInterval(21 * 60)]
        #expect(ChatTimeLine.indexesWithTime(dates, calendar: calendar) == [0, 2])
        #expect(ChatTimeLine.indexesWithTime([], calendar: calendar).isEmpty)
    }

    @Test func labelsSayTodayYesterdayOrTheDay() {
        let now = date(2026, 12, 3, 10, 0)
        #expect(ChatTimeLine.label(for: date(2026, 12, 3, 7, 48), now: now, calendar: calendar) == "Today 7:48 AM")
        #expect(ChatTimeLine.label(for: date(2026, 12, 2, 18, 2), now: now, calendar: calendar) == "Yesterday 6:02 PM")
        #expect(ChatTimeLine.label(for: date(2026, 11, 16, 9, 15), now: now, calendar: calendar) == "Mon 16 Nov 9:15 AM")
        #expect(ChatTimeLine.label(for: date(2025, 12, 12, 9, 15), now: now, calendar: calendar) == "Fri 12 Dec 2025 9:15 AM")
    }

    @Test func exactTimeHasSeconds() {
        #expect(ChatTimeLine.exact(date(2026, 12, 3, 7, 48).addingTimeInterval(4), calendar: calendar) == "Thu 3 Dec 2026 7:48:04 AM")
    }

    @Test func runsStartOnANewAuthorACardOrATimeLine() {
        #expect(ChatRuns.startsRun(author: "a", previousAuthor: nil, previousWasCard: false, hasTimeLine: false))
        #expect(!ChatRuns.startsRun(author: "a", previousAuthor: "a", previousWasCard: false, hasTimeLine: false))
        #expect(ChatRuns.startsRun(author: "a", previousAuthor: "b", previousWasCard: false, hasTimeLine: false))
        #expect(ChatRuns.startsRun(author: "a", previousAuthor: "a", previousWasCard: true, hasTimeLine: false))
        #expect(ChatRuns.startsRun(author: "a", previousAuthor: "a", previousWasCard: false, hasTimeLine: true))
    }
}
