//
//  SignTaughtSigns.swift
//  ClickyCore
//
//  Sign to text, signs a person teaches Vello: their own commands, regional signs, anything the word model never
//  learned. Each example keeps two things about one signed stretch: the word model's description (its pooled vector
//  before the classifier) and the stretch's motion (both hands' shape and both wrists' place, 32 frames). A new
//  stretch is compared with every taught sign by both, and the two are combined:
//
//  - each taught sign's distance is its nearest stored example: cosine distance of descriptions, and dynamic time
//    warping (DTW) of the motions;
//  - the sign read is the one with the lowest sum of the two distances z-scored across the taught signs;
//  - how clear-cut it is: (description distance / the nearest other sign's) × (DTW distance / the nearest other
//    sign's). Under `SignTaughtSignBars.acceptRatioBar` it is read; over it, when the nearest description is still
//    under `offerDistanceBar`, it is a close call and the top 3 are offered as an unsure reading; otherwise no taught
//    sign matched.
//
//  Measured (Tools/signs/studio/teach/teach2.py, ~/sign-data/access/teach/results-round2.md): on signs the model never
//  learned (Indian signs read with the American model's descriptions), 3 examples of each of 20 signs read 87.6%
//  right with 10% of the same person's untaught signs accepted (93.4% with 50 signs); the description alone gave
//  81.2%, DTW alone 81.2%. The bars come from the same measurements, chosen leave-one-signer-out. Pure Foundation.
//

import Foundation

// MARK: - What is kept about one stretch

/// One signed stretch, as taught signs see it.
public struct SignTaughtSignQuery: Equatable, Codable, Sendable {
    /// The word model's description vector (empty when there was no word model).
    public var description: [Float]
    /// `SignTaughtSignMotion.frameCount × featuresPerFrame` numbers, row-major (`SignTaughtSignMotion.sequence`).
    public var motion: [Float]

    public init(description: [Float], motion: [Float]) {
        self.description = description
        self.motion = motion
    }

    public var isUsable: Bool {
        !description.isEmpty && motion.count == SignTaughtSignMotion.frameCount * SignTaughtSignMotion.featuresPerFrame
    }
}

public struct SignTaughtSignExample: Equatable, Codable, Sendable {
    /// The word or command it means, as the person named it ("scroll up").
    public var label: String
    public var query: SignTaughtSignQuery
    public var addedAt: Date
    /// True when it was stored from a correction of a reading, not while teaching.
    public var fromCorrection: Bool

    public init(label: String, query: SignTaughtSignQuery, addedAt: Date, fromCorrection: Bool) {
        self.label = label
        self.query = query
        self.addedAt = addedAt
        self.fromCorrection = fromCorrection
    }
}

// MARK: - The motion, with no model

public enum SignTaughtSignMotion {
    /// Frames every stretch is resampled to before warping.
    public static let frameCount = 32
    /// Features 0–83 (both hands, joints from the wrist over hand size) and 84–87 (both wrists from the shoulders'
    /// middle over body size): SPEC section 3.
    public static let featuresPerFrame = 88
    /// The 4 wrist numbers count double against the 84 hand-shape numbers, so where the hands are matters.
    public static let wristWeight: Float = 2

    /// The stretch's features (already brought to 30 a second and cut to the frames with a hand) resampled to
    /// `frameCount` frames by straight-line interpolation in time.
    public static func sequence(of clip: SignFeatureClip) -> [Float] {
        let sourceFrameCount = min(clip.frameCount, clip.values.count / SignFeatures.featureCount)
        var out = [Float](repeating: 0, count: frameCount * featuresPerFrame)
        guard sourceFrameCount > 0 else { return out }
        for targetFrame in 0..<frameCount {
            let position = sourceFrameCount == 1 ? 0 : Double(targetFrame) * Double(sourceFrameCount - 1) / Double(frameCount - 1)
            let below = Int(position.rounded(.down))
            let above = min(below + 1, sourceFrameCount - 1)
            let fraction = Float(position - Double(below))
            for feature in 0..<featuresPerFrame {
                let weight: Float = feature >= 84 ? wristWeight : 1
                let value = clip[frame: below, feature: feature] * (1 - fraction) + clip[frame: above, feature: feature] * fraction
                out[targetFrame * featuresPerFrame + feature] = value * weight
            }
        }
        return out
    }

