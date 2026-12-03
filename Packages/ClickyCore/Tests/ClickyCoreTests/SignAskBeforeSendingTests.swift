import Foundation
import Testing
@testable import ClickyCore

/// "Ask before sending": the careful level holds ISL to words 0.98 and runs 0.97, whatever the model's own bar; the
/// quicker level and ASL keep today's bars; and a word at 0.96 is read under one level and left unsure under the other.
struct SignAskBeforeSendingTests {
    @Test func carefulIsTheDefaultAndRaisesTheIndianBars() {
        #expect(SignAskBeforeSending.standard == .wheneverUnsure)
        let careful = SignAskBeforeSending.wheneverUnsure.readingSettings(for: .isl)
        #expect(careful.leastWordProbabilityFloor == 0.98)
        #expect(careful.leastSentenceWordConfidence == 0.97)
        let quicker = SignAskBeforeSending.lessOften.readingSettings(for: .isl)
        #expect(quicker.leastWordProbabilityFloor == nil)
        #expect(quicker.leastSentenceWordConfidence == 0.93)
    }

    @Test func americanSignsKeepOneLevelUntilTheirBarsAreFitted() {
        #expect(!SignAskBeforeSending.hasLevels(for: .asl))
        #expect(SignAskBeforeSending.wheneverUnsure.readingSettings(for: .asl) == SignReadingSettings())
        #expect(SignAskBeforeSending.lessOften.readingSettings(for: .asl) == SignReadingSettings())
    }

    /// One word model whose read word is "open" at 0.96, with the model's own bar 0.95 (as SignWordsISL's reading.json).
    final class OpenAtNinetySixPercent: SignStretchScoring {
        let wordLabels = ["open", "close", "help", "yes", "no", "stop", "read", "write", "find", "push"]
        var wordModelFrameCount: Int? { 96 }
        var spellingModelFrameCount: Int? { nil }
        var spellingModelKind: SignSpellingModelKind { .movingLetters }
        var spellingCharacters: [String] { [] }
        var leastWordProbabilityOverride: Float? { 0.95 }

        func wordScores(features: [Float], mask: [Float]) throws -> [Float] {
            // e^s / (e^s + 9) = 0.96 for the first label, the other nine at 0.
            var scores = [Float](repeating: 0, count: wordLabels.count)
            scores[0] = Float(log(0.96 * 9 / 0.04))
            return scores
        }

        func spellingScores(features: [Float], mask: [Float]) throws -> [Float] { [] }
    }

    private static func frame(signing: Bool, frameNumber: Int) -> SignLandmarkFrame {
        var frame = SignLandmarkFrame()
        frame[SignBodyPoint.leftShoulder] = SignLandmarkPoint(x: 0.6, y: 0.45, confidence: 0.9)
        frame[SignBodyPoint.rightShoulder] = SignLandmarkPoint(x: 0.4, y: 0.45, confidence: 0.9)
        guard signing else { return frame }
        let fingertips: Set<HandJoint> = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        for (jointNumber, joint) in HandJoint.allCases.enumerated() {
            let offset = Float(jointNumber) * 0.002
            let bob: Float = fingertips.contains(joint) && frameNumber % 2 == 1 ? 0.04 : 0
            frame.setHandJoint(side: .right, joint: joint, point: SignLandmarkPoint(x: 0.5 + offset, y: 0.5 - offset - bob, confidence: 0.9))
        }
        return frame
    }

    private static func lineRead(at level: SignAskBeforeSending) -> SignedLine {
        let scorer = OpenAtNinetySixPercent()
        var reader = SignLiveReader(language: .isl, pictureWidth: 0, pictureHeight: 0, autoSendSeconds: 1,
                                    readingSettings: level.readingSettings(for: .isl))
        var frameNumber = 0
        for (signing, count) in [(false, 15), (true, 30), (false, 60)] {
            for _ in 0..<count {
                _ = reader.observeAndReadNow(frame(signing: signing, frameNumber: frameNumber), at: Double(frameNumber) / 30, scoring: scorer)
                frameNumber += 1
            }
        }
        return reader.line
    }

    @Test func aWordAtNinetySixPercentIsReadWhenQuickerAndLeftUnsureWhenCareful() {
        #expect(Self.lineRead(at: .lessOften).plainText == "open")
        let carefulLine = Self.lineRead(at: .wheneverUnsure)
        #expect(carefulLine.plainText != "open")
        // Careful: nothing goes out on its own; the gate asks (or there is nothing to send).
        if case .send = SignedLineGate.decide(carefulLine) { Issue.record("a 0.96 word went out on its own at the careful level") }
    }
}
