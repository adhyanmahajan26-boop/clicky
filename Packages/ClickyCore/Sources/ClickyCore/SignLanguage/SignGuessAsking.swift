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
    /// The pick row (SignGuessPicking.swift) shows at most this many guesses for the one unsure sign (under 2: no row),
    /// numbered 1 to 4: picked by click, keys 1–4, or 1–4 fingers held up (`SignFingerCountReader`).
    public var mostGuessesToPick: Int
    /// A guess under this isn't shown in the pick row (an unsure word's top guess always is). 0.05, from `sign-eval
    /// ask` on the tuning sets (2 Dec 2026): against 0.12 the row shows on about twice as many asked clips and the
    /// signed word is among its guesses about as often per row (PopSign test 76% vs 74%, INCLUDE 97% vs 95%), so the
    /// right word is one pick away on 48% of asked PopSign clips instead of 28%. A row is only ever a question: nothing
    /// goes on without a pick.
    public var leastGuessProbabilityToPick: Float
    /// The language's basic words (SignBasicWords.swift): among an unsure sign's guesses they are ordered as if
    /// `basicWordPreference` times as likely, and offered from `leastBasicGuessProbabilityToOffer`. Only the order and
    /// what is offered: how sure a sign is stays its own probability. Empty: no preference.
    public var basicWordLabels: Set<String>
    public var basicWordPreference: Float
    public var leastBasicGuessProbabilityToOffer: Float

    public init(
        leastSureWordProbability: Float = 0.5,
        leastGapToTheNextGuess: Float = 0.25,
        leastGuessProbabilityToOffer: Float = 0.12,
        mostReadingsOffered: Int = 3,
        mostGuessesToPick: Int = 4,
        leastGuessProbabilityToPick: Float = 0.05,
        basicWordLabels: Set<String> = [],
        basicWordPreference: Float = SignBasicsPreference.preference,
        leastBasicGuessProbabilityToOffer: Float = SignBasicsPreference.leastBasicGuessProbabilityToOffer
    ) {
        self.leastSureWordProbability = leastSureWordProbability
        self.leastGapToTheNextGuess = leastGapToTheNextGuess
        self.leastGuessProbabilityToOffer = leastGuessProbabilityToOffer
        self.mostReadingsOffered = mostReadingsOffered
        self.mostGuessesToPick = mostGuessesToPick
        self.leastGuessProbabilityToPick = leastGuessProbabilityToPick
        self.basicWordLabels = basicWordLabels
        self.basicWordPreference = basicWordPreference
        self.leastBasicGuessProbabilityToOffer = leastBasicGuessProbabilityToOffer
    }

    /// The shipped settings with one language's basic words preferred (what the app uses).
    public static func preferringBasics(of language: SignLanguage) -> SignAskSettings {
        SignAskSettings(basicWordLabels: SignBasicWords.labels(for: language))
    }

    /// A guess's weight for ordering: its probability, times `basicWordPreference` for a basic word.
    func orderingWeight(of guess: SignWordGuess) -> Float {
        guess.probability * (basicWordLabels.contains(guess.label) ? basicWordPreference : 1)
    }

    /// Whether a guess may be offered as a swap or an unclear sign's guess.
    func mayOffer(_ guess: SignWordGuess) -> Bool {
        let bar = basicWordLabels.contains(guess.label)
            ? min(leastBasicGuessProbabilityToOffer, leastGuessProbabilityToOffer) : leastGuessProbabilityToOffer
        return guess.probability >= bar
    }

    /// Guesses in the order to offer them (`orderingWeight`, ties in the given order).
    func orderedForOffering(_ guesses: [SignWordGuess]) -> [SignWordGuess] {
        guesses.enumerated().sorted { first, second in
            let firstWeight = orderingWeight(of: first.element), secondWeight = orderingWeight(of: second.element)
            return firstWeight != secondWeight ? firstWeight > secondWeight : first.offset < second.offset
        }.map(\.element)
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

    /// True when every sign on the line was read surely. A word a taught sign decided (`taughtSignPlaces`) is sure: the
    /// taught signs only give a word when it is clear-cut, and their shares aren't probabilities.
    public static func isSure(_ line: SignedLine, settings: SignAskSettings = SignAskSettings(), taughtSignPlaces: Set<Int> = []) -> Bool {
        line.tokens.enumerated().allSatisfy { place, token in
            if taughtSignPlaces.contains(place), case .word = token { return true }
            return sureness(of: token, settings: settings) == .sure
        }
    }
}

