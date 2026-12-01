//
//  SignGuessAsking.swift
//  ClickyCore
//
//  Sign to text, before a line goes anywhere: guess and ask. A line read clearly goes straight on. A line the reader
//  wasn't sure of (a sign it couldn't read, a word under `leastSureWordProbability`, or a top guess too close to the
//  next one) goes nowhere yet: its best reading is shown as a yes/no question ("Open safari?"), a no offers the next
//  reading, and only a yes sends a line on. This is the only way from a signed line to Vello, Pointer Assistant or the
//  app in front (`SignedLineGate`), so nothing that acts or speaks for the person runs on an unsure reading without
//  their yes. Pure Foundation.
//

import Foundation

// MARK: - Settings

/// When a signed line counts as unsure, and which readings are offered instead.
public struct SignAskSettings: Equatable, Sendable {
    /// A signed word whose top guess is under this is unsure. 0.5 is chosen by hand, not tuned on data yet: a word
    /// the model gives less than even odds is worth one yes.
    public var leastSureWordProbability: Float
    /// A signed word whose top guess beats the next one by less than this is unsure (two words close together).
    public var leastGapToTheNextGuess: Float
    /// A guess under this is never offered (a word as a swap, or an unclear sign's guess).
    public var leastGuessProbabilityToOffer: Float
    /// At most this many readings are offered, the best one included; after the last no, "Sign it again".
    public var mostReadingsOffered: Int

    public init(
        leastSureWordProbability: Float = 0.5,
        leastGapToTheNextGuess: Float = 0.25,
        leastGuessProbabilityToOffer: Float = 0.12,
        mostReadingsOffered: Int = 3
    ) {
        self.leastSureWordProbability = leastSureWordProbability
        self.leastGapToTheNextGuess = leastGapToTheNextGuess
        self.leastGuessProbabilityToOffer = leastGuessProbabilityToOffer
        self.mostReadingsOffered = mostReadingsOffered
    }
}

// MARK: - How sure each sign was

public enum SignTokenSureness: Equatable, Sendable {
    case sure
    /// The top word is under `leastSureWordProbability`.
    case lowConfidence
    /// The top word beats the next by less than `leastGapToTheNextGuess`.
    case closeGuesses
    /// A sign the reader couldn't read ("?").
    case unclear
}

public enum SignLineSureness {
    /// How sure one read sign was. Finger-spelling is sure: it only counts at all at a high confidence.
    public static func sureness(of token: SignToken, settings: SignAskSettings = SignAskSettings()) -> SignTokenSureness {
        switch token {
        case .spelled:
            return .sure
        case .unclear:
            return .unclear
        case .word(guesses: let guesses):
            let ordered = guesses.sorted { $0.probability > $1.probability }
            guard let topGuess = ordered.first else { return .unclear }
            if topGuess.probability < settings.leastSureWordProbability { return .lowConfidence }
            if ordered.count > 1, topGuess.probability - ordered[1].probability < settings.leastGapToTheNextGuess { return .closeGuesses }
            return .sure
        }
    }

    /// True when every sign on the line was read surely.
    public static func isSure(_ line: SignedLine, settings: SignAskSettings = SignAskSettings()) -> Bool {
        line.tokens.allSatisfy { sureness(of: $0, settings: settings) == .sure }
    }
}

// MARK: - Readings to offer

/// One reading of the whole line that can be offered: the line it would send, and how likely it is next to the
/// best reading (1 for the best one).
public struct SignGuessReading: Equatable, Sendable {
    public let line: SignedLine
    public let likelihoodNextToTheBest: Float

    public init(line: SignedLine, likelihoodNextToTheBest: Float) {
        self.line = line
        self.likelihoodNextToTheBest = likelihoodNextToTheBest
    }

    /// The words as the person reads them in the question.
    public var text: String { line.plainText }

    /// "Open safari?": the reading with a capital first letter, asked.
    public var question: String {
        guard let firstCharacter = text.first else { return "" }
        return firstCharacter.uppercased() + text.dropFirst() + "?"
    }
}

public enum SignGuessReadings {
    /// One way to read one sign: a word (with how likely it was), or leaving an unclear sign out.
    private struct Choice {
        let token: SignToken?
        let probability: Float
    }