    /// Dynamic time warping cost of two sequences (steps right, down or diagonal; Euclidean distance per frame pair),
    /// divided by twice the frame count. 0 for identical sequences.
    public static func distance(_ first: [Float], _ second: [Float]) -> Float {
        let length = frameCount
        guard first.count == length * featuresPerFrame, second.count == length * featuresPerFrame else { return .infinity }
        var previousRow = [Float](repeating: .infinity, count: length + 1)
        var currentRow = [Float](repeating: .infinity, count: length + 1)
        previousRow[0] = 0
        for i in 1...length {
            currentRow[0] = .infinity
            for j in 1...length {
                var squared: Float = 0
                let firstStart = (i - 1) * featuresPerFrame
                let secondStart = (j - 1) * featuresPerFrame
                for feature in 0..<featuresPerFrame {
                    let difference = first[firstStart + feature] - second[secondStart + feature]
                    squared += difference * difference
                }
                currentRow[j] = squared.squareRoot() + min(previousRow[j], currentRow[j - 1], previousRow[j - 1])
            }
            swap(&previousRow, &currentRow)
        }
        return previousRow[length] / Float(2 * length)
    }
}

// MARK: - The bars

/// Fitted to the leave-one-signer-out bars measured for 5, 10, 20, 35 and 50 taught signs with 1–3 examples each
/// (~/sign-data/access/teach/bars-by-size.txt). With more taught signs, the nearest other sign is nearer for every
/// stretch, so the clear-cut ratio of an untaught sign rises too and the bar that keeps 10% of untaught signs out
/// rises with it (0.36 at 5 signs), but never past `highestAcceptRatioBar`. The closeness needed to offer guesses at
/// all tightens with more signs and more examples (more chances for an untaught sign to land near one), and keeps
/// tightening past 50 signs, down to a floor.
public enum SignTaughtSignBars {
    public static let fewestSignsMeasured = 5
    public static let mostSignsMeasured = 50
    /// The log fit overshoots the measured bars from about 20 signs on: checked with both ISL encoders and the ASL
    /// one (2 Dec 2026, ~/sign-data/access/teach-cam-lb/bar-check.md), the uncapped bar let in 11-19% of untaught signs
    /// at 35-50 signs. The highest bar that kept every measured case at or under 10% was 0.553 (INCLUDE signs in the
    /// ASL encoder, 35 signs, 2 examples each); 0.55 keeps them all under it, from 18 taught signs on.
    public static let highestAcceptRatioBar: Float = 0.55

    /// The clear-cut ratio at or under which a taught sign is read.
    public static func acceptRatioBar(taughtSignCount: Int) -> Float {
        let signs = Double(min(max(taughtSignCount, fewestSignsMeasured), mostSignsMeasured))
        return min(Float(0.111 + 0.154 * log(signs)), highestAcceptRatioBar)
    }

    /// With fewer than 10 taught signs the clear-cut ratio alone is not enough: it is relative (nearest against next
    /// nearest), so a stretch far from every taught sign can still be "clearly" nearest one of them (2 Dec 2026: an
    /// untaught "pocket" read as the taught "white" with 3 taught signs). A clear read then also needs the chosen sign's
    /// description distance at or under this bar: 0.33 under 5 signs, 0.40 from 5 to 9, each lowered by
    /// 0.0273 × ln(examples per sign) (0.30 / 0.37 at 3 examples); no bar from 10 signs on, where the ratio alone kept
    /// untaught signs at or under 10%. Measured with Tools/signs/studio/teach/teach4.py (INCLUDE signers in the ASL
    /// encoder, fresh episodes): untaught accepted 8.9% / 9.9% at 3 signs with 1 / 3 examples (12.9% / 14.8% without
    /// the bar), 7.4% / 8.2% at 5, 7.4% / 9.7% at 7; right reads 77.0% / 87.3% at 3 signs (83.7% / 91.4% without).
    public static let signCountFromWhichTheRatioAloneIsEnough = 10

    public static func nearestDescriptionBar(taughtSignCount: Int, examplesPerSign: Double) -> Float? {
        guard taughtSignCount < signCountFromWhichTheRatioAloneIsEnough else { return nil }
        let loweredForMoreExamples = 0.0273 * log(max(examplesPerSign, 1))
        let bar = taughtSignCount < fewestSignsMeasured ? 0.33 : 0.40
        return Float(bar - loweredForMoreExamples)
    }

    /// The description distance at or under which a close call is offered as an unsure reading.
    public static func offerDistanceBar(taughtSignCount: Int, examplesPerSign: Double) -> Float {
        let signs = Double(max(taughtSignCount, fewestSignsMeasured))
        let examples = max(examplesPerSign, 1)
        return Float(max(0.05, 0.2408 - 0.037 * log(signs) - 0.0162 * log(examples)))
    }
}

// MARK: - The store

/// Every taught example for one sign language, in the order taught. Saved as JSON in the app's data folder.
public struct SignTaughtSignStore: Equatable, Codable, Sendable {
    public var language: SignLanguage
    public private(set) var examples: [SignTaughtSignExample]

