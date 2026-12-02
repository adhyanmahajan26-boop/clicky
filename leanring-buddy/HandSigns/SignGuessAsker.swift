//
//  SignGuessAsker.swift
//  leanring-buddy
//
//  Sign to text's guess and ask, in the app. When the reader wasn't sure of a signed line (ClickyCore
//  `SignedLineGate`), nothing is sent: the hand sign panel shows the best reading as a question ("Open safari?") with
//  Yes and No. When one sign alone was in doubt and it has two or more plausible words (ClickyCore
//  `SignGuessPickRow`), the question shows those words instead as up to three numbered guesses to pick from: a click,
//  keys 1-4, 1-4 fingers held up, Return or a thumbs up held (the first guess) send that line; Escape, a thumbs down held or Sign
//  again send nothing. The person answers by clicking, with Return (yes) or Escape (no) while the question shows, or by
//  holding thumbs up (yes) or thumbs down (no) to the camera. Yes sends that reading on, marked as confirmed; No offers
//  the next reading, and after the last one the panel says to sign it again. Each answer is kept as a correction in
//  `~/Library/Application Support/Theo/SignCorrections/<language>.jsonl` (the test profile's own home in a test
//  profile), never sent anywhere. A question nobody answers is dropped after a while, with nothing sent.
//
//  Also here: `SignedLineBrainNotes` (the section on top of a signed turn, taken by BotsStore and the call) and, in a
//  test profile only, the stand-in brain trial (`handSigns {action: signsTrial}`) that follows a line to Vello's action
//  steps in a dry run with no model.
//

import AppKit
import ClickyCore
import Combine
import SwiftUI

@MainActor
final class SignGuessAsker: ObservableObject {
    static let shared = SignGuessAsker()

    /// A question left this long with no answer is dropped (nothing is sent).
    static let questionLastsSeconds: TimeInterval = 90

    @Published private(set) var conversation: SignGuessConversation?
    /// 0–1 while a thumbs up or down is being held, for the panel.
    @Published private(set) var thumbsHoldProgress: Double = 0
    @Published private(set) var thumbsSeen: HandSign?
    /// A nod or shake being seen right now, and 1–4 fingers being held, for the panel's small signs.
    @Published private(set) var headGestureSeen: SignHeadGesture?
    @Published private(set) var fingersHeld: Int?

    private var language: SignLanguage = .asl
    private var headGestures = SignHeadGestureReader()
    private var fingerCounts = SignFingerCountReader()
    private var signsRead: [SignCorrection.SignRead] = []
    private var sendConfirmedReading: ((SignGuessReading) -> Void)?
    private var showLine: ((String) -> Void)?
    private var answerHands = SignAnswerHandReader()
    private var expiryTask: Task<Void, Never>?
    private var frontAppBeforeTheQuestion: NSRunningApplication?
    /// The last answers, for the debug inbox.
    private(set) var recentAnswers: [(answer: SignGuessAnswer, way: SignGuessAnswerWay, offered: String, date: Date)] = []

    var isAsking: Bool { conversation?.phase == .asking }

