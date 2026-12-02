//
//  SignStretches.swift
//  ClickyCore
//
//  Sign to text, live: where one sign (or one finger-spelled word) starts and ends in the camera's stream of
//  frames. Signing happens with the hands up in front of the body; between signs the hands drop to rest, below
//  the chest, or lie still (on a desk, in the lap). So a stretch starts once a raised wrist has been moving for a
//  couple of frames, and ends once no wrist has been raised and moving for a short while. Each stretch is then read
//  on its own (SignFeatures, the models, SignReading). A sign held still at its end keeps only a short part of the
//  hold, and a stretch in which Vision never saw a hand (only the body pose's wrist moving, as hands drop to rest after
//  a held sign) is not a sign.
//
//  A wrist is the hand's own wrist when Vision saw the hand, else the body pose's wrist on that side: in a fast sign
//  Vision finds the whole hand in only a few frames, but the body pose keeps the wrist all through.
//
//  Pure Foundation: the app feeds frames and their times in.
//

import Foundation

// MARK: - Settings

/// Every number that decides where a stretch starts and ends, so they can be tuned in one place.
public struct SignStretchSettings: Equatable, Sendable {
    /// How far below the middle of the shoulders the rest line is, in shoulder widths. A wrist above the line is a
    /// raised (signing) hand; below it, a hand at rest. 1.5 sits around the waist, under where signs are made.
    public var restLineBelowShouldersInShoulderWidths: Double
    /// How many frames in a row need a raised hand before a stretch starts, so a single noisy frame never does.
    public var framesToStart: Int
    /// How long no hand may be raised before the stretch ends. Shorter than a pause between signs, longer than the
    /// moment a hand dips while signing.
    public var endGapSeconds: Double
    /// How many frames from just before the start are kept, so the model sees the hand coming up into the sign.
    public var leadInFrames: Int
    /// How many frames after the last raised frame are kept (not the whole gap), so the end of the sign is there
    /// without a long tail of resting hands.
    public var leadOutFrames: Int
    /// A stretch whose raised part is shorter than this is a hand passing by, not a sign, and is dropped.
    public var shortestStretchSeconds: Double
    /// A stretch is cut here even with the hands still up, so one reading never waits forever (and memory stays
    /// bounded); the finger-spelling model reads at most about 8.5 s anyway.
    public var longestStretchSeconds: Double
    /// A raised hand only counts while it has moved lately: over the last `stillSeconds` its wrist or, when Vision saw
    /// the hand, one of its fingertips has gone further than `stillDistanceInShoulderWidths` (0.03 picture heights
    /// before shoulders were ever seen). Hands lying still above the rest line (on a desk, holding a phone) then start
    /// nothing, and a sign held without moving ends its stretch once it has been still this long. Fingertips count
    /// because finger-spelling moves the fingers while the wrist stays nearly put.
    public var stillSeconds: Double
    public var stillDistanceInShoulderWidths: Double
    /// A pose held still at the end of a stretch (a beginner holding the last sign before the hands drop) is kept for
    /// at most this long: the rest of the hold is left out, so the models see the sign as it was made rather than a
    /// second of frozen hands. Held still means every hand point stays within `heldDistanceInShoulderWidths` of where
    /// it is at the end. 0 or less keeps the whole hold. 0.15 s and 0.08 shoulder widths: tuned on sign-eval's "hold"
    /// variants (PopSign sample, stranger tuning sets) with the plain sets unchanged; 0.3 s gave back less.
    public var longestHeldEndSeconds: Double
    public var heldDistanceInShoulderWidths: Double
    /// A stretch in which Vision never saw a hand while it was raised (only the body pose's wrist moved, as when hands
    /// drop to rest after a held sign) is not a sign and is dropped: the reader cuts every stretch to its frames with a
    /// hand, so such a stretch could only ever be read as an unclear sign.
    public var needsASeenHand: Bool

