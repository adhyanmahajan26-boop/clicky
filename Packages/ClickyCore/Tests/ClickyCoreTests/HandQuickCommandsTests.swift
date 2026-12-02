import Foundation
import Testing
@testable import ClickyCore

/// Hand quick commands: shapes from made-up hands (a palm one unit long, y up, turned to point any way), every gesture
/// held on a made-up clock, the rules that keep signing from firing them, the book of which gesture does what, what each
/// command does in context, and how its step waits on Vello's tiers.
struct HandQuickCommandsTests {
    // MARK: Made-up hands

    private enum Thumb { case tucked, out }

    /// A hand pointing up (fingers toward +y) with `extendedFingers` straight out and the rest folded, then turned by
    /// `degrees` (counter-clockwise) and moved to `at`. Turned 90° the fingers point to picture-left, the signer's right.
    private static func hand(extendedFingers: Set<String>, thumb: Thumb, degrees: Double = 0, at offset: HandPoint = HandPoint(x: 0, y: 0),
                             scale: Double = 1) -> HandPose {
        let knuckles: [String: HandPoint] = [
            "index": HandPoint(x: -0.25, y: 0.95), "middle": HandPoint(x: 0, y: 1),
            "ring": HandPoint(x: 0.22, y: 0.95), "little": HandPoint(x: 0.42, y: 0.88)
        ]
        var joints: [HandJoint: HandPoint] = [.wrist: HandPoint(x: 0, y: 0)]
        let fingerJoints: [String: [HandJoint]] = [
            "index": [.indexMCP, .indexPIP, .indexDIP, .indexTip], "middle": [.middleMCP, .middlePIP, .middleDIP, .middleTip],
            "ring": [.ringMCP, .ringPIP, .ringDIP, .ringTip], "little": [.littleMCP, .littlePIP, .littleDIP, .littleTip]
        ]
        for (fingerName, jointNames) in fingerJoints {
            let knuckle = knuckles[fingerName]!
            let offsets: [Double] = extendedFingers.contains(fingerName) ? [0, 0.45, 0.75, 1.0] : [0, 0.35, 0.05, -0.15]
            for (jointName, step) in zip(jointNames, offsets) { joints[jointName] = HandPoint(x: knuckle.x, y: knuckle.y + step) }
        }
        let thumbChain: [HandPoint]
        switch thumb {
        // Straight, pointing the same way as the fingers would (up before turning), well away from the index knuckle.
        case .out: thumbChain = [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.62, y: 0.5), HandPoint(x: -0.66, y: 0.9), HandPoint(x: -0.7, y: 1.3)]
        case .tucked: thumbChain = [HandPoint(x: -0.3, y: 0.3), HandPoint(x: -0.4, y: 0.6), HandPoint(x: -0.25, y: 0.85), HandPoint(x: 0, y: 0.9)]
        }
        for (jointName, point) in zip([HandJoint.thumbCMC, .thumbMP, .thumbIP, .thumbTip], thumbChain) { joints[jointName] = point }
        let radians = degrees * .pi / 180
        var turned: [HandJoint: HandPoint] = [:]
        for (joint, point) in joints {
            let x = point.x * cos(radians) - point.y * sin(radians)
            let y = point.x * sin(radians) + point.y * cos(radians)
            turned[joint] = HandPoint(x: x * scale + offset.x, y: y * scale + offset.y)
        }
        return HandPose(joints: turned)
    }

    private static let allFour: Set<String> = ["index", "middle", "ring", "little"]
    private static let openHand = hand(extendedFingers: allFour, thumb: .tucked)
    private static let fist = hand(extendedFingers: [], thumb: .tucked)
    private static let thumbUp = hand(extendedFingers: [], thumb: .out)
    private static let pointUp = hand(extendedFingers: ["index"], thumb: .tucked)

    /// The thumb of `thumbUp` sits on the far side of the index; turned, it points the way the fingers were turned.
    private static func pose(for gesture: HandQuickGesture) -> HandPose? {
        switch gesture {
        case .openHandUp: return openHand
        case .openHandDown: return hand(extendedFingers: allFour, thumb: .tucked, degrees: 180)
        case .openHandSideways: return hand(extendedFingers: allFour, thumb: .tucked, degrees: 90)
        case .fist: return fist
        case .thumbUp: return thumbUp
        case .thumbDown: return hand(extendedFingers: [], thumb: .out, degrees: 180)
        case .thumbToYourRight: return hand(extendedFingers: [], thumb: .out, degrees: 90)
        case .thumbToYourLeft: return hand(extendedFingers: [], thumb: .out, degrees: -90)
        case .indexUp: return pointUp
        case .indexDown: return hand(extendedFingers: ["index"], thumb: .tucked, degrees: 180)
        case .indexToYourRight: return hand(extendedFingers: ["index"], thumb: .tucked, degrees: 90)
        case .indexToYourLeft: return hand(extendedFingers: ["index"], thumb: .tucked, degrees: -90)
        case .peace: return hand(extendedFingers: ["index", "middle"], thumb: .tucked)
        case .loveYou: return hand(extendedFingers: ["index", "little"], thumb: .out)
        case .callMe: return hand(extendedFingers: ["little"], thumb: .out)
        case .okay:
            var pose = hand(extendedFingers: allFour, thumb: .out)
            pose.joints[.indexPIP] = HandPoint(x: -0.4, y: 1.3)
            pose.joints[.indexDIP] = HandPoint(x: -0.55, y: 1.25)
            pose.joints[.indexTip] = HandPoint(x: -0.6, y: 1.1)
            pose.joints[.thumbMP] = HandPoint(x: -0.5, y: 0.55)
            pose.joints[.thumbIP] = HandPoint(x: -0.6, y: 0.8)
            pose.joints[.thumbTip] = HandPoint(x: -0.62, y: 1.05)
            return pose
        case .squeeze, .squeezeTwice: return nil
        }
    }

    /// Feeds `pose` (nil = no hand) at 30 frames a second from `start` for `seconds`; returns every fire.
    @discardableResult
    private static func feed(_ detector: inout HandQuickCommandDetector, _ hands: [HandPose], from start: Double, seconds: Double,
                             drift: (Double) -> HandPoint = { _ in HandPoint(x: 0, y: 0) }) -> [HandQuickCommandDetection] {
        var fires: [HandQuickCommandDetection] = []
        let frameCount = Int((seconds * 30).rounded())
        for frameIndex in 0..<frameCount {
            let time = start + Double(frameIndex) / 30
            let shift = drift(time - start)
            let movedHands = hands.map { hand in
                HandPose(joints: hand.joints.mapValues { HandPoint(x: $0.x + shift.x, y: $0.y + shift.y) })
            }
            if let fire = detector.observe(hands: movedHands, at: time) { fires.append(fire) }
        }
        return fires
    }

    // MARK: Shapes

    @Test func readsEveryHeldShape() {
        for gesture in HandQuickGesture.allCases {
            guard let pose = Self.pose(for: gesture) else { continue }
            #expect(HandQuickShapeReader.read(pose) == gesture.heldShape, "\(gesture)")
        }
    }

    @Test func readsTheSameShapeAtAnySizeOrPlace() {
        let farAndSmall = Self.hand(extendedFingers: [], thumb: .out, at: HandPoint(x: 400, y: 300), scale: 40)
        #expect(HandQuickShapeReader.read(farAndSmall) == .thumbUp)
    }

    @Test func leavesDiagonalsAndHalfShapesUnread() {
        // 45° is between up and sideways: neither.
        #expect(HandQuickShapeReader.read(Self.hand(extendedFingers: Self.allFour, thumb: .tucked, degrees: 45)) == nil)
        #expect(HandQuickShapeReader.read(Self.hand(extendedFingers: [], thumb: .out, degrees: 40)) == nil)
        // The index with the thumb out is the letter L, not a point.
        #expect(HandQuickShapeReader.read(Self.hand(extendedFingers: ["index"], thumb: .out)) == nil)
        // Index and ring: no shape.
        #expect(HandQuickShapeReader.read(Self.hand(extendedFingers: ["index", "ring"], thumb: .tucked)) == nil)
    }

    // MARK: Every gesture fires

    @Test func everyCommandFiresFromItsDefaultHeldGesture() {
        let settings = HandQuickCommandSettings()
        for command in HandQuickCommand.allCases {
            guard let pose = Self.pose(for: command.defaultGesture) else { continue }
            var detector = HandQuickCommandDetector()
            let hold = detector.holdSeconds(for: command, gesture: command.defaultGesture)
            // Not before its hold…
            #expect(Self.feed(&detector, [pose], from: 0, seconds: hold - 0.1).isEmpty, "\(command) fired early")
            // …and once just after.
            let fires = Self.feed(&detector, [pose], from: hold - 0.1, seconds: 0.25)
            #expect(fires.map(\.command) == [command], "\(command)")
            #expect(fires.first?.gestureStartTime == 0)
            _ = settings
        }
    }

    @Test func everySpareGestureWorksWhenAssigned() {
        for gesture in HandQuickGesture.allCases where gesture.heldShape != nil {
            var book = HandQuickCommandBook.defaults
            book.setGesture(gesture, for: .typeToVello)
            var detector = HandQuickCommandDetector(book: book)
            let fires = Self.feed(&detector, [Self.pose(for: gesture)!], from: 0, seconds: 2)
            #expect(fires.first?.command == .typeToVello, "\(gesture)")
        }
    }

    @Test func holdsAreLongerForWhatActsAndLongestForSending() {
        let detector = HandQuickCommandDetector()
        let back = detector.holdSeconds(for: .back, gesture: .thumbToYourLeft)
        let close = detector.holdSeconds(for: .close, gesture: .openHandDown)
        let send = detector.holdSeconds(for: .yesOrSend, gesture: .thumbUp)
        #expect(back < close && close < send)
        // While the squeeze is in use, the open hand waits until no squeeze can be coming.
        #expect(detector.holdSeconds(for: .listenOrDone, gesture: .openHandUp) >= 1.6)
        var withoutSqueezes = HandQuickCommandBook.defaults
        withoutSqueezes.turnOff(.click)
        withoutSqueezes.turnOff(.doubleClick)
        #expect(HandQuickCommandDetector(book: withoutSqueezes).holdSeconds(for: .listenOrDone, gesture: .openHandUp) == 1.0)
    }

    @Test func squeezeClicks() {
        var detector = HandQuickCommandDetector()
        #expect(Self.feed(&detector, [Self.openHand], from: 0, seconds: 0.8).isEmpty)
        let fires = Self.feed(&detector, [Self.fist], from: 0.8, seconds: 1.0)
        #expect(fires.map(\.command) == [.click])
        #expect(fires.first?.gesture == .squeeze)
        #expect(fires.first?.gestureStartTime == 0)
        // The fist kept after the click doesn't also stop.
        #expect(Self.feed(&detector, [Self.fist], from: 1.8, seconds: 2).isEmpty)
    }

    @Test func squeezeTwiceDoubleClicks() {
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.openHand], from: 0, seconds: 0.8)
        fires += Self.feed(&detector, [Self.fist], from: 0.8, seconds: 0.3)
        fires += Self.feed(&detector, [Self.openHand], from: 1.1, seconds: 0.3)
        fires += Self.feed(&detector, [Self.fist], from: 1.4, seconds: 1.0)
        #expect(fires.map(\.command) == [.doubleClick])
    }

    @Test func aSqueezeNeedsTheOpenHandHeldStillFirst() {
        var detector = HandQuickCommandDetector()
        // Open hand only a moment (a hand passing through), then a fist: no click (the fist alone stops, later).
        var fires = Self.feed(&detector, [Self.openHand], from: 0, seconds: 0.3)
        fires += Self.feed(&detector, [Self.fist], from: 0.3, seconds: 0.9)
        #expect(!fires.contains { $0.command == .click || $0.command == .doubleClick })
    }

    @Test func aSqueezeMustCloseWhereTheHandWas() {
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.openHand], from: 0, seconds: 0.8)
        let movedFist = HandPose(joints: Self.fist.joints.mapValues { HandPoint(x: $0.x + 3, y: $0.y) })
        fires += Self.feed(&detector, [movedFist], from: 0.8, seconds: 1.0)
        #expect(!fires.contains { $0.command == .click })
    }

    @Test func scrollingRepeatsWhileHeldAndOthersFireOnce() {
        var detector = HandQuickCommandDetector()
        let scrolls = Self.feed(&detector, [Self.pointUp], from: 0, seconds: 3)
        #expect(scrolls.count >= 3)
        #expect(scrolls.allSatisfy { $0.command == .scrollUp })
        #expect(scrolls.first?.isRepeat == false && scrolls.dropFirst().allSatisfy(\.isRepeat))

        var otherDetector = HandQuickCommandDetector()
        #expect(Self.feed(&otherDetector, [Self.thumbUp], from: 0, seconds: 5).count == 1)
    }

    @Test func aBriefGapInTheReadingKeepsTheHold() {
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 0.8)
        fires += Self.feed(&detector, [], from: 0.8, seconds: 0.1)
        fires += Self.feed(&detector, [Self.thumbUp], from: 0.9, seconds: 1.0)
        #expect(fires.map(\.command) == [.yesOrSend])
        #expect(fires.first?.gestureStartTime == 0)
        // Sign to text drops what the reader made of the gesture, from a moment before it (the hand coming up).
        #expect(fires.first?.signsMadeFrom == -HandQuickCommandDetection.secondsBeforeTheGestureItsSignsStart)
    }

    @Test func theSameCommandNeedsTheHandToLetGoFirst() {
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 2)
        fires += Self.feed(&detector, [], from: 2, seconds: 0.5)
        fires += Self.feed(&detector, [Self.thumbUp], from: 2.5, seconds: 2)
        #expect(fires.map(\.command) == [.yesOrSend, .yesOrSend])
    }

    @Test func framesThatStopComingEndAHold() {
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 1.0)
        // A second with no frames at all (the camera paused), then the same thumb: the hold starts over.
        fires += Self.feed(&detector, [Self.thumbUp], from: 2.0, seconds: 1.0)
        #expect(fires.isEmpty)
        fires += Self.feed(&detector, [Self.thumbUp], from: 3.0, seconds: 0.6)
        #expect(fires.map(\.command) == [.yesOrSend])
    }

    @Test func aThumbHeldToAnswerElsewhereNeverAlsoSends() {
        var detector = HandQuickCommandDetector()
        Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 0.5)
        // The frames went to Sign to text's question, which took the thumb as its yes.
        detector.waitForRelease()
        #expect(Self.feed(&detector, [Self.thumbUp], from: 2.0, seconds: 3).isEmpty)
        // Let go, and the next thumb up counts.
        Self.feed(&detector, [], from: 5.0, seconds: 0.5)
        #expect(Self.feed(&detector, [Self.thumbUp], from: 5.5, seconds: 2).map(\.command) == [.yesOrSend])
        // Changing shape is a let-go too.
        detector.waitForRelease()
        var fires = Self.feed(&detector, [Self.thumbUp], from: 8.0, seconds: 0.5)
        fires += Self.feed(&detector, [Self.fist], from: 8.5, seconds: 1.5)
        #expect(fires.map(\.command) == [.stop])
    }

    @Test func nothingFiresInTheCooldown() {
        var settings = HandQuickCommandSettings()
        settings.cooldownSeconds = 5
        var detector = HandQuickCommandDetector(settings: settings)
        var fires = Self.feed(&detector, [Self.hand(extendedFingers: [], thumb: .out, degrees: -90)], from: 0, seconds: 1.1)
        fires += Self.feed(&detector, [Self.pose(for: .thumbToYourRight)!], from: 1.1, seconds: 2)
        #expect(fires.map(\.command) == [.back])
    }

    @Test func aTurnedOffCommandNeverFires() {
        var book = HandQuickCommandBook.defaults
        book.turnOff(.yesOrSend)
        var detector = HandQuickCommandDetector(book: book)
        #expect(Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 3).isEmpty)
    }

    // MARK: No trigger while signing

    @Test func aShapeMadeOnTheMoveNeverFires() {
        // Signing: the right shape, but the hand travels (a palm length a second).
        for command in HandQuickCommand.allCases {
            guard let pose = Self.pose(for: command.defaultGesture) else { continue }
            var detector = HandQuickCommandDetector()
            let fires = Self.feed(&detector, [pose], from: 0, seconds: 3) { elapsed in HandPoint(x: elapsed, y: 0.3 * sin(elapsed * 6)) }
            #expect(fires.isEmpty, "\(command) fired on a moving hand")
        }
    }

    @Test func aSmallTremorStillCounts() {
        // A shaky hand (a tenth of a palm) is still held.
        var detector = HandQuickCommandDetector()
        let fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 2) { elapsed in HandPoint(x: 0.1 * sin(elapsed * 40), y: 0.1 * cos(elapsed * 33)) }
        #expect(fires.map(\.command) == [.yesOrSend])
    }

    @Test func fingerSpelledLettersHeldBrieflyNeverFire() {
        // Finger-spelling: fist (A/S), open hand (B), point (D), thumb out … each held a third of a second, in place.
        let letters: [HandPose] = [Self.fist, Self.openHand, Self.pointUp, Self.thumbUp, Self.pose(for: .peace)!, Self.fist,
                                   Self.pose(for: .callMe)!, Self.pose(for: .indexToYourRight)!, Self.pose(for: .thumbDown)!, Self.openHand]
        var detector = HandQuickCommandDetector()
        var fires: [HandQuickCommandDetection] = []
        for _ in 0..<4 {
            for (letterIndex, letter) in letters.enumerated() {
                fires += Self.feed(&detector, [letter], from: detector.lastTimeForTests + 1.0 / 30, seconds: 0.33)
                _ = letterIndex
            }
        }
        #expect(fires.isEmpty)
    }

    @Test func twoHandsInThePictureNeverFire() {
        let otherHand = HandPose(joints: Self.openHand.joints.mapValues { HandPoint(x: $0.x + 5, y: $0.y) })
        for command in HandQuickCommand.allCases {
            guard let pose = Self.pose(for: command.defaultGesture) else { continue }
            var detector = HandQuickCommandDetector()
            #expect(Self.feed(&detector, [pose, otherHand], from: 0, seconds: 3).isEmpty, "\(command)")
        }
        // A second hand coming in mid-hold ends the hold.
        var detector = HandQuickCommandDetector()
        var fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 1.0)
        fires += Self.feed(&detector, [Self.thumbUp, otherHand], from: 1.0, seconds: 0.2)
        fires += Self.feed(&detector, [Self.thumbUp], from: 1.2, seconds: 0.5)
        #expect(fires.isEmpty)
    }

    @Test func aShapeThatMovesAndStopsStartsItsHoldWhereItStopped() {
        var detector = HandQuickCommandDetector()
        // Moving for a second, then still: fires a full hold after it stopped, not before.
        var fires = Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 1.0) { elapsed in HandPoint(x: 2 * elapsed, y: 0) }
        let stillFrom = HandPose(joints: Self.thumbUp.joints.mapValues { HandPoint(x: $0.x + 2, y: $0.y) })
        fires += Self.feed(&detector, [stillFrom], from: 1.0, seconds: 1.4)
        #expect(fires.isEmpty)
        fires += Self.feed(&detector, [stillFrom], from: 2.4, seconds: 0.3)
        #expect(fires.map(\.command) == [.yesOrSend])
    }

    @Test func progressRisesTowardTheHeldCommand() {
        var detector = HandQuickCommandDetector()
        Self.feed(&detector, [Self.thumbUp], from: 0, seconds: 0.75)
        let progress = detector.progress(at: 0.75)
        #expect(progress?.command == .yesOrSend)
        #expect((progress?.fraction ?? 0) > 0.4 && (progress?.fraction ?? 1) < 0.6)
    }

    // MARK: Sign to text's frames

    @Test func handsFromSignToTextFramesMatchTheCamerasHands() {
        var frame = SignLandmarkFrame()
        var joints: [HandJoint: SignLandmarkPoint] = [:]
        // The thumb-up hand drawn in picture coordinates (x right, y down, 0–1): flip y and shrink.
        for (joint, point) in Self.thumbUp.joints {
            joints[joint] = SignLandmarkPoint(x: Float(0.5 + point.x * 0.1), y: Float(0.5 - point.y * 0.1), confidence: 0.9)
        }
        frame.setHand(side: .right, jointsByName: joints)
        let hands = HandQuickCommandHands.hands(in: frame, pictureWidth: 640, pictureHeight: 640)
        #expect(hands.count == 1)
        #expect(hands.first.flatMap(HandQuickShapeReader.read) == .thumbUp)
        // Half a hand doesn't count.
        var halfFrame = SignLandmarkFrame()
        halfFrame.setHand(side: .left, jointsByName: joints.filter { [.wrist, .thumbTip, .indexTip].contains($0.key) })
        #expect(HandQuickCommandHands.hands(in: halfFrame, pictureWidth: 640, pictureHeight: 480).isEmpty)
    }

    // MARK: Which gesture does what

    @Test func defaultGesturesAreAllDifferent() {
        let gestures = HandQuickCommand.allCases.map(\.defaultGesture)
        #expect(Set(gestures).count == gestures.count)
        #expect(HandQuickCommand.allCases.count == 12)
    }

    @Test func movingAGestureSwapsItWithTheCommandThatHadIt() {
        var book = HandQuickCommandBook.defaults
        book.setGesture(.thumbUp, for: .stop)
        #expect(book.gesture(for: .stop) == .thumbUp)
        #expect(book.gesture(for: .yesOrSend) == .fist)
        #expect(Set(book.gestureByCommand.values).count == book.gestureByCommand.count)
    }

    @Test func savesOnlyWhatDiffersAndReadsItBack() {
        #expect(HandQuickCommandBook.defaults.encode() == "{}")
        var book = HandQuickCommandBook.defaults
        book.turnOff(.close)
        book.setGesture(.peace, for: .typeToVello)
        let json = book.encode()
        #expect(json == #"{"close":"off","typeToVello":"peace"}"#)
        #expect(HandQuickCommandBook.decode(json) == book)
        #expect(HandQuickCommandBook.decode(nil) == .defaults)
        #expect(HandQuickCommandBook.decode("not json") == .defaults)
        // A saved file naming one gesture twice can't make two commands share it.
        let clash = HandQuickCommandBook.decode(#"{"close":"fist","back":"fist"}"#)
        #expect(Set(clash.gestureByCommand.values).count == clash.gestureByCommand.count)
    }

    @Test func handShortcutsKeepOnlyTheSignsQuickCommandsDontUse() {
        var book = HandQuickCommandBook.defaults
        #expect(!book.leavesToHandShortcuts(.thumbsUp))
        #expect(!book.leavesToHandShortcuts(.openPalm))
        #expect(book.leavesToHandShortcuts(.peace))
        book.setGesture(.peace, for: .typeToVello)
        #expect(!book.leavesToHandShortcuts(.peace))
        #expect(book.leavesToHandShortcuts(.callMe))
    }

    // MARK: What a command does

    @Test func yesAndNoAnswerAQuestionFirst() {
        let asking = HandQuickCommandSituation(mode: .signs, questionIsWaiting: true, signedLineHasWords: true)
        #expect(HandQuickCommandActions.effect(for: .yesOrSend, in: asking) == .answerQuestion(yes: true))
        #expect(HandQuickCommandActions.effect(for: .noOrUndo, in: asking) == .answerQuestion(yes: false))
        let signing = HandQuickCommandSituation(mode: .signs, signedLineHasWords: true)
        #expect(HandQuickCommandActions.effect(for: .yesOrSend, in: signing) == .sendSignedLine)
        #expect(HandQuickCommandActions.effect(for: .noOrUndo, in: signing) == .undoLastSignedWord)
        let shortcuts = HandQuickCommandSituation(mode: .control)
        #expect(HandQuickCommandActions.effect(for: .noOrUndo, in: shortcuts) == .pressKeys(HandQuickCommandActions.undoKeys))
        #expect(HandQuickCommandActions.effect(for: .listenOrDone, in: shortcuts) == .startListening)
        #expect(HandQuickCommandActions.effect(for: .listenOrDone, in: HandQuickCommandSituation(mode: .control, handsFreeSessionIsOn: true)) == .endListening)
    }

    @Test func screenCommandsAreJudgedByTheTiers() {
        let situation = HandQuickCommandSituation(mode: .control)
        let context = ActionTurnContext(ownerTranscript: "", leavesSafariAlone: false)
        let plainApp = ActionTargetFacts(bundleIdentifier: "com.example.notes", applicationName: "Notes")
        func tier(_ command: HandQuickCommand, target: ActionTargetFacts?) -> ActionTier? {
            let effect = HandQuickCommandActions.effect(for: command, in: situation)
            guard let step = HandQuickCommandActions.tierStep(for: effect) else { return nil }
            return ActionTierClassifier.classify(step, target: target, context: context).tier
        }
        #expect(tier(.scrollUp, target: plainApp) == .free)
        #expect(tier(.back, target: plainApp) == .free)
        #expect(tier(.switchApp, target: nil) == .free)
        #expect(tier(.close, target: plainApp) == .countdown)
        #expect(tier(.noOrUndo, target: plainApp) == .countdown)
        #expect(tier(.click, target: plainApp) == .countdown)
        var sendButton = plainApp
        sendButton.role = "AXButton"
        sendButton.label = "Send"
        #expect(tier(.click, target: sendButton) == .confirm)
        #expect(tier(.doubleClick, target: sendButton) == .confirm)
        var passwordField = plainApp
        passwordField.subrole = "AXSecureTextField"
        #expect(tier(.click, target: passwordField) == .refused)
        // Clicking with nothing known under the pointer is refused, never guessed.
        #expect(tier(.click, target: nil) == .refused)
        // Vello's own things have no step.
        for command in [HandQuickCommand.typeToVello, .stop, .listenOrDone, .yesOrSend] {
            #expect(tier(command, target: plainApp) == nil)
        }
    }

    // MARK: Waiting on a tier

    @Test func countdownRunsAtItsEndUnlessAnythingCancelsIt() {
        let decision = ActionTierDecision(.countdown, "a button")
        guard case .wait(let pending) = HandQuickTierGate.plan(command: .click, effect: .click(count: 1), decision: decision, at: 10,
                                                                countdownSeconds: 1.5) else {
            Issue.record("expected a countdown")
            return
        }
        #expect(pending.kind == .countdown)
        #expect(HandQuickTierGate.tick(pending, at: 11) == .waiting)
        #expect(HandQuickTierGate.tick(pending, at: 11.6) == .run)
        // Any gesture during the countdown cancels it, even yes.
        if case .cancelled = HandQuickTierGate.answer(pending, with: .yesOrSend) {} else { Issue.record("yes should cancel a countdown") }
        if case .cancelled = HandQuickTierGate.answer(pending, with: .stop) {} else { Issue.record("stop should cancel") }
    }

    @Test func confirmWaitsForAThumbUpAndNothingElse() {
        let decision = ActionTierDecision(.confirm, "“Send” sends")
        guard case .wait(let pending) = HandQuickTierGate.plan(command: .click, effect: .click(count: 1), decision: decision, at: 0,
                                                                countdownSeconds: 1.5) else {
            Issue.record("expected a question")
            return
        }
        #expect(pending.kind == .waitingForYes)
        // Time alone never makes it run.
        if case .cancelled = HandQuickTierGate.tick(pending, at: HandQuickTierGate.yesWindowSeconds + 1) {} else { Issue.record("should expire") }
        #expect(HandQuickTierGate.tick(pending, at: 5) == .waiting)
        #expect(HandQuickTierGate.answer(pending, with: .yesOrSend) == .run)
        for command in HandQuickCommand.allCases where command != .yesOrSend {
            if case .cancelled = HandQuickTierGate.answer(pending, with: command) {} else { Issue.record("\(command) should be a no") }
        }
    }

    @Test func freeRunsAndRefusedSaysWhy() {
        #expect(HandQuickTierGate.plan(command: .scrollUp, effect: .scroll(.up), decision: ActionTierDecision(.free, "scrolling"), at: 0,
                                       countdownSeconds: 1.5) == .runNow)
        #expect(HandQuickTierGate.plan(command: .stop, effect: .stopEverything, decision: nil, at: 0, countdownSeconds: 1.5) == .runNow)
        let refused = HandQuickTierGate.plan(command: .click, effect: .click(count: 1), decision: ActionTierDecision(.refused, "that's a password field"),
                                             at: 0, countdownSeconds: 1.5)
        #expect(refused == .refuse(line: "Click: not done, that's a password field."))
    }
}

