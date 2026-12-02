import Foundation
import Testing
@testable import ClickyCore

/// Sign to text: cutting a run of signs made without resting into signs (`SignRunSplitter`).
struct SignRunsTests {
    // MARK: Made-up features

    /// A feature clip of `wristAcrossPlaces.count` frames: the right hand seen in each frame whose place is not nil,
    /// its wrist that far across (body sizes) and its joints in a fixed shape.
    private static func featureClip(wristAcrossPlaces: [Float?]) -> SignFeatureClip {
        let featureCount = SignFeatures.featureCount
        var values = [Float](repeating: 0, count: wristAcrossPlaces.count * featureCount)
        for (frameIndex, wristAcross) in wristAcrossPlaces.enumerated() {
            guard let wristAcross else { continue }
            let rowStart = frameIndex * featureCount
            for jointNumber in 0..<21 {
                values[rowStart + SignFeatures.rightHandFeaturesStart + 2 * jointNumber] = Float(jointNumber) * 0.05
                values[rowStart + SignFeatures.rightHandFeaturesStart + 2 * jointNumber + 1] = -Float(jointNumber) * 0.05
            }
            values[rowStart + SignFeatures.rightWristFeaturesStart] = wristAcross
            values[rowStart + SignFeatures.rightWristFeaturesStart + 1] = 0.5
            values[rowStart + SignFeatures.rightHandSeenFeature] = 1
            values[rowStart + SignFeatures.bothShouldersSeenFeature] = 1
        }
        return SignFeatureClip(frameCount: wristAcrossPlaces.count, values: values, handSize: 0.05, bodySize: 0.2, handSizeIsDegenerate: false)
    }

    private static func guesses(_ label: String, _ probability: Float) -> [SignWordGuess] {
        [SignWordGuess(label: label, probability: probability), SignWordGuess(label: "other", probability: 1 - probability)]
    }

    // MARK: Hand speed and cut places

    @Test func handSpeedIsHowFarTheWristMovedBetweenFramesWithTheHandSeen() {
        let clip = Self.featureClip(wristAcrossPlaces: [0, 0.1, 0.3, nil, 0.3])
        let speeds = SignRunSplitter.handSpeeds(of: clip)
        #expect(speeds.count == 5)
        #expect(speeds[0] == 0)
        #expect(abs(speeds[1] - 0.1) < 1e-6)
        #expect(abs(speeds[2] - 0.2) < 1e-6)
        // A frame without the hand, and the frame after it, have nothing to compare.
        #expect(speeds[3] == 0)
        #expect(speeds[4] == 0)
    }

    @Test func cutPlacesAreTheStartTheEndAndWhereTheHandsSlowDownMost() {
        // Fast, slow at frame 10, fast, slow at frame 25, fast.
        var speeds = [Double](repeating: 1, count: 36)
        for frameIndex in 8...12 { speeds[frameIndex] = 0.2 }
        speeds[10] = 0
        for frameIndex in 23...27 { speeds[frameIndex] = 0.3 }
        speeds[25] = 0.1
        let settings = SignRunSettings(speedSmoothingFrames: 1, fewestFramesBetweenCuts: 3)
        #expect(SignRunSplitter.cutPlaces(speeds: speeds, settings: settings) == [0, 10, 25, 36])
    }

    @Test func cutPlacesTooCloseTogetherKeepTheSlowerOne() {
        var speeds = [Double](repeating: 1, count: 30)
        speeds[10] = 0.5
        speeds[12] = 0.1
        let settings = SignRunSettings(speedSmoothingFrames: 1, fewestFramesBetweenCuts: 4)
        #expect(SignRunSplitter.cutPlaces(speeds: speeds, settings: settings) == [0, 12, 30])
    }

    @Test func cutPlacesAreCappedAtTheSlowest() {
        var speeds = [Double](repeating: 1, count: 60)
        for (rank, frameIndex) in [10, 20, 30, 40, 50].enumerated() { speeds[frameIndex] = Double(rank) * 0.1 }
        let settings = SignRunSettings(speedSmoothingFrames: 1, fewestFramesBetweenCuts: 3, mostCutPlaces: 2)
        #expect(SignRunSplitter.cutPlaces(speeds: speeds, settings: settings) == [0, 10, 20, 60])
    }

    // MARK: Choosing pieces

