//
//  SignCameraFraming.swift
//  ClickyCore
//
//  Plain-words camera advice for the hand sign panel, from the landmarks the reader already gets: "move back", "your
//  hands keep leaving the picture", "too dark". Measured on 2 Dec 2026 (docs/SIGN-LANGUAGE.md, "Real camera"):
//  a laptop's head-and-chest picture took the ISL reader from 77.7% to 4-8% right, because hands were seen in under a
//  third of frames and the hips and elbows it leans on were cut off. Bucketing every Phase 1 clip by the share of its
//  frames with a hand seen: ISL clips with hands in 70% or more of frames read 64-79% right, below 70% only 2-8%;
//  the ASL reader held 25-38% in every bucket. So the bar is 70% of the frames while signing.
//
//  Pure logic: the camera code passes each frame (and the picture's brightness when it has it); the advisor answers
//  with at most one piece of advice, shown only after the problem has lasted a moment and kept a moment after, so the
//  line doesn't flicker.
//

import Foundation

/// One thing the person can change about the camera picture, in the order the panel prefers to say them.
public enum SignCameraAdvice: String, CaseIterable, Sendable {
    case tooDark
    case nobodyInPicture
    case tooClose
    case handsLeaveThePicture
    case handsNotSeen
    case offToTheSide
    case slowCamera

    /// The panel line: what's wrong and what to do, in plain words.
    public var line: String {
        switch self {
        case .tooDark: return "It's too dark for me to see your hands. Turn on a light in front of you."
        case .nobodyInPicture: return "I can't see you. Sit facing the camera, about an arm's length away."
        case .tooClose: return "Move back a little, or tilt the screen down, so I can see your hands and elbows."
        case .handsLeaveThePicture: return "Your hands keep leaving the picture. Move back or tilt the screen down."
        case .handsNotSeen: return "I can see your arms but not your hands. More light on your hands, or a plain background, helps."
        case .offToTheSide: return "Move toward the middle of the picture."
        case .slowCamera: return "The camera is slow, so signs are hard to read. More light usually helps."
        }
    }
}

public struct SignCameraFramingSettings: Equatable, Sendable {
    /// How far back the advisor looks.
    public var windowSeconds: Double = 3.0
    /// A problem shows only after it has lasted this long.
    public var showAfterSeconds: Double = 1.0
    /// Once shown, a line stays at least this long, even if the problem goes.
    public var keepShownSeconds: Double = 2.5
    /// Mean picture brightness (0-1) under which the room counts as too dark.
    public var darkestUsableBrightness: Double = 0.12
    /// The least room below the shoulders, in shoulder widths, before the person counts as too close: the measured
    /// laptop head-and-chest pictures had 0.38 and 0.57 (ASL reader 40.4% -> 30-32% right, ISL 77.7% -> 4%); PopSign's
    /// phone pictures, which the ASL reader reads well, have 0.64-1.30 (5th-95th percentile); INCLUDE 2.3-3.1.
    public var leastRoomBelowShouldersInShoulderWidths: Float = 0.6
    /// While signing (between the first and last frame with a hand in the window), the least share of frames that
    /// must show a hand. Below it the ISL reader dropped from 64-79% right to 2-8%.
    public var leastShareOfSigningFramesWithHands: Double = 0.70
    /// The signing span has to be at least this long to judge it.
    public var shortestSigningSpanSeconds: Double = 1.0
    /// A shoulder centre further than this from the middle (as a share of the width) is off to the side.
    public var farthestFromMiddle: Float = 0.25
    /// Fewer frames a second than this counts as a slow camera.
    public var slowestUsableFramesPerSecond: Double = 12

    public init() {}
}

/// What one frame showed, kept for the window.
struct SignCameraFrameFacts: Equatable, Sendable {
    var time: Double
    var personSeen: Bool
    var handSeen: Bool
    var wristSeenWithoutHand: Bool
    var roomBelowShouldersInShoulderWidths: Float?
    var shoulderCentreX: Float?
    var brightness: Double?

    init(frame: SignLandmarkFrame, time: Double, brightness: Double?, pictureWidth: Float, pictureHeight: Float) {
        self.time = time
        self.brightness = brightness
        let handSeen = frame.seenJointCount(side: .right) > 0 || frame.seenJointCount(side: .left) > 0
        self.handSeen = handSeen
        let bodyPointsSeen = SignBodyPoint.allCases.filter { frame[$0.pointIndex].isSeen }
        personSeen = !bodyPointsSeen.isEmpty || handSeen
        let wristSeen = frame[SignBodyPoint.leftWrist.pointIndex].isSeen || frame[SignBodyPoint.rightWrist.pointIndex].isSeen
        wristSeenWithoutHand = wristSeen && !handSeen
        let leftShoulder = frame[SignBodyPoint.leftShoulder.pointIndex]
        let rightShoulder = frame[SignBodyPoint.rightShoulder.pointIndex]
        if leftShoulder.isSeen && rightShoulder.isSeen {
            let shoulderWidthInPixels = abs(leftShoulder.x - rightShoulder.x) * pictureWidth
            let roomBelowInPixels = (1 - (leftShoulder.y + rightShoulder.y) / 2) * pictureHeight
            roomBelowShouldersInShoulderWidths = shoulderWidthInPixels > 0 ? roomBelowInPixels / shoulderWidthInPixels : nil
            shoulderCentreX = (leftShoulder.x + rightShoulder.x) / 2
        } else {
            roomBelowShouldersInShoulderWidths = nil
            shoulderCentreX = nil
        }
    }
}