    static var correctionsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Theo/SignCorrections", isDirectory: true)
    }

    // MARK: Asking

    /// Shows the question. `sendConfirmedReading` gets the reading the person said yes to; `showLine` the panel's
    /// status line ("Sign it again.").
    func ask(_ conversation: SignGuessConversation, language: SignLanguage, signsRead: [SignCorrection.SignRead],
             sendConfirmedReading: @escaping (SignGuessReading) -> Void, showLine: @escaping (String) -> Void) {
        self.conversation = conversation
        self.language = language
        self.signsRead = signsRead
        self.sendConfirmedReading = sendConfirmedReading
        self.showLine = showLine
        resetAnswerReaders()
        thumbsHoldProgress = 0
        thumbsSeen = nil
        takeTheKeyboard()
        expiryTask?.cancel()
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.questionLastsSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isAsking else { return }
            self.finish(line: "No answer, so nothing was sent. Sign it again.")
        }
    }

    /// An answer from a click, a key, the thumbs or the debug inbox. With a pick row, yes takes the first guess and no
    /// dismisses the row (`SignGuessConversation.answerOnThePanel`).
    func answer(_ answer: SignGuessAnswer, way: SignGuessAnswerWay) {
        guard var conversation, conversation.phase == .asking, let offered = conversation.offeredReading else { return }
        let pickRow = conversation.isPicking ? conversation.pickRow : nil
        let offeredIndex = conversation.offeredIndex
        let outcome = conversation.answerOnThePanel(answer)
        let offeredText = pickRow?.readings.first?.text ?? offered.text
        settle(conversation, outcome: outcome, answer: answer, way: way, offeredText: offeredText,
               offeredIndex: pickRow == nil ? offeredIndex : 0, pickedFrom: pickRow?.guessTexts)
    }

    /// A guess picked from the row (a click, keys 1-4, 1-4 fingers held up, or the debug inbox): its line goes on, confirmed.
    func pick(_ guessIndex: Int, way: SignGuessAnswerWay) {
        guard var conversation, conversation.isPicking, let pickRow = conversation.pickRow, pickRow.readings.indices.contains(guessIndex) else { return }
        let outcome = conversation.pick(guessIndex)
        settle(conversation, outcome: outcome, answer: .yes, way: way, offeredText: pickRow.readings[guessIndex].text,
               offeredIndex: guessIndex, pickedFrom: pickRow.guessTexts)
    }

    /// The question after an answer or a pick: the correction kept, then the line sent, the next reading asked, or the
    /// question closed.
    private func settle(_ conversation: SignGuessConversation, outcome: SignGuessAnswerOutcome, answer: SignGuessAnswer, way: SignGuessAnswerWay,
                        offeredText: String, offeredIndex: Int, pickedFrom: [String]?) {
        self.conversation = conversation
        keepCorrection(SignCorrection(answeredAt: Date(), language: language, signsRead: signsRead, offeredText: offeredText,
                                      offeredIndex: offeredIndex, answer: answer, answeredBy: way, pickedFrom: pickedFrom))
        recentAnswers.append((answer, way, offeredText, Date()))
        if recentAnswers.count > 20 { recentAnswers.removeFirst(recentAnswers.count - 20) }
        resetAnswerReaders()
        thumbsHoldProgress = 0
        switch outcome {
        case .send:
            let send = sendConfirmedReading
            finish(line: nil)
            if let accepted = conversation.acceptedReading { send?(accepted) }
        case .askNext:
            break
        case .signAgain:
            if answer == .signAgain {
                finish(line: "Sign it again.")
            } else {
                finish(line: pickedFrom == nil ? "Sorry, I didn't get it. Sign it again." : "Nothing sent. Sign it again.")
            }
        case .ignored:
            break
        }
    }

    /// While the question shows, the camera's frames answer it (thumbs up or down held) instead of being read as
    /// signs. True when the frame was taken.
    func takesFrame(_ frame: SignLandmarkFrame, at frameTime: Double, pictureWidth: Int, pictureHeight: Int) -> Bool {
        guard isAsking else { return false }
        let width = Double(pictureWidth), height = Double(pictureHeight)
        let answer = answerHands.observe(frame: frame, at: frameTime, pictureWidth: width, pictureHeight: height)
        let progress = answerHands.holdProgress(at: frameTime)
        if abs(progress - thumbsHoldProgress) > 0.02 || (progress == 0) != (thumbsHoldProgress == 0) { thumbsHoldProgress = progress }
        if thumbsSeen != answerHands.seenSign { thumbsSeen = answerHands.seenSign }
        if let answer {
            self.answer(answer, way: .thumbs)
            return true
        }
        // 1–4 fingers held up pick that option while the pick row shows.
        if let pickRow = conversation?.isPicking == true ? conversation?.pickRow : nil {
            let picked = fingerCounts.observe(frame: frame, at: frameTime, pictureWidth: width, pictureHeight: height, mostOptions: pickRow.guesses.count)
            if fingersHeld != fingerCounts.countBeingHeld { fingersHeld = fingerCounts.countBeingHeld }
            if let picked {
                pick(picked - 1, way: .fingers)
                return true
            }
        }
        // A nod is yes, a shake no (what was signed is never a confirm-tier step, so a nod may answer it).
        if Self.answersWithHead {
            let gesture = headGestures.observe(frame: frame, at: frameTime, pictureWidth: width, pictureHeight: height)
            if headGestureSeen != headGestures.gestureBeingSeen { headGestureSeen = headGestures.gestureBeingSeen }
            switch gesture {
            case .nod? where SignQuestionAnswerRules.nodMayApprove(.whatWasSigned): self.answer(.yes, way: .head)
            case .shake?: self.answer(.no, way: .head)
            default: break
            }
        }
        return true
    }

    /// Settings › Accessibility › "Answer with a nod or a shake" (on unless switched off).
    nonisolated static let answersWithHeadKey = "v5.handSigns.answerWithHead"
    nonisolated static var answersWithHead: Bool {
        UserDefaults.standard.object(forKey: answersWithHeadKey) as? Bool ?? true
    }

    /// Test profile (`handSigns {action: signsHead}`): a head track, 30 places a second, fed to the question as the
    /// camera would; a nod answers yes and a shake no, as from the camera.
    func feedHeadTrack(_ track: [SignHeadPlace]) -> [String: Any] {
        var reader = SignHeadGestureReader()
        for (index, place) in track.enumerated() {
            guard let gesture = reader.observe(place, at: Double(index) / 30) else { continue }
            switch gesture {
            case .nod where SignQuestionAnswerRules.nodMayApprove(.whatWasSigned): answer(.yes, way: .head)
            case .shake: answer(.no, way: .head)
            default: break
            }
            return ["gesture": gesture.rawValue, "atFrame": index]
        }
        return ["gesture": NSNull()]
    }

    /// Test profile (`handSigns {action: signsFingers}`): `count` fingers held still for `seconds`, after a moment with
    /// none, fed to the pick row.
    func feedFingerCount(_ count: Int, seconds: Double) -> [String: Any] {
        guard let pickRow = conversation?.isPicking == true ? conversation?.pickRow : nil else { return ["picked": NSNull(), "reason": "no pick row"] }
        var reader = SignFingerCountReader()
        let noneFrames = 20
        for index in 0..<(noneFrames + Int(seconds * 30)) {
            let held: Int? = index < noneFrames ? nil : count
            if let picked = reader.observe(count: held, at: Double(index) / 30, mostOptions: pickRow.guesses.count) {
                pick(picked - 1, way: .fingers)
                return ["picked": picked]
            }
        }
        return ["picked": NSNull()]
    }

    /// Every way of answering starts again for a new question (or the next reading): only a movement or shape begun
    /// after it appeared answers it.
    // MARK: Vello's brain words the guess

    /// Settings › Accessibility › "Let Vello word its guess" (on unless switched off).
    nonisolated static let brainWordsTheGuessKey = "v5.handSigns.brainWordsTheGuess"
    nonisolated static var brainWordsTheGuess: Bool {
        UserDefaults.standard.object(forKey: brainWordsTheGuessKey) as? Bool ?? true
    }

    /// Asks the helper brain (a small, fast turn) to word the unsure line from the reader's options
    /// (ClickyCore SignLineGuessPrompt). When its line passes the check and the question is still unanswered, that line
    /// is asked first; otherwise the local guess stays. Any answer reader's progress starts over, so a nod has to begin
    /// after the new words show.
    func askTheBrainToWordTheGuess(for request: SignLineGuessRequest) {
        guard Self.brainWordsTheGuess, let askedLine = conversation?.readLine, conversation?.pickRow == nil else { return }
        let turn = Task { () -> String? in
            try? await CompanionWorkerRunner.makeWorkerClaudeCodeBridge().runTurn(
                systemPromptFileName: "sign-line-guess-prompt.md", systemPrompt: SignLineGuessPrompt.systemPrompt,
                contentBlocks: [.text(SignLineGuessPrompt.prompt(for: request))]).text
        }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: UInt64(SignLineGuessPrompt.waitSeconds * 1_000_000_000))
            turn.cancel()
        }
        Task { @MainActor [weak self] in
            let reply = await turn.value
            timeout.cancel()
            guard let self, let reply, var conversation = self.conversation, conversation.readLine == askedLine else { return }
            switch SignLineGuessPrompt.outcome(of: reply, for: request) {
            case .brainGuess(let guessText):
                guard conversation.askTheBrainsGuessFirst(guessText) else { return }
                self.conversation = conversation
                self.resetAnswerReaders()
                self.thumbsHoldProgress = 0
                NSLog("Vello: sign question worded by the brain: \(guessText)")
            case .keepLocalGuess(let reason):
                NSLog("Vello: kept the local sign guess (\(reason))")
            }
        }
    }

    private func resetAnswerReaders() {
        answerHands = SignAnswerHandReader()
        headGestures = SignHeadGestureReader()
        fingerCounts = SignFingerCountReader()
        headGestureSeen = nil
        fingersHeld = nil
    }

    private func finish(line: String?) {
        expiryTask?.cancel()
        expiryTask = nil
        conversation = nil
        sendConfirmedReading = nil
        thumbsHoldProgress = 0
        thumbsSeen = nil
        headGestureSeen = nil
        fingersHeld = nil
        giveBackTheKeyboard()
        if let line { showLine?(line) }
        showLine = nil
    }

    private func keepCorrection(_ correction: SignCorrection) {
        let store = SignCorrectionStore(folder: Self.correctionsFolder, language: correction.language)
        do {
            try store.append(correction)
        } catch {
            print("⚠️ Sign to text: couldn't keep a correction: \(error.localizedDescription)")
        }
    }

    // MARK: Keyboard

    /// The hand sign panel takes the keyboard while the question shows, so Return and Escape answer it and never reach
    /// the app in front. The app in front is given it back afterwards.
    private func takeTheKeyboard() {
        guard let panel = NSApp.windows.compactMap({ $0 as? SignAnswerKeyPanel }).first, panel.isVisible, !panel.isKeyWindow else { return }
        frontAppBeforeTheQuestion = NSWorkspace.shared.frontmostApplication
        panel.makeKey()
    }

    private func giveBackTheKeyboard() {
        guard let panel = NSApp.windows.compactMap({ $0 as? SignAnswerKeyPanel }).first, panel.isKeyWindow else {
            frontAppBeforeTheQuestion = nil
            return
        }
        if let frontApp = frontAppBeforeTheQuestion, frontApp != NSRunningApplication.current {
            frontApp.activate()
        } else {
            panel.resignKey()
        }
        frontAppBeforeTheQuestion = nil
    }

    // MARK: Debug inbox

    /// `handSigns {action: signsAsk}`: the question, its readings and the last answers.
    func snapshot() -> [String: Any] {
        let dateFormatter = ISO8601DateFormatter()
        var result: [String: Any] = [
            "asking": isAsking,
            "question": conversation?.question.map { $0 as Any } ?? NSNull(),
            "readings": conversation?.readings.map(\.text) ?? [],
            "pickGuesses": (conversation?.isPicking == true ? conversation?.pickRow?.guessTexts : nil) ?? [],
            "offeredIndex": conversation?.offeredIndex ?? 0,
            "answers": recentAnswers.map { ["answer": $0.answer.rawValue, "way": $0.way.rawValue, "offered": $0.offered, "at": dateFormatter.string(from: $0.date)] },
            "correctionsFile": SignCorrectionStore(folder: Self.correctionsFolder, language: language).fileURL.path,
            "correctionsKept": SignCorrectionStore(folder: Self.correctionsFolder, language: language).readAll().count
        ]
        if TheoProfile.isTest { result["standInTurns"] = SignStandInTrial.turns }
        return result
    }

    /// The debug inbox's guess-and-ask actions: `signsSend` (test profile: send the line as the Send button does),
    /// `signsAnswer {answer: yes|no|signAgain, way?}`, `signsPick {index: 0-2, way?}` (a guess from the pick row),
    /// `signsAsk` (the question's state), and `signsTrial {on}` (test profile: the stand-in brain and dry-run actions
    /// in place of Vello's chat).
    static func debugAction(_ action: String, _ commandObject: [String: Any], controller: HandSignController,
                            reply: @escaping ([String: Any]?, String?) -> Void) {
        let asker = SignGuessAsker.shared
        switch action {
        case "signsSend":
            guard TheoProfile.isTest else { return reply(nil, "handSigns signsSend only runs in a test profile (--profile test)") }
            controller.sendSignedLine()
            // The stand-in's dry run is asynchronous: answer once it has a result (at most 20 s).
            let turnsBefore = SignStandInTrial.turns.count
            Task { @MainActor in
                let waitStart = Date()
                while SignStandInTrial.isOn, SignStandInTrial.pendingDryRuns > 0, Date().timeIntervalSince(waitStart) < 20 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                var result = asker.snapshot()
                result["lastLine"] = controller.lastLine
                result["newStandInTurns"] = Array(SignStandInTrial.turns.dropFirst(turnsBefore))
                reply(result, nil)
            }
        case "signsAnswer", "signsPick":
            let way = (commandObject["way"] as? String).flatMap(SignGuessAnswerWay.init(rawValue:)) ?? .debug
            guard asker.isAsking else { return reply(nil, "no question is showing") }
            if action == "signsPick" {
                guard let guessIndex = commandObject["index"] as? Int else { return reply(nil, "handSigns signsPick needs \"index\": 0, 1 or 2") }
                guard asker.conversation?.isPicking == true, let guessCount = asker.conversation?.pickRow?.guesses.count, guessIndex >= 0, guessIndex < guessCount else {
                    return reply(nil, "no pick row with a guess \(guessIndex) is showing")
                }
            } else if (commandObject["answer"] as? String).flatMap(SignGuessAnswer.init(rawValue:)) == nil {
                return reply(nil, "handSigns signsAnswer needs \"answer\": yes | no | signAgain")
            }
            let turnsBefore = SignStandInTrial.turns.count
            if action == "signsPick", let guessIndex = commandObject["index"] as? Int {
                asker.pick(guessIndex, way: way)
            } else if let answer = (commandObject["answer"] as? String).flatMap(SignGuessAnswer.init(rawValue:)) {
                asker.answer(answer, way: way)
            }
            Task { @MainActor in
                let waitStart = Date()
                while SignStandInTrial.isOn, SignStandInTrial.pendingDryRuns > 0, Date().timeIntervalSince(waitStart) < 20 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                var result = asker.snapshot()
                result["lastLine"] = controller.lastLine
                result["newStandInTurns"] = Array(SignStandInTrial.turns.dropFirst(turnsBefore))
                reply(result, nil)
            }
        case "signsHead", "signsFingers":
            // Test profile: a made-up head track ({track: [{down, across}], 30 a second, head sizes from the shoulders})
            // or a finger count held ({count, seconds}) fed to the question as if from the camera.
            guard TheoProfile.isTest else { return reply(nil, "handSigns \(action) only runs in a test profile (--profile test)") }
            guard asker.isAsking else { return reply(nil, "no question is showing") }
            let turnsBefore = SignStandInTrial.turns.count
            let fed: [String: Any]
            if action == "signsHead" {
                let track = (commandObject["track"] as? [[String: Any]] ?? []).map { point in
                    SignHeadPlace(down: (point["down"] as? NSNumber)?.doubleValue ?? 0, across: (point["across"] as? NSNumber)?.doubleValue ?? 0)
                }
                fed = asker.feedHeadTrack(track)
            } else {
                fed = asker.feedFingerCount(commandObject["count"] as? Int ?? 0, seconds: (commandObject["seconds"] as? NSNumber)?.doubleValue ?? 1)
            }
            Task { @MainActor in
                let waitStart = Date()
                while SignStandInTrial.isOn, SignStandInTrial.pendingDryRuns > 0, Date().timeIntervalSince(waitStart) < 20 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                var result = asker.snapshot()
                result["fed"] = fed
                result["lastLine"] = controller.lastLine
                result["newStandInTurns"] = Array(SignStandInTrial.turns.dropFirst(turnsBefore))
                reply(result, nil)
            }
        case "signsNodRule":
            // What a nod may approve: {tier: free|countdown|confirm|refused} or none for what was signed.
            let kind: SignQuestionKind = (commandObject["tier"] as? String).flatMap(ActionTier.init(rawValue:)).map { .actionStep($0) } ?? .whatWasSigned
            reply(["nodMayApprove": SignQuestionAnswerRules.nodMayApprove(kind), "hint": SignQuestionAnswerRules.hint(for: kind)], nil)
        case "signsTrial":
            guard TheoProfile.isTest else { return reply(nil, "handSigns signsTrial only runs in a test profile (--profile test)") }
            SignStandInTrial.isOn = commandObject["on"] as? Bool ?? true
            reply(["standInBrain": SignStandInTrial.isOn], nil)
        default:
            reply(asker.snapshot(), nil)
        }
    }
}

