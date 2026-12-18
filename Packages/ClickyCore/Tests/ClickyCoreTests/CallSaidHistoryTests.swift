import Foundation
import Testing
@testable import ClickyCore

struct CallSaidHistoryTests {
    @Test func keepsTheLastTwentyNewestLast() {
        var history = CallSaidHistory()
        for number in 1...25 { history.add("Line number \(number).", wasTyped: number % 2 == 0) }
        #expect(history.entries.count == CallSaidHistory.limit)
        #expect(history.entries.first?.text == "Line number 6.")
        #expect(history.entries.last?.text == "Line number 25.")
        #expect(history.newestFirst.first?.text == "Line number 25.")
        #expect(history.entries.last?.wasTyped == false)
        #expect(history.entries[history.entries.count - 2].wasTyped == true)
    }

    @Test func leavesOutEmptyLinesAndTheSameLineTwiceInARow() {
        var history = CallSaidHistory()
        #expect(history.add("   ", wasTyped: true) == nil)
        #expect(history.add("…", wasTyped: false) == nil)
        #expect(history.add("🙂", wasTyped: false) == nil)
        #expect(history.add("Haan bhai,\n  main   yahin hun.", wasTyped: true)?.text == "Haan bhai, main yahin hun.")
        #expect(history.add("Haan bhai, main yahin hun.", wasTyped: false) == nil)
        #expect(history.add("मैं यहीं हूँ", wasTyped: true) != nil)
        #expect(history.entries.count == 2)
    }

    @Test func findsAnEntryByItsID() throws {
        var history = CallSaidHistory()
        let added = history.add("So who's defending this, you or your cousin?", wasTyped: false)
        let entry = try #require(added)
        #expect(history.entry(entry.id)?.text == entry.text)
        #expect(history.entry(UUID()) == nil)
    }

    @Test func menuTitlesAreCutAtAWord() {
        #expect(CallSaidHistory.menuTitle("Short line.") == "Short line.")
        let long = String(repeating: "word ", count: 30)
        let title = CallSaidHistory.menuTitle(long, width: 22)
        #expect(title == "word word word word…")
    }

    @Test func theBrainIsToldWhatWasTypedForIt() {
        #expect(CallTypedLine.brainNote([], owner: "Addy") == nil)
        #expect(CallTypedLine.brainNote(["  "], owner: "Addy") == nil)
        let note = CallTypedLine.brainNote(["Hello Space.", "Source do bhai"], owner: "Addy") ?? ""
        #expect(note.contains("\"Hello Space.\" \"Source do bhai\""))
        #expect(note.contains("Addy typed"))
    }
}