    /// The ways to read the sign at one place on the line, the best first. A sure sign has one; an unsure word its
    /// guesses that are at least `leastGuessProbabilityToOffer` (always the top one); an unclear sign its offerable
    /// guesses, then leaving it out.
    private static func choices(for token: SignToken, settings: SignAskSettings) -> [Choice] {
        let sureness = SignLineSureness.sureness(of: token, settings: settings)
        switch token {
        case .spelled(text: _, confidence: let confidence):
            return [Choice(token: token, probability: confidence)]
        case .word(guesses: let guesses):
            let ordered = guesses.sorted { $0.probability > $1.probability }
            guard let topGuess = ordered.first else { return [Choice(token: nil, probability: 1)] }
            // The read word keeps its own guesses, so a sure word still tells the brain what else it may be.
            let best = Choice(token: token, probability: topGuess.probability)
            guard sureness != .sure else { return [best] }
            let swaps = ordered.dropFirst()
                .filter { $0.probability >= settings.leastGuessProbabilityToOffer }
                .map { Choice(token: .word(guesses: [$0]), probability: $0.probability) }
            return [Choice(token: .word(guesses: [topGuess]), probability: topGuess.probability)] + swaps
        case .unclear(guesses: let guesses):
            let offerable = guesses.sorted { $0.probability > $1.probability }
                .filter { $0.probability >= settings.leastGuessProbabilityToOffer }
                .map { Choice(token: .word(guesses: [$0]), probability: $0.probability) }
            let leaveOut = Choice(token: nil, probability: 0)
            return offerable + [leaveOut]
        }
    }

    /// The readings to offer for a line, the best first: every sign at its best reading, then lines with one unsure
    /// sign read another way, the likelier first (an unclear sign left out comes after every guess). Readings with no
    /// words, and the same words twice, are left out; at most `mostReadingsOffered`.
    public static func readings(for line: SignedLine, settings: SignAskSettings = SignAskSettings()) -> [SignGuessReading] {
        let choicesByPlace = line.tokens.map { choices(for: $0, settings: settings) }
        func lineWith(_ choiceIndexByPlace: [Int]) -> SignedLine {
            SignedLine(tokens: zip(choicesByPlace, choiceIndexByPlace).compactMap { choices, index in choices[index].token })
        }
        var candidates: [(line: SignedLine, likelihood: Float, order: Int)] = []
        let bestIndexes = [Int](repeating: 0, count: choicesByPlace.count)
        candidates.append((lineWith(bestIndexes), 1, 0))
        var order = 1
        for (place, choices) in choicesByPlace.enumerated() where choices.count > 1 {
            let bestProbability = max(choices[0].probability, .leastNonzeroMagnitude)
            for choiceIndex in 1..<choices.count {
                var indexes = bestIndexes
                indexes[place] = choiceIndex
                let likelihood = choices[choiceIndex].token == nil ? 0 : choices[choiceIndex].probability / bestProbability
                candidates.append((lineWith(indexes), likelihood, order))
                order += 1
            }
        }
        let best = candidates.removeFirst()
        candidates.sort { first, second in
            first.likelihood != second.likelihood ? first.likelihood > second.likelihood : first.order < second.order
        }
        var readings: [SignGuessReading] = []
        var textsOffered: Set<String> = []
        for candidate in [best] + candidates {
            let reading = SignGuessReading(line: candidate.line, likelihoodNextToTheBest: candidate.likelihood)
            guard !reading.line.isEmpty, !reading.text.isEmpty, !textsOffered.contains(reading.text) else { continue }
            textsOffered.insert(reading.text)
            readings.append(reading)
            if readings.count >= max(settings.mostReadingsOffered, 1) { break }
        }
        return readings
    }
}

// MARK: - Asking

/// How the person answers the question: Yes (click, Return, thumbs up held), No (click, Escape, thumbs down held),
/// or Sign it again (drops the question, nothing sent).
public enum SignGuessAnswer: String, Codable, CaseIterable, Sendable {
    case yes
    case no
    case signAgain
}

/// Where an answer came from, kept with each correction.
public enum SignGuessAnswerWay: String, Codable, CaseIterable, Sendable {
    case click
    case key
    case thumbs
    /// The debug inbox (test profile).
    case debug
}