    /// Reads a piece as the word whose span (in frames) it matches: `spans` maps a word to the frames it was signed in;
    /// a piece mostly inside one span reads as that word at `sureProbability`, anything else at 0.3.
    private static func reader(spans: [(word: String, frames: Range<Int>)], sureProbability: Float = 0.99) -> (Int, Int) -> [SignWordGuess]? {
        { startFrame, endFrame in
            for span in spans {
                let overlap = max(0, min(endFrame, span.frames.upperBound) - max(startFrame, span.frames.lowerBound))
                if Double(overlap) >= 0.8 * Double(endFrame - startFrame) && Double(overlap) >= 0.8 * Double(span.frames.count) {
                    return guesses(span.word, sureProbability)
                }
            }
            return guesses("unsure", 0.3)
        }
    }

    @Test func aRunOfThreeSignsIsCutIntoThreeWordsInOrder() {
        let settings = SignRunSettings()
        let pieces = SignRunSplitter.pieces(
            cutPlaces: [0, 15, 30, 45, 66, 80, 96],
            longestFrames: 96,
            settings: settings,
            leastWordProbability: 0.95,
            readPiece: Self.reader(spans: [("hello", 0..<30), ("thankyou", 30..<66), ("please", 66..<96)])
        )
        #expect(pieces.map { $0.topLabel } == ["hello", "thankyou", "please"])
        #expect(pieces.map { $0.startFrame } == [0, 30, 66])
        #expect(pieces.map { $0.endFrame } == [30, 66, 96])
    }

    @Test func piecesUnderTheThresholdAreNeverWords() {
        let pieces = SignRunSplitter.pieces(
            cutPlaces: [0, 30, 60],
            longestFrames: 96,
            settings: SignRunSettings(),
            leastWordProbability: 0.95,
            readPiece: Self.reader(spans: [("hello", 0..<30), ("thankyou", 30..<60)], sureProbability: 0.9)
        )
        #expect(pieces.isEmpty)
    }

    @Test func piecesShorterOrLongerThanASignAreNeverRead() {
        var piecesAsked: [Range<Int>] = []
        _ = SignRunSplitter.pieces(
            cutPlaces: [0, 5, 40, 150],
            longestFrames: 96,
            settings: SignRunSettings(shortestSignSeconds: 0.4, longestSignSeconds: 3.2),
            leastWordProbability: 0.95
        ) { startFrame, endFrame in
            piecesAsked.append(startFrame..<endFrame)
            return nil
        }
        // 0..<5 is under 12 frames; 40..<150 and 5..<150 are over 96.
        #expect(Set(piecesAsked) == [0..<40, 5..<40])
    }

    @Test func oneSignCutInTwoWithTheSameWordIsJoinedBackIntoOne() {
        let pieces = SignRunSplitter.pieces(
            cutPlaces: [0, 20, 40],
            longestFrames: 96,
            settings: SignRunSettings(),
            leastWordProbability: 0.95
        ) { startFrame, endFrame in
            endFrame - startFrame == 20 ? Self.guesses("hello", 0.97) : Self.guesses("hello", 0.5)
        }
        #expect(pieces.count == 1)
        #expect(pieces.first?.topLabel == "hello")
        #expect(pieces.first?.startFrame == 0)
        #expect(pieces.first?.endFrame == 40)
    }

    @Test func moreSureWordsWinOverOneLongerPiece() {
        // The whole run is also read as one sure word, but two sure signs in it explain it better.
        let pieces = SignRunSplitter.pieces(
            cutPlaces: [0, 30, 60],
            longestFrames: 96,
            settings: SignRunSettings(),
            leastWordProbability: 0.95
        ) { startFrame, endFrame in
            switch (startFrame, endFrame) {
            case (0, 30): return Self.guesses("hello", 0.96)
            case (30, 60): return Self.guesses("thankyou", 0.96)
            default: return Self.guesses("please", 0.999)
            }
        }
        #expect(pieces.map { $0.topLabel } == ["hello", "thankyou"])
    }

    // MARK: A piece's own features

    @Test func aPieceIsCutToItsFramesWithAHand() throws {
        let clip = Self.featureClip(wristAcrossPlaces: [nil, 0.1, 0.2, nil, 0.3, nil, nil, 0.4])
        let piece = try #require(SignRunSplitter.piece(of: clip, startFrame: 0, endFrame: 6))
        #expect(piece.frameCount == 4)
        #expect(piece[frame: 0, feature: SignFeatures.rightWristFeaturesStart] == 0.1)
        #expect(piece[frame: 3, feature: SignFeatures.rightWristFeaturesStart] == 0.3)
        #expect(piece.bodySize == clip.bodySize)
        #expect(SignRunSplitter.piece(of: clip, startFrame: 5, endFrame: 5) == nil)
    }
}