    public init(language: SignLanguage, examples: [SignTaughtSignExample] = []) {
        self.language = language
        self.examples = examples
    }

    /// The taught signs, each once, in the order first taught.
    public var labels: [String] {
        var seen = Set<String>()
        return examples.compactMap { example in seen.insert(example.label).inserted ? example.label : nil }
    }

    public var taughtSignCount: Int { labels.count }
    public var isEmpty: Bool { examples.isEmpty }

    public func exampleCount(for label: String) -> Int {
        examples.filter { $0.label == label }.count
    }

    public var examplesPerSign: Double {
        taughtSignCount == 0 ? 0 : Double(examples.count) / Double(taughtSignCount)
    }

    /// Adds one example; one without a description or motion is not kept (returns false).
    @discardableResult
    public mutating func add(label: String, query: SignTaughtSignQuery, at date: Date = Date(), fromCorrection: Bool = false) -> Bool {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty, query.isUsable else { return false }
        if let first = examples.first, first.query.description.count != query.description.count { return false }
        examples.append(SignTaughtSignExample(label: trimmedLabel, query: query, addedAt: date, fromCorrection: fromCorrection))
        return true
    }

    public mutating func remove(label: String) {
        examples.removeAll { $0.label == label }
    }

    public mutating func removeAll() {
        examples.removeAll()
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decoded(from data: Data) throws -> SignTaughtSignStore {
        try JSONDecoder().decode(SignTaughtSignStore.self, from: data)
    }
}

// MARK: - Matching

public enum SignTaughtSignMatch: Equatable, Sendable {
    /// Clear-cut: this taught sign, then the next best (at most 3 in all).
    case clear(guesses: [SignWordGuess])
    /// Something taught is near but it is a close call: the best 3, most likely first.
    case closeCall(guesses: [SignWordGuess])
    case noMatch
}

public struct SignTaughtSignMatcher: Equatable, Sendable {
    public let store: SignTaughtSignStore
    public static let guessesOffered = 3

    public init(store: SignTaughtSignStore) {
        self.store = store
    }

    public var isEmpty: Bool { store.isEmpty }

    /// Per taught sign (in `store.labels` order): the nearest example's description distance and DTW distance.
    public func distances(to query: SignTaughtSignQuery) -> [(label: String, description: Float, motion: Float)] {
        let queryNorm = Self.norm(query.description)
        var nearest: [String: (description: Float, motion: Float)] = [:]
        for example in store.examples {
            let descriptionDistance = 1 - Self.dot(query.description, example.query.description) / max(queryNorm * Self.norm(example.query.description), 1e-9)
            let motionDistance = SignTaughtSignMotion.distance(query.motion, example.query.motion)
            let current = nearest[example.label] ?? (.infinity, .infinity)
            nearest[example.label] = (min(current.description, descriptionDistance), min(current.motion, motionDistance))
        }
        return store.labels.map { label in (label, nearest[label]!.description, nearest[label]!.motion) }
    }

    public func match(_ query: SignTaughtSignQuery) -> SignTaughtSignMatch {
        guard query.isUsable, !store.isEmpty, query.description.count == store.examples[0].query.description.count else { return .noMatch }
        let perSign = distances(to: query)
        let descriptionScores = Self.zScores(perSign.map { $0.description })
        let motionScores = Self.zScores(perSign.map { $0.motion })
        let combined = zip(descriptionScores, motionScores).map { $0 + $1 }
        let order = combined.indices.sorted { combined[$0] != combined[$1] ? combined[$0] < combined[$1] : $0 < $1 }

        // A share for each guess (a softmax of minus the combined score): only for ordering and the panel, not a
        // calibrated probability.
        let largest = order.map { -combined[$0] }.max() ?? 0
        let weights = order.map { exp(Double(-combined[$0] - largest)) }
        let total = weights.reduce(0, +)
        let guesses = zip(order, weights).prefix(Self.guessesOffered).map { index, weight in
            SignWordGuess(label: perSign[index].label, probability: Float(weight / max(total, 1e-12)))
        }

        let best = order[0]
        let clearCutRatio = Self.ratio(perSign.map { $0.description }, best) * Self.ratio(perSign.map { $0.motion }, best)
        let chosenSignIsNearEnough = SignTaughtSignBars.nearestDescriptionBar(
            taughtSignCount: perSign.count, examplesPerSign: store.examplesPerSign
        ).map { perSign[best].description <= $0 } ?? true
        if perSign.count >= 2, clearCutRatio <= SignTaughtSignBars.acceptRatioBar(taughtSignCount: perSign.count), chosenSignIsNearEnough {
            return .clear(guesses: guesses)
        }
        let nearestDescription = perSign.map { $0.description }.min() ?? .infinity
        if nearestDescription <= SignTaughtSignBars.offerDistanceBar(taughtSignCount: perSign.count, examplesPerSign: store.examplesPerSign) {
            return .closeCall(guesses: guesses)
        }
        return .noMatch
    }

