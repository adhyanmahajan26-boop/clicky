import Foundation
import Testing
@testable import ClickyCore

/// The one-line guess worded by Vello's brain: what it is shown, and that only a line made of the signs' own words
/// (or the basic words they stand for) is used; anything else keeps the local guess.
struct SignLineGuessPromptTests {
    private static func guesses(_ pairs: [(String, Float)]) -> [SignWordGuess] {
        pairs.map { SignWordGuess(label: $0.0, probability: $0.1) }
    }

    /// The 2 Dec Part 2 line: the taught "this" missed, read as push/garage.
    private static let pushThatRequest = SignLineGuessRequest(
        language: .asl,
        optionsBySign: [guesses([("push", 0.31), ("pocket", 0.12)]), guesses([("garage", 0.22), ("that", 0.18), ("sock", 0.09)])],
        localGuess: "push garage"
    )

    @Test func thePromptListsEverySignsGuessesWithWhatBasicsStandFor() {
        let prompt = SignLineGuessPrompt.prompt(for: Self.pushThatRequest)
        #expect(prompt.contains("American Sign Language"))
        #expect(prompt.contains("1. push (= press) 0.31, pocket 0.12"))
        #expect(prompt.contains("2. garage 0.22, that 0.18, sock 0.09"))
        #expect(prompt.contains("Reader's own best guess: push garage"))
        #expect(SignLineGuessPrompt.systemPrompt.contains("GUESS: <words>"))
    }

    @Test func aLineOfTheSignsOwnWordsIsUsed() {
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: press that", for: Self.pushThatRequest) == .brainGuess("press that"))
        #expect(SignLineGuessPrompt.outcome(of: "Sure.\nGUESS: Push that.", for: Self.pushThatRequest) == .brainGuess("push that"))
    }

    @Test func aWordNobodySignedKeepsTheLocalGuess() {
        // "send" and "delete" are actions nobody signed: refused.
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: send that", for: Self.pushThatRequest)
                == .keepLocalGuess(reason: "\"send\" isn't among the signs' guesses"))
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: delete the garage", for: Self.pushThatRequest)
                == .keepLocalGuess(reason: "\"delete\" isn't among the signs' guesses"))
    }

    @Test func noLineTwoLinesNoneOrOnlyJoiningWordsKeepTheLocalGuess() {
        #expect(SignLineGuessPrompt.outcome(of: "press that", for: Self.pushThatRequest) == .keepLocalGuess(reason: "no single GUESS line"))
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: press that\nGUESS: push garage", for: Self.pushThatRequest)
                == .keepLocalGuess(reason: "no single GUESS line"))
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: NONE", for: Self.pushThatRequest) == .keepLocalGuess(reason: "the brain found no meaning"))
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: to the", for: Self.pushThatRequest) == .keepLocalGuess(reason: "no signed word in the guess"))
        let tooLong = "GUESS: " + Array(repeating: "push", count: 9).joined(separator: " ")
        #expect(SignLineGuessPrompt.outcome(of: tooLong, for: Self.pushThatRequest) == .keepLocalGuess(reason: "more than 8 words"))
    }

    @Test func aSignedWordThatIsAlsoAJoiningWordCountsAsSigned() {
        // "down" signed alone: the line "down" is the sign's own word.
        let downRequest = SignLineGuessRequest(language: .asl, optionsBySign: [Self.guesses([("down", 0.42), ("sit", 0.25)])], localGuess: "down")
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: down", for: downRequest) == .brainGuess("down"))
        // "scroll" was not signed (ASL's model has no scroll sign): refused.
        #expect(SignLineGuessPrompt.outcome(of: "GUESS: scroll down", for: downRequest) == .keepLocalGuess(reason: "\"scroll\" isn't among the signs' guesses"))
    }

    @Test func theRequestIsMadeFromTheGatesQuestion() {
        let line = SignedLine(tokens: [.word(guesses: Self.guesses([("push", 0.31), ("pocket", 0.12)])),
                                       .word(guesses: Self.guesses([("garage", 0.22), ("that", 0.18)]))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("an unsure line should be asked about")
            return
        }
        let request = SignLineGuessRequest(conversation: conversation, language: .asl,
                                           guessesByPlace: [[], Self.guesses([("garage", 0.22), ("that", 0.18), ("sock", 0.09)])])
        #expect(request.optionsBySign.map { $0.map(\.label) } == [["push", "pocket"], ["garage", "that", "sock"]])
        #expect(request.localGuess == conversation.readings.first?.text)
    }

    @Test func theBrainsGuessIsAskedFirstOnlyBeforeAnyAnswerAndStillNeedsAYes() {
        let line = SignedLine(tokens: [.word(guesses: Self.guesses([("push", 0.31), ("pocket", 0.12)])),
                                       .word(guesses: Self.guesses([("garage", 0.22), ("that", 0.18)]))])
        guard case .ask(var conversation) = SignedLineGate.decide(line) else {
            Issue.record("an unsure line should be asked about")
            return
        }
        #expect(conversation.pickRow == nil)
        let localFirst = conversation.question
        let questionChanged = conversation.askTheBrainsGuessFirst("press that")
        #expect(questionChanged)
        #expect(conversation.question == "Press that?")
        #expect(conversation.firstReadingIsTheBrainsGuess)
        // Only once.
        let changedAgain = conversation.askTheBrainsGuessFirst("push that")
        #expect(!changedAgain)
        // No moves on to the local guess; yes sends only what was asked.
        let afterNo = conversation.answer(.no)
        #expect(afterNo == .askNext(localFirst ?? ""))
        let afterYes = conversation.answer(.yes)
        guard case .send(let sent) = afterYes else {
            Issue.record("yes should send")
            return
        }
        #expect(sent.plainText == localFirst?.dropLast().lowercased())

        // Too late after an answer.
        guard case .ask(var answered) = SignedLineGate.decide(line) else { return }
        _ = answered.answer(.no)
        let changedAfterAnAnswer = answered.askTheBrainsGuessFirst("press that")
        #expect(!changedAfterAnAnswer)
        // The same words as the local guess change nothing.
        guard case .ask(var same) = SignedLineGate.decide(line) else { return }
        let localText = same.readings[0].text
        let changedBySameWords = same.askTheBrainsGuessFirst(localText)
        #expect(!changedBySameWords)
    }
}
