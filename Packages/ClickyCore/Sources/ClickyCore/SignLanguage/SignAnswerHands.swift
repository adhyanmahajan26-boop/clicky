//
//  SignAnswerHands.swift
//  ClickyCore
//
//  Answering Sign to text's yes/no question with a hand: thumbs up held is yes, thumbs down held is no (the shapes of
//  hand shortcuts, HandSignClassifier). Read from the camera's landmark frames while the question shows; every other
//  shape is ignored. Pure Foundation.
//
//  Only a deliberate answer counts (2 Dec 2026: a hand still signing the next line passed through a thumbs-down shape
//  for long enough and dismissed a question nobody had answered). So:
//  - nothing counts in the first moment after the question shows (the hand coming down from the last sign);
//  - a shape already being made then must be let go first: the answer is a hold that began after the question
//    appeared, after a frame with no answering shape;
//  - the hand holds still for the whole hold, 1.5 s (its wrist within a third of a palm of where the hold began), so a
//    hand moving through a thumbs shape while signing never answers;
//  - the other hand is out of the picture (two hands in view are signing);
//  - one answer per question.
//

import Foundation

public struct SignAnswerHandReader: Sendable {
    /// Nothing counts this soon after the question shows: the hand coming down from the last sign can pass through a
    /// thumbs shape.
    public static let ignoredSecondsAtTheStart = 0.5
    /// How long a thumbs up or down must be held, still (the default of `holdSeconds`). 1.5 s: at 0.8 s a question
    /// waiting through other people's signing took a thumbs up about once every 8 minutes of PopSign and of the ASL
    /// strangers (question-answer-eval, docs/SIGN-LANGUAGE.md).
    public static let defaultHoldSeconds = 1.5
    /// Still: the wrist stays within this many palm lengths (wrist to middle knuckle) of where the hold began.
    public static let stillnessInPalms = 0.35

    private var firstFrameTime: Double?
    /// True once a frame after the ignored start showed no answering shape: only a hold begun after that counts.
    private var isArmed = false
    private var holdSign: HandSign?
    private var holdStartTime: Double = 0
    private var holdLastSeenTime: Double = 0
    private var holdStartWrist: HandPoint?
    private var holdPalmLength: Double = 0
    private var hasAnswered = false
    public private(set) var seenSign: HandSign?
    /// How long a thumbs up or down must be held, still.
    public var holdSeconds: Double
    /// A thumbs shape counts only with the other hand out of the picture: two hands in view are signing (INCLUDE's
    /// two-handed signs held a thumbs-down shape 20 times in 35 minutes; with this rule, see docs/SIGN-LANGUAGE.md).
    public var needsTheOtherHandOutOfView: Bool

    public init(holdSeconds: Double = SignAnswerHandReader.defaultHoldSeconds, needsTheOtherHandOutOfView: Bool = true) {
        self.holdSeconds = holdSeconds
        self.needsTheOtherHandOutOfView = needsTheOtherHandOutOfView
    }

    /// 0–1: how far a thumbs up or down has been held, for the panel's ring.
    public func holdProgress(at time: Double) -> Double {
        guard let holdSign, holdSign == .thumbsUp || holdSign == .thumbsDown, !hasAnswered else { return 0 }
        return min(max((time - holdStartTime) / holdSeconds, 0), 1)
    }

    /// One frame's answering shape (from either hand), with where its wrist was and how long its palm is (any units,
    /// the same for both; nil when unknown, then the hold counts as still). Returns yes or no when a thumbs up or
    /// down completes a still hold begun after the question appeared.
    public mutating func observe(sign: HandSign?, wrist: HandPoint? = nil, palmLength: Double? = nil, at time: Double) -> SignGuessAnswer? {
        if firstFrameTime == nil { firstFrameTime = time }
        guard !hasAnswered else { seenSign = nil; return nil }
        let answeringSign: HandSign? = (sign == .thumbsUp || sign == .thumbsDown) ? sign : nil
        let countsYet = time - (firstFrameTime ?? time) >= Self.ignoredSecondsAtTheStart
        guard countsYet else { seenSign = nil; holdSign = nil; return nil }
        guard let answeringSign else {
            // No answering shape: from here on a hold can begin. A frame or two missing inside a hold (Vision
            // dropping the hand) doesn't break it.
            if holdSign == nil || time - holdLastSeenTime >= HandSignHoldTracker.bridgedGapSeconds {
                isArmed = true
                seenSign = nil
                holdSign = nil
            }
            return nil
        }
        guard isArmed else { seenSign = nil; return nil }
        seenSign = answeringSign
        holdLastSeenTime = time

        let movedTooFar: Bool = {
            guard let holdStartWrist, let wrist, holdPalmLength > 0 else { return false }
            return holdStartWrist.distance(to: wrist) > Self.stillnessInPalms * holdPalmLength
        }()
        if holdSign != answeringSign || movedTooFar {
            holdSign = answeringSign
            holdStartTime = time
            holdStartWrist = wrist
            holdPalmLength = palmLength ?? 0
            return nil
        }
        guard time - holdStartTime >= holdSeconds else { return nil }
        hasAnswered = true
        return answeringSign == .thumbsUp ? .yes : .no
    }

    /// One camera frame: the right hand's shape, else the left's.
    public mutating func observe(frame: SignLandmarkFrame, at time: Double, pictureWidth: Double, pictureHeight: Double) -> SignGuessAnswer? {
        let bothHandsInView = SignSide.allCases.allSatisfy { SignFeatures.handIsSeen(in: frame, side: $0) }
        let hand = needsTheOtherHandOutOfView && bothHandsInView
            ? nil : Self.answeringHand(in: frame, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
        return observe(sign: hand?.sign, wrist: hand?.wrist, palmLength: hand?.palmLength, at: time)
    }

    /// A thumbs up or down made by either hand in this frame, nil for anything else. An unknown picture size reads
    /// as 640 × 480 (the shapes only need x and y in the same units).
    public static func answeringSign(in frame: SignLandmarkFrame, pictureWidth: Double, pictureHeight: Double) -> HandSign? {
        answeringHand(in: frame, pictureWidth: pictureWidth, pictureHeight: pictureHeight)?.sign
    }

    /// The answering shape with its wrist and palm length (picture units), for the stillness check.
    public static func answeringHand(in frame: SignLandmarkFrame, pictureWidth: Double, pictureHeight: Double)
        -> (sign: HandSign, wrist: HandPoint?, palmLength: Double?)? {
        let width = pictureWidth > 0 ? pictureWidth : 640
        let height = pictureHeight > 0 ? pictureHeight : 480
        for side in SignSide.allCases {
            guard let pose = ISLLetterReading.handPose(in: frame, side: side, pictureWidth: width, pictureHeight: height),
                  let sign = HandSignClassifier.classify(pose) else { continue }
            guard sign == .thumbsUp || sign == .thumbsDown else { continue }
            let wrist = pose[.wrist]
            let palmLength: Double? = {
                guard let wrist, let middleKnuckle = pose[.middleMCP] else { return nil }
                return wrist.distance(to: middleKnuckle)
            }()
            return (sign, wrist, palmLength)
        }
        return nil
    }
}