    /// The reading once taught signs have had their say: a clear taught sign wins over the dictionary and
    /// finger-spelling; a close call is an unsure reading with the top 3 taught signs unless the dictionary read a
    /// word or a spelled word itself; no match leaves the dictionary's reading as it was.
    public func reading(dictionaryToken: SignToken?, query: SignTaughtSignQuery) -> (token: SignToken?, taughtSignWon: Bool) {
        switch match(query) {
        case .clear(let guesses):
            return (.word(guesses: guesses), true)
        case .closeCall(let guesses):
            switch dictionaryToken {
            case .word?, .spelled?: return (dictionaryToken, false)
            case .unclear?, nil: return (.unclear(guesses: guesses), true)
            }
        case .noMatch:
            return (dictionaryToken, false)
        }
    }

    // MARK: Arithmetic

    static func dot(_ first: [Float], _ second: [Float]) -> Float {
        var total: Float = 0
        for index in 0..<min(first.count, second.count) { total += first[index] * second[index] }
        return total
    }

    static func norm(_ values: [Float]) -> Float { dot(values, values).squareRoot() }

    /// Each value minus the mean, over the standard deviation (all zeros when they are all the same).
    static func zScores(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        let mean = values.reduce(0, +) / Float(values.count)
        let spread = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)).squareRoot()
        return values.map { ($0 - mean) / max(spread, 1e-9) }
    }

    /// The value at `index` over the smallest of the others: 1 when there are no others, or when the nearest other
    /// is as near as can be (two signs the same by this measure tell nothing apart).
    static func ratio(_ values: [Float], _ index: Int) -> Float {
        let others = values.enumerated().filter { $0.offset != index }.map { $0.element }
        guard let nearestOther = others.min(), nearestOther > 1e-6 else { return 1 }
        return values[index] / nearestOther
    }
}

// MARK: - Starter commands and the teaching walk-through

public enum SignStarterCommands {
    /// What "Teach Vello your commands" walks through.
    public static let words: [String] = [
        "open", "close", "scroll up", "scroll down", "click", "type", "send", "yes", "no", "stop",
        "help", "search", "back", "next", "delete", "copy", "paste", "save", "again", "done"
    ]
    /// Examples of each: 3 (5 measured no better, on too few signers to trust).
    public static let examplesPerWord = 3
}

/// Where the person is in teaching a list of words, a few examples each. Pure: the app feeds it each example taken.
public struct SignCommandTeachingSession: Equatable, Sendable {
    public let words: [String]
    public let examplesPerWord: Int
    public private(set) var wordIndex = 0
    public private(set) var examplesTakenForThisWord = 0
    public private(set) var wordsTaught: [String] = []

    public init(words: [String] = SignStarterCommands.words, examplesPerWord: Int = SignStarterCommands.examplesPerWord) {
        self.words = words
        self.examplesPerWord = max(examplesPerWord, 1)
    }

    public var isFinished: Bool { wordIndex >= words.count }
    public var currentWord: String? { isFinished ? nil : words[wordIndex] }

    /// 0–1 over every example of every word.
    public var progress: Double {
        guard !words.isEmpty else { return 1 }
        let examplesDone = min(wordIndex, words.count) * examplesPerWord + (isFinished ? 0 : examplesTakenForThisWord)
        return Double(examplesDone) / Double(words.count * examplesPerWord)
    }

    /// One example of the current word was kept.
    public mutating func exampleTaken() {
        guard let word = currentWord else { return }
        examplesTakenForThisWord += 1
        if examplesTakenForThisWord >= examplesPerWord {
            wordsTaught.append(word)
            moveToNextWord()
        }
    }

    /// Leaves the current word out (examples already kept for it stay).
    public mutating func skipWord() {
        guard !isFinished else { return }
        moveToNextWord()
    }

    private mutating func moveToNextWord() {
        wordIndex += 1
        examplesTakenForThisWord = 0
    }

    /// What the panel says.
    public var instruction: String {
        guard let word = currentWord else {
            return wordsTaught.isEmpty ? "No signs taught." : "Done: \(wordsTaught.count) signs taught. Sign them any time."
        }
        return "Sign \u{201C}\(word)\u{201D}, then rest your hands (\(examplesTakenForThisWord + 1) of \(examplesPerWord))"
    }

    public var wordCountLine: String {
        isFinished ? "\(words.count) of \(words.count) words" : "Word \(wordIndex + 1) of \(words.count)"
    }
}
