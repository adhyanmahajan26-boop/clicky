import Foundation
import Testing
@testable import ClickyCore

/// Answering the panel's question with the head (nod yes, shake no) or 1–4 fingers, only on purpose, and never a nod
/// for a step in the confirm tier.
struct SignQuestionGesturesTests {
    // MARK: Head tracks

    /// Feeds a head track at 30 frames a second from `start` for `seconds`; returns every gesture answered.
    @discardableResult
    static func feed(_ reader: inout SignHeadGestureReader, from start: Double = 0, seconds: Double,
                     place: (Double) -> SignHeadPlace?) -> [SignHeadGesture] {
        var answers: [SignHeadGesture] = []
        for frameNumber in 0..<Int(seconds * 30) {
            let time = start + Double(frameNumber) / 30
            if let answer = reader.observe(place(time), at: time) { answers.append(answer) }
        }
        return answers
    }

    static func still(_ time: Double) -> SignHeadPlace { SignHeadPlace(down: 2.0, across: 0.0, shouldersX: 320, shouldersY: 300, eyeDistance: 20) }

    /// Still for the first second, then the head swings `amplitude` head sizes each way at 2 swings a second.
    static func swinging(down: Bool, amplitude: Double = 0.4, startsAt: Double = 1.0) -> (Double) -> SignHeadPlace {
        { time in
            let swing = time < startsAt ? 0 : amplitude * sin((time - startsAt) * 2 * Double.pi * 1.0)
            return SignHeadPlace(down: 2.0 + (down ? swing : 0.03 * swing), across: down ? 0.03 * swing : swing,
                                 shouldersX: 320, shouldersY: 300, eyeDistance: 20)
        }
    }

    @Test func aNodIsYesAndAShakeIsNo() {
        var nodReader = SignHeadGestureReader()
        #expect(Self.feed(&nodReader, seconds: 2.5, place: Self.swinging(down: true)) == [.nod])
        var shakeReader = SignHeadGestureReader()
        #expect(Self.feed(&shakeReader, seconds: 2.5, place: Self.swinging(down: false)) == [.shake])
    }

    @Test func aNodWhileTheHandsKeepSigningIsNotAnAnswer() {
        // The same nod, with the right wrist moving a head size back and forth: still signing.
        let nod = Self.swinging(down: true)
        var signingReader = SignHeadGestureReader()
        let answers = Self.feed(&signingReader, seconds: 2.5) { time in
            var place = nod(time)
            place.wristsBySide = [.right: HandPoint(x: 2 + sin(time * 9), y: 4)]
            return place
        }
        #expect(answers.isEmpty)
        // Hands resting still in view don't stop it.
        var restingReader = SignHeadGestureReader()
        let restingAnswers = Self.feed(&restingReader, seconds: 2.5) { time in
            var place = nod(time)
            place.wristsBySide = [.right: HandPoint(x: 2, y: 4), .left: HandPoint(x: -2, y: 4.1)]
            return place
        }
        #expect(restingAnswers == [.nod])
    }

    @Test func singleFramesOfBodyPointJitterAreNotSwings() {
        // A still head whose nose jumps a third of a head size for one frame in every five (phone-video jitter).
        var reader = SignHeadGestureReader()
        let answers = Self.feed(&reader, seconds: 4) { time in
            let frameNumber = Int((time * 30).rounded())
            return SignHeadPlace(down: frameNumber % 5 == 0 ? 2.33 : 2.0, across: 0, shouldersX: 320, shouldersY: 300, eyeDistance: 20)
        }
        #expect(answers.isEmpty)
    }

    @Test func oneDipOfTheHeadIsNotANod() {
        // Down and back up once (two swings): a nod needs two dips (four swings).
        var reader = SignHeadGestureReader()
        let answers = Self.feed(&reader, seconds: 3) { time in
            let swing = (time >= 1.0 && time < 1.5) ? 0.4 * sin((time - 1.0) * 2 * Double.pi) : 0
            return SignHeadPlace(down: 2.0 + swing, across: 0, shouldersX: 320, shouldersY: 300, eyeDistance: 20)
        }
        #expect(answers.isEmpty)
    }

    @Test func aStillHeadOrASmallMovementAnswersNothing() {
        var reader = SignHeadGestureReader()
        #expect(Self.feed(&reader, seconds: 3, place: Self.still).isEmpty)
        var smallReader = SignHeadGestureReader()
        #expect(Self.feed(&smallReader, seconds: 3, place: Self.swinging(down: true, amplitude: 0.08)).isEmpty)
    }