// MARK: - Readings to offer

/// One reading of the whole line that can be offered: the line it would send, and how likely it is next to the
/// best reading (1 for the best one).
public struct SignGuessReading: Equatable, Sendable {
    public let line: SignedLine
    public let likelihoodNextToTheBest: Float
    /// For each sign of the line as read (its place in `readLine.tokens`), the label this reading took for it (the
    /// spelled text for finger-spelling), or nil when it leaves that sign out.
    public let chosenLabelByPlace: [String?]

    public init(line: SignedLine, likelihoodNextToTheBest: Float, chosenLabelByPlace: [String?] = []) {
        self.line = line
        self.likelihoodNextToTheBest = likelihoodNextToTheBest
        self.chosenLabelByPlace = chosenLabelByPlace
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
    private static func choices(for token: SignToken, settings: SignAskSettings, isTaughtSign: Bool) -> [Choice] {
        var settings = settings
        if isTaughtSign {
            // A clear taught sign is sure. A close call's guesses already passed the taught signs' own bar, and their
            // shares aren't probabilities, so each is offered. Taught signs are the person's own: no basics preference.
            if case .word(guesses: let guesses) = token { return [Choice(token: token, probability: guesses.first?.probability ?? 1)] }
            settings.leastGuessProbabilityToOffer = 0
            settings.basicWordLabels = []
        }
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
            // The read word and the offerable swaps, a basic word first when it is close enough (its weight; the
            // weight also orders the readings that differ here).
            let offered = [topGuess] + ordered.dropFirst().filter { settings.mayOffer($0) }
            return settings.orderedForOffering(offered).map { Choice(token: .word(guesses: [$0]), probability: settings.orderingWeight(of: $0)) }
        case .unclear(guesses: let guesses):
            let offerable = settings.orderedForOffering(guesses.sorted { $0.probability > $1.probability }.filter { settings.mayOffer($0) })
                .map { Choice(token: .word(guesses: [$0]), probability: settings.orderingWeight(of: $0)) }
            let leaveOut = Choice(token: nil, probability: 0)
            return offerable + [leaveOut]
        }
    }

