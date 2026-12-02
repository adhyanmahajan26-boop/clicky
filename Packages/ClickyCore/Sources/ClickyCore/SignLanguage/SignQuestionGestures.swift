//
//  SignQuestionGestures.swift
//  ClickyCore
//
//  Answering a question on the hand sign panel without touching the Mac, beside thumbs, Return / Escape and a click:
//  - a nod is yes and a head shake is no (`SignHeadGestureReader`), read from points the camera path already has in
//    every frame: the body pose's nose, eyes and shoulders (no face model, nothing extra run per frame);
//  - 1 to 4 fingers held up pick option 1 to 4 of the pick row (`SignFingerCountReader`);
//  - what a nod may answer (`SignQuestionAnswerRules`): never a step in the confirm tier (send, post, buy, pay,
//    book, delete, discard, merge, deploy, uninstall, sign out). Those keep a deliberate thumbs up, a click or a key.
//
//  Every reader answers only to a movement or shape that began after the question appeared: nothing counts in the
//  first half second, the head (or hand) has to be still first, and a question takes one answer. Pure Foundation.
//

import Foundation

// MARK: - What a nod may answer

/// The kind of question showing, for what may answer it.
public enum SignQuestionKind: Equatable, Sendable {
    /// "Is this what you signed?": a reading of the signed line, or the pick row.
    case whatWasSigned
    /// Vello's own guess at what to do ("Open Safari?") before any step runs.
    case velloGuess
    /// An action step waiting for a yes, in its tier (ActionTierClassifier).
    case actionStep(ActionTier)
}

public enum SignQuestionAnswerRules {
    /// A nod may say yes to what was signed, to Vello's guess, and to free and countdown-tier steps. Never to a step in
    /// the confirm tier (it can't be taken back and reaches money or other people) or a refused one.
    public static func nodMayApprove(_ kind: SignQuestionKind) -> Bool {
        switch kind {
        case .whatWasSigned, .velloGuess: return true
        case .actionStep(let tier): return tier == .free || tier == .countdown
        }
    }

    /// A shake may say no to anything.
    public static func shakeMayRefuse(_ kind: SignQuestionKind) -> Bool { true }

    /// The hint beside the question on the panel.
    public static func hint(for kind: SignQuestionKind) -> String {
        nodMayApprove(kind) ? "Nod for yes, shake for no" : "Thumbs up to send. Shake for no"
    }
}

// MARK: - The head

public enum SignHeadGesture: String, Equatable, Sendable {
    case nod
    case shake
}

/// Where the head is in one frame, against the shoulders, in head sizes (the distance between the eyes), so the same
/// nod reads the same near or far from the camera. Nil when the nose, both eyes or both shoulders aren't seen.
public struct SignHeadPlace: Equatable, Sendable {
    /// The nose below the shoulders' middle (y down).
    public var down: Double
    /// The nose right of the shoulders' middle.
    public var across: Double
    /// The shoulders' middle in picture pixels, and the eye distance in pixels (to tell a nod from the whole body
    /// shifting in the chair).
    public var shouldersX: Double
    public var shouldersY: Double
    public var eyeDistance: Double
    /// Each seen wrist against the shoulders' middle, in head sizes (to tell an answer from a person still signing).
    public var wristsBySide: [SignSide: HandPoint]

    public init(down: Double, across: Double, shouldersX: Double = 0, shouldersY: Double = 0, eyeDistance: Double = 20,
                wristsBySide: [SignSide: HandPoint] = [:]) {
        self.down = down
        self.across = across
        self.shouldersX = shouldersX
        self.shouldersY = shouldersY
        self.eyeDistance = eyeDistance
        self.wristsBySide = wristsBySide
    }