    @Test func leaningForwardOnceIsNotANod() {
        // The head goes down a whole head size, slowly, once, and stays: one swing.
        var reader = SignHeadGestureReader()
        let leaning: (Double) -> SignHeadPlace = { time in
            SignHeadPlace(down: 2.0 + min(max(time - 1.0, 0), 1.0), across: 0, shouldersX: 320, shouldersY: 300, eyeDistance: 20)
        }
        #expect(Self.feed(&reader, seconds: 3, place: leaning).isEmpty)
    }

    @Test func theWholeBodyShiftingIsNotANod() {
        // The nose swings against the shoulders, but the shoulders move even more: shifting in the chair.
        var reader = SignHeadGestureReader()
        let shifting: (Double) -> SignHeadPlace = { time in
            let swing = time < 1.0 ? 0 : sin((time - 1.0) * 2 * Double.pi)
            return SignHeadPlace(down: 2.0 + 0.4 * swing, across: 0, shouldersX: 320, shouldersY: 300 + 20 * swing, eyeDistance: 20)
        }
        #expect(Self.feed(&reader, seconds: 3, place: shifting).isEmpty)
    }

    @Test func movementThatBeganBeforeTheQuestionNeverAnswers() {
        // Nodding from the moment the question appears, never still first: no answer.
        var reader = SignHeadGestureReader()
        #expect(Self.feed(&reader, seconds: 3, place: Self.swinging(down: true, startsAt: 0)).isEmpty)
        // Still for a moment after that, then a nod: yes.
        #expect(Self.feed(&reader, from: 3, seconds: 0.5, place: Self.still).isEmpty)
        let laterNod = Self.swinging(down: true, startsAt: 3.5)
        #expect(Self.feed(&reader, from: 3.5, seconds: 2, place: laterNod) == [.nod])
    }

    @Test func aQuestionTakesOneHeadAnswer() {
        var reader = SignHeadGestureReader()
        let answers = Self.feed(&reader, seconds: 2.5, place: Self.swinging(down: true))
            + Self.feed(&reader, from: 2.5, seconds: 0.5, place: Self.still)
            + Self.feed(&reader, from: 3.0, seconds: 2.5, place: Self.swinging(down: false, startsAt: 3.5))
        #expect(answers == [.nod])
    }

    @Test func aLostHeadStartsAgain() {
        var reader = SignHeadGestureReader()
        let flickering: (Double) -> SignHeadPlace? = { time in
            Int(time * 30) % 10 == 0 ? nil : Self.swinging(down: true)(time)
        }
        #expect(Self.feed(&reader, seconds: 2.5, place: flickering).isEmpty)
    }

    @Test func swingsAreCountedBetweenTurningPoints() {
        #expect(SignHeadGestureReader.swings([0, 0.3, 0, 0.3, 0], least: 0.25) == 4)
        #expect(SignHeadGestureReader.swings([0, 0.1, 0.2, 0.3, 0.4], least: 0.25) == 1)
        #expect(SignHeadGestureReader.swings([0, 0.1, 0, 0.1, 0], least: 0.25) == 0)
    }

    @Test func theHeadIsReadFromTheBodyPose() {
        var frame = SignLandmarkFrame()
        frame[SignBodyPoint.nose.pointIndex] = SignLandmarkPoint(x: 0.5, y: 0.30, confidence: 0.9)
        frame[SignBodyPoint.leftEye.pointIndex] = SignLandmarkPoint(x: 0.52, y: 0.27, confidence: 0.9)
        frame[SignBodyPoint.rightEye.pointIndex] = SignLandmarkPoint(x: 0.48, y: 0.27, confidence: 0.9)
        frame[SignBodyPoint.leftShoulder.pointIndex] = SignLandmarkPoint(x: 0.65, y: 0.55, confidence: 0.9)
        frame[SignBodyPoint.rightShoulder.pointIndex] = SignLandmarkPoint(x: 0.35, y: 0.55, confidence: 0.9)
        let place = SignHeadPlace(frame: frame, pictureWidth: 640, pictureHeight: 480)
        // Eyes 25.6 pixels apart; the nose 120 pixels above the shoulders' middle.
        #expect(place != nil)
        #expect(abs((place?.down ?? 0) - (-120.0 / 25.6)) < 0.01)
        #expect(abs(place?.across ?? 1) < 0.01)
        var noEyes = frame
        noEyes[SignBodyPoint.leftEye.pointIndex] = .notSeen
        #expect(SignHeadPlace(frame: noEyes, pictureWidth: 640, pictureHeight: 480) == nil)
    }

    // MARK: What a nod may answer

