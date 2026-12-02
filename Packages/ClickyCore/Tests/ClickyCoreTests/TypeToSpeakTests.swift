import Foundation
import Testing
@testable import ClickyCore

/// Type to speak, for someone who can't speak: what is said for a typed line, and the saved phrases. Nothing here
/// plays sound; only the words are checked.
struct TypeToSpeakTests {
    @Test func typedLineIsSaidAsOneCleanLine() {
        #expect(TypedSpeech.wordsToSay("  I'd like a   coffee,\nplease  ") == "I'd like a coffee, please")
        #expect(TypedSpeech.wordsToSay("") == nil)
        #expect(TypedSpeech.wordsToSay(" \n\t ") == nil)
    }

    @Test func aPastedDocumentIsCutToWhatAVoiceSaysAtOnce() {
        let longText = String(repeating: "word ", count: 500)
        let wordsToSay = TypedSpeech.wordsToSay(longText)
        #expect(wordsToSay?.count == TypedSpeech.mostCharactersSaidAtOnce)
    }

    @Test func nobodySavedAnythingStartsWithTheCommonPhrases() {
        #expect(SpokenPhraseBook.decode(nil).phrases == SpokenPhraseBook.startingPhrases)
        #expect(SpokenPhraseBook.decode("not json").phrases == SpokenPhraseBook.startingPhrases)
        // Someone who removed every phrase keeps an empty book.
        #expect(SpokenPhraseBook.decode("[]").phrases.isEmpty)
    }

    @Test func savingAddsAtTheEndOnceAndCleaned() {
        var book = SpokenPhraseBook(phrases: ["Yes"])
        #expect(book.save("  Where is the   lift? ") == .saved)
        #expect(book.phrases == ["Yes", "Where is the lift?"])
        // The same phrase in another case, spacing or end mark is already there.
        #expect(book.save("where is the lift") == .alreadySaved)
        #expect(book.save("YES!") == .alreadySaved)
        #expect(book.save("   ") == .nothingToSave)
        #expect(book.phrases.count == 2)
    }

    @Test func aFullBookRefusesRatherThanDroppingAnOldPhrase() {
        var book = SpokenPhraseBook(phrases: (1...SpokenPhraseBook.mostPhrases).map { "Phrase \($0)" })
        #expect(book.phrases.count == SpokenPhraseBook.mostPhrases)
        #expect(book.save("One more") == .bookIsFull)
        #expect(book.phrases.first == "Phrase 1")
    }

    @Test func aLongPhraseIsKeptToALine() {
        var book = SpokenPhraseBook(phrases: [])
        book.save(String(repeating: "a", count: 500))
        #expect(book.phrases.first?.count == SpokenPhraseBook.longestPhraseCharacters)
    }

    @Test func removingTakesItOutWhateverTheCase() {
        var book = SpokenPhraseBook.starting
        book.remove("thank you")
        #expect(!book.contains("Thank you"))
        #expect(book.phrases.count == SpokenPhraseBook.startingPhrases.count - 1)
    }

    @Test func savedPhrasesComeBackInTheirOrder() {
        var book = SpokenPhraseBook(phrases: ["Hello", "मुझे पानी चाहिए", "Bye \"now\""])
        book.save("Call my sister")
        let decodedBook = SpokenPhraseBook.decode(book.encode())
        #expect(decodedBook == book)
        #expect(decodedBook.phrases.last == "Call my sister")
    }
}

/// Saying it instead of clicking it: Accessibility mode and its modes by voice, for someone who can't use their hands.
struct AccessibilityVoiceCommandTests {
    @Test func startingAModeByName() {
        #expect(AccessibilityVoiceCommand.parse("start sign to text") == .turnOn(mode: .signs))
        #expect(AccessibilityVoiceCommand.parse("Hey Vello, please turn on Sign-to-Text!") == .turnOn(mode: .signs))
        #expect(AccessibilityVoiceCommand.parse("switch to spell to text") == .turnOn(mode: .spell))
        #expect(AccessibilityVoiceCommand.parse("start fingerspelling") == .turnOn(mode: .spell))
        #expect(AccessibilityVoiceCommand.parse("turn on speak for me") == .turnOn(mode: .speakForMe))
        #expect(AccessibilityVoiceCommand.parse("hand shortcuts on") == .turnOn(mode: .control))
        #expect(AccessibilityVoiceCommand.parse("can you turn on accessibility mode") == .turnOn(mode: nil))
        #expect(AccessibilityVoiceCommand.parse("start hand signs") == .turnOn(mode: nil))
    }

    @Test func stoppingEndsAccessibilityMode() {
        #expect(AccessibilityVoiceCommand.parse("stop sign to text") == .turnOff)
        #expect(AccessibilityVoiceCommand.parse("turn off hand signs") == .turnOff)
        #expect(AccessibilityVoiceCommand.parse("accessibility mode off") == .turnOff)
        #expect(AccessibilityVoiceCommand.parse("Okay, stop speak for me.") == .turnOff)
    }

    @Test func questionsAndBareNamesAreNotCommands() {
        // A mode's name on its own, or inside a question, goes to Pointer Assistant as usual.
        #expect(AccessibilityVoiceCommand.parse("sign to text") == nil)
        #expect(AccessibilityVoiceCommand.parse("speak for me") == nil)
        #expect(AccessibilityVoiceCommand.parse("how do I start sign to text") == nil)
        #expect(AccessibilityVoiceCommand.parse("start the sign to text video on youtube") == nil)
        #expect(AccessibilityVoiceCommand.parse("stop") == nil)
        #expect(AccessibilityVoiceCommand.parse("") == nil)
        // HandsFreeVoiceCommand's own words stay its own.
        #expect(AccessibilityVoiceCommand.parse("stop listening") == nil)
    }
}

/// For someone who can't hear: Vello's answer to a signed or spelled line, as one readable line on the hand sign panel.
struct VelloAnswerOnPanelTests {
    @Test func answerIsOneLineWithVellosName() {
        #expect(VelloAnswerOnPanel.line(answerText: "Sure.\nThe meeting is at **3 pm**.") == "Vello: Sure. The meeting is at 3 pm.")
    }

    @Test func controlLinesAndMarkdownMarksAreLeftOut() {
        let answer = "## Done\n- Opened `Mail`\n[CLICKY: open Mail]\n[PASS]"
        #expect(VelloAnswerOnPanel.line(answerText: answer) == "Vello: Done Opened Mail")
        // Only control lines, or nothing yet: nothing to show.
        #expect(VelloAnswerOnPanel.line(answerText: "[PASS]") == nil)
        #expect(VelloAnswerOnPanel.line(answerText: "  \n ") == nil)
        // A bracket inside a sentence is part of what was said.
        #expect(VelloAnswerOnPanel.line(answerText: "Use [this] one.") == "Vello: Use [this] one.")
    }

    @Test func aLongAnswerIsCutAtAWord() {
        let longAnswer = String(repeating: "readable words ", count: 40)
        let line = VelloAnswerOnPanel.line(answerText: longAnswer) ?? ""
        #expect(line.hasSuffix("words…") || line.hasSuffix("readable…"))
        #expect(line.count <= "Vello: ".count + VelloAnswerOnPanel.mostCharacters + 1)
    }

    @Test func anotherBotsCallSaysItsOwnName() {
        #expect(VelloAnswerOnPanel.line(answerText: "Hi", speakerName: "Observer") == "Observer: Hi")
    }
}