    public init(
        restLineBelowShouldersInShoulderWidths: Double = 1.5,
        framesToStart: Int = 2,
        endGapSeconds: Double = 0.4,
        leadInFrames: Int = 6,
        leadOutFrames: Int = 2,
        shortestStretchSeconds: Double = 0.25,
        longestStretchSeconds: Double = 12,
        stillSeconds: Double = 1.0,
        stillDistanceInShoulderWidths: Double = 0.15,
        longestHeldEndSeconds: Double = 0.15,
        heldDistanceInShoulderWidths: Double = 0.08,
        needsASeenHand: Bool = true
    ) {
        self.restLineBelowShouldersInShoulderWidths = restLineBelowShouldersInShoulderWidths
        self.framesToStart = framesToStart
        self.endGapSeconds = endGapSeconds
        self.leadInFrames = leadInFrames
        self.leadOutFrames = leadOutFrames
        self.shortestStretchSeconds = shortestStretchSeconds
        self.longestStretchSeconds = longestStretchSeconds
        self.stillSeconds = stillSeconds
        self.stillDistanceInShoulderWidths = stillDistanceInShoulderWidths
        self.longestHeldEndSeconds = longestHeldEndSeconds
        self.heldDistanceInShoulderWidths = heldDistanceInShoulderWidths
        self.needsASeenHand = needsASeenHand
    }
}

// MARK: - Stretches and events

/// One sign's frames, lead-in and lead-out included, each with the time the camera gave it (`frameTimes`, the same
/// count as `frames`), so a stretch can be brought to 30 frames a second from its own times.
public struct SignStretch: Equatable, Sendable {
    public var frames: [SignLandmarkFrame]
    public var frameTimes: [Double]

    public init(frames: [SignLandmarkFrame], frameTimes: [Double]) {
        precondition(frames.count == frameTimes.count, "a stretch needs one time per frame")
        self.frames = frames
        self.frameTimes = frameTimes
    }

    /// The times of the first and last frame kept.
    public var startTime: Double { frameTimes.first ?? 0 }
    public var endTime: Double { frameTimes.last ?? 0 }
    public var seconds: Double { endTime - startTime }
}

public enum SignStretchEvent: Equatable, Sendable {
    /// A hand came up: a stretch is being collected.
    case started
    /// The stretch is over and ready to read.
    case ended(SignStretch)
    /// The stretch was too short to be a sign and was thrown away.
    case droppedTooShort
}

// MARK: - Finder

/// Watches frames one by one and says when a stretch starts and ends.
public struct SignStretchFinder: Sendable {
    public let settings: SignStretchSettings
    /// The camera picture's size in pixels; 0 when unknown. Only used to measure the shoulder width.
    public let pictureWidth: Double
    public let pictureHeight: Double

    /// A guard for a stream whose times stop moving (the time limit would never be reached): no stretch holds more
    /// frames than this. 60 s at 30 frames a second.
    static let mostFramesInOneStretch = 1800

    private struct TimedFrame: Equatable, Sendable {
        var frame: SignLandmarkFrame
        var time: Double
        var hasARaisedHand: Bool
    }

    /// While idle: the last few frames, for the lead-in. Never longer than `idleFrameCapacity`.
    private var recentIdleFrames: [TimedFrame] = []
    private var raisedFramesInARow = 0

    /// While in a stretch: its frames so far.
    private var stretchFrames: [TimedFrame] = []
    private var stretchIsRunning = false
    /// Index into `stretchFrames` of the last frame with a raised hand, and of the first one.
    private var lastRaisedFrameIndex = 0
    private var firstRaisedFrameIndex = 0

    /// Where the rest line was last measured (picture y, down), nil before shoulders were ever seen.
    private var lastKnownRestLineY: Double? = nil
    /// The last shoulder width measured (picture heights), for how far a wrist must move to count as moving.
    private var lastKnownShoulderWidth: Double? = nil

    /// Where one side's hand was at one moment: the wrist first, then the five fingertips when the hand was seen.
    private struct HandPlaceSample: Equatable, Sendable {
        var time: Double
        var points: [SignPicturePoint]
    }

    /// Each side's hand over the last `stillSeconds` (oldest first), to tell a moving hand from one lying still.
    private var recentHandPlacesBySide: [SignSide: [HandPlaceSample]] = [:]

    private static let fingertipJoints: [HandJoint] = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
    private var lastStretchEndTime: Double? = nil

    public init(settings: SignStretchSettings = SignStretchSettings(), pictureWidth: Double = 0, pictureHeight: Double = 0) {
        self.settings = settings
        self.pictureWidth = pictureWidth
        self.pictureHeight = pictureHeight
    }