/// Feed it every camera frame; it answers with the advice to show now, or nil.
public struct SignCameraFramingAdvisor: Sendable {
    public var settings: SignCameraFramingSettings
    /// The camera picture's size in pixels (landmarks are 0-1 of each side, so the shape matters for distances).
    public var pictureWidth: Float
    public var pictureHeight: Float
    private var recentFrames: [SignCameraFrameFacts] = []
    private var problemStartTimes: [SignCameraAdvice: Double] = [:]
    private var shownAdvice: SignCameraAdvice?
    private var shownSince: Double = 0

    public init(pictureWidth: Float = 640, pictureHeight: Float = 480, settings: SignCameraFramingSettings = SignCameraFramingSettings()) {
        self.pictureWidth = pictureWidth
        self.pictureHeight = pictureHeight
        self.settings = settings
    }

    /// The advice showing now (nil when the picture is fine).
    public var currentAdvice: SignCameraAdvice? { shownAdvice }

    /// One frame in. `pictureBrightness` is the picture's mean brightness 0-1, nil when the camera doesn't measure it.
    @discardableResult
    public mutating func observe(_ frame: SignLandmarkFrame, at time: Double, pictureBrightness: Double? = nil) -> SignCameraAdvice? {
        recentFrames.append(SignCameraFrameFacts(frame: frame, time: time, brightness: pictureBrightness,
                                                 pictureWidth: pictureWidth, pictureHeight: pictureHeight))
        recentFrames.removeAll { $0.time < time - settings.windowSeconds }

        let problemsNow = Set(Self.problems(in: recentFrames, settings: settings))
        for advice in SignCameraAdvice.allCases {
            if problemsNow.contains(advice) {
                if problemStartTimes[advice] == nil { problemStartTimes[advice] = time }
            } else {
                problemStartTimes[advice] = nil
            }
        }
        let lastingProblem = SignCameraAdvice.allCases.first { advice in
            guard let startTime = problemStartTimes[advice] else { return false }
            return time - startTime >= settings.showAfterSeconds
        }

        if let shown = shownAdvice, time - shownSince < settings.keepShownSeconds, lastingProblem != shown {
            // Keep the line up a moment, unless a more important problem has lasted long enough to replace it.
            if let lastingProblem, Self.order(lastingProblem) < Self.order(shown) {
                shownAdvice = lastingProblem
                shownSince = time
            }
            return shownAdvice
        }
        if lastingProblem != shownAdvice {
            shownAdvice = lastingProblem
            shownSince = time
        }
        return shownAdvice
    }

    public mutating func reset() {
        recentFrames.removeAll()
        problemStartTimes.removeAll()
        shownAdvice = nil
    }

    private static func order(_ advice: SignCameraAdvice) -> Int {
        SignCameraAdvice.allCases.firstIndex(of: advice) ?? 0
    }

    /// Every problem the window shows now, most important first.
    static func problems(in frames: [SignCameraFrameFacts], settings: SignCameraFramingSettings) -> [SignCameraAdvice] {
        guard let firstFrame = frames.first, let lastFrame = frames.last else { return [] }
        let windowLength = lastFrame.time - firstFrame.time
        var problems: [SignCameraAdvice] = []

        let brightnessValues = frames.compactMap(\.brightness)
        if !brightnessValues.isEmpty,
           brightnessValues.reduce(0, +) / Double(brightnessValues.count) < settings.darkestUsableBrightness {
            problems.append(.tooDark)
        }

        let framesWithPerson = frames.filter(\.personSeen)
        if framesWithPerson.isEmpty {
            problems.append(.nobodyInPicture)
            return problems
        }

        let roomsBelowShoulders = framesWithPerson.compactMap(\.roomBelowShouldersInShoulderWidths)
        if !roomsBelowShoulders.isEmpty, median(roomsBelowShoulders) < settings.leastRoomBelowShouldersInShoulderWidths {
            problems.append(.tooClose)
        }

        if let firstHandIndex = frames.firstIndex(where: \.handSeen), let lastHandIndex = frames.lastIndex(where: \.handSeen),
           frames[lastHandIndex].time - frames[firstHandIndex].time >= settings.shortestSigningSpanSeconds {
            let signingFrames = frames[firstHandIndex...lastHandIndex]
            let shareWithHands = Double(signingFrames.filter(\.handSeen).count) / Double(signingFrames.count)
            if shareWithHands < settings.leastShareOfSigningFramesWithHands {
                problems.append(.handsLeaveThePicture)
            }
        }

        let framesWithArmsButNoHands = framesWithPerson.filter(\.wristSeenWithoutHand).count
        let framesWithHands = framesWithPerson.filter(\.handSeen).count
        if framesWithArmsButNoHands * 2 > framesWithPerson.count && framesWithHands * 5 < framesWithPerson.count {
            problems.append(.handsNotSeen)
        }

        let centres = framesWithPerson.compactMap(\.shoulderCentreX)
        if !centres.isEmpty, abs(median(centres) - 0.5) > settings.farthestFromMiddle {
            problems.append(.offToTheSide)
        }

        if windowLength >= settings.windowSeconds * 0.8, frames.count > 1 {
            let framesPerSecond = Double(frames.count - 1) / windowLength
            if framesPerSecond < settings.slowestUsableFramesPerSecond { problems.append(.slowCamera) }
        }
        return problems
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
