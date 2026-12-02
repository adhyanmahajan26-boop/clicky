import Foundation
import Testing
@testable import ClickyCore

/// Signs a person teaches: the motion and its warping, the bars, the store, the matcher, the teaching walk-through,
/// and the live reader using them.
struct SignTaughtSignsTests {
    // MARK: Made-up examples

    private static let descriptionWidth = 8

    private static func basis(_ index: Int, plus extra: [Int: Float] = [:]) -> [Float] {
        var vector = [Float](repeating: 0, count: descriptionWidth)
        vector[index] = 1
        for (otherIndex, amount) in extra { vector[otherIndex] += amount }
        return vector
    }

    /// Every frame the same: feature 0 is `level`.
    private static func flatMotion(level: Float) -> [Float] {
        var motion = [Float](repeating: 0, count: SignTaughtSignMotion.frameCount * SignTaughtSignMotion.featuresPerFrame)
        for frame in 0..<SignTaughtSignMotion.frameCount { motion[frame * SignTaughtSignMotion.featuresPerFrame] = level }
        return motion
    }

    private static func query(_ description: [Float], level: Float) -> SignTaughtSignQuery {
        SignTaughtSignQuery(description: description, motion: flatMotion(level: level))
    }

    /// Five signs, each with its own description direction and motion level, `examples` examples each.
    private static func fiveSignStore(examples: Int = 3) -> SignTaughtSignStore {
        var store = SignTaughtSignStore(language: .asl)
        for (index, label) in ["open", "close", "yes", "no", "stop"].enumerated() {
            for _ in 0..<examples {
                store.add(label: label, query: query(basis(index), level: Float(index)), at: Date(timeIntervalSince1970: 0))
            }
        }
        return store
    }

    // MARK: Motion

    @Test func motionIsResampledToItsFrameCountWithTheWristsCountingDouble() {
        let frameCount = 10
        var values = [Float](repeating: 0, count: frameCount * SignFeatures.featureCount)
        for frame in 0..<frameCount {
            values[frame * SignFeatures.featureCount] = Float(frame)  // a hand joint, rising
            values[frame * SignFeatures.featureCount + 84] = 0.5  // the right wrist across
        }
        let clip = SignFeatureClip(frameCount: frameCount, values: values, handSize: 1, bodySize: 1, handSizeIsDegenerate: false)
        let motion = SignTaughtSignMotion.sequence(of: clip)
        #expect(motion.count == SignTaughtSignMotion.frameCount * SignTaughtSignMotion.featuresPerFrame)
        #expect(motion[0] == 0)
        #expect(abs(motion[(SignTaughtSignMotion.frameCount - 1) * SignTaughtSignMotion.featuresPerFrame] - 9) < 1e-5)
        #expect(motion[84] == 1.0)  // 0.5 doubled
    }

    @Test func warpingIsZeroForTheSameMotionAndForgivesADifferentPace() {
        let rising = (0..<SignTaughtSignMotion.frameCount).flatMap { frame -> [Float] in
            var row = [Float](repeating: 0, count: SignTaughtSignMotion.featuresPerFrame)
            row[0] = min(Float(frame) / 16, 1)
            return row
        }
        let risingFaster = (0..<SignTaughtSignMotion.frameCount).flatMap { frame -> [Float] in
            var row = [Float](repeating: 0, count: SignTaughtSignMotion.featuresPerFrame)
            row[0] = min(Float(frame) / 8, 1)
            return row
        }
        let falling = Array(rising.reversed())
        #expect(SignTaughtSignMotion.distance(rising, rising) == 0)
        #expect(SignTaughtSignMotion.distance(rising, risingFaster) < SignTaughtSignMotion.distance(rising, falling))
        #expect(SignTaughtSignMotion.distance(rising, [1, 2, 3]) == .infinity)
    }

    // MARK: Bars

