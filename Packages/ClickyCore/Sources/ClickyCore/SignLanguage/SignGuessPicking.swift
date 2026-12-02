//
//  SignGuessPicking.swift
//  ClickyCore
//
//  Sign to text's guess and ask, the pick row: when exactly one sign on an unsure line is in doubt and the reader has
//  two or more plausible words for it, the question shows those words (at most `mostGuessesToPick`, the likeliest
//  first) as numbered guesses to pick from, instead of offering them one at a time. A pick becomes a normal word on
//  the line, which goes on as confirmed by the person; Yes (Return, thumbs up held) takes the first guess and No
//  (Escape, thumbs down held) dismisses the row with nothing sent (`SignGuessConversation.answerOnThePanel`). The
//  answers are the same keys and the same thumbs as the yes/no question, so no new hand shape is read. Pure
//  Foundation.
//

import Foundation

/// The guesses to pick from for the one unsure sign on a line, each with the line it would send.
public struct SignGuessPickRow: Equatable, Sendable {
    /// A row with fewer guesses than this isn't shown: one guess is the yes/no question.
    public static let fewestGuessesToShow = 2
    /// What stands for the unsure sign in `lineWithBlank`.
    public static let blankText = "…"

    /// The unsure sign's place on the line as read (an index into `SignGuessConversation.readLine.tokens`).
    public let place: Int
    /// The guesses shown, the likeliest first (`SignWordGuess.label` is the dataset's label).
    public let guesses: [SignWordGuess]
    /// For each guess, the line a pick sends: the line as read with that guess as a plain word at `place`.
    public let readings: [SignGuessReading]
    /// "Open …": the rest of the line with the unsure sign as a blank; nil when the sign is alone on the line.
    public let lineWithBlank: String?

    /// The guesses as the person reads them.
    public var guessTexts: [String] { guesses.map { SignWordNames.displayText(for: $0.label) } }

    /// The row for a line, or nil when it doesn't get one: no unsure sign, more than one (then the yes/no question
    /// offers whole readings), or fewer than `fewestGuessesToShow` guesses worth showing.
    /// `guessesByPlace` (optional, one list per place on the line) are every guess the word model gave a sign (the
    /// panel entry's `wordGuesses`): more than the line keeps on an unclear sign, so the row can show three.
    /// `taughtSignPlaces`: a taught sign's close call shows its guesses whatever their share (they aren't
    /// probabilities), and only its own guesses.
    public static func row(for line: SignedLine, settings: SignAskSettings = SignAskSettings(), taughtSignPlaces: Set<Int> = [],
                           guessesByPlace: [[SignWordGuess]] = []) -> SignGuessPickRow? {
        guard settings.mostGuessesToPick >= fewestGuessesToShow else { return nil }
        let unsurePlaces = line.tokens.indices.filter { place in
            let token = line.tokens[place]
            if taughtSignPlaces.contains(place), case .word = token { return false }
            return SignLineSureness.sureness(of: token, settings: settings) != .sure
        }
        guard unsurePlaces.count == 1, let place = unsurePlaces.first else { return nil }
        let guesses = guessesToShow(for: line.tokens[place], settings: settings, isTaughtSign: taughtSignPlaces.contains(place),
                                    everyWordGuess: place < guessesByPlace.count ? guessesByPlace[place] : [])
        guard guesses.count >= fewestGuessesToShow else { return nil }

        let topProbability = max(guesses[0].probability, .leastNonzeroMagnitude)
        let readings = guesses.map { guess -> SignGuessReading in
            var tokens = line.tokens
            tokens[place] = .word(guesses: [guess])
            let labels: [String?] = tokens.map { token in
                switch token {
                case .word(guesses: let wordGuesses): return wordGuesses.first?.label
                case .spelled(text: let text, confidence: _): return text
                case .unclear: return nil
                }
            }
            return SignGuessReading(line: SignedLine(tokens: tokens.filter { !$0.isUnclear }),
                                    likelihoodNextToTheBest: guess.probability / topProbability, chosenLabelByPlace: labels)
        }
        let otherWords = line.tokens.indices.compactMap { otherPlace -> String? in
            if otherPlace == place { return blankText }
            let token = line.tokens[otherPlace]
            return token.isUnclear || token.text.isEmpty ? nil : token.text
        }
        let lineWithBlank: String? = otherWords.count > 1 ? otherWords.joined(separator: " ") : nil
        return SignGuessPickRow(place: place, guesses: guesses, readings: readings, lineWithBlank: lineWithBlank)
    }

    /// The guesses worth showing for one unsure sign, the likeliest first, each word once, at most
    /// `mostGuessesToPick`. An unsure word's top guess is always shown; every other guess needs
    /// `leastGuessProbabilityToPick`. A taught sign shows its own guesses whatever their share.
    public static func guessesToShow(for token: SignToken, settings: SignAskSettings = SignAskSettings(), isTaughtSign: Bool = false,
                                     everyWordGuess: [SignWordGuess] = []) -> [SignWordGuess] {
        let tokenGuesses: [SignWordGuess]
        let topIsAWord: Bool
        switch token {
        case .spelled:
            return []
        case .word(guesses: let guesses):
            tokenGuesses = guesses
            topIsAWord = true
        case .unclear(guesses: let guesses):
            tokenGuesses = guesses
            topIsAWord = false
        }
        // The word model's full list has more than the token keeps, but only for the same sign: it must agree on the
        // top word (a taught sign's or the sentence model's token has guesses of its own).
        let tokenTop = tokenGuesses.max { $0.probability < $1.probability }
        let everyGuessAgrees = !isTaughtSign && !everyWordGuess.isEmpty
            && everyWordGuess.max(by: { $0.probability < $1.probability })?.label == tokenTop?.label
        // Likeliest first; with the language's basics preferred (SignBasicWords.swift), a basic word close enough goes
        // ahead (a taught sign's guesses are the person's own and keep their order).
        var orderSettings = settings
        if isTaughtSign { orderSettings.basicWordLabels = [] }
        let candidates = orderSettings.orderedForOffering(everyGuessAgrees ? everyWordGuess : tokenGuesses)
        let leastProbability: Float = isTaughtSign ? 0 : settings.leastGuessProbabilityToPick
        var shown: [SignWordGuess] = []
        var textsShown: Set<String> = []
        for guess in candidates {
            let isTheReadWord = topIsAWord && guess.label == tokenTop?.label
            guard isTheReadWord || guess.probability >= leastProbability else { continue }
            let text = SignWordNames.displayText(for: guess.label)
            guard !text.isEmpty, !textsShown.contains(text) else { continue }
            textsShown.insert(text)
            shown.append(guess)
            if shown.count >= settings.mostGuessesToPick { break }
        }
        return shown
    }
}