    public var isInStretch: Bool { stretchIsRunning }

    /// Seconds from the end of the last stretch that was read (not one dropped as too short) to `time`; nil before any.
    public func secondsSinceLastStretchEnded(at time: Double) -> Double? {
        guard let lastStretchEndTime else { return nil }
        return time - lastStretchEndTime
    }

    /// Forgets everything: any stretch in progress, the recent frames, the rest line and the last stretch's end.
    public mutating func reset() {
        recentIdleFrames = []
        raisedFramesInARow = 0
        stretchFrames = []
        stretchIsRunning = false
        lastRaisedFrameIndex = 0
        firstRaisedFrameIndex = 0
        lastKnownRestLineY = nil
        lastKnownShoulderWidth = nil
        recentHandPlacesBySide = [:]
        lastStretchEndTime = nil
    }

    /// How many frames are held right now (for tests: it must stay bounded).
    var heldFrameCount: Int { recentIdleFrames.count + stretchFrames.count }

    private var framesNeededToStart: Int { max(settings.framesToStart, 1) }
    private var leadInFrameCount: Int { max(settings.leadInFrames, 0) }
    private var leadOutFrameCount: Int { max(settings.leadOutFrames, 0) }
    private var idleFrameCapacity: Int { framesNeededToStart + leadInFrameCount }

    /// Takes the next frame (times in seconds, rising) and says what happened, if anything.
    public mutating func observe(_ frame: SignLandmarkFrame, at time: Double) -> SignStretchEvent? {
        updateRestLine(from: frame)
        let timedFrame = TimedFrame(frame: frame, time: time, hasARaisedHand: hasARaisedMovingWrist(in: frame, at: time))

        if !stretchIsRunning {
            recentIdleFrames.append(timedFrame)
            if recentIdleFrames.count > idleFrameCapacity {
                recentIdleFrames.removeFirst(recentIdleFrames.count - idleFrameCapacity)
            }
            raisedFramesInARow = timedFrame.hasARaisedHand ? raisedFramesInARow + 1 : 0
            guard raisedFramesInARow >= framesNeededToStart else { return nil }

            // Start: the run of raised frames plus up to `leadInFrames` frames from just before it, which is all
            // the idle ring holds.
            stretchFrames = recentIdleFrames
            recentIdleFrames = []
            raisedFramesInARow = 0
            stretchIsRunning = true
            lastRaisedFrameIndex = stretchFrames.count - 1
            firstRaisedFrameIndex = max(stretchFrames.count - framesNeededToStart, 0)
            return .started
        }

        stretchFrames.append(timedFrame)
        if timedFrame.hasARaisedHand {
            lastRaisedFrameIndex = stretchFrames.count - 1
        }

        let lastRaisedTime = stretchFrames[lastRaisedFrameIndex].time
        let firstFrameTime = stretchFrames[0].time
        let handsHaveRestedLongEnough = time - lastRaisedTime >= settings.endGapSeconds
        let stretchIsAsLongAsAllowed = time - firstFrameTime >= settings.longestStretchSeconds
            || stretchFrames.count >= Self.mostFramesInOneStretch
        guard handsHaveRestedLongEnough || stretchIsAsLongAsAllowed else { return nil }
        return finishStretch()
    }

    // MARK: Private

