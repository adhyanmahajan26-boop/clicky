//
//  SignCorrections.swift
//  ClickyCore
//
//  Every answer to Sign to text's yes/no question (or pick from its row of guesses), kept for later learning: what the reader made of each sign (its
//  guesses with their probabilities, or the spelled letters), the reading offered, and the person's answer. One JSON
//  line per answer in a small file per language in the signer's own data folder (never sent anywhere), the newest
//  `mostRecordsKeptByDefault` kept. Pure Foundation.
//

import Foundation

public struct SignCorrection: Codable, Equatable, Sendable {
    public struct Guess: Codable, Equatable, Sendable {
        public var label: String
        public var probability: Float

        public init(label: String, probability: Float) {
            self.label = label
            self.probability = probability
        }
    }

    /// What the reader made of one sign.
    public struct SignRead: Codable, Equatable, Sendable {
        /// "word", "spelled" or "unclear".
        public var kind: String
        /// The models' guesses, most likely first (as many as the reader kept).
        public var guesses: [Guess]
        public var spelledText: String?
        public var spelledConfidence: Float?

        public init(kind: String, guesses: [Guess], spelledText: String? = nil, spelledConfidence: Float? = nil) {
            self.kind = kind
            self.guesses = guesses
            self.spelledText = spelledText
            self.spelledConfidence = spelledConfidence
        }

        /// From a line's sign: its kept guesses.
        public init(token: SignToken) {
            switch token {
            case .word(guesses: let guesses):
                self.init(kind: "word", guesses: guesses.map { Guess(label: $0.label, probability: $0.probability) })
            case .spelled(text: let text, confidence: let confidence):
                self.init(kind: "spelled", guesses: [], spelledText: text, spelledConfidence: confidence)
            case .unclear(guesses: let guesses):
                self.init(kind: "unclear", guesses: guesses.map { Guess(label: $0.label, probability: $0.probability) })
            }
        }

        /// From the panel's entry: every guess the word model gave (more than the line keeps).
        public init(entry: SignLiveLineEntry) {
            if let token = entry.token {
                self.init(token: token)
            } else {
                self.init(kind: "unclear", guesses: [])
            }
            if !entry.wordGuesses.isEmpty {
                guesses = entry.wordGuesses.map { Guess(label: $0.label, probability: $0.probability) }
            }
            if let spelling = entry.spelling {
                spelledText = spelledText ?? spelling.text
                spelledConfidence = spelledConfidence ?? spelling.confidence
            }
        }
    }

    public var answeredAt: Date
    public var language: SignLanguage
    public var signsRead: [SignRead]
    /// The reading asked about, as the person saw it, and its place in the order offered (0 = the best).
    public var offeredText: String
    public var offeredIndex: Int
    public var answer: SignGuessAnswer
    public var answeredBy: SignGuessAnswerWay
    /// What the person meant, when they said yes.
    public var chosenText: String?
    /// When the question was a pick row: the guesses shown, in order (then a yes is the pick, `offeredIndex` its place
    /// in the row, and a no dismissed the row). Nil for the yes/no question (and in records from before the row).
    public var pickedFrom: [String]?

    public init(answeredAt: Date, language: SignLanguage, signsRead: [SignRead], offeredText: String, offeredIndex: Int,
                answer: SignGuessAnswer, answeredBy: SignGuessAnswerWay, pickedFrom: [String]? = nil) {
        self.answeredAt = answeredAt
        self.language = language
        self.signsRead = signsRead
        self.offeredText = offeredText
        self.offeredIndex = offeredIndex
        self.answer = answer
        self.answeredBy = answeredBy
        self.chosenText = answer == .yes ? offeredText : nil
        self.pickedFrom = pickedFrom
    }
}

/// The signer's corrections for one language: `<folder>/<language>.jsonl`.
public struct SignCorrectionStore: Sendable {
    public static let mostRecordsKeptByDefault = 2000
    public let fileURL: URL
    public let mostRecordsKept: Int

    public init(folder: URL, language: SignLanguage, mostRecordsKept: Int = SignCorrectionStore.mostRecordsKeptByDefault) {
        fileURL = folder.appendingPathComponent("\(language.rawValue).jsonl")
        self.mostRecordsKept = max(mostRecordsKept, 1)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Adds one record, then keeps only the newest `mostRecordsKept`.
    public func append(_ correction: SignCorrection) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = String(decoding: try Self.encoder().encode(correction), as: UTF8.self)
        var lines = (try? String(contentsOf: fileURL, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        lines.append(line)
        if lines.count > mostRecordsKept { lines.removeFirst(lines.count - mostRecordsKept) }
        try (lines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// Every record, oldest first; lines that don't read are skipped.
    public func readAll() -> [SignCorrection] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let decoder = Self.decoder()
        return text.split(separator: "\n").compactMap { line in try? decoder.decode(SignCorrection.self, from: Data(line.utf8)) }
    }
}
