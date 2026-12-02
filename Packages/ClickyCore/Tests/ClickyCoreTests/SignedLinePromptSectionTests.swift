import Foundation
import Testing
@testable import ClickyCore

/// The words Vello's brain gets on top of a signed turn, and that only signed turns get them.
struct SignedLinePromptSectionTests {
    @Test func theSectionSaysGlossesIntentOneQuestionWrittenAnswersAndPointer() {
        let section = SignedLinePromptSection.text(language: .asl, place: .velloChat, confirmedByYes: false)
        #expect(section.contains("American Sign Language"))
        #expect(section.contains("sign glosses"))
        #expect(section.contains("ME WANT OPEN NOTES"))
        // Never an app a tier rule looks for in the owner's words.
        #expect(!section.lowercased().contains("safari") && !section.lowercased().contains("netflix"))
        #expect(section.contains("can miss or misread words"))
        #expect(section.contains("Read what they mean"))
        #expect(section.contains("ask one short yes/no question"))
        #expect(section.contains("do nothing until they say yes"))
        #expect(section.contains("written words on screen"))
        #expect(section.contains("never rely on voice alone"))
        #expect(section.contains("\"This\", \"that\" and \"here\" mean what their pointer is on"))
        #expect(section.contains("[CLICKY: …]"))
        // Short: one paragraph a brain reads in a glance.
        #expect(section.count < 900)
        #expect(!section.contains("\n"))
    }

    @Test func aReadingTheyConfirmedIsNotAskedAboutAgain() {
        let section = SignedLinePromptSection.text(language: .isl, place: .velloChat, confirmedByYes: true)
        #expect(section.contains("Indian Sign Language"))
        #expect(section.contains("they said yes to these words"))
        #expect(!section.contains("ask one short yes/no question"))
    }

    @Test func aBrainThatSeesTheScreenIsPointedAtItsCursorLine() {
        let section = SignedLinePromptSection.text(language: .asl, place: .seesTheScreen, confirmedByYes: false)
        #expect(section.contains("cursor line"))
        #expect(!section.contains("[CLICKY:"))
    }

    @Test func onlyTheSignedMessageGetsTheSectionAndOnlyOnce() {
        var notes = SignedLineTurnNotes()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let delivery = SignedLineDelivery(line: SignedLine(tokens: [.word(guesses: [SignWordGuess(label: "open", probability: 0.9)])]), language: .asl, confirmedByYes: false)
        let section = delivery.promptSection(place: .velloChat)
        notes.expect(section: section, forMessage: delivery.messageForBrain, at: start)

        // A typed or spoken message never matches.
        #expect(notes.take(forMessage: "open safari", at: start) == nil)
        #expect(SignedLineTurnNotes.prompt("open safari", withSection: nil) == "open safari")
        // The signed one does, once.
        let taken = notes.take(forMessage: delivery.messageForBrain, at: start.addingTimeInterval(2))
        #expect(taken == section)
        #expect(SignedLineTurnNotes.prompt("open", withSection: taken) == "(\(section))\n\nopen")
        #expect(notes.take(forMessage: delivery.messageForBrain, at: start.addingTimeInterval(3)) == nil)
    }

    @Test func aSectionNobodyTookIsDroppedAfterFiveMinutes() {
        var notes = SignedLineTurnNotes()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        notes.expect(section: "signed", forMessage: "hello", at: start)
        #expect(notes.take(forMessage: "hello", at: start.addingTimeInterval(SignedLineTurnNotes.lastsSeconds + 1)) == nil)
    }
}
