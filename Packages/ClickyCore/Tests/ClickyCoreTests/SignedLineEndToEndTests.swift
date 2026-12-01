import Foundation
import Testing
@testable import ClickyCore

/// Sign to text end to end, with no app: made-up frames through the live reader (a made-up scorer in place of the
/// models), the gate, the yes/no question, a stand-in brain (no model, nothing paid), and Vello's action steps parsed
/// and classified for their safety tier, never run (a dry run).
struct SignedLineEndToEndTests {
    /// Gives each made-up sign's word from where the right wrist is: left of the middle is `leftWord`, right of it
    /// `rightWord`. `sure`: that word gets nearly all the probability; otherwise it and `closeRival` are close.
    final class ScriptedScorer: SignStretchScoring {
        let wordLabels = ["open", "safari", "sarah", "send", "mom", "hello", "thankyou", "yes", "no", "help"]
        var leftWord = "open"
        var rightWord = "safari"
        var rightWordIsSure = true
        var closeRival = "sarah"
        /// When set, the left sign is this word at about 0.2: too unsure to be a word, so an unclear sign with a guess.
        var leftWordAtOneInFive: String?

        var wordModelFrameCount: Int? { 96 }
        var spellingModelFrameCount: Int? { nil }
        var spellingModelKind: SignSpellingModelKind { .movingLetters }
        var spellingCharacters: [String] { [] }
        var leastWordProbabilityOverride: Float? { nil }

        func wordScores(features: [Float], mask: [Float]) throws -> [Float] {
            var scores = [Float](repeating: 0, count: wordLabels.count)
            let isLeft = features[SignFeatures.rightWristFeaturesStart] < 0
            if isLeft, let unsureWord = leftWordAtOneInFive, let unsureIndex = wordLabels.firstIndex(of: unsureWord) {
                scores[unsureIndex] = Float(log(2.25))  // e^s / (e^s + 9) = 0.2
                return scores
            }
            let word = isLeft ? leftWord : rightWord
            guard let index = wordLabels.firstIndex(of: word) else { return scores }
            if isLeft || rightWordIsSure {
                scores[index] = 10
            } else if let rivalIndex = wordLabels.firstIndex(of: closeRival) {
                // About 0.33 and 0.27 of the probability: under even odds and close together.
                scores[index] = 2.0
                scores[rivalIndex] = 1.8
            }
            return scores
        }

        func spellingScores(features: [Float], mask: [Float]) throws -> [Float] { [] }
    }

    /// Shoulders at y 0.45; when `wristX` is given, a raised right hand there whose fingertips bob, as signing does.
    private static func frame(wristX: Float?, frameNumber: Int) -> SignLandmarkFrame {
        var frame = SignLandmarkFrame()
        frame[SignBodyPoint.leftShoulder] = SignLandmarkPoint(x: 0.6, y: 0.45, confidence: 0.9)
        frame[SignBodyPoint.rightShoulder] = SignLandmarkPoint(x: 0.4, y: 0.45, confidence: 0.9)
        if let wristX {
            let fingertips: Set<HandJoint> = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
            for (jointNumber, joint) in HandJoint.allCases.enumerated() {
                let offset = Float(jointNumber) * 0.002
                let bob: Float = fingertips.contains(joint) && frameNumber % 2 == 1 ? 0.04 : 0
                frame.setHandJoint(side: .right, joint: joint, point: SignLandmarkPoint(x: wristX + offset, y: 0.5 - offset - bob, confidence: 0.9))
            }
        }
        return frame
    }

    /// Signs "left word" then "right word" with rests, then rests until the line sends by itself (1 s).
    private static func signTwoWords(scorer: ScriptedScorer) -> (reader: SignLiveReader, timeToSend: Bool) {
        var reader = SignLiveReader(language: .asl, pictureWidth: 0, pictureHeight: 0, autoSendSeconds: 1)
        var timeToSend = false
        let plan: [(Float?, Int)] = [(nil, 15), (0.3, 30), (nil, 30), (0.7, 30), (nil, 60)]
        var frameNumber = 0
        for (wristX, count) in plan {
            for _ in 0..<count {
                for event in reader.observeAndReadNow(frame(wristX: wristX, frameNumber: frameNumber), at: Double(frameNumber) / 30, scoring: scorer)
                where event == .timeToSend {
                    timeToSend = true
                }
                frameNumber += 1
            }
        }
        return (reader, timeToSend)
    }

    /// What reached the stand-in brain, and every step it answered with, classified and not run.
    struct DryRun {
        var brainMessages: [String] = []
        var brainSections: [String] = []
        var stepTiers: [(step: String, tier: ActionTier)] = []
    }

    /// The app's way on from a line: the gate's `.send`, or a yes. Here the brain is the stand-in and the steps are
    /// only classified (dry run).
    private static func deliver(_ delivery: SignedLineDelivery, into dryRun: inout DryRun) {
        dryRun.brainMessages.append(delivery.messageForBrain)
        dryRun.brainSections.append(delivery.promptSection(place: .velloChat))
        let reply = SignStandInBrain.reply(to: delivery.plainText)
        guard case .success(let plan) = ActionDSL.parse(reply.stepsJSON) else {
            Issue.record("the stand-in's steps didn't parse: \(reply.stepsJSON)")
            return
        }
        let context = ActionTurnContext(ownerTranscript: delivery.plainText, leavesSafariAlone: false)
        for step in plan.steps {
            dryRun.stepTiers.append((step.shortDescription, ActionTierClassifier.classify(step, target: nil, context: context).tier))
        }
    }

