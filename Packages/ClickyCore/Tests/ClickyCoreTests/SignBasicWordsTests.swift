import Foundation
import Testing
@testable import ClickyCore

/// Basics first: the basic words are real labels of the shipped models, the gaps are listed, a basic guess close to
/// the top goes first in the options, and nothing is sent that wasn't before.
struct SignBasicWordsTests {
    private static let signModelsFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../Resources/SignModels").standardizedFileURL

    private static func shippedLabels(_ modelName: String) throws -> Set<String> {
        let data = try Data(contentsOf: signModelsFolder.appendingPathComponent("\(modelName).labels.json"))
        return Set(try JSONDecoder().decode([String].self, from: data))
    }

    private static func guesses(_ pairs: [(String, Float)]) -> [SignWordGuess] {
        pairs.map { SignWordGuess(label: $0.0, probability: $0.1) }
    }

    @Test func everyBasicIsALabelOfTheShippedModel() throws {
        let american = try Self.shippedLabels("SignWordsASL")
        let indian = try Self.shippedLabels("SignWordsISL")
        #expect(SignBasicWords.labels(for: .asl).subtracting(american).isEmpty)
        #expect(SignBasicWords.labels(for: .isl).subtracting(indian).isEmpty)
    }

    @Test func theGapsAreTheWishedForWordsNeitherModelReads() {
        let americanGaps = SignBasicWords.gaps(for: .asl)
        #expect(americanGaps.contains("scroll") && americanGaps.contains("send") && americanGaps.contains("back"))
        #expect(americanGaps == ["mail", "click", "this", "scroll", "back", "next", "send"])
        #expect(!americanGaps.contains("open") && !americanGaps.contains("search") && !americanGaps.contains("press"))
        // Good morning is covered by good + morning.
        #expect(!americanGaps.contains("good morning"))
        let indianGaps = SignBasicWords.gaps(for: .isl)
        #expect(indianGaps.contains("yes") && indianGaps.contains("open") && indianGaps.contains("help"))
        #expect(!indianGaps.contains("hello") && !indianGaps.contains("mail") && !indianGaps.contains("good morning"))
    }

    @Test func aBasicGuessCloseToTheTopGoesFirstInThePickRow() {
        // "garage" read at 0.30, "push" (press) at 0.22: with basics preferred, push is option 1; garage stays shown.
        let token = SignToken.word(guesses: Self.guesses([("garage", 0.30), ("push", 0.22), ("pocket", 0.10)]))
        let line = SignedLine(tokens: [token])
        let plain = SignGuessPickRow.row(for: line)
        #expect(plain?.guessTexts == ["garage", "push", "pocket"])
        let preferring = SignGuessPickRow.row(for: line, settings: .preferringBasics(of: .asl))
        #expect(preferring?.guessTexts == ["push", "garage", "pocket"])
        // A basic guess far below the top keeps its place.
        let farBelow = SignedLine(tokens: [.word(guesses: Self.guesses([("garage", 0.45), ("push", 0.10)]))])
        #expect(SignGuessPickRow.row(for: farBelow, settings: .preferringBasics(of: .asl))?.guessTexts.first == "garage")
    }

    @Test func theQuestionsFirstReadingCanBeABasicWordButNothingIsSentWithoutYes() {
        // Two unsure signs: the yes/no question, its first reading with the basic word.
        let line = SignedLine(tokens: [
            .word(guesses: Self.guesses([("garage", 0.30), ("push", 0.22)])),
            .word(guesses: Self.guesses([("pocket", 0.35), ("that", 0.25)]))
        ])
        let decision = SignedLineGate.decide(line, settings: .preferringBasics(of: .asl))
        guard case .ask(let conversation) = decision else {
            Issue.record("an unsure line should be asked about, got \(decision)")
            return
        }
        #expect(conversation.question == "Push that?")
        // The same line without the preference asks about the model's own top words.
        guard case .ask(let plainConversation) = SignedLineGate.decide(line) else {
            Issue.record("an unsure line should be asked about")
            return
        }
        #expect(plainConversation.question == "Garage pocket?")
    }

    @Test func preferringBasicsNeverMakesALineSure() {
        // Every mix of sure and unsure signs: the gate sends at once exactly as often with basics preferred as without.
        let kinds: [SignToken] = [
            .word(guesses: Self.guesses([("open", 0.95)])), .word(guesses: Self.guesses([("garage", 0.45), ("push", 0.3)])),
            .word(guesses: Self.guesses([("push", 0.55), ("pocket", 0.4)])), .unclear(guesses: Self.guesses([("hello", 0.08), ("pocket", 0.07)])),
            .unclear(guesses: []), .spelled(text: "mom", confidence: 0.9)
        ]
        for first in kinds {
            for second in kinds {
                let line = SignedLine(tokens: [first, second])
                let plain = SignedLineGate.decide(line)
                let preferring = SignedLineGate.decide(line, settings: .preferringBasics(of: .asl))
                if case .send = plain { #expect(preferring == plain) } else {
                    if case .send = preferring { Issue.record("basics sent \(line) at once") }
                }
            }
        }
    }

    @Test func anUnclearSignsBasicGuessIsOfferedFromTheBasicsBarWhenOneIsSet() {
        // Unclear, with "hello" at 0.08: under the 0.12 offer bar. Shipped, basics use the same bar (a lower one only
        // added basic words to other signs); with a lower basics bar set, it is asked about.
        let line = SignedLine(tokens: [.unclear(guesses: Self.guesses([("hello", 0.08), ("pocket", 0.07)]))])
        #expect(SignedLineGate.decide(line) == .nothingToSend)
        #expect(SignedLineGate.decide(line, settings: .preferringBasics(of: .asl)) == .nothingToSend)
        var lowerBar = SignAskSettings.preferringBasics(of: .asl)
        lowerBar.leastBasicGuessProbabilityToOffer = 0.06
        guard case .ask(let conversation) = SignedLineGate.decide(line, settings: lowerBar) else {
            Issue.record("a basic guess over its bar should be asked about")
            return
        }
        #expect(conversation.question == "Hello?")
    }

    @Test func theBrainIsToldWhatABasicGlossUsuallyMeansAtAComputer() {
        let openLetter = SignedLine(tokens: [.word(guesses: Self.guesses([("open", 0.9)])), .word(guesses: Self.guesses([("letter", 0.9)]))])
        #expect(openLetter.messageForBrain(language: .isl).contains("At a computer, \"letter\" usually means mail."))
        let pushThat = SignedLine(tokens: [.word(guesses: Self.guesses([("push", 0.9)])), .word(guesses: Self.guesses([("that", 0.9)]))])
        #expect(pushThat.messageForBrain(language: .asl).contains("At a computer, \"push\" usually means press."))
        // Words that mean what they say get no note.
        let hiThere = SignedLine(tokens: [.word(guesses: Self.guesses([("hi", 0.9)])), .word(guesses: Self.guesses([("open", 0.9)]))])
        #expect(!hiThere.messageForBrain(language: .asl).contains("usually means"))
    }
}