    private mutating func finishStretch() -> SignStretchEvent {
        // Keep up to `leadOutFrames` after the last raised frame, not the whole resting gap, and at most
        // `longestHeldEndSeconds` of a pose held still at the end.
        var lastKeptFrameIndex = min(lastRaisedFrameIndex + leadOutFrameCount, stretchFrames.count - 1)
        lastKeptFrameIndex = lastFrameIndexKeepingAShortHold(endingAt: lastKeptFrameIndex)
        let raisedFramesHaveASeenHand = stretchFrames[firstRaisedFrameIndex...max(firstRaisedFrameIndex, lastRaisedFrameIndex)]
            .contains { timedFrame in
                timedFrame.hasARaisedHand
                    && (SignFeatures.handIsSeen(in: timedFrame.frame, side: .right) || SignFeatures.handIsSeen(in: timedFrame.frame, side: .left))
            }
        let keptFrames = Array(stretchFrames[0...lastKeptFrameIndex])
        // The frames after the kept part were hands at rest: they can be the next stretch's lead-in.
        let leftoverFrames = Array(stretchFrames[(lastKeptFrameIndex + 1)...])
        // Measured before a held end is cut short: a sign made with little movement is still a sign, not a blip.
        let raisedSeconds = stretchFrames[lastRaisedFrameIndex].time - stretchFrames[firstRaisedFrameIndex].time

        stretchFrames = []
        stretchIsRunning = false
        lastRaisedFrameIndex = 0
        firstRaisedFrameIndex = 0
        raisedFramesInARow = 0
        recentIdleFrames = Array(leftoverFrames.suffix(idleFrameCapacity))

        guard raisedSeconds >= settings.shortestStretchSeconds, let lastKeptFrame = keptFrames.last else { return .droppedTooShort }
        guard raisedFramesHaveASeenHand || !settings.needsASeenHand else { return .droppedTooShort }

        lastStretchEndTime = lastKeptFrame.time
        return .ended(SignStretch(frames: keptFrames.map { $0.frame }, frameTimes: keptFrames.map { $0.time }))
    }

    /// The last frame to keep so a pose held still at the end of the stretch lasts at most `longestHeldEndSeconds`:
    /// going back from `endIndex`, the hold is every frame whose hand points (each side seen at the end: the hand's
    /// wrist and fingertips, else the body pose's wrist) all stay within `heldDistanceInShoulderWidths` of where they
    /// are at `endIndex`. Never earlier than the stretch's first raised frame.
    private func lastFrameIndexKeepingAShortHold(endingAt endIndex: Int) -> Int {
        guard settings.longestHeldEndSeconds > 0, endIndex > firstRaisedFrameIndex else { return endIndex }
        let endFrame = stretchFrames[endIndex].frame
        let endPlacesBySide = SignSide.allCases.compactMap { side in handPlaces(in: endFrame, side: side).map { (side, $0) } }
        guard !endPlacesBySide.isEmpty else { return endIndex }
        let heldDistance = settings.heldDistanceInShoulderWidths * (lastKnownShoulderWidth ?? 0.2)
        var holdStartIndex = endIndex
        while holdStartIndex - 1 >= firstRaisedFrameIndex {
            let earlierFrame = stretchFrames[holdStartIndex - 1].frame
            let isStillHeld = endPlacesBySide.allSatisfy { side, endPlaces in
                guard let places = handPlaces(in: earlierFrame, side: side), places.count == endPlaces.count else { return false }
                return zip(places, endPlaces).allSatisfy { pictureDistance($0, $1) <= heldDistance }
            }
            guard isStillHeld else { break }
            holdStartIndex -= 1
        }
        let latestTimeKept = stretchFrames[holdStartIndex].time + settings.longestHeldEndSeconds
        var lastKeptIndex = holdStartIndex
        while lastKeptIndex + 1 <= endIndex && stretchFrames[lastKeptIndex + 1].time <= latestTimeKept {
            lastKeptIndex += 1
        }
        return lastKeptIndex
    }

    /// The distance between two picture points in picture heights (x counts width / height times more when known).
    private func pictureDistance(_ firstPoint: SignPicturePoint, _ secondPoint: SignPicturePoint) -> Double {
        let pictureWidthOverHeight = (pictureWidth > 0 && pictureHeight > 0) ? pictureWidth / pictureHeight : 1.0
        let horizontalDistance = Double(firstPoint.x - secondPoint.x) * pictureWidthOverHeight
        let verticalDistance = Double(firstPoint.y - secondPoint.y)
        return (horizontalDistance * horizontalDistance + verticalDistance * verticalDistance).squareRoot()
    }