    public init?(frame: SignLandmarkFrame, pictureWidth: Double, pictureHeight: Double) {
        let width = pictureWidth > 0 ? pictureWidth : 640
        let height = pictureHeight > 0 ? pictureHeight : 480
        let nose = frame[SignBodyPoint.nose.pointIndex], leftEye = frame[SignBodyPoint.leftEye.pointIndex]
        let rightEye = frame[SignBodyPoint.rightEye.pointIndex]
        let leftShoulder = frame[SignBodyPoint.leftShoulder.pointIndex], rightShoulder = frame[SignBodyPoint.rightShoulder.pointIndex]
        guard nose.isSeen, leftEye.isSeen, rightEye.isSeen, leftShoulder.isSeen, rightShoulder.isSeen else { return nil }
        func pixels(_ point: SignLandmarkPoint) -> (x: Double, y: Double) { (Double(point.x) * width, Double(point.y) * height) }
        let nosePoint = pixels(nose), leftEyePoint = pixels(leftEye), rightEyePoint = pixels(rightEye)
        let leftShoulderPoint = pixels(leftShoulder), rightShoulderPoint = pixels(rightShoulder)
        let eyeDistance = ((leftEyePoint.x - rightEyePoint.x) * (leftEyePoint.x - rightEyePoint.x)
                           + (leftEyePoint.y - rightEyePoint.y) * (leftEyePoint.y - rightEyePoint.y)).squareRoot()
        guard eyeDistance > 1 else { return nil }
        let shouldersMiddle = ((leftShoulderPoint.x + rightShoulderPoint.x) / 2, (leftShoulderPoint.y + rightShoulderPoint.y) / 2)
        down = (nosePoint.y - shouldersMiddle.1) / eyeDistance
        across = (nosePoint.x - shouldersMiddle.0) / eyeDistance
        shouldersX = shouldersMiddle.0
        shouldersY = shouldersMiddle.1
        self.eyeDistance = eyeDistance
        var wrists: [SignSide: HandPoint] = [:]
        for side in SignSide.allCases {
            let wrist = frame.handJoint(side: side, joint: .wrist)
            guard SignFeatures.handIsSeen(in: frame, side: side), wrist.isSeen else { continue }
            let wristPoint = pixels(wrist)
            wrists[side] = HandPoint(x: (wristPoint.x - shouldersMiddle.0) / eyeDistance, y: (wristPoint.y - shouldersMiddle.1) / eyeDistance)
        }
        wristsBySide = wrists
    }
}

public struct SignHeadGestureSettings: Equatable, Sendable {
    /// Nothing counts this soon after the question shows.
    public var ignoredSecondsAtTheStart = 0.5
    /// The head has to be this still (both directions, in head sizes) for `stillSeconds` before a nod or shake counts.
    public var stillRange = 0.12
    public var stillSeconds = 0.3
    /// The swings must all fall within this long.
    public var windowSeconds = 1.5
    /// One swing: the head moving at least this far (head sizes) one way between two turning points.
    public var leastSwing = 0.25
    /// A nod or shake needs this many swings (4: down, up, down, up — two nods). 3 let body-point jitter on phone
    /// video through about once every 20 minutes of PopSign signing; 4 with the hands quiet, about once in 30 minutes.
    public var leastSwings = 4
    /// Across the other way, the head moves at most this share of the gesture's own range.
    public var mostCrossShare = 0.5
    /// The shoulders move at most this share of the head's range (more is the whole body shifting).
    public var mostShoulderShare = 0.5
    /// Hands quiet: over the gesture, each seen wrist stays within this many head sizes (eye distances). A nod made
    /// while still signing moves the hands too; a person answering lets them rest. Measured on 419 minutes of other
    /// people's signing (question-answer-eval).
    public var mostWristMovement = 0.5

    public init() {}
}

/// Feed it every frame while a question shows; it answers once with a nod or a shake.
public struct SignHeadGestureReader: Sendable {
    public var settings: SignHeadGestureSettings
    private var firstFrameTime: Double?
    /// The time the head was last still for long enough: only movement after it counts.
    private var armedAt: Double?
    private var samples: [(time: Double, place: SignHeadPlace)] = []
    private var hasAnswered = false
    /// The gesture being seen right now (for the panel's small sign), nil when none.
    public private(set) var gestureBeingSeen: SignHeadGesture?

    public init(settings: SignHeadGestureSettings = SignHeadGestureSettings()) {
        self.settings = settings
    }

    public mutating func observe(frame: SignLandmarkFrame, at time: Double, pictureWidth: Double, pictureHeight: Double) -> SignHeadGesture? {
        observe(SignHeadPlace(frame: frame, pictureWidth: pictureWidth, pictureHeight: pictureHeight), at: time)
    }