    @Test func theClearCutBarFollowsTheMeasuredBarsAndStopsAtFiftySigns() {
        #expect(abs(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 10) - 0.466) < 0.002)
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 5) < SignTaughtSignBars.acceptRatioBar(taughtSignCount: 10))
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 10) < SignTaughtSignBars.acceptRatioBar(taughtSignCount: 20))
        // From 18 signs on it is held at the highest bar that kept every measured case at 10% untaught or under.
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 20) == SignTaughtSignBars.highestAcceptRatioBar)
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 50) == 0.55)
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 50) == SignTaughtSignBars.acceptRatioBar(taughtSignCount: 400))
        #expect(SignTaughtSignBars.acceptRatioBar(taughtSignCount: 1) == SignTaughtSignBars.acceptRatioBar(taughtSignCount: 5))
    }

    @Test func theCloseCallBarTightensWithMoreSignsAndMoreExamplesDownToAFloor() {
        let twentySignsThreeEach = SignTaughtSignBars.offerDistanceBar(taughtSignCount: 20, examplesPerSign: 3)
        #expect(abs(twentySignsThreeEach - 0.1121) < 0.002)
        #expect(SignTaughtSignBars.offerDistanceBar(taughtSignCount: 50, examplesPerSign: 3) < twentySignsThreeEach)
        #expect(SignTaughtSignBars.offerDistanceBar(taughtSignCount: 20, examplesPerSign: 6) < twentySignsThreeEach)
        #expect(SignTaughtSignBars.offerDistanceBar(taughtSignCount: 200, examplesPerSign: 3)
                < SignTaughtSignBars.offerDistanceBar(taughtSignCount: 50, examplesPerSign: 3))
        #expect(SignTaughtSignBars.offerDistanceBar(taughtSignCount: 1_000_000, examplesPerSign: 100) == 0.05)
    }

    @Test func aSmallBookAlsoNeedsTheChosenSignNearEnoughUntilTenSigns() throws {
        let threeSignsOneExample = try #require(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 3, examplesPerSign: 1))
        let threeSignsThreeEach = try #require(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 3, examplesPerSign: 3))
        let fiveSignsOneExample = try #require(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 5, examplesPerSign: 1))
        let nineSignsThreeEach = try #require(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 9, examplesPerSign: 3))
        #expect(abs(threeSignsOneExample - 0.33) < 0.001)
        #expect(abs(threeSignsThreeEach - 0.30) < 0.001)
        #expect(abs(fiveSignsOneExample - 0.40) < 0.001)
        #expect(abs(nineSignsThreeEach - 0.37) < 0.001)
        #expect(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 10, examplesPerSign: 1) == nil)
        #expect(SignTaughtSignBars.nearestDescriptionBar(taughtSignCount: 40, examplesPerSign: 3) == nil)
    }

    /// The 2 Dec "pocket" read as the taught "white": with three taught signs, a stretch whose motion is like one of
    /// them but whose description is far from all of them was clear-cut by the ratio alone.
    @Test func withThreeTaughtSignsAStretchFarFromAllOfThemIsNotReadEvenWhenItsMotionMatches() {
        var store = SignTaughtSignStore(language: .asl)
        for (index, label) in ["white", "this", "help"].enumerated() {
            for _ in 0..<3 { store.add(label: label, query: Self.query(Self.basis(index), level: Float(index))) }
        }
        let matcher = SignTaughtSignMatcher(store: store)
        // Description 0.6 toward "white" and 0.8 elsewhere: cosine distance 0.4, over the 0.30 bar for 3 signs × 3.
        var farDescription = Self.basis(0)
        farDescription[0] = 0.6
        farDescription[7] = 0.8
        #expect(matcher.match(Self.query(farDescription, level: 0)) == .noMatch)
        // The same motion with a description near "white" is still read clearly.
        guard case .clear(let guesses) = matcher.match(Self.query(Self.basis(0, plus: [7: 0.05]), level: 0)) else {
            Issue.record("expected a clear reading")
            return
        }
        #expect(guesses.first?.label == "white")
    }

    // MARK: Store

    @Test func theStoreKeepsSignsInTeachingOrderAndRefusesUnusableExamples() throws {
        var store = fiveSignStoreWithOneExtra()
        #expect(store.labels == ["open", "close", "yes", "no", "stop"])
        #expect(store.exampleCount(for: "open") == 4)
        let blankLabelKept = store.add(label: "  ", query: Self.query(Self.basis(0), level: 0))
        let noDescriptionKept = store.add(label: "go", query: SignTaughtSignQuery(description: [], motion: Self.flatMotion(level: 0)))
        let otherWidthKept = store.add(label: "go", query: SignTaughtSignQuery(description: [1, 0], motion: Self.flatMotion(level: 0)))
        #expect(!blankLabelKept && !noDescriptionKept && !otherWidthKept)
        #expect(store.examples.count == 16)
        store.remove(label: "open")
        #expect(store.labels == ["close", "yes", "no", "stop"])
        let reloaded = try SignTaughtSignStore.decoded(from: store.encoded())
        #expect(reloaded == store)
    }

    private func fiveSignStoreWithOneExtra() -> SignTaughtSignStore {
        var store = Self.fiveSignStore()
        store.add(label: "open", query: Self.query(Self.basis(0), level: 0), fromCorrection: true)
        return store
    }

    // MARK: Matching

    @Test func aStretchLikeOneTaughtSignIsReadClearly() {
        let matcher = SignTaughtSignMatcher(store: Self.fiveSignStore())
        let match = matcher.match(Self.query(Self.basis(2, plus: [7: 0.05]), level: 2.02))
        guard case .clear(let guesses) = match else {
            Issue.record("expected a clear reading, got \(match)")
            return
        }
        #expect(guesses.first?.label == "yes")
        #expect(guesses.count == 3)
    }

    @Test func aStretchBetweenTwoTaughtSignsIsACloseCallWithBothOffered() {
        var store = SignTaughtSignStore(language: .asl)
        let close = Self.basis(0, plus: [3: 0.25])
        for _ in 0..<3 {
            store.add(label: "open", query: Self.query(Self.basis(0), level: 0))
            store.add(label: "close", query: Self.query(close, level: 0))
            store.add(label: "yes", query: Self.query(Self.basis(4), level: 5))
            store.add(label: "no", query: Self.query(Self.basis(5), level: 6))
            store.add(label: "stop", query: Self.query(Self.basis(6), level: 7))
        }
        let match = SignTaughtSignMatcher(store: store).match(Self.query(Self.basis(0, plus: [3: 0.12]), level: 0))
        guard case .closeCall(let guesses) = match else {
            Issue.record("expected a close call, got \(match)")
            return
        }
        #expect(Set(guesses.prefix(2).map(\.label)) == ["open", "close"])
        #expect(guesses.count == 3)
    }

    @Test func aStretchLikeNoTaughtSignMatchesNothing() {
        let matcher = SignTaughtSignMatcher(store: Self.fiveSignStore())
        #expect(matcher.match(Self.query(Self.basis(7), level: 20)) == .noMatch)
        #expect(SignTaughtSignMatcher(store: SignTaughtSignStore(language: .asl)).match(Self.query(Self.basis(0), level: 0)) == .noMatch)
    }

    @Test func oneTaughtSignIsNeverReadClearlyHavingNothingToBeTellingApartFrom() {
        var store = SignTaughtSignStore(language: .asl)
        store.add(label: "open", query: Self.query(Self.basis(0), level: 0))
        let match = SignTaughtSignMatcher(store: store).match(Self.query(Self.basis(0), level: 0))
        #expect(match == .closeCall(guesses: [SignWordGuess(label: "open", probability: 1)]))
    }

    @Test func aClearTaughtSignWinsAndACloseCallOnlyFillsInForTheDictionary() {
        let matcher = SignTaughtSignMatcher(store: Self.fiveSignStore())
        let dictionaryWord = SignToken.word(guesses: [SignWordGuess(label: "hello", probability: 0.97)])

        let clear = matcher.reading(dictionaryToken: dictionaryWord, query: Self.query(Self.basis(1), level: 1))
        #expect(clear.taughtSignWon)
        #expect(clear.token?.text == "close")

        let unrelated = matcher.reading(dictionaryToken: dictionaryWord, query: Self.query(Self.basis(7), level: 20))
        #expect(!unrelated.taughtSignWon)
        #expect(unrelated.token == dictionaryWord)

        var nearPair = SignTaughtSignStore(language: .asl)
        for _ in 0..<3 {
            nearPair.add(label: "open", query: Self.query(Self.basis(0), level: 0))
            nearPair.add(label: "close", query: Self.query(Self.basis(0, plus: [3: 0.25]), level: 0))
            nearPair.add(label: "yes", query: Self.query(Self.basis(4), level: 5))
        }
        let between = Self.query(Self.basis(0, plus: [3: 0.12]), level: 0)
        let closeCallMatcher = SignTaughtSignMatcher(store: nearPair)
        #expect(closeCallMatcher.reading(dictionaryToken: dictionaryWord, query: between).token == dictionaryWord)
        let unsure = closeCallMatcher.reading(dictionaryToken: nil, query: between)
        #expect(unsure.taughtSignWon)
        guard case .unclear(let guesses)? = unsure.token else {
            Issue.record("expected an unsure reading, got \(String(describing: unsure.token))")
            return
        }
        #expect(guesses.count == 3)
    }

    // MARK: Teaching walk-through

    @Test func teachingWalksThroughEveryWordThreeTimes() {
        var session = SignCommandTeachingSession()
        #expect(session.words.count == 20)
        #expect(session.currentWord == "open")
        #expect(session.instruction.contains("(1 of 3)"))
        session.exampleTaken()
        session.exampleTaken()
        #expect(session.currentWord == "open")
        session.exampleTaken()
        #expect(session.currentWord == "close")
        #expect(session.wordsTaught == ["open"])
        session.skipWord()
        #expect(session.currentWord == "scroll up")
        #expect(abs(session.progress - 6.0 / 60.0) < 1e-9)
        for _ in 0..<(18 * 3) { session.exampleTaken() }
        #expect(session.isFinished)
        #expect(session.progress == 1)
        #expect(session.wordsTaught.count == 19)
        #expect(session.instruction.hasPrefix("Done: 19 signs taught"))
    }

    // MARK: The live reader with taught signs

    final class DescribingScorer: SignStretchScoring, SignDescribingScoring {
        var wordModelFrameCount: Int? = 96
        var wordLabels = ["hello", "thankyou"]
        var spellingModelFrameCount: Int? = nil
        var spellingModelKind: SignSpellingModelKind = .movingLetters
        var spellingCharacters: [String] = []
        var leastWordProbabilityOverride: Float?

        /// Flat scores: the dictionary is never sure.
        func wordScores(features: [Float], mask: [Float]) throws -> [Float] { [0, 0] }
        func spellingScores(features: [Float], mask: [Float]) throws -> [Float] { [] }

        /// A direction from where the right wrist is across.
        func wordDescription(features: [Float], mask: [Float]) throws -> [Float] {
            let across = features[SignFeatures.rightWristFeaturesStart]
            return [cos(across * 3), sin(across * 3), 0.1]
        }
    }

    private static func job(wristX: Float, frames: Int = 30) -> SignStretchJob {
        var landmarkFrames: [SignLandmarkFrame] = []
        for frameNumber in 0..<frames {
            var frame = SignLandmarkFrame()
            frame[SignBodyPoint.leftShoulder] = SignLandmarkPoint(x: 0.6, y: 0.45, confidence: 0.9)
            frame[SignBodyPoint.rightShoulder] = SignLandmarkPoint(x: 0.4, y: 0.45, confidence: 0.9)
            for (jointNumber, joint) in HandJoint.allCases.enumerated() {
                let offset = Float(jointNumber) * 0.002
                let bob: Float = frameNumber % 2 == 1 ? 0.01 : 0
                frame.setHandJoint(side: .right, joint: joint, point: SignLandmarkPoint(x: wristX + offset, y: 0.5 - offset - bob, confidence: 0.9))
            }
            landmarkFrames.append(frame)
        }
        return SignStretchJob(readerIdentifier: UUID(), sequenceNumber: 0, frames: landmarkFrames,
                              frameTimes: (0..<frames).map { Double($0) / 30 }, pictureWidth: 1280, pictureHeight: 720)
    }

    @Test func theLiveReaderKeepsWhatTeachingNeedsAndReadsATaughtSign() throws {
        let scorer = DescribingScorer()
        let settings = SignReadingSettings()
        var store = SignTaughtSignStore(language: .asl)
        for (label, wristX) in [("open", Float(0.3)), ("close", Float(0.5)), ("stop", Float(0.7))] {
            for _ in 0..<3 {
                let taught = SignLiveReader.read(Self.job(wristX: wristX), scoring: scorer, settings: settings, keepsTaughtSignQuery: true)
                let query = try #require(taught.taughtSignQuery)
                let kept = store.add(label: label, query: query)
                #expect(kept)
            }
        }
        let plain = SignLiveReader.read(Self.job(wristX: 0.3), scoring: scorer, settings: settings)
        #expect(plain.taughtSignQuery == nil)
        #expect(plain.token?.text != "open")

        let read = SignLiveReader.read(Self.job(wristX: 0.3), scoring: scorer, settings: settings, taughtSigns: SignTaughtSignMatcher(store: store))
        #expect(read.taughtSignWon)
        #expect(read.token?.text == "open")
    }
}