    /// The rest line is `shoulder midpoint y + restLineBelowShouldersInShoulderWidths × shoulder width`, the width
    /// measured in picture heights (x counts width / height times more when the picture's size is known).
    private mutating func updateRestLine(from frame: SignLandmarkFrame) {
        let leftShoulder = frame[SignBodyPoint.leftShoulder]
        let rightShoulder = frame[SignBodyPoint.rightShoulder]
        guard leftShoulder.isSeen && rightShoulder.isSeen else { return }
        let pictureWidthOverHeight = (pictureWidth > 0 && pictureHeight > 0) ? pictureWidth / pictureHeight : 1.0
        let horizontalDistance = (Double(leftShoulder.x) - Double(rightShoulder.x)) * pictureWidthOverHeight
        let verticalDistance = Double(leftShoulder.y) - Double(rightShoulder.y)
        let shoulderWidth = (horizontalDistance * horizontalDistance + verticalDistance * verticalDistance).squareRoot()
        let shoulderMidpointY = (Double(leftShoulder.y) + Double(rightShoulder.y)) / 2
        lastKnownRestLineY = shoulderMidpointY + settings.restLineBelowShouldersInShoulderWidths * shoulderWidth
        lastKnownShoulderWidth = shoulderWidth
    }

    /// One side's hand places: the hand's own wrist and its seen fingertips when the hand counts as seen, else the body
    /// pose's wrist on that side when it was seen; nil when neither. The wrist is always first.
    private func handPlaces(in frame: SignLandmarkFrame, side: SignSide) -> [SignPicturePoint]? {
        if SignFeatures.handIsSeen(in: frame, side: side) {
            let handWrist = frame.handJoint(side: side, joint: .wrist)
            var places = [SignPicturePoint(x: handWrist.x, y: handWrist.y)]
            for fingertip in Self.fingertipJoints {
                let fingertipPoint = frame.handJoint(side: side, joint: fingertip)
                // A fingertip not seen keeps its slot (at the wrist), so slots line up from frame to frame.
                places.append(fingertipPoint.isSeen ? SignPicturePoint(x: fingertipPoint.x, y: fingertipPoint.y) : places[0])
            }
            return places
        }
        let bodyWrist = frame[side == .right ? SignBodyPoint.rightWrist : SignBodyPoint.leftWrist]
        guard bodyWrist.isSeen else { return nil }
        return [SignPicturePoint(x: bodyWrist.x, y: bodyWrist.y)]
    }

    /// True when some side's wrist is above the rest line (y is down, so above is a smaller y; before any shoulders
    /// were seen there is no line and any wrist counts) and that hand has moved lately (`stillSeconds`,
    /// `stillDistanceInShoulderWidths`). Keeps each side's recent hand places as it goes.
    private mutating func hasARaisedMovingWrist(in frame: SignLandmarkFrame, at time: Double) -> Bool {
        let movingDistance = settings.stillDistanceInShoulderWidths * (lastKnownShoulderWidth ?? 0.2)
        let pictureWidthOverHeight = (pictureWidth > 0 && pictureHeight > 0) ? pictureWidth / pictureHeight : 1.0
        func distance(_ firstPoint: SignPicturePoint, _ secondPoint: SignPicturePoint) -> Double {
            let horizontalDistance = Double(firstPoint.x - secondPoint.x) * pictureWidthOverHeight
            let verticalDistance = Double(firstPoint.y - secondPoint.y)
            return (horizontalDistance * horizontalDistance + verticalDistance * verticalDistance).squareRoot()
        }

        var someRaisedHandIsMoving = false
        for side in SignSide.allCases {
            var samples = recentHandPlacesBySide[side] ?? []
            samples.removeAll { time - $0.time > settings.stillSeconds }
            guard let places = handPlaces(in: frame, side: side) else {
                recentHandPlacesBySide[side] = samples
                continue
            }
            samples.append(HandPlaceSample(time: time, points: places))
            recentHandPlacesBySide[side] = samples

            let isRaised = lastKnownRestLineY.map { Double(places[0].y) < $0 } ?? true
            guard isRaised else { continue }
            // A hand that has only just come into view counts as moving (it got there somehow); one lying still is
            // found out from the next frame on, so it never starts a stretch (that takes `framesToStart` in a row).
            let hasJustAppeared = samples.count == 1
            let hasMoved = hasJustAppeared || samples.contains { sample in
                // Fingertips are compared only between two frames where the hand itself was seen; the wrist always.
                let comparedCount = sample.points.count == places.count ? places.count : 1
                return (0..<comparedCount).contains { pointIndex in distance(sample.points[pointIndex], places[pointIndex]) > movingDistance }
            }
            if hasMoved {
                someRaisedHandIsMoving = true
            }
        }
        return someRaisedHandIsMoving
    }
}