    /// One frame's head place (nil when the head wasn't seen). Returns a nod or shake once, when it completes.
    public mutating func observe(_ place: SignHeadPlace?, at time: Double) -> SignHeadGesture? {
        if firstFrameTime == nil { firstFrameTime = time }
        guard !hasAnswered else { gestureBeingSeen = nil; return nil }
        guard time - (firstFrameTime ?? time) >= settings.ignoredSecondsAtTheStart else { return nil }
        guard let place else {
            // The head lost: start again (a nod needs every frame of it).
            samples.removeAll()
            armedAt = nil
            gestureBeingSeen = nil
            return nil
        }
        samples.append((time, place))
        samples.removeAll { $0.time < time - max(settings.windowSeconds, settings.stillSeconds) - 0.5 }

        // Still first: the head within `stillRange` over the last `stillSeconds` (with that long of frames seen).
        let recent = samples.filter { $0.time >= time - settings.stillSeconds }
        let recentDown = recent.map(\.place.down), recentAcross = recent.map(\.place.across)
        let isStillNow = (recentDown.max()! - recentDown.min()!) <= settings.stillRange
            && (recentAcross.max()! - recentAcross.min()!) <= settings.stillRange
        if isStillNow, let earliest = recent.first?.time, time - earliest >= settings.stillSeconds * 0.8 { armedAt = time }
        guard let armedAt else { return nil }

        let window = samples.filter { $0.time >= max(armedAt - settings.stillSeconds, time - settings.windowSeconds) }
        guard window.count >= 3 else { return nil }
        // A median of three frames first: a single frame of body-point jitter (a shoulder or eye seen a third of a head
        // off for one frame, common on phone video) must not count as a swing.
        let down = Self.medianOfThree(window.map(\.place.down)), across = Self.medianOfThree(window.map(\.place.across))
        let shoulderX = Self.medianOfThree(window.map(\.place.shouldersX)), shoulderY = Self.medianOfThree(window.map(\.place.shouldersY))
        let eyeDistances = window.map(\.place.eyeDistance).sorted()
        let headSize = max(eyeDistances[eyeDistances.count / 2], 1)
        let downRange = down.max()! - down.min()!, acrossRange = across.max()! - across.min()!
        let shoulderRange = max(shoulderX.max()! - shoulderX.min()!, shoulderY.max()! - shoulderY.min()!) / headSize
        let downSwings = Self.swings(down, least: settings.leastSwing)
        let acrossSwings = Self.swings(across, least: settings.leastSwing)

        var seen: SignHeadGesture?
        if downSwings >= 1, acrossRange <= settings.mostCrossShare * downRange { seen = .nod }
        if acrossSwings >= 1, downRange <= settings.mostCrossShare * acrossRange { seen = .shake }
        gestureBeingSeen = seen
        guard let seen else { return nil }
        let swingCount = seen == .nod ? downSwings : acrossSwings
        let gestureRange = seen == .nod ? downRange : acrossRange
        guard swingCount >= settings.leastSwings, shoulderRange <= settings.mostShoulderShare * gestureRange,
              Self.handsWereQuiet(window.map(\.place), mostMovement: settings.mostWristMovement) else { return nil }
        hasAnswered = true
        gestureBeingSeen = nil
        return seen
    }

    /// Each value replaced by the median of itself and its two neighbours (the ends kept as they are).
    static func medianOfThree(_ values: [Double]) -> [Double] {
        guard values.count >= 3 else { return values }
        var smoothed = values
        for index in 1..<(values.count - 1) {
            let three = [values[index - 1], values[index], values[index + 1]].sorted()
            smoothed[index] = three[1]
        }
        return smoothed
    }

    /// True when every wrist seen during the gesture stayed within `mostMovement` head sizes (both directions).
    static func handsWereQuiet(_ places: [SignHeadPlace], mostMovement: Double) -> Bool {
        for side in SignSide.allCases {
            let wrists = places.compactMap { $0.wristsBySide[side] }
            guard let first = wrists.first else { continue }
            var lowestX = first.x, highestX = first.x, lowestY = first.y, highestY = first.y
            for wrist in wrists {
                lowestX = min(lowestX, wrist.x); highestX = max(highestX, wrist.x)
                lowestY = min(lowestY, wrist.y); highestY = max(highestY, wrist.y)
            }
            if highestX - lowestX > mostMovement || highestY - lowestY > mostMovement { return false }
        }
        return true
    }

    /// How many swings of at least `least` the values make (moves between turning points, with hysteresis).
    static func swings(_ values: [Double], least: Double) -> Int {
        guard let first = values.first, least > 0 else { return 0 }
        var direction = 0
        var highest = first, lowest = first
        var extreme = first
        var count = 0
        for value in values.dropFirst() {
            switch direction {
            case 0:
                highest = max(highest, value)
                lowest = min(lowest, value)
                if value - lowest >= least {
                    direction = 1; extreme = value; count = 1
                } else if highest - value >= least {
                    direction = -1; extreme = value; count = 1
                }
            case 1:
                if value > extreme {
                    extreme = value
                } else if extreme - value >= least {
                    direction = -1; extreme = value; count += 1
                }
            default:
                if value < extreme {
                    extreme = value
                } else if value - extreme >= least {
                    direction = 1; extreme = value; count += 1
                }
            }
        }
        return count
    }
}

// MARK: - Fingers held up