    /// The readings to offer for a line, the best first: every sign at its best reading, then lines with one unsure
    /// sign read another way, the likelier first (an unclear sign left out comes after every guess). Readings with no
    /// words, and the same words twice, are left out; at most `mostReadingsOffered`.
    /// `taughtSignPlaces`: places on the line (indexes into `line.tokens`) a taught sign decided: a word there is sure,
    /// and every guess of a close call there is offered, whatever its share.
    public static func readings(for line: SignedLine, settings: SignAskSettings = SignAskSettings(),
                                taughtSignPlaces: Set<Int> = []) -> [SignGuessReading] {
        let choicesByPlace = line.tokens.enumerated().map { place, token in
            choices(for: token, settings: settings, isTaughtSign: taughtSignPlaces.contains(place))
        }
        func label(of token: SignToken?) -> String? {
            switch token {
            case .word(guesses: let guesses)?: return guesses.max { $0.probability < $1.probability }?.label
            case .spelled(text: let text, confidence: _)?: return text
            case .unclear?, nil: return nil
            }
        }
        var candidates: [(line: SignedLine, likelihood: Float, order: Int, labels: [String?])] = []
        func add(_ choiceIndexByPlace: [Int], likelihood: Float, order: Int) {
            let chosen = zip(choicesByPlace, choiceIndexByPlace).map { choices, index in choices[index].token }
            candidates.append((SignedLine(tokens: chosen.compactMap { $0 }), likelihood, order, chosen.map(label(of:))))
        }
        let bestIndexes = [Int](repeating: 0, count: choicesByPlace.count)
        add(bestIndexes, likelihood: 1, order: 0)
        var order = 1
        for (place, choices) in choicesByPlace.enumerated() where choices.count > 1 {
            let bestProbability = max(choices[0].probability, .leastNonzeroMagnitude)
            for choiceIndex in 1..<choices.count {
                var indexes = bestIndexes
                indexes[place] = choiceIndex
                let likelihood = choices[choiceIndex].token == nil ? 0 : choices[choiceIndex].probability / bestProbability
                add(indexes, likelihood: likelihood, order: order)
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
            let reading = SignGuessReading(line: candidate.line, likelihoodNextToTheBest: candidate.likelihood, chosenLabelByPlace: candidate.labels)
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
    /// A nod (yes) or a head shake (no), SignQuestionGestures.swift.
    case head
    /// 1–4 fingers held up, picking that option of the pick row.
    case fingers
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

/// One question and its answers: the readings offered in turn until a yes (that line goes on) or the last no. When
/// one sign alone is in doubt, its guesses can be picked from instead (`pickRow`, `pick`, `answerOnThePanel`).
public struct SignGuessConversation: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case asking
        /// Yes was answered, or a guess picked: `acceptedReading` went on.
        case accepted
        /// No to every reading, the pick row dismissed, or Sign it again: nothing went anywhere.
        case signAgain
    }

    /// The line as it was read, before any reading was chosen.
    public let readLine: SignedLine
    public private(set) var readings: [SignGuessReading]
    /// True once the first reading is Vello's brain's wording of the line (`askTheBrainsGuessFirst`).
    public private(set) var firstReadingIsTheBrainsGuess = false
    /// The guesses to pick from for the line's one unsure sign; nil when the line has no such row.
    public let pickRow: SignGuessPickRow?
    public private(set) var offeredIndex = 0
    public private(set) var phase: Phase = .asking
    /// Every answer given, in order, with the reading it answered.
    public private(set) var answers: [(answer: SignGuessAnswer, readingIndex: Int)] = []
    /// The guess picked from `pickRow` (its index), once picked.
    public private(set) var pickedGuessIndex: Int?

    /// Nil when there is no reading to offer (then nothing is asked: "Sign it again"). `guessesByPlace`: every word
    /// guess of each sign on the line, for the pick row (`SignGuessPickRow.row`).
    public init?(readLine: SignedLine, settings: SignAskSettings = SignAskSettings(), taughtSignPlaces: Set<Int> = [],
                 guessesByPlace: [[SignWordGuess]] = []) {
        let readings = SignGuessReadings.readings(for: readLine, settings: settings, taughtSignPlaces: taughtSignPlaces)
        guard !readings.isEmpty else { return nil }
        self.readLine = readLine
        self.readings = readings
        pickRow = SignGuessPickRow.row(for: readLine, settings: settings, taughtSignPlaces: taughtSignPlaces, guessesByPlace: guessesByPlace)
    }

    /// Vello's brain worded the line (SignLineGuessPrompt, already checked to use only the signs' own words): it is asked
    /// first and the local readings follow. Only before any answer, only for the yes/no question (a pick row is its own
    /// question), and not when it reads the same as the local guess. Returns whether the question changed. Nothing is
    /// sent without a yes, as for every reading.
    public mutating func askTheBrainsGuessFirst(_ guessText: String) -> Bool {
        guard phase == .asking, answers.isEmpty, offeredIndex == 0, pickRow == nil, !firstReadingIsTheBrainsGuess else { return false }
        let words = guessText.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return false }
        let line = SignedLine(tokens: words.map { .word(guesses: [SignWordGuess(label: $0, probability: 1)]) })
        guard line.plainText.lowercased() != readings.first?.text.lowercased() else { return false }
        readings.removeAll { $0.text.lowercased() == line.plainText.lowercased() }
        readings.insert(SignGuessReading(line: line, likelihoodNextToTheBest: 1), at: 0)
        firstReadingIsTheBrainsGuess = true
        return true
    }

    /// True while the question shows guesses to pick from.
    public var isPicking: Bool { phase == .asking && pickRow != nil }

    /// The reading being asked about, while asking.
    public var offeredReading: SignGuessReading? { phase == .asking ? readings[offeredIndex] : nil }

    /// "Open safari?" while asking.
    public var question: String? { offeredReading?.question }

    public var acceptedReading: SignGuessReading? {
        guard phase == .accepted else { return nil }
        if let pickedGuessIndex, let pickRow { return pickRow.readings[pickedGuessIndex] }
        guard let lastYes = answers.last(where: { $0.answer == .yes }) else { return nil }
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

    /// Picks one of the row's guesses: its line goes on, as confirmed by the person. Ignored with no row, an index
    /// past the row, or once answered.
    public mutating func pick(_ guessIndex: Int) -> SignGuessAnswerOutcome {
        guard phase == .asking, let pickRow, pickRow.readings.indices.contains(guessIndex) else { return .ignored }
        pickedGuessIndex = guessIndex
        phase = .accepted
        return .send(pickRow.readings[guessIndex].line)
    }

    /// Yes, No and Sign it again as the panel means them (keys, thumbs, buttons): with a pick row, yes takes the
    /// first guess and no dismisses the row (nothing is sent); without one, `answer`.
    public mutating func answerOnThePanel(_ answer: SignGuessAnswer) -> SignGuessAnswerOutcome {
        guard isPicking else { return self.answer(answer) }
        switch answer {
        case .yes:
            return pick(0)
        case .no, .signAgain:
            answers.append((answer, offeredIndex))
            phase = .signAgain
            return .signAgain
        }
    }

    public static func == (lhs: SignGuessConversation, rhs: SignGuessConversation) -> Bool {
        lhs.readLine == rhs.readLine && lhs.readings == rhs.readings && lhs.pickRow == rhs.pickRow && lhs.offeredIndex == rhs.offeredIndex
            && lhs.phase == rhs.phase && lhs.pickedGuessIndex == rhs.pickedGuessIndex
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
    public static func decide(_ line: SignedLine, settings: SignAskSettings = SignAskSettings(),
                              taughtSignPlaces: Set<Int> = [], guessesByPlace: [[SignWordGuess]] = []) -> SignedLineGateDecision {
        if !line.isEmpty, SignLineSureness.isSure(line, settings: settings, taughtSignPlaces: taughtSignPlaces) {
            return .send(line)
        }
        guard let conversation = SignGuessConversation(readLine: line, settings: settings, taughtSignPlaces: taughtSignPlaces,
                                                       guessesByPlace: guessesByPlace) else {
            return .nothingToSend
        }
        return .ask(conversation)
    }

    /// The line on the panel: its read signs, with the places a taught sign decided (`taughtSignPlaces`) and every
    /// word guess of each sign (for the pick row).
    public static func decide(entries: [SignLiveLineEntry], settings: SignAskSettings = SignAskSettings()) -> SignedLineGateDecision {
        let (line, taughtPlaces) = lineAndTaughtPlaces(entries)
        let guessesByPlace = entries.filter { $0.token != nil }.map(\.wordGuesses)
        return decide(line, settings: settings, taughtSignPlaces: taughtPlaces, guessesByPlace: guessesByPlace)
    }

    /// The entries with a token, as a line (`SignLiveReader.line`), and the places on it a taught sign decided.
    public static func lineAndTaughtPlaces(_ entries: [SignLiveLineEntry]) -> (line: SignedLine, taughtPlaces: Set<Int>) {
        let readEntries = entries.filter { $0.token != nil }
        let taughtPlaces = Set(readEntries.indices.filter { readEntries[$0].taughtSignWon })
        return (SignedLine(tokens: readEntries.compactMap { $0.token }), taughtPlaces)
    }

    /// True when sending this line would send something or ask about something: a line of unclear signs alone counts
    /// when one of them has a guess worth offering, so the hands resting can ask about it.
    public static func hasSomethingToSendOrAsk(_ line: SignedLine, settings: SignAskSettings = SignAskSettings()) -> Bool {
        decide(line, settings: settings) != .nothingToSend
    }

    public static func hasSomethingToSendOrAsk(entries: [SignLiveLineEntry], settings: SignAskSettings = SignAskSettings()) -> Bool {
        decide(entries: entries, settings: settings) != .nothingToSend
    }
}

extension SignedLineGate {
    /// A reading the person said yes to, as examples for the taught signs: each sign a taught sign decided (with its
    /// description and motion kept) becomes one more example of the label the reading took for it. Dictionary words
    /// and signs the reading left out teach nothing.
    public static func taughtExamplesConfirmed(by reading: SignGuessReading, entries: [SignLiveLineEntry]) -> [(label: String, query: SignTaughtSignQuery)] {
        let readEntries = entries.filter { $0.token != nil }
        return readEntries.indices.compactMap { place in
            let entry = readEntries[place]
            guard entry.taughtSignWon, let query = entry.taughtSignQuery, place < reading.chosenLabelByPlace.count,
                  let label = reading.chosenLabelByPlace[place] else { return nil }
            return (label, query)
        }
    }
}