// MARK: - The panel's question

/// Covers Sign to text's area of the hand sign panel while a question shows; nothing otherwise.
struct SignGuessQuestionView: View {
    @ObservedObject var asker: SignGuessAsker
    private static let panelInk = Color(red: 0.07, green: 0.07, blue: 0.08)

    var body: some View {
        if let conversation = asker.conversation, conversation.isPicking, let pickRow = conversation.pickRow {
            pickRowView(pickRow)
        } else if let conversation = asker.conversation, conversation.phase == .asking, let question = conversation.question {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Not sure I read that. Did you mean")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if conversation.readings.count > 1 {
                        Text("\(conversation.offeredIndex + 1) of \(conversation.readings.count)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                    }
                }
                Text(question)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    answerButton("Yes", systemImage: "hand.thumbsup.fill", isPrimary: true, holdProgress: asker.thumbsSeen == .thumbsUp ? asker.thumbsHoldProgress : 0,
                                 help: "Yes, send it (Return, or hold thumbs up)") { asker.answer(.yes, way: .click) }
                    answerButton("No", systemImage: "hand.thumbsdown.fill", isPrimary: false, holdProgress: asker.thumbsSeen == .thumbsDown ? asker.thumbsHoldProgress : 0,
                                 help: conversation.hasAnotherReading ? "No, show the next guess (Escape, or hold thumbs down)" : "No (Escape, or hold thumbs down)") {
                        asker.answer(.no, way: .click)
                    }
                    Spacer(minLength: 2)
                    Button {
                        asker.answer(.signAgain, way: .click)
                    } label: {
                        Text("Sign again")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).pointerCursor()
                    .help("Nothing is sent: sign it again")
                }
                answerHint(isPickRow: false)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.panelInk))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Colors.overlayCompanionOrange.opacity(0.6), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Did you mean: \(question)")
        }
    }

    // MARK: The pick row

    /// One sign alone was in doubt: its guesses as numbered buttons to pick from (click, keys 1-4, fingers, Return or a
    /// thumbs up held for the first); Sign again (Escape, or a thumbs down held) dismisses it with nothing sent.
    private func pickRowView(_ pickRow: SignGuessPickRow) -> some View {
        let guessTexts = pickRow.guessTexts
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Not sure of that sign. Which one?")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                Button {
                    asker.answer(.signAgain, way: .click)
                } label: {
                    Text("Sign again")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .overlay(Capsule().trim(from: 0, to: asker.thumbsSeen == .thumbsDown ? asker.thumbsHoldProgress : 0)
                            .stroke(DS.Colors.overlayCompanionOrange, lineWidth: 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerCursor()
                .help("None of these: nothing is sent, sign it again (Escape, or hold thumbs down)")
                .accessibilityLabel("None of these, sign it again")
            }
            if let lineWithBlank = pickRow.lineWithBlank, let firstCharacter = lineWithBlank.first {
                Text(firstCharacter.uppercased() + lineWithBlank.dropFirst() + "?")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .accessibilityLabel("The line: \(lineWithBlank.replacingOccurrences(of: SignGuessPickRow.blankText, with: "blank"))")
            }
            HStack(spacing: 6) {
                ForEach(Array(guessTexts.enumerated()), id: \.offset) { guessIndex, guessText in
                    guessButton(guessIndex: guessIndex, guessText: guessText, guessCount: guessTexts.count,
                                sends: pickRow.readings[guessIndex].text)
                }
            }
            answerHint(isPickRow: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.panelInk))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Colors.overlayCompanionOrange.opacity(0.6), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Not sure of that sign. Pick one of: \(guessTexts.joined(separator: ", "))")
    }

    /// "Nod for yes, shake for no" (and the fingers for a pick row), with a small sign while a nod, a shake or a
    /// finger count is being seen.
    private func answerHint(isPickRow: Bool) -> some View {
        let seeing: String? = {
            if let fingers = asker.fingersHeld { return "Seeing \(fingers) finger\(fingers == 1 ? "" : "s")…" }
            switch asker.headGestureSeen {
            case .nod?: return "Seeing a nod…"
            case .shake?: return "Seeing a shake…"
            case nil: return nil
            }
        }()
        let headHint = SignGuessAsker.answersWithHead ? SignQuestionAnswerRules.hint(for: .whatWasSigned) : nil
        let hint = [headHint, isPickRow ? "or hold up 1–4 fingers" : nil].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: 4) {
            if seeing != nil {
                Image(systemName: asker.fingersHeld != nil ? "hand.raised.fill" : (asker.headGestureSeen == .shake ? "arrow.left.and.right" : "arrow.up.and.down"))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(DS.Colors.overlayCompanionOrange)
            }
            Text(seeing ?? hint)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(.white.opacity(seeing == nil ? 0.5 : 0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(seeing ?? hint)
    }

    private func guessButton(guessIndex: Int, guessText: String, guessCount: Int, sends lineText: String) -> some View {
        let isFirst = guessIndex == 0
        let number = guessIndex + 1
        return Button {
            asker.pick(guessIndex, way: .click)
        } label: {
            HStack(spacing: 4) {
                Text("\(number)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(isFirst ? .white : .black)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(isFirst ? Self.panelInk : Color.white.opacity(0.85)))
                Text(guessText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(isFirst ? .black : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(isFirst ? Color.white : Color.white.opacity(0.14)))
            .overlay(Capsule().trim(from: 0, to: isFirst && asker.thumbsSeen == .thumbsUp ? asker.thumbsHoldProgress : 0)
                .stroke(DS.Colors.overlayCompanionOrange, lineWidth: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerCursor()
        .help(isFirst ? "Send \"\(lineText)\" (\(number), Return, or hold thumbs up)" : "Send \"\(lineText)\" (\(number))")
        .accessibilityLabel("Guess \(number) of \(guessCount): \(guessText)")
        .accessibilityHint("Sends \(lineText)")
    }

    private func answerButton(_ title: String, systemImage: String, isPrimary: Bool, holdProgress: Double, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(isPrimary ? .black : .white)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(isPrimary ? Color.white : Color.white.opacity(0.14)))
            .overlay(Capsule().trim(from: 0, to: holdProgress).stroke(DS.Colors.overlayCompanionOrange, lineWidth: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerCursor()
        .help(help)
        .accessibilityLabel(title)
    }
}

/// The hand sign panel. It never takes the keyboard, except while Sign to text asks a question: then Return answers
/// yes and Escape no, and with a pick row 1 to 4 (top row or keypad) pick that guess; any other key is left alone.
final class SignAnswerKeyPanel: NSPanel {
    override var canBecomeKey: Bool { MainActor.assumeIsolated { SignGuessAsker.shared.isAsking } }

    /// The guess a key picks: 1, 2, 3, 4 on the top row (by key position, so any layout) or the keypad.
    private static let guessIndexByKeyCode: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 83: 0, 84: 1, 85: 2, 86: 3]

    override func keyDown(with event: NSEvent) {
        let isAsking = MainActor.assumeIsolated { SignGuessAsker.shared.isAsking }
        guard isAsking else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76:  // Return, keypad Enter
            MainActor.assumeIsolated { SignGuessAsker.shared.answer(.yes, way: .key) }
        case 53:  // Escape
            MainActor.assumeIsolated { SignGuessAsker.shared.answer(.no, way: .key) }
        default:
            let pickedGuessIndex: Int? = MainActor.assumeIsolated {
                guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                      let guessIndex = Self.guessIndexByKeyCode[event.keyCode],
                      let conversation = SignGuessAsker.shared.conversation, conversation.isPicking,
                      let guessCount = conversation.pickRow?.guesses.count, guessIndex < guessCount else { return nil }
                return guessIndex
            }
            if let pickedGuessIndex {
                MainActor.assumeIsolated { SignGuessAsker.shared.pick(pickedGuessIndex, way: .key) }
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        let isAsking = MainActor.assumeIsolated { SignGuessAsker.shared.isAsking }
        if isAsking { MainActor.assumeIsolated { SignGuessAsker.shared.answer(.no, way: .key) } }
    }
}

// MARK: - The section on top of a signed turn

/// Sign to text names the message it sends; the brain's turn for exactly that message (Vello's chat in BotsStore, or a
/// call) takes the section, once (ClickyCore `SignedLineTurnNotes`).
@MainActor
enum SignedLineBrainNotes {
    private static var notes = SignedLineTurnNotes()

    static func expect(_ delivery: SignedLineDelivery, place: SignedLineBrainPlace) {
        notes.expect(section: delivery.promptSection(place: place), forMessage: delivery.messageForBrain)
    }

    static func take(forMessage message: String) -> String? {
        notes.take(forMessage: message)
    }
}

// MARK: - The stand-in brain trial (test profile only)

/// `handSigns {action: signsTrial, on: true}` in a test profile: every signed line (whatever its destination, so nothing
/// real is ever sent while it's on) goes to ClickyCore's `SignStandInBrain` instead (no model, nothing paid), and the steps it answers with are resolved and
/// classified by the action runner in a dry run (`actionsRun`'s), never run.
@MainActor
enum SignStandInTrial {
    private static let defaultsKey = "test.signs.standInBrain"

    static var isOn: Bool {
        get { TheoProfile.isTest && UserDefaults.standard.bool(forKey: defaultsKey) }
        set { if TheoProfile.isTest { UserDefaults.standard.set(newValue, forKey: defaultsKey) } }
    }

    /// Every line the stand-in took: the prompt the brain would get, its reply, and the dry run.
    private(set) static var turns: [[String: Any]] = []
    private(set) static var pendingDryRuns = 0

    /// Takes every signed line while the trial is on. True when taken.
    static func takes(_ delivery: SignedLineDelivery, to target: SpelledTextDestination) -> Bool {
        guard isOn, let companionManager = CompanionManager.current else { return false }
        let section = delivery.promptSection(place: .velloChat)
        let prompt = SignedLineTurnNotes.prompt(delivery.messageForBrain, withSection: section)
        let reply = SignStandInBrain.reply(to: delivery.plainText)
        let turnIndex = turns.count
        turns.append([
            "line": delivery.plainText,
            "to": target.rawValue,
            "confirmedByYes": delivery.confirmedByYes,
            "promptForTheBrain": prompt,
            "standInReply": reply.text,
            "steps": reply.stepsJSON
        ])
        guard let data = reply.stepsJSON.data(using: .utf8), let planObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            turns[turnIndex]["dryRun"] = ["error": "steps didn't read"]
            return true
        }
        pendingDryRuns += 1
        Task { @MainActor in
            let (isSuccess, result) = await companionManager.actionTaskController.debugRun(planObject: planObject, ownerTranscript: delivery.plainText, isDryRun: true)
            var dryRun = result
            dryRun["ok"] = isSuccess
            if turnIndex < turns.count { turns[turnIndex]["dryRun"] = dryRun }
            pendingDryRuns -= 1
        }
        return true
    }
}
