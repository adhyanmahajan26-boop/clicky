import Foundation
import Testing
@testable import ClickyCore

/// Sign to text's pick row: which guesses are shown for the one unsure sign (at most four, likeliest first, none
/// under the bar), what the line becomes after a pick, how Yes / No / thumbs / keys answer it, and that nothing goes on
/// without a pick or a yes.
struct SignGuessPickingTests {
    private static func guesses(_ pairs: [(String, Float)]) -> [SignWordGuess] {
        pairs.map { SignWordGuess(label: $0.0, probability: $0.1) }
    }

    private static func word(_ pairs: (String, Float)...) -> SignToken { .word(guesses: guesses(pairs)) }
    private static func unclear(_ pairs: (String, Float)...) -> SignToken { .unclear(guesses: guesses(pairs)) }

    private static func conversation(_ line: SignedLine, guessesByPlace: [[SignWordGuess]] = []) -> SignGuessConversation? {
        guard case .ask(let conversation) = SignedLineGate.decide(line, guessesByPlace: guessesByPlace) else { return nil }
        return conversation
    }

    // MARK: Which guesses are shown

    @Test func oneUnsureWordShowsItsGuessesLikeliestFirst() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("sarah", 0.2), ("safari", 0.4), ("sorry", 0.15))])
        let row = SignGuessPickRow.row(for: line)
        #expect(row?.place == 1)
        #expect(row?.guessTexts == ["safari", "sarah", "sorry"])
        #expect(row?.lineWithBlank == "open …")
        #expect(row?.readings.map(\.text) == ["open safari", "open sarah", "open sorry"])
    }

    @Test func atMostFourGuessesAreShown() {
        let everyGuess = Self.guesses([("safari", 0.3), ("sarah", 0.25), ("sorry", 0.2), ("salt", 0.15), ("sad", 0.1)])
        let row = SignGuessPickRow.row(for: SignedLine(tokens: [.word(guesses: Array(everyGuess.prefix(3)))]), guessesByPlace: [everyGuess])
        #expect(row?.guessTexts == ["safari", "sarah", "sorry", "salt"])
        // A setting of three still shows three.
        let threeAtMost = SignGuessPickRow.row(
            for: SignedLine(tokens: [.word(guesses: Array(everyGuess.prefix(3)))]), settings: SignAskSettings(mostGuessesToPick: 3),
            guessesByPlace: [everyGuess])
        #expect(threeAtMost?.guessTexts == ["safari", "sarah", "sorry"])
    }

    @Test func aGuessUnderTheBarIsNotShownButTheReadWordAlwaysIs() {
        let settings = SignAskSettings(leastGuessProbabilityToPick: 0.12)
        #expect(SignGuessPickRow.guessesToShow(for: Self.word(("safari", 0.3), ("sarah", 0.12), ("sorry", 0.11)), settings: settings).map(\.label)
            == ["safari", "sarah"])
        // An unclear sign's top guess is only a guess: it needs the bar too.
        #expect(SignGuessPickRow.guessesToShow(for: Self.unclear(("safari", 0.11), ("sarah", 0.05)), settings: settings).isEmpty)
        // A word read under the bar (a low word bar elsewhere) is still the word read.
        #expect(SignGuessPickRow.guessesToShow(for: Self.word(("safari", 0.1)), settings: settings).map(\.label) == ["safari"])
    }

    @Test func anUnclearSignShowsTheWordModelsOtherGuessesToo() {
        // The line keeps two guesses on an unclear sign; the panel entry has all of the word model's.
        let token = Self.unclear(("safari", 0.2), ("sarah", 0.18))
        let everyGuess = Self.guesses([("safari", 0.2), ("sarah", 0.18), ("sorry", 0.14), ("salt", 0.05)])
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), token])
        #expect(SignGuessPickRow.row(for: line)?.guessTexts == ["safari", "sarah"])
        #expect(SignGuessPickRow.row(for: line, guessesByPlace: [[], everyGuess])?.guessTexts == ["safari", "sarah", "sorry", "salt"])
    }

    @Test func theWordModelsListIsUsedOnlyWhenItIsTheSameSign() {
        // A sentence-model word with a different top guess than the word model's: the token's own guesses stand.
        let token = Self.word(("help", 0.4), ("hello", 0.3))
        let otherList = Self.guesses([("home", 0.5), ("house", 0.3)])
        #expect(SignGuessPickRow.guessesToShow(for: token, everyWordGuess: otherList).map(\.label) == ["help", "hello"])
    }

    @Test func theSameWordTwiceIsShownOnce() {
        // Two labels that read the same ("thank_you" and "thank-you").
        let row = SignGuessPickRow.row(for: SignedLine(tokens: [Self.word(("thank_you", 0.4), ("thank-you", 0.3), ("please", 0.2))]))
        #expect(row?.guessTexts == ["thank you", "please"])
    }

    @Test func noRowWhenNothingOrMoreThanOneSignIsUnsure() {
        // Sure.
        #expect(SignGuessPickRow.row(for: SignedLine(tokens: [Self.word(("open", 0.9))])) == nil)
        // Two unsure signs: the yes/no question offers whole readings instead.
        #expect(SignGuessPickRow.row(for: SignedLine(tokens: [Self.word(("open", 0.45), ("close", 0.3)), Self.word(("safari", 0.4), ("sarah", 0.35))])) == nil)
        // One guess worth showing: that is the yes/no question.
        #expect(SignGuessPickRow.row(for: SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sorry", 0.04))])) == nil)
        // A row of fewer than two allowed.
        let oneGuessRow = SignAskSettings(mostGuessesToPick: 1)
        #expect(SignGuessPickRow.row(for: SignedLine(tokens: [Self.word(("safari", 0.4), ("sarah", 0.3))]), settings: oneGuessRow) == nil)
    }

    @Test func aSignAloneHasNoLineWithABlank() {
        let row = SignGuessPickRow.row(for: SignedLine(tokens: [Self.unclear(("safari", 0.2), ("sarah", 0.15))]))
        #expect(row?.guessTexts == ["safari", "sarah"])
        #expect(row?.lineWithBlank == nil)
    }

    @Test func aTaughtSignsCloseCallShowsItsOwnGuessesWhateverTheirShare() {
        let closeCall = SignLiveLineEntry(token: Self.unclear(("open mail", 0.09), ("open notes", 0.08)), startTime: 0, endTime: 1,
                                          wordGuesses: Self.guesses([("hello", 0.6), ("help", 0.2)]), spelling: nil, taughtSignWon: true,
                                          taughtSignQuery: SignTaughtSignQuery(description: [0.1], motion: []))
        guard case .ask(let conversation) = SignedLineGate.decide(entries: [closeCall]) else {
            Issue.record("a taught sign's close call should be asked about")
            return
        }
        #expect(conversation.pickRow?.guessTexts == ["open mail", "open notes"])
    }

    // MARK: Picking

    @Test func aPickBecomesAPlainWordOnTheLineAndGoesOnConfirmed() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sarah", 0.2))])
        guard var conversation = Self.conversation(line) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.isPicking)
        let expected = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("sarah", 0.2))])
        #expect(conversation.pick(1) == .send(expected))
        #expect(conversation.phase == .accepted)
        #expect(conversation.acceptedReading?.text == "open sarah")
        #expect(conversation.acceptedReading?.chosenLabelByPlace == ["open", "sarah"])
        #expect(!conversation.isPicking)
        #expect(conversation.pick(0) == .ignored)
    }

    @Test func anUnclearSignPickedBecomesAWord() {
        let line = SignedLine(tokens: [Self.unclear(("safari", 0.2), ("sarah", 0.15))])
        guard var conversation = Self.conversation(line) else {
            Issue.record("expected a question")
            return
        }
        guard case .send(let sent) = conversation.pick(1) else {
            Issue.record("a pick should send")
            return
        }
        #expect(sent.plainText == "sarah")
        #expect(!sent.isEmpty)
    }

    @Test func aPickPastTheRowOrWithNoRowIsIgnored() {
        let rowLine = SignedLine(tokens: [Self.word(("safari", 0.4), ("sarah", 0.3))])
        var withRow = Self.conversation(rowLine)!
        #expect(withRow.pick(2) == .ignored)
        #expect(withRow.phase == .asking)
        let noRowLine = SignedLine(tokens: [Self.word(("open", 0.45), ("close", 0.3)), Self.word(("safari", 0.4), ("sarah", 0.35))])
        var withoutRow = Self.conversation(noRowLine)!
        #expect(withoutRow.pickRow == nil)
        #expect(withoutRow.pick(0) == .ignored)
    }

    @Test func yesTakesTheFirstGuessAndNoDismissesTheRow() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sarah", 0.2))])
        var yes = Self.conversation(line)!
        #expect(yes.answerOnThePanel(.yes) == .send(SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4))])))
        #expect(yes.pickedGuessIndex == 0)

        var no = Self.conversation(line)!
        #expect(no.answerOnThePanel(.no) == .signAgain)
        #expect(no.phase == .signAgain)
        #expect(no.acceptedReading == nil)
        #expect(no.answers.map(\.answer) == [.no])

        var again = Self.conversation(line)!
        #expect(again.answerOnThePanel(.signAgain) == .signAgain)
    }

    @Test func withNoRowThePanelsAnswersAreTheYesNoQuestions() {
        let line = SignedLine(tokens: [Self.word(("open", 0.45), ("close", 0.3)), Self.word(("safari", 0.4), ("sarah", 0.35))])
        var conversation = Self.conversation(line)!
        #expect(conversation.answerOnThePanel(.no) == .askNext("Open sarah?"))
        #expect(conversation.answerOnThePanel(.yes) == .send(conversation.readings[1].line))
    }

    @Test func thumbsDownHeldDismissesTheRowAndThumbsUpTakesTheFirstGuess() {
        // The same hold logic as the yes/no question: no new hand shape.
        let line = SignedLine(tokens: [Self.word(("safari", 0.4), ("sarah", 0.3))])
        for (sign, expectedPhase) in [(HandSign.thumbsUp, SignGuessConversation.Phase.accepted), (.thumbsDown, .signAgain)] {
            var conversation = Self.conversation(line)!
            var reader = SignAnswerHandReader()
            // No hand for the first 20 frames: a thumb already held when the question shows must be let go first.
            for frameNumber in 0..<80 {
                let signSeen: HandSign? = frameNumber < 20 ? nil : sign
                if let answer = reader.observe(sign: signSeen, at: Double(frameNumber) / 30) { _ = conversation.answerOnThePanel(answer) }
            }
            #expect(conversation.phase == expectedPhase)
            if sign == .thumbsUp { #expect(conversation.acceptedReading?.text == "safari") }
        }
    }

    // MARK: The hard rule

    @Test func nothingGoesOnFromTheRowWithoutAPickOrAYes() {
        let kinds: [SignToken] = [
            Self.word(("open", 0.95)), Self.word(("open", 0.45), ("close", 0.3), ("copy", 0.2)), Self.word(("send", 0.55), ("sorry", 0.4)),
            Self.unclear(("safari", 0.2), ("sarah", 0.13)), Self.unclear(), .spelled(text: "mom", confidence: 0.9)
        ]
        var rowsSeen = 0
        for first in kinds {
            for second in kinds {
                let line = SignedLine(tokens: [first, second])
                guard let conversation = Self.conversation(line), let row = conversation.pickRow else { continue }
                rowsSeen += 1
                var dismissed = conversation
                #expect(dismissed.answerOnThePanel(.no) == .signAgain)
                #expect(dismissed.answerOnThePanel(.yes) == .ignored)
                for guessIndex in row.readings.indices {
                    var picked = conversation
                    #expect(picked.pick(guessIndex) == .send(row.readings[guessIndex].line))
                    // The pick is the only word changed: every other sign stays as read.
                    let pickedTokens = row.readings[guessIndex].line.tokens
                    #expect(pickedTokens.count == line.tokens.count)
                    for place in line.tokens.indices where place != row.place { #expect(pickedTokens[place] == line.tokens[place]) }
                    #expect(pickedTokens[row.place] == .word(guesses: [row.guesses[guessIndex]]))
                }
            }
        }
        #expect(rowsSeen > 0)
    }

    // MARK: Corrections

    @Test func aPickIsKeptAsAYesWithTheGuessesShown() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sign-picks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SignCorrectionStore(folder: folder, language: .isl)
        try store.append(SignCorrection(answeredAt: Date(timeIntervalSince1970: 1_800_000_000), language: .isl, signsRead: [],
                                        offeredText: "open sarah", offeredIndex: 1, answer: .yes, answeredBy: .key,
                                        pickedFrom: ["safari", "sarah", "sorry"]))
        // A record from before the row reads with no guesses shown.
        let olderLine = #"{"answer":"no","answeredAt":"2027-01-15T08:00:00Z","answeredBy":"thumbs","language":"isl","offeredIndex":0,"offeredText":"open","signsRead":[]}"#
        try (String(contentsOf: store.fileURL, encoding: .utf8) + olderLine + "\n").write(to: store.fileURL, atomically: true, encoding: .utf8)
        let kept = store.readAll()
        #expect(kept.count == 2)
        #expect(kept[0].pickedFrom == ["safari", "sarah", "sorry"] && kept[0].chosenText == "open sarah" && kept[0].offeredIndex == 1)
        #expect(kept[1].pickedFrom == nil && kept[1].answer == .no)
    }
}