/// 1 to 4 fingers held up, still, pick option 1 to 4 of the pick row: index (1); index and middle (2); index, middle
/// and ring (3); all four with the thumb held in (4). The thumb out with all four is an open hand, not 4.
public struct SignFingerCountReader: Sendable {
    public static let ignoredSecondsAtTheStart = 0.5
    /// Held this long, still, to pick (the default of `holdSeconds`). Finger-spelling holds letters that look like
    /// counts (D, V, W, B): at 0.5 s a waiting pick row was picked from 3.4 to 3.9 times a minute of FSboard
    /// finger-spelling, at 1.5 s 0.04 a minute (question-answer-eval, docs/SIGN-LANGUAGE.md).
    public static let defaultHoldSeconds = 1.5
    public static let stillnessInPalms = 0.35

    /// Held this long, still, to pick.
    public var holdSeconds: Double
    private var firstFrameTime: Double?
    private var isArmed = false
    private var holdCount: Int?
    private var holdStartTime: Double = 0
    private var holdLastSeenTime: Double = 0
    private var holdStartWrist: HandPoint?
    private var holdPalmLength: Double = 0
    private var hasPicked = false
    /// The count being held now (for the panel), nil when none.
    public private(set) var countBeingHeld: Int?

    public init(holdSeconds: Double = SignFingerCountReader.defaultHoldSeconds) {
        self.holdSeconds = holdSeconds
    }

    /// The number of fingers a hand holds up (1–4), nil for any other shape.
    public static func fingerCount(of pose: HandPose) -> Int? {
        guard let reading = HandSignClassifier.read(pose) else { return nil }
        let fingers = [reading.index, reading.middle, reading.ring, reading.little]
        guard !fingers.contains(.unclear) else { return nil }
        switch fingers.map({ $0 == .extended }) {
        case [true, false, false, false]: return reading.thumbIsOut ? nil : 1
        case [true, true, false, false]: return reading.thumbIsOut ? nil : 2
        case [true, true, true, false]: return reading.thumbIsOut ? nil : 3
        case [true, true, true, true]: return reading.thumbIsOut ? nil : 4
        default: return nil
        }
    }

    public func holdProgress(at time: Double) -> Double {
        guard holdCount != nil, !hasPicked else { return 0 }
        return min(max((time - holdStartTime) / holdSeconds, 0), 1)
    }

    /// One frame's finger count (nil for none), with its wrist and palm length when known. Returns the count once,
    /// when a still hold begun after the question appeared completes.
    public mutating func observe(count: Int?, wrist: HandPoint? = nil, palmLength: Double? = nil, at time: Double, mostOptions: Int = 4) -> Int? {
        if firstFrameTime == nil { firstFrameTime = time }
        guard !hasPicked else { countBeingHeld = nil; return nil }
        let usable = count.flatMap { (1...max(mostOptions, 1)).contains($0) ? $0 : nil }
        guard time - (firstFrameTime ?? time) >= Self.ignoredSecondsAtTheStart else { countBeingHeld = nil; holdCount = nil; return nil }
        guard let usable else {
            if holdCount == nil || time - holdLastSeenTime >= HandSignHoldTracker.bridgedGapSeconds {
                isArmed = true
                holdCount = nil
                countBeingHeld = nil
            }
            return nil
        }
        guard isArmed else { countBeingHeld = nil; return nil }
        countBeingHeld = usable
        holdLastSeenTime = time
        let movedTooFar: Bool = {
            guard let holdStartWrist, let wrist, holdPalmLength > 0 else { return false }
            return holdStartWrist.distance(to: wrist) > Self.stillnessInPalms * holdPalmLength
        }()
        if holdCount != usable || movedTooFar {
            holdCount = usable
            holdStartTime = time
            holdStartWrist = wrist
            holdPalmLength = palmLength ?? 0
            return nil
        }
        guard time - holdStartTime >= holdSeconds else { return nil }
        hasPicked = true
        countBeingHeld = nil
        return usable
    }

    /// One camera frame: either hand's finger count (the right hand first).
    public mutating func observe(frame: SignLandmarkFrame, at time: Double, pictureWidth: Double, pictureHeight: Double, mostOptions: Int = 4) -> Int? {
        let width = pictureWidth > 0 ? pictureWidth : 640
        let height = pictureHeight > 0 ? pictureHeight : 480
        for side in SignSide.allCases {
            guard let pose = ISLLetterReading.handPose(in: frame, side: side, pictureWidth: width, pictureHeight: height),
                  let count = Self.fingerCount(of: pose) else { continue }
            let wrist = pose[.wrist]
            let palm: Double? = { guard let wrist, let knuckle = pose[.middleMCP] else { return nil }; return wrist.distance(to: knuckle) }()
            return observe(count: count, wrist: wrist, palmLength: palm, at: time, mostOptions: mostOptions)
        }
        return observe(count: nil, at: time, mostOptions: mostOptions)
    }
}