    @Test func aNodNeverApprovesAConfirmTierStep() {
        #expect(SignQuestionAnswerRules.nodMayApprove(.whatWasSigned))
        #expect(SignQuestionAnswerRules.nodMayApprove(.velloGuess))
        #expect(SignQuestionAnswerRules.nodMayApprove(.actionStep(.free)))
        #expect(SignQuestionAnswerRules.nodMayApprove(.actionStep(.countdown)))
        #expect(!SignQuestionAnswerRules.nodMayApprove(.actionStep(.confirm)))
        #expect(!SignQuestionAnswerRules.nodMayApprove(.actionStep(.refused)))
        for tier in ActionTier.allCases { #expect(SignQuestionAnswerRules.shakeMayRefuse(.actionStep(tier))) }
        #expect(SignQuestionAnswerRules.hint(for: .actionStep(.confirm)).hasPrefix("Thumbs up to send"))
        #expect(SignQuestionAnswerRules.hint(for: .whatWasSigned) == "Nod for yes, shake for no")
    }

    // MARK: Fingers

    /// A right hand (palm one unit, wrist at the origin, y up) with the given fingers out and the thumb in or out.
    static func hand(extended: [Bool], thumbOut: Bool = false) -> HandPose {
        var joints: [HandJoint: HandPoint] = [.wrist: HandPoint(x: 0, y: 0)]
        let fingers: [(HandJoint, HandJoint, HandJoint, HandJoint, Double)] = [
            (.indexMCP, .indexPIP, .indexDIP, .indexTip, -0.25), (.middleMCP, .middlePIP, .middleDIP, .middleTip, 0),
            (.ringMCP, .ringPIP, .ringDIP, .ringTip, 0.22), (.littleMCP, .littlePIP, .littleDIP, .littleTip, 0.42)
        ]
        for ((knuckle, middle, end, tip, x), isOut) in zip(fingers, extended) {
            let ys: [Double] = isOut ? [1.0, 1.4, 1.65, 1.85] : [1.0, 1.3, 1.1, 0.9]
            for (joint, y) in zip([knuckle, middle, end, tip], ys) { joints[joint] = HandPoint(x: x, y: y) }
        }
        let thumb: [HandPoint] = thumbOut
            ? [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.6, y: 0.45), HandPoint(x: -0.85, y: 0.55), HandPoint(x: -1.1, y: 0.65)]
            : [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.2, y: 0.5), HandPoint(x: -0.05, y: 0.6), HandPoint(x: 0.05, y: 0.7)]
        for (joint, point) in zip([HandJoint.thumbCMC, .thumbMP, .thumbIP, .thumbTip], thumb) { joints[joint] = point }
        return HandPose(joints: joints)
    }

    @Test func oneToFourFingersAreCounted() {
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, false, false, false])) == 1)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, true, false, false])) == 2)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, true, true, false])) == 3)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, true, true, true])) == 4)
        // An open hand (thumb out too), a fist, and shapes that aren't a count.
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, true, true, true], thumbOut: true)) == nil)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [false, false, false, false])) == nil)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [true, false, false, true])) == nil)
        #expect(SignFingerCountReader.fingerCount(of: Self.hand(extended: [false, true, false, false])) == nil)
    }

    @Test func aCountHeldStillAfterTheQuestionPicksThatOption() {
        // Held 1.5 s (SignFingerCountReader.defaultHoldSeconds) and a little more.
        var reader = SignFingerCountReader()
        var picks: [Int] = []
        for frameNumber in 0..<70 {
            let count: Int? = frameNumber < 20 ? nil : 2
            if let pick = reader.observe(count: count, at: Double(frameNumber) / 30) { picks.append(pick) }
        }
        #expect(picks == [2])
    }

    @Test func aCountAlreadyHeldOrMovingOrTooHighNeverPicks() {
        // Held from the moment the question appeared.
        var heldReader = SignFingerCountReader()
        for frameNumber in 0..<60 { #expect(heldReader.observe(count: 3, at: Double(frameNumber) / 30) == nil) }
        // Moving half a palm every 0.3 s.
        var movingReader = SignFingerCountReader()
        for frameNumber in 0..<20 { #expect(movingReader.observe(count: nil, at: Double(frameNumber) / 30) == nil) }
        for frameNumber in 20..<80 {
            let time = Double(frameNumber) / 30
            let wrist = HandPoint(x: 300 + (time / 0.3).rounded(.down) * 30, y: 200)
            #expect(movingReader.observe(count: 1, wrist: wrist, palmLength: 60, at: time) == nil)
        }
        // 4 fingers when the row shows 3 options.
        var shortRowReader = SignFingerCountReader()
        for frameNumber in 0..<60 {
            #expect(shortRowReader.observe(count: frameNumber < 20 ? nil : 4, at: Double(frameNumber) / 30, mostOptions: 3) == nil)
        }
    }
}
