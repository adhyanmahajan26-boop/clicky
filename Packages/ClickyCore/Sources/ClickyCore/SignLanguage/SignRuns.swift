//
//  SignRuns.swift
//  ClickyCore
//
//  Sign to text: reading a run of signs made without the hands resting between them. People go straight from one
//  sign to the next, so one stretch (SignStretches.swift) often holds two or more signs, and the word model, which
//  learned one sign per clip, reads such a stretch as nothing sure. Here the stretch is cut into signs with the word
//  model itself: the places where the hands slow down most are the likely joins, every piece between two of them that
//  is as long as a sign is read by the word model, and the pieces it is sure of (at the same threshold that decides a
//  lone sign, so never-taught signs are no more likely to be answered) that don't overlap and give the most sure words
//  are kept, in order.
//
//  Pure Foundation: the word model comes in as a closure, so tests use made-up scores.
//

import Foundation

// MARK: - Settings

/// The numbers that decide how a stretch is cut into signs.
public struct SignRunSettings: Equatable, Sendable {
    /// A stretch shorter than this (from its first to its last frame with a hand, at 30 frames a second) is read as
    /// one sign, as before: two signs take longer.
    public var shortestStretchToSplitSeconds: Double
    /// A piece read as one sign is at least this long…
    public var shortestSignSeconds: Double
    /// …and at most this long (never more than the word model's frame count at 30 a second).
    public var longestSignSeconds: Double
    /// How many frames the hands' speed is averaged over before looking for where it is lowest.
    public var speedSmoothingFrames: Int
    /// Two places to cut are at least this many frames apart.
    public var fewestFramesBetweenCuts: Int
    /// How many cut places at most (the slowest ones are kept), so a long stretch never asks the model too often.
    public var mostCutPlaces: Int
    /// How sure the word model must be of a piece for it to count as a sign; nil uses the lone-sign threshold
    /// (`SignReadingSettings.leastWordProbability`, or the model's own).
    public var leastPieceProbability: Float?
    /// False: a stretch the word model reads as one sure word as a whole stays that word and is not looked at for a
    /// run (a lone sign's parts can look like other signs; a run of signs is seldom one sure word as a whole).
    public var looksForARunInAStretchReadAsAWord: Bool

    public init(
        shortestStretchToSplitSeconds: Double = 1.0,
        shortestSignSeconds: Double = 0.4,
        longestSignSeconds: Double = 3.2,
        speedSmoothingFrames: Int = 5,
        fewestFramesBetweenCuts: Int = 3,
        mostCutPlaces: Int = 60,
        leastPieceProbability: Float? = nil,
        looksForARunInAStretchReadAsAWord: Bool = false
    ) {
        self.shortestStretchToSplitSeconds = shortestStretchToSplitSeconds
        self.shortestSignSeconds = shortestSignSeconds
        self.longestSignSeconds = longestSignSeconds
        self.speedSmoothingFrames = speedSmoothingFrames
        self.fewestFramesBetweenCuts = fewestFramesBetweenCuts
        self.mostCutPlaces = mostCutPlaces
        self.leastPieceProbability = leastPieceProbability
        self.looksForARunInAStretchReadAsAWord = looksForARunInAStretchReadAsAWord
    }
}

// MARK: - Pieces

/// One sign found in a run: frames `startFrame..<endFrame` of the stretch's features and the word model's guesses for
/// them, most likely first.
public struct SignRunPiece: Equatable, Sendable {
    public var startFrame: Int
    public var endFrame: Int
    public var guesses: [SignWordGuess]

    public init(startFrame: Int, endFrame: Int, guesses: [SignWordGuess]) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.guesses = guesses
    }

    public var topProbability: Float { guesses.first?.probability ?? 0 }
    public var topLabel: String? { guesses.first?.label }
}

// MARK: - Splitting

public enum SignRunSplitter {
    /// Two cut places, by their index in the cut places: a piece.
    struct PlacePair: Hashable {
        var start: Int
        var end: Int
    }