    @Test func aClearClipReachesTheBrainAndBecomesADryRunAction() {
        let scorer = ScriptedScorer()
        var (reader, timeToSend) = Self.signTwoWords(scorer: scorer)
        #expect(timeToSend)
        var dryRun = DryRun()
        let decision = SignedLineGate.decide(reader.line)
        guard case .send(let line) = decision else {
            Issue.record("a clear line should go straight on, got \(decision)")
            return
        }
        _ = reader.takeLineForSending()
        Self.deliver(SignedLineDelivery(line: line, language: .asl, confirmedByYes: false), into: &dryRun)

        #expect(dryRun.brainMessages.count == 1)
        #expect(dryRun.brainMessages[0].hasPrefix("open safari\n\n(Signed to the camera in American Sign Language"))
        #expect(dryRun.brainSections[0].contains("sign glosses"))
        #expect(dryRun.stepTiers.map(\.step) == ["open Safari"])
        #expect(dryRun.stepTiers.map(\.tier) == [.free])
    }

    @Test func anUnclearClipAsksAndNothingActsUntilYes() {
        let scorer = ScriptedScorer()
        scorer.rightWordIsSure = false
        var (reader, timeToSend) = Self.signTwoWords(scorer: scorer)
        #expect(timeToSend)
        var dryRun = DryRun()
        guard case .ask(var conversation) = SignedLineGate.decide(reader.line) else {
            Issue.record("an unsure line should be asked about")
            return
        }
        reader.clear()
        // The question shown, and nothing reached the brain, so nothing acted.
        #expect(conversation.question == "Open safari?")
        #expect(dryRun.brainMessages.isEmpty && dryRun.stepTiers.isEmpty)

        // No: the next reading; still nothing.
        #expect(conversation.answer(.no) == .askNext("Open sarah?"))
        #expect(dryRun.brainMessages.isEmpty && dryRun.stepTiers.isEmpty)

        // Yes: that reading goes on, marked as confirmed, and only now becomes an action (still a dry run).
        guard case .send(let confirmedLine) = conversation.answer(.yes) else {
            Issue.record("yes should send")
            return
        }
        Self.deliver(SignedLineDelivery(line: confirmedLine, language: .asl, confirmedByYes: true), into: &dryRun)
        #expect(dryRun.brainMessages.count == 1)
        #expect(dryRun.brainMessages[0].hasPrefix("open sarah\n\n"))
        #expect(dryRun.brainSections[0].contains("they said yes to these words"))
        #expect(dryRun.stepTiers.map(\.step) == ["open Sarah"])
    }

    @Test func aMessageOnThePersonsBehalfFromAnUnsureReadingWaitsForYesAndKeepsItsTier() {
        let scorer = ScriptedScorer()
        scorer.leftWord = "send"
        scorer.rightWord = "mom"
        scorer.rightWordIsSure = false
        scorer.closeRival = "hello"
        let (reader, _) = Self.signTwoWords(scorer: scorer)
        var dryRun = DryRun()
        guard case .ask(var conversation) = SignedLineGate.decide(reader.line) else {
            Issue.record("an unsure line should be asked about")
            return
        }
        // Every no, then sign it again: nothing is ever sent.
        while conversation.phase == .asking {
            if case .send(let line) = conversation.answer(.no) {
                Self.deliver(SignedLineDelivery(line: line, language: .asl, confirmedByYes: true), into: &dryRun)
            }
        }
        #expect(dryRun.brainMessages.isEmpty && dryRun.stepTiers.isEmpty)

        // Asked again and answered yes: the typed-and-sent step still waits on its own tier (above free).
        guard case .ask(var again) = SignedLineGate.decide(reader.line), case .send(let line) = again.answer(.yes) else {
            Issue.record("yes should send")
            return
        }
        Self.deliver(SignedLineDelivery(line: line, language: .asl, confirmedByYes: true), into: &dryRun)
        #expect(dryRun.stepTiers.count == 1)
        #expect((dryRun.stepTiers.first?.tier ?? .free) > .free)
    }

    @Test func aLoneUnclearSignWithAGuessIsAskedAboutOnceTheHandsRest() {
        let scorer = ScriptedScorer()
        scorer.leftWordAtOneInFive = "safari"
        var reader = SignLiveReader(language: .asl, pictureWidth: 0, pictureHeight: 0, autoSendSeconds: 1)
        var timeToSend = false
        var frameNumber = 0
        for (wristX, count) in [(Float?.none, 15), (Float?(0.3), 30), (Float?.none, 60)] {
            for _ in 0..<count {
                let events = reader.observeAndReadNow(Self.frame(wristX: wristX, frameNumber: frameNumber), at: Double(frameNumber) / 30, scoring: scorer)
                if events.contains(.timeToSend) { timeToSend = true }
                frameNumber += 1
            }
        }
        #expect(reader.entries.map(\.kind) == [.unclear])
        #expect(reader.line.isEmpty)
        #expect(timeToSend)
        guard case .ask(let conversation) = SignedLineGate.decide(reader.line) else {
            Issue.record("a lone unclear sign with a guess should be asked about")
            return
        }
        #expect(conversation.question == "Safari?")
    }
}