extension HandQuickCommandDetector {
    /// The last frame time seen, for tests that chain feeds.
    var lastTimeForTests: Double { currentRun?.lastSeenTime ?? earlierRuns.last?.lastSeenTime ?? -1.0 / 30 }
    @Test func aFistIsStopOnlyWhileThereIsSomethingToStop() {
        // Nothing running: a fist is part of the signing (it is several finger-spelled letters).
        #expect(!HandQuickCommandActions.isLive(.stop, in: HandQuickCommandSituation(mode: .signs)))
        #expect(!HandQuickCommandActions.isLive(.stop, in: HandQuickCommandSituation(mode: .control, signedLineHasWords: true, handsFreeSessionIsOn: true)))
        // Vello speaking, thinking or doing steps, or a question waiting: a fist stops it.
        #expect(HandQuickCommandActions.isLive(.stop, in: HandQuickCommandSituation(mode: .signs, velloIsBusy: true)))
        #expect(HandQuickCommandActions.isLive(.stop, in: HandQuickCommandSituation(mode: .control, questionIsWaiting: true)))
        // Every other gesture is always live.
        for command in HandQuickCommand.allCases where command != .stop {
            #expect(HandQuickCommandActions.isLive(command, in: HandQuickCommandSituation(mode: .signs)))
        }
    }

}