    /// How fast the hands move at each frame of a stretch's features: for each hand seen in this frame and the one
    /// before, how far its wrist moved (body sizes) plus how much its shape changed (the mean move of its joints from
    /// the wrist, in hand sizes, counted a quarter). The first frame is 0.
    public static func handSpeeds(of clip: SignFeatureClip) -> [Double] {
        let frameCount = min(clip.frameCount, clip.values.count / SignFeatures.featureCount)
        guard frameCount > 1 else { return [Double](repeating: 0, count: max(frameCount, 0)) }
        var speeds = [Double](repeating: 0, count: frameCount)
        for frameIndex in 1..<frameCount {
            var speed = 0.0
            for side in SignSide.allCases {
                let seenFeature = SignFeatures.handSeenFeature(for: side)
                guard clip[frame: frameIndex, feature: seenFeature] > 0.5, clip[frame: frameIndex - 1, feature: seenFeature] > 0.5 else { continue }
                let wristStart = SignFeatures.wristFeaturesStart(for: side)
                let wristAcross = Double(clip[frame: frameIndex, feature: wristStart] - clip[frame: frameIndex - 1, feature: wristStart])
                let wristUpDown = Double(clip[frame: frameIndex, feature: wristStart + 1] - clip[frame: frameIndex - 1, feature: wristStart + 1])
                speed += (wristAcross * wristAcross + wristUpDown * wristUpDown).squareRoot()
                let handStart = SignFeatures.handFeaturesStart(for: side)
                var shapeChange = 0.0
                for jointNumber in 0..<21 {
                    let across = Double(clip[frame: frameIndex, feature: handStart + 2 * jointNumber] - clip[frame: frameIndex - 1, feature: handStart + 2 * jointNumber])
                    let upDown = Double(clip[frame: frameIndex, feature: handStart + 2 * jointNumber + 1] - clip[frame: frameIndex - 1, feature: handStart + 2 * jointNumber + 1])
                    shapeChange += (across * across + upDown * upDown).squareRoot()
                }
                speed += 0.25 * shapeChange / 21
            }
            speeds[frameIndex] = speed
        }
        return speeds
    }

    /// Where a stretch of `frameCount` frames may be cut: its start and end, and every frame where the smoothed hand
    /// speed is lowest around it (a local minimum, the earliest of equal ones), at least `fewestFramesBetweenCuts`
    /// apart (the slower one wins), at most `mostCutPlaces` of them (the slowest). Rising order.
    public static func cutPlaces(speeds: [Double], settings: SignRunSettings) -> [Int] {
        let frameCount = speeds.count
        guard frameCount > 2 else { return frameCount > 0 ? [0, frameCount] : [0] }
        let halfWindow = max(settings.speedSmoothingFrames, 1) / 2
        var smoothed = [Double](repeating: 0, count: frameCount)
        for frameIndex in 0..<frameCount {
            let low = max(0, frameIndex - halfWindow)
            let high = min(frameCount - 1, frameIndex + halfWindow)
            smoothed[frameIndex] = speeds[low...high].reduce(0, +) / Double(high - low + 1)
        }
        var minima: [Int] = []
        for frameIndex in 1..<(frameCount - 1) {
            if smoothed[frameIndex] < smoothed[frameIndex - 1] && smoothed[frameIndex] <= smoothed[frameIndex + 1] {
                minima.append(frameIndex)
            }
        }
        // Slowest first; each kept only when no slower one is too near.
        let fewestApart = max(settings.fewestFramesBetweenCuts, 1)
        var kept: [Int] = []
        for minimum in minima.sorted(by: { smoothed[$0] != smoothed[$1] ? smoothed[$0] < smoothed[$1] : $0 < $1 }) {
            if kept.count >= max(settings.mostCutPlaces, 0) { break }
            if kept.allSatisfy({ abs($0 - minimum) >= fewestApart }) && minimum >= fewestApart && frameCount - minimum >= fewestApart {
                kept.append(minimum)
            }
        }
        return [0] + kept.sorted() + [frameCount]
    }

