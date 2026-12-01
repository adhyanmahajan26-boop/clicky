//
//  SignAnswerHands.swift
//  ClickyCore
//
//  Answering Sign to text's yes/no question with a hand: thumbs up held is yes, thumbs down held is no (the same
//  shapes and hold as hand shortcuts: HandSignClassifier, HandSignHoldTracker). Read from the camera's landmark
//  frames while the question shows; every other shape is ignored. Pure Foundation.
//

import Foundation

public struct SignAnswerHandReader: Sendable {
    /// Nothing counts this soon after the question shows: the hand coming down from the last sign can pass through a
    /// thumbs shape.
    public static let ignoredSecondsAtTheStart = 0.5

    private var holdTracker = HandSignHoldTracker()
    private var firstFrameTime: Double?
    public private(set) var seenSign: HandSign?

    public init() {}

    /// 0–1: how far a thumbs up or down has been held, for the panel's ring.
    public func holdProgress(at time: Double) -> Double {
        guard seenSign == .thumbsUp || seenSign == .thumbsDown else { return 0 }
        return holdTracker.holdProgress(at: time)
    }

    /// One frame's shape (from either hand). Returns yes or no when a thumbs up or down completes its hold.
    public mutating func observe(sign: HandSign?, at time: Double) -> SignGuessAnswer? {
        if firstFrameTime == nil { firstFrameTime = time }
        let answeringSign: HandSign? = (sign == .thumbsUp || sign == .thumbsDown) ? sign : nil
        let countsYet = time - (firstFrameTime ?? time) >= Self.ignoredSecondsAtTheStart
        seenSign = countsYet ? answeringSign : nil
        guard let firedSign = holdTracker.observe(seenSign, at: time) else { return nil }
        return firedSign == .thumbsUp ? .yes : .no
    }

    /// One camera frame: the right hand's shape, else the left's.
    public mutating func observe(frame: SignLandmarkFrame, at time: Double, pictureWidth: Double, pictureHeight: Double) -> SignGuessAnswer? {
        observe(sign: Self.answeringSign(in: frame, pictureWidth: pictureWidth, pictureHeight: pictureHeight), at: time)
    }

    /// A thumbs up or down made by either hand in this frame, nil for anything else. An unknown picture size reads
    /// as 640 × 480 (the shapes only need x and y in the same units).
    public static func answeringSign(in frame: SignLandmarkFrame, pictureWidth: Double, pictureHeight: Double) -> HandSign? {
        let width = pictureWidth > 0 ? pictureWidth : 640
        let height = pictureHeight > 0 ? pictureHeight : 480
        for side in SignSide.allCases {
            guard let pose = ISLLetterReading.handPose(in: frame, side: side, pictureWidth: width, pictureHeight: height),
                  let sign = HandSignClassifier.classify(pose) else { continue }
            if sign == .thumbsUp || sign == .thumbsDown { return sign }
        }
        return nil
    }
}