/// What happens after an answer.
public enum SignGuessAnswerOutcome: Equatable, Sendable {
    /// Yes: this line goes on, as confirmed by the person.
    case send(SignedLine)
    /// No: ask about the next reading (its question).
    case askNext(String)
    /// No to the last reading, or Sign it again: nothing is sent.
    case signAgain
    /// The question was already answered; nothing changes.
    case ignored
}

/// One question and its answers: the readings offered in turn until a yes (that line goes on) or the last no.
public struct SignGuessConversation: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case asking
        /// Yes was answered: `acceptedReading` went on.
        case accepted
        /// No to every reading, or Sign it again: nothing went anywhere.
        case signAgain
    }

    /// The line as it was read, before any reading was chosen.
    public let readLine: SignedLine
    public let readings: [SignGuessReading]
    public private(set) var offeredIndex = 0
    public private(set) var phase: Phase = .asking
    /// Every answer given, in order, with the reading it answered.
    public private(set) var answers: [(answer: SignGuessAnswer, readingIndex: Int)] = []

    /// Nil when there is no reading to offer (then nothing is asked: "Sign it again").
    public init?(readLine: SignedLine, settings: SignAskSettings = SignAskSettings()) {
        let readings = SignGuessReadings.readings(for: readLine, settings: settings)
        guard !readings.isEmpty else { return nil }
        self.readLine = readLine
        self.readings = readings
    }

    /// The reading being asked about, while asking.
    public var offeredReading: SignGuessReading? { phase == .asking ? readings[offeredIndex] : nil }

    /// "Open safari?" while asking.
    public var question: String? { offeredReading?.question }

    public var acceptedReading: SignGuessReading? {
        guard phase == .accepted, let lastYes = answers.last(where: { $0.answer == .yes }) else { return nil }
        return readings[lastYes.readingIndex]
    }

    /// Whether another reading is left after the one being asked about.
    public var hasAnotherReading: Bool { offeredIndex + 1 < readings.count }

    public mutating func answer(_ answer: SignGuessAnswer) -> SignGuessAnswerOutcome {
        guard phase == .asking else { return .ignored }
        answers.append((answer, offeredIndex))
        switch answer {
        case .yes:
            phase = .accepted
            return .send(readings[offeredIndex].line)
        case .no:
            guard hasAnotherReading else {
                phase = .signAgain
                return .signAgain
            }
            offeredIndex += 1
            return .askNext(readings[offeredIndex].question)
        case .signAgain:
            phase = .signAgain
            return .signAgain
        }
    }

    public static func == (lhs: SignGuessConversation, rhs: SignGuessConversation) -> Bool {
        lhs.readLine == rhs.readLine && lhs.readings == rhs.readings && lhs.offeredIndex == rhs.offeredIndex && lhs.phase == rhs.phase
            && lhs.answers.map(\.answer) == rhs.answers.map(\.answer) && lhs.answers.map(\.readingIndex) == rhs.answers.map(\.readingIndex)
    }
}

// MARK: - The gate

/// What becomes of a signed line when it is sent.
public enum SignedLineGateDecision: Equatable, Sendable {
    /// Nothing worth sending or asking about (no words, no guess to offer).
    case nothingToSend
    /// Read surely: it goes on as it is.
    case send(SignedLine)
    /// Unsure: nothing goes on; ask this first.
    case ask(SignGuessConversation)
}

/// The only way from a signed line to where it goes. A sure line goes on; an unsure one only as a reading the person
/// said yes to (`SignGuessConversation.answer`).
public enum SignedLineGate {
    public static func decide(_ line: SignedLine, settings: SignAskSettings = SignAskSettings()) -> SignedLineGateDecision {
        if !line.isEmpty, SignLineSureness.isSure(line, settings: settings) {
            return .send(line)
        }
        guard let conversation = SignGuessConversation(readLine: line, settings: settings) else { return .nothingToSend }
        return .ask(conversation)
    }

    /// True when sending this line would send something or ask about something: a line of unclear signs alone counts
    /// when one of them has a guess worth offering, so the hands resting can ask about it.
    public static func hasSomethingToSendOrAsk(_ line: SignedLine, settings: SignAskSettings = SignAskSettings()) -> Bool {
        decide(line, settings: settings) != .nothingToSend
    }
}