    /// The pieces to read as signs: between cut places, `shortestSignSeconds` to `longestSignSeconds` long (and no more
    /// than `longestFrames`), each read by `readPiece` (nil when it can't be read); among those whose top word is at
    /// least `leastWordProbability`, the set that doesn't overlap with the most pieces (then the highest probabilities
    /// added up). Two pieces in a row with the same top word and less than a sign's length between them become one
    /// (one sign cut in two). In order.
    public static func pieces(
        cutPlaces: [Int],
        framesPerSecond: Double = SignFrameRate.modelFramesPerSecond,
        longestFrames: Int,
        settings: SignRunSettings,
        leastWordProbability: Float,
        readPiece: (_ startFrame: Int, _ endFrame: Int) -> [SignWordGuess]?
    ) -> [SignRunPiece] {
        guard cutPlaces.count >= 2 else { return [] }
        let shortestFrames = max(Int((settings.shortestSignSeconds * framesPerSecond).rounded()), 1)
        let longestAllowedFrames = min(Int((settings.longestSignSeconds * framesPerSecond).rounded()), max(longestFrames, 1))

        // Every piece of a sign's length between two cut places, read once.
        var guessesByPlaces: [PlacePair: [SignWordGuess]] = [:]
        for endPlace in 1..<cutPlaces.count {
            for startPlace in stride(from: endPlace - 1, through: 0, by: -1) {
                let pieceFrames = cutPlaces[endPlace] - cutPlaces[startPlace]
                if pieceFrames > longestAllowedFrames { break }
                guard pieceFrames >= shortestFrames else { continue }
                if let guesses = readPiece(cutPlaces[startPlace], cutPlaces[endPlace]), !guesses.isEmpty {
                    guessesByPlaces[PlacePair(start: startPlace, end: endPlace)] = guesses
                }
            }
        }

        // best[k]: the best choice of pieces ending at or before cut place k.
        struct Choice {
            var pieceCount = 0
            var probabilityTotal: Float = 0
            var pieces: [SignRunPiece] = []
            func isBetter(than other: Choice) -> Bool {
                pieceCount != other.pieceCount ? pieceCount > other.pieceCount : probabilityTotal > other.probabilityTotal
            }
        }
        var best = [Choice](repeating: Choice(), count: cutPlaces.count)
        for endPlace in 1..<cutPlaces.count {
            var bestHere = best[endPlace - 1]
            for startPlace in stride(from: endPlace - 1, through: 0, by: -1) {
                let places = PlacePair(start: startPlace, end: endPlace)
                guard let guesses = guessesByPlaces[places], let top = guesses.first, top.probability >= leastWordProbability else { continue }
                var candidate = best[startPlace]
                candidate.pieceCount += 1
                candidate.probabilityTotal += top.probability
                candidate.pieces.append(SignRunPiece(startFrame: cutPlaces[startPlace], endFrame: cutPlaces[endPlace], guesses: guesses))
                if candidate.isBetter(than: bestHere) { bestHere = candidate }
            }
            best[endPlace] = bestHere
        }
        return joiningRepeats(best[cutPlaces.count - 1].pieces, mostFramesBetween: shortestFrames - 1)
    }

    /// Two pieces in a row with the same top word, at most `mostFramesBetween` frames apart, are one sign cut in two:
    /// they become one piece with the surer guesses.
    static func joiningRepeats(_ pieces: [SignRunPiece], mostFramesBetween: Int) -> [SignRunPiece] {
        var joined: [SignRunPiece] = []
        for piece in pieces {
            if let last = joined.last, piece.startFrame - last.endFrame <= mostFramesBetween, last.topLabel == piece.topLabel {
                joined[joined.count - 1] = SignRunPiece(
                    startFrame: last.startFrame,
                    endFrame: piece.endFrame,
                    guesses: piece.topProbability > last.topProbability ? piece.guesses : last.guesses
                )
            } else {
                joined.append(piece)
            }
        }
        return joined
    }

    /// Frames `startFrame..<endFrame` of a stretch's features as a clip of their own, cut to run from the first to the
    /// last frame with a hand (as a stretch is before it is read); the same sizes. Nil when there is no frame left.
    public static func piece(of clip: SignFeatureClip, startFrame: Int, endFrame: Int) -> SignFeatureClip? {
        let featureCount = SignFeatures.featureCount
        let frameCount = min(clip.frameCount, clip.values.count / featureCount)
        let low = max(startFrame, 0)
        let high = min(endFrame, frameCount)
        guard high > low else { return nil }
        func hasAHand(_ frameIndex: Int) -> Bool {
            clip[frame: frameIndex, feature: SignFeatures.rightHandSeenFeature] > 0.5 || clip[frame: frameIndex, feature: SignFeatures.leftHandSeenFeature] > 0.5
        }
        var first = low
        var last = high - 1
        while first < last && !hasAHand(first) { first += 1 }
        while last > first && !hasAHand(last) { last -= 1 }
        let values = Array(clip.values[(first * featureCount)..<((last + 1) * featureCount)])
        return SignFeatureClip(
            frameCount: last - first + 1,
            values: values,
            handSize: clip.handSize,
            bodySize: clip.bodySize,
            handSizeIsDegenerate: clip.handSizeIsDegenerate
        )
    }
}
