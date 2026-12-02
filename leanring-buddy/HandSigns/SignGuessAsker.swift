//
//  SignGuessAsker.swift
//  leanring-buddy
//
//  Sign to text's guess and ask, in the app. When the reader wasn't sure of a signed line (ClickyCore
//  `SignedLineGate`), nothing is sent: the hand sign panel shows the best reading as a question ("Open safari?") with
//  Yes and No. The person answers by clicking, with Return (yes) or Escape (no) while the question shows, or by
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

    private var language: SignLanguage = .asl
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
        answerHands = SignAnswerHandReader()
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

    /// An answer from a click, a key, the thumbs or the debug inbox.
    func answer(_ answer: SignGuessAnswer, way: SignGuessAnswerWay) {
        guard var conversation, conversation.phase == .asking, let offered = conversation.offeredReading else { return }
        let offeredIndex = conversation.offeredIndex
        let outcome = conversation.answer(answer)
        self.conversation = conversation
        keepCorrection(SignCorrection(answeredAt: Date(), language: language, signsRead: signsRead, offeredText: offered.text,
                                      offeredIndex: offeredIndex, answer: answer, answeredBy: way))
        recentAnswers.append((answer, way, offered.text, Date()))
        if recentAnswers.count > 20 { recentAnswers.removeFirst(recentAnswers.count - 20) }
        answerHands = SignAnswerHandReader()
        thumbsHoldProgress = 0
        switch outcome {
        case .send:
            let send = sendConfirmedReading
            finish(line: nil)
            if let accepted = conversation.acceptedReading { send?(accepted) }
        case .askNext:
            break
        case .signAgain:
            finish(line: answer == .signAgain ? "Sign it again." : "Sorry, I didn't get it. Sign it again.")
        case .ignored:
            break
        }
    }

    /// While the question shows, the camera's frames answer it (thumbs up or down held) instead of being read as
    /// signs. True when the frame was taken.
    func takesFrame(_ frame: SignLandmarkFrame, at frameTime: Double, pictureWidth: Int, pictureHeight: Int) -> Bool {
        guard isAsking else { return false }
        let answer = answerHands.observe(frame: frame, at: frameTime, pictureWidth: Double(pictureWidth), pictureHeight: Double(pictureHeight))
        let progress = answerHands.holdProgress(at: frameTime)
        if abs(progress - thumbsHoldProgress) > 0.02 || (progress == 0) != (thumbsHoldProgress == 0) { thumbsHoldProgress = progress }
        if thumbsSeen != answerHands.seenSign { thumbsSeen = answerHands.seenSign }
        if let answer { self.answer(answer, way: .thumbs) }
        return true
    }

    private func finish(line: String?) {
        expiryTask?.cancel()
        expiryTask = nil
        conversation = nil
        sendConfirmedReading = nil
        thumbsHoldProgress = 0
        thumbsSeen = nil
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
            "offeredIndex": conversation?.offeredIndex ?? 0,
            "answers": recentAnswers.map { ["answer": $0.answer.rawValue, "way": $0.way.rawValue, "offered": $0.offered, "at": dateFormatter.string(from: $0.date)] },
            "correctionsFile": SignCorrectionStore(folder: Self.correctionsFolder, language: language).fileURL.path,
            "correctionsKept": SignCorrectionStore(folder: Self.correctionsFolder, language: language).readAll().count
        ]
        if TheoProfile.isTest { result["standInTurns"] = SignStandInTrial.turns }
        return result
    }

    /// The debug inbox's guess-and-ask actions: `signsSend` (test profile: send the line as the Send button does),
    /// `signsAnswer {answer: yes|no|signAgain, way?}`, `signsAsk` (the question's state), and `signsTrial {on}` (test
    /// profile: the stand-in brain and dry-run actions in place of Vello's chat).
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
        case "signsAnswer":
            guard let answerName = commandObject["answer"] as? String, let answer = SignGuessAnswer(rawValue: answerName) else {
                return reply(nil, "handSigns signsAnswer needs \"answer\": yes | no | signAgain")
            }
            let way = (commandObject["way"] as? String).flatMap(SignGuessAnswerWay.init(rawValue:)) ?? .debug
            guard asker.isAsking else { return reply(nil, "no question is showing") }
            let turnsBefore = SignStandInTrial.turns.count
            asker.answer(answer, way: way)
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
        if let conversation = asker.conversation, conversation.phase == .asking, let question = conversation.question {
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
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.panelInk))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Colors.overlayCompanionOrange.opacity(0.6), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Did you mean: \(question)")
        }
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

/// The hand sign panel. It never takes the keyboard, except while Sign to text asks a yes/no question: then Return
/// answers yes and Escape no, and any other key is left alone.
final class SignAnswerKeyPanel: NSPanel {
    override var canBecomeKey: Bool { MainActor.assumeIsolated { SignGuessAsker.shared.isAsking } }

    override func keyDown(with event: NSEvent) {
        let isAsking = MainActor.assumeIsolated { SignGuessAsker.shared.isAsking }
        guard isAsking else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76:  // Return, keypad Enter
            MainActor.assumeIsolated { SignGuessAsker.shared.answer(.yes, way: .key) }
        case 53:  // Escape
            MainActor.assumeIsolated { SignGuessAsker.shared.answer(.no, way: .key) }
        default:
            super.keyDown(with: event)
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
