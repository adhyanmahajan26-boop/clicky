import Foundation
import Testing
@testable import ClickyCore

/// Sign to text's guess and ask: when a signed line is unsure, which readings are offered, the yes/no answers, the
/// thumbs that answer, the corrections kept, and the hard rule that nothing goes on from an unsure line without a yes.
struct SignGuessAskingTests {
    private static func word(_ guesses: (String, Float)...) -> SignToken {
        .word(guesses: guesses.map { SignWordGuess(label: $0.0, probability: $0.1) })
    }

    private static func unclear(_ guesses: (String, Float)...) -> SignToken {
        .unclear(guesses: guesses.map { SignWordGuess(label: $0.0, probability: $0.1) })
    }

    // MARK: When to ask

    @Test func aLineReadSurelyGoesStraightOn() {
        let line = SignedLine(tokens: [Self.word(("open", 0.92)), Self.word(("safari", 0.81), ("sorry", 0.1))])
        #expect(SignLineSureness.isSure(line))
        #expect(SignedLineGate.decide(line) == .send(line))
    }

    @Test func finger_spellingCountsAsSure() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), .spelled(text: "safari", confidence: 0.86)])
        #expect(SignedLineGate.decide(line) == .send(line))
    }

    @Test func aWordUnderEvenOddsIsUnsure() {
        #expect(SignLineSureness.sureness(of: Self.word(("safari", 0.45), ("sorry", 0.1))) == .lowConfidence)
    }

    @Test func twoGuessesCloseTogetherAreUnsure() {
        #expect(SignLineSureness.sureness(of: Self.word(("open", 0.55), ("close", 0.4))) == .closeGuesses)
        #expect(SignLineSureness.sureness(of: Self.word(("open", 0.7), ("close", 0.25))) == .sure)
    }

    @Test func anUnclearSignIsUnsure() {
        #expect(SignLineSureness.sureness(of: Self.unclear(("safari", 0.2))) == .unclear)
    }

    @Test func anUnsureLineAsksItsBestReadingFirst() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sarah", 0.2), ("sorry", 0.05))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.question == "Open safari?")
        // "sorry" is under the least probability offered.
        #expect(conversation.readings.map(\.text) == ["open safari", "open sarah"])
    }

    @Test func closeGuessesOfferTheOtherWordNext() {
        let line = SignedLine(tokens: [Self.word(("open", 0.55), ("close", 0.4)), Self.word(("safari", 0.95))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.readings.map(\.text) == ["open safari", "close safari"])
    }

    @Test func anUnclearSignIsGuessedThenLeftOut() {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.unclear(("safari", 0.2), ("sorry", 0.13))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.readings.map(\.text) == ["open safari", "open sorry", "open"])
    }

    @Test func atMostThreeReadingsAreOfferedTheLikeliestFirst() {
        let line = SignedLine(tokens: [Self.word(("open", 0.45), ("close", 0.3)), Self.word(("safari", 0.4), ("sarah", 0.35), ("sorry", 0.2))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("expected a question")
            return
        }
        // sarah is 0.875 of safari, close 0.67 of open, sorry 0.5 of safari.
        #expect(conversation.readings.map(\.text) == ["open safari", "open sarah", "close safari"])
    }

    @Test func aLoneUnclearSignWithAGuessIsAskedAbout() {
        let line = SignedLine(tokens: [Self.unclear(("safari", 0.2))])
        #expect(line.isEmpty)
        guard case .ask(let conversation) = SignedLineGate.decide(line) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.question == "Safari?")
        #expect(conversation.readings.count == 1)
    }

    @Test func unclearSignsWithNoGuessWorthOfferingAreNothingToSend() {
        #expect(SignedLineGate.decide(SignedLine(tokens: [Self.unclear(("safari", 0.1))])) == .nothingToSend)
        #expect(SignedLineGate.decide(SignedLine(tokens: [Self.unclear()])) == .nothingToSend)
        #expect(SignedLineGate.decide(SignedLine()) == .nothingToSend)
        #expect(!SignedLineGate.hasSomethingToSendOrAsk(SignedLine(tokens: [Self.unclear(("safari", 0.1))])))
        #expect(SignedLineGate.hasSomethingToSendOrAsk(SignedLine(tokens: [Self.unclear(("safari", 0.2))])))
    }

    // MARK: Answers

    private static func conversation() -> SignGuessConversation {
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sarah", 0.2))])
        guard case .ask(let conversation) = SignedLineGate.decide(line) else { fatalError("expected a question") }
        return conversation
    }

    @Test func yesSendsTheReadingAskedAbout() {
        var conversation = Self.conversation()
        let outcome = conversation.answer(.yes)
        let expected = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4))])
        #expect(outcome == .send(expected))
        #expect(conversation.phase == .accepted)
        #expect(conversation.acceptedReading?.text == "open safari")
        #expect(conversation.question == nil)
    }

    @Test func noOffersTheNextReadingThenSignItAgain() {
        var conversation = Self.conversation()
        #expect(conversation.answer(.no) == .askNext("Open sarah?"))
        #expect(conversation.question == "Open sarah?")
        #expect(conversation.answer(.no) == .signAgain)
        #expect(conversation.phase == .signAgain)
        #expect(conversation.answer(.yes) == .ignored)
        #expect(conversation.answers.map(\.answer) == [.no, .no])
    }

    @Test func noThenYesSendsTheSecondReading() {
        var conversation = Self.conversation()
        _ = conversation.answer(.no)
        #expect(conversation.answer(.yes) == .send(SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("sarah", 0.2))])))
        #expect(conversation.answers.map(\.readingIndex) == [0, 1])
    }

    @Test func signItAgainDropsTheQuestion() {
        var conversation = Self.conversation()
        #expect(conversation.answer(.signAgain) == .signAgain)
        #expect(conversation.acceptedReading == nil)
    }

    // MARK: The hard rule

    /// Every line made from these signs, two at a time, sure and unsure.
    private static let everyKindOfSign: [SignToken] = [
        word(("open", 0.95)), word(("open", 0.45), ("close", 0.3)), word(("send", 0.55), ("sorry", 0.4)), word(("delete", 0.3)),
        unclear(("safari", 0.2)), unclear(), unclear(("buy", 0.6)), .spelled(text: "mom", confidence: 0.9)
    ]

    @Test func nothingGoesOnFromAnUnsureLineWithoutAYes() {
        var linesChecked = 0
        for first in Self.everyKindOfSign {
            for second in Self.everyKindOfSign {
                let line = SignedLine(tokens: [first, second])
                linesChecked += 1
                switch SignedLineGate.decide(line) {
                case .send:
                    #expect(SignLineSureness.isSure(line), "an unsure line was sent: \(line.plainText)")
                case .nothingToSend:
                    break
                case .ask(var conversation):
                    // Answering no to everything never sends anything.
                    var sent: [SignedLine] = []
                    while conversation.phase == .asking {
                        if case .send(let sentLine) = conversation.answer(.no) { sent.append(sentLine) }
                    }
                    #expect(sent.isEmpty)
                    // Only a yes sends, and only the reading it answered.
                    guard case .ask(var answered) = SignedLineGate.decide(line) else { continue }
                    let offered = answered.offeredReading?.line
                    #expect(answered.answer(.yes) == .send(offered ?? SignedLine()))
                }
            }
        }
        #expect(linesChecked == 64)
    }

    // MARK: Thumbs

    /// A right hand made from the classifier's own test shapes (palm one unit long), placed in a 640 × 480 picture.
    private static func frameWithThumb(up: Bool) -> SignLandmarkFrame {
        var joints: [HandJoint: HandPoint] = [.wrist: HandPoint(x: 0, y: 0)]
        let knuckles: [(HandJoint, HandJoint, HandJoint, HandJoint, Double, Double)] = [
            (.indexMCP, .indexPIP, .indexDIP, .indexTip, -0.25, 0.95), (.middleMCP, .middlePIP, .middleDIP, .middleTip, 0, 1),
            (.ringMCP, .ringPIP, .ringDIP, .ringTip, 0.22, 0.95), (.littleMCP, .littlePIP, .littleDIP, .littleTip, 0.42, 0.88)
        ]
        for (knuckle, middle, end, tip, x, y) in knuckles {
            for (joint, offset) in zip([knuckle, middle, end, tip], [0, 0.35, 0.05, -0.15]) { joints[joint] = HandPoint(x: x, y: y + offset) }
        }
        let thumb: [HandPoint] = up
            ? [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.38, y: 0.65), HandPoint(x: -0.42, y: 1.05), HandPoint(x: -0.47, y: 1.5)]
            : [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.35, y: 0), HandPoint(x: -0.38, y: -0.35), HandPoint(x: -0.4, y: -0.7)]
        for (joint, point) in zip([HandJoint.thumbCMC, .thumbMP, .thumbIP, .thumbTip], thumb) { joints[joint] = point }
        var frame = SignLandmarkFrame()
        for (joint, point) in joints {
            // 60 pixels a palm, wrist at (320, 240); landmarks are 0–1 with y down.
            let pixelX = 320 + point.x * 60
            let pixelYUp = 240 + point.y * 60
            frame.setHandJoint(side: .right, joint: joint, point: SignLandmarkPoint(x: Float(pixelX / 640), y: Float(1 - pixelYUp / 480), confidence: 0.9))
        }
        return frame
    }

    @Test func aThumbsUpOrDownInAFrameIsSeen() {
        #expect(SignAnswerHandReader.answeringSign(in: Self.frameWithThumb(up: true), pictureWidth: 640, pictureHeight: 480) == .thumbsUp)
        #expect(SignAnswerHandReader.answeringSign(in: Self.frameWithThumb(up: false), pictureWidth: 640, pictureHeight: 480) == .thumbsDown)
        #expect(SignAnswerHandReader.answeringSign(in: SignLandmarkFrame(), pictureWidth: 640, pictureHeight: 480) == nil)
    }

    @Test func aThumbsUpHeldIsYesAndAThumbsDownHeldIsNo() {
        // No hand for the first 0.67 s after the question shows, then a thumbs up held still.
        // Held 1.5 s (SignAnswerHandReader.defaultHoldSeconds) and a little more.
        var reader = SignAnswerHandReader()
        var answers: [SignGuessAnswer] = []
        for frameNumber in 0..<90 {
            let frame = frameNumber < 20 ? SignLandmarkFrame() : Self.frameWithThumb(up: true)
            if let answer = reader.observe(frame: frame, at: Double(frameNumber) / 30, pictureWidth: 640, pictureHeight: 480) {
                answers.append(answer)
            }
        }
        #expect(answers == [.yes])

        var downReader = SignAnswerHandReader()
        var downAnswers: [SignGuessAnswer] = []
        for frameNumber in 0..<90 {
            if let answer = downReader.observe(sign: frameNumber < 20 ? nil : .thumbsDown, at: Double(frameNumber) / 30) { downAnswers.append(answer) }
        }
        #expect(downAnswers == [.no])
    }

    @Test func aThumbsShapeWithTheOtherHandInViewIsSigningNotAnswering() {
        // Two hands in the picture: one in a thumbs-up shape, held still for 2 s. Never an answer (INCLUDE's
        // two-handed signs held thumbs shapes like this).
        var otherHandFrame = Self.frameWithThumb(up: true)
        for joint in HandJoint.allCases {
            otherHandFrame.setHandJoint(side: .left, joint: joint, point: SignLandmarkPoint(x: 0.2, y: 0.5, confidence: 0.9))
        }
        var reader = SignAnswerHandReader()
        for frameNumber in 0..<90 {
            let frame = frameNumber < 20 ? SignLandmarkFrame() : otherHandFrame
            #expect(reader.observe(frame: frame, at: Double(frameNumber) / 30, pictureWidth: 640, pictureHeight: 480) == nil)
        }
    }

    @Test func aThumbsShapeAlreadyHeldWhenTheQuestionShowsMustBeLetGoFirst() {
        // The hand was in a thumbs-down shape when the question appeared and kept it: never an answer.
        var reader = SignAnswerHandReader()
        for frameNumber in 0..<90 { #expect(reader.observe(sign: .thumbsDown, at: Double(frameNumber) / 30) == nil) }
        // Let go for a moment, then a fresh, still hold answers.
        #expect(reader.observe(sign: nil, at: 3.0) == nil)
        var answers: [SignGuessAnswer] = []
        for frameNumber in 0..<60 {
            if let answer = reader.observe(sign: .thumbsDown, at: 3.05 + Double(frameNumber) / 30) { answers.append(answer) }
        }
        #expect(answers == [.no])
    }

    @Test func aHandStillSigningNeverAnswersEvenThroughAThumbsShape() {
        // The 2 Dec regression: the next line's signing passed through a thumbs-down shape for a second while the
        // question showed. The wrist moves half a palm every 0.4 s, so no hold stays still long enough.
        var reader = SignAnswerHandReader()
        for frameNumber in 0..<20 { #expect(reader.observe(sign: nil, at: Double(frameNumber) / 30) == nil) }
        for frameNumber in 0..<60 {
            let time = 0.7 + Double(frameNumber) / 30
            let wrist = HandPoint(x: 300 + (time * 2.5).rounded(.down) * 30, y: 200)
            #expect(reader.observe(sign: .thumbsDown, wrist: wrist, palmLength: 60, at: time) == nil)
        }
        // The same shape held still answers.
        var answers: [SignGuessAnswer] = []
        for frameNumber in 0..<60 {
            if let answer = reader.observe(sign: .thumbsDown, wrist: HandPoint(x: 400, y: 200), palmLength: 60, at: 2.8 + Double(frameNumber) / 30) {
                answers.append(answer)
            }
        }
        #expect(answers == [.no])
    }

    @Test func aQuestionTakesOneAnswer() {
        var reader = SignAnswerHandReader()
        var answers: [SignGuessAnswer] = []
        for frameNumber in 0..<150 {
            let sign: HandSign? = frameNumber < 20 ? nil : (frameNumber < 70 ? .thumbsUp : (frameNumber < 80 ? nil : .thumbsDown))
            if let answer = reader.observe(sign: sign, at: Double(frameNumber) / 30) { answers.append(answer) }
        }
        #expect(answers == [.yes])
    }

    @Test func aThumbsShapeInTheFirstHalfSecondOrAnyOtherShapeIsNotAnAnswer() {
        var reader = SignAnswerHandReader()
        // Held 0.0–0.5 s only: the hand coming down from the last sign.
        for frameNumber in 0..<15 { #expect(reader.observe(sign: .thumbsUp, at: Double(frameNumber) / 30) == nil) }
        for frameNumber in 15..<60 { #expect(reader.observe(sign: frameNumber < 30 ? nil : .fist, at: Double(frameNumber) / 30) == nil) }
        #expect(reader.observe(sign: .openPalm, at: 2.1) == nil)
    }

    // MARK: Corrections

    @Test func eachAnswerIsKeptAsACorrectionInTheSignersFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sign-corrections-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SignCorrectionStore(folder: folder, language: .asl, mostRecordsKept: 3)
        let line = SignedLine(tokens: [Self.word(("open", 0.9)), Self.word(("safari", 0.4), ("sarah", 0.2))])
        var conversation = SignGuessConversation(readLine: line)!
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for (answer, way) in [(SignGuessAnswer.no, SignGuessAnswerWay.thumbs), (.yes, .key)] {
            let offered = conversation.offeredReading!
            let index = conversation.offeredIndex
            _ = conversation.answer(answer)
            try store.append(SignCorrection(answeredAt: date, language: .asl, signsRead: line.tokens.map(SignCorrection.SignRead.init(token:)),
                                            offeredText: offered.text, offeredIndex: index, answer: answer, answeredBy: way))
        }
        let kept = store.readAll()
        #expect(kept.count == 2)
        #expect(kept[0].answer == .no && kept[0].chosenText == nil && kept[0].offeredText == "open safari" && kept[0].answeredBy == .thumbs)
        #expect(kept[1].answer == .yes && kept[1].chosenText == "open sarah" && kept[1].offeredIndex == 1)
        #expect(kept[1].signsRead[1].guesses.map(\.label) == ["safari", "sarah"])
        #expect(kept[1].answeredAt == date)
        #expect(store.fileURL.lastPathComponent == "asl.jsonl")

        for _ in 0..<3 {
            try store.append(SignCorrection(answeredAt: date, language: .asl, signsRead: [], offeredText: "newer", offeredIndex: 0, answer: .signAgain, answeredBy: .click))
        }
        #expect(store.readAll().map(\.offeredText) == ["newer", "newer", "newer"])
    }

    @Test func aCorrectionFromThePanelEntryKeepsEveryWordGuess() {
        let entry = SignLiveLineEntry(token: Self.unclear(("safari", 0.2)), startTime: 0, endTime: 1,
                                      wordGuesses: [SignWordGuess(label: "safari", probability: 0.2), SignWordGuess(label: "sorry", probability: 0.1),
                                                    SignWordGuess(label: "car", probability: 0.05)],
                                      spelling: nil)
        let signRead = SignCorrection.SignRead(entry: entry)
        #expect(signRead.kind == "unclear")
        #expect(signRead.guesses.map(\.label) == ["safari", "sorry", "car"])
    }

    // MARK: Taught signs

    private static let query = SignTaughtSignQuery(description: [0.1, 0.2], motion: [])

    @Test func aTaughtSignsCloseCallOffersEachOfItsGuessesWhateverTheirShare() {
        // A close call among many taught signs: shares well under the dictionary's least guess offered.
        let closeCall = SignLiveLineEntry(token: Self.unclear(("open mail", 0.09), ("open notes", 0.08), ("scroll up", 0.07)), startTime: 0, endTime: 1,
                                          wordGuesses: [], spelling: nil, taughtSignWon: true, taughtSignQuery: Self.query)
        guard case .ask(let conversation) = SignedLineGate.decide(entries: [closeCall]) else {
            Issue.record("a taught sign's close call should be asked about")
            return
        }
        #expect(conversation.readings.map(\.text) == ["open mail", "open notes", "scroll up"])
        // The same guesses from the dictionary are under its bar: nothing to ask.
        let dictionaryEntry = SignLiveLineEntry(token: closeCall.token, startTime: 0, endTime: 1, wordGuesses: [], spelling: nil)
        #expect(SignedLineGate.decide(entries: [dictionaryEntry]) == .nothingToSend)
    }

    @Test func aClearTaughtSignIsSureWhateverItsShare() {
        let clearTaught = SignLiveLineEntry(token: Self.word(("open mail", 0.4), ("open notes", 0.3)), startTime: 0, endTime: 1,
                                            wordGuesses: [], spelling: nil, taughtSignWon: true, taughtSignQuery: Self.query)
        guard case .send(let line) = SignedLineGate.decide(entries: [clearTaught]) else {
            Issue.record("a clear taught sign should go straight on")
            return
        }
        #expect(line.plainText == "open mail")
    }

    @Test func aConfirmedReadingTeachesOnlyTheTaughtSignsItChose() {
        let couldNotRead = SignLiveLineEntry(token: nil, startTime: 0, endTime: 0.5, wordGuesses: [], spelling: nil)
        let dictionaryWord = SignLiveLineEntry(token: Self.word(("please", 0.9)), startTime: 0.5, endTime: 1, wordGuesses: [], spelling: nil,
                                               taughtSignQuery: Self.query)
        let closeCall = SignLiveLineEntry(token: Self.unclear(("open mail", 0.09), ("open notes", 0.08)), startTime: 1, endTime: 2,
                                          wordGuesses: [], spelling: nil, taughtSignWon: true, taughtSignQuery: Self.query)
        let entries = [couldNotRead, dictionaryWord, closeCall]
        guard case .ask(var conversation) = SignedLineGate.decide(entries: entries) else {
            Issue.record("expected a question")
            return
        }
        #expect(conversation.question == "Please open mail?")
        _ = conversation.answer(.no)
        _ = conversation.answer(.yes)
        let accepted = conversation.acceptedReading!
        #expect(accepted.chosenLabelByPlace == ["please", "open notes"])
        let examples = SignedLineGate.taughtExamplesConfirmed(by: accepted, entries: entries)
        #expect(examples.map(\.label) == ["open notes"])
        #expect(examples.first?.query == Self.query)
    }
}
