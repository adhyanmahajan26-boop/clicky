//
//  SignLineGuessPrompt.swift
//  ClickyCore
//
//  Sign to text's one-line guess, worded by Vello's brain: when a signed line is unsure, the reader's options for each
//  sign (with how likely each was) and the language's basic words go to a small, fast brain turn, which answers with
//  the one short line the person most likely meant ([push, press] + [garage, that] → "press that"). That line becomes
//  the question on the panel, to nod (or click, or thumbs up) at; nothing goes on without a yes, as always.
//
//  The brain may only word what the reader saw: every word of its line must be one of the options' words, a basic
//  word an option stands for (push → press, find → search, write → type, letter → mail), or a small joining word.
//  Anything else (a word it made up, a second line, a refusal, more than `mostWords` words) is refused and the panel
//  keeps today's local guess (the best reading). Pure Foundation; the app runs the turn.
//

import Foundation

/// One unsure line, as the brain is shown it.
public struct SignLineGuessRequest: Equatable, Sendable {
    public let language: SignLanguage
    /// Per sign, in signing order: the reader's options, likeliest first (labels as the model names them).
    public let optionsBySign: [[SignWordGuess]]
    /// Today's local guess (the gate's best reading), kept when the brain's answer can't be used.
    public let localGuess: String

    public init(language: SignLanguage, optionsBySign: [[SignWordGuess]], localGuess: String) {
        self.language = language
        self.optionsBySign = optionsBySign.map { options in options.sorted { $0.probability > $1.probability } }
        self.localGuess = localGuess
    }

    /// From the gate's question: each sign's guesses on the line as read (the panel entry's full list where it has
    /// one, as the pick row uses), and the best reading as the local guess.
    public init(conversation: SignGuessConversation, language: SignLanguage, guessesByPlace: [[SignWordGuess]] = []) {
        var options: [[SignWordGuess]] = []
        for (place, token) in conversation.readLine.tokens.enumerated() {
            let fullList = place < guessesByPlace.count ? guessesByPlace[place] : []
            switch token {
            case .word(guesses: let guesses), .unclear(guesses: let guesses):
                let chosen = fullList.count > guesses.count ? fullList : guesses
                if !chosen.isEmpty { options.append(Array(chosen.sorted { $0.probability > $1.probability }.prefix(SignLineGuessPrompt.mostOptionsPerSign))) }
            case .spelled(text: let text, confidence: let confidence):
                options.append([SignWordGuess(label: text, probability: confidence)])
            }
        }
        self.init(language: language, optionsBySign: options, localGuess: conversation.readings.first?.text ?? "")
    }
}

/// What came of the brain's answer.
public enum SignLineGuessOutcome: Equatable, Sendable {
    /// The brain's line, to show as the question.
    case brainGuess(String)
    /// The brain's answer couldn't be used (why); the panel keeps the local guess.
    case keepLocalGuess(reason: String)
}

public enum SignLineGuessPrompt {
    public static let mostWords = 8
    public static let mostOptionsPerSign = 4
    /// Words the brain may add to join the signs' words.
    public static let joiningWords: Set<String> = [
        "a", "an", "the", "to", "my", "me", "i", "it", "this", "that", "on", "in", "for", "of", "and", "please", "is", "are", "you", "up", "down"
    ]
    /// The brain's turn is a one-line wording job: at most this long before the panel keeps its own guess.
    public static let waitSeconds: TimeInterval = 8

    /// The system prompt of the brain's turn.
    public static let systemPrompt = """
    You help a person who signs to their Mac in sign language. A camera reader turned their signs into guesses, and it \
    was not sure. Your only job: say in one short line what they most likely meant, using the guesses. Signers at a Mac \
    mostly greet or give short commands (open, close, search, press, scroll, read, type, stop, help, yes, no), and \
    "this" or "that" means what their pointer is on; when such a word is among a sign's guesses and close to the top, \
    it is usually the one meant. \
    Use only words from the guesses, a plain-English word a guess stands for (like push meaning press), or small \
    joining words (a, the, to, my, this, that). Keep the signs' order. You may leave out a sign whose guesses make no \
    sense together with the rest. Never add an action nobody signed. Reply with exactly one line: GUESS: <words>. If \
    nothing makes sense, reply GUESS: NONE.
    """

    /// The user turn: the signs and their guesses, and the basic words of the language.
    public static func prompt(for request: SignLineGuessRequest) -> String {
        var lines: [String] = ["Signed in \(request.language.fullName). Guesses for each sign, in signing order (how likely, 0 to 1):"]
        for (index, options) in request.optionsBySign.enumerated() {
            let listed = options.prefix(mostOptionsPerSign).map { option -> String in
                let word = SignWordNames.displayText(for: option.label)
                let standsFor = basicMeaning(of: option.label, language: request.language).map { $0 == word ? "" : " (= \($0))" } ?? ""
                return "\(word)\(standsFor) \(String(format: "%.2f", option.probability))"
            }
            lines.append("\(index + 1). " + listed.joined(separator: ", "))
        }
        lines.append("Reader's own best guess: \(request.localGuess.isEmpty ? "none" : request.localGuess)")
        return lines.joined(separator: "\n")
    }

    /// The brain's reply, checked: one "GUESS:" line whose every word the signs' options allow.
    public static func outcome(of reply: String, for request: SignLineGuessRequest) -> SignLineGuessOutcome {
        let guessLines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.lowercased().hasPrefix("guess:") }
        guard guessLines.count == 1, let guessLine = guessLines.first else { return .keepLocalGuess(reason: "no single GUESS line") }
        var guess = String(guessLine.dropFirst("guess:".count)).trimmingCharacters(in: .whitespaces)
        guess = guess.trimmingCharacters(in: CharacterSet(charactersIn: "\"'.!?").union(.whitespaces)).lowercased()
        guard !guess.isEmpty, guess != "none" else { return .keepLocalGuess(reason: "the brain found no meaning") }
        let words = guess.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard words.count <= mostWords else { return .keepLocalGuess(reason: "more than \(mostWords) words") }
        let signedWords = signedWords(for: request)
        let allowed = signedWords.union(joiningWords.map(comparable))
        if let stranger = words.first(where: { !allowed.contains(comparable($0)) }) {
            return .keepLocalGuess(reason: "\"\(stranger)\" isn't among the signs' guesses")
        }
        // At least one word must come from the signs themselves (not only joining words).
        guard words.contains(where: { signedWords.contains(comparable($0)) }) else { return .keepLocalGuess(reason: "no signed word in the guess") }
        return .brainGuess(words.joined(separator: " "))
    }

    /// The words the signs give: the options' words and the basic words they stand for. The brain may use these and
    /// `joiningWords`.
    static func signedWords(for request: SignLineGuessRequest) -> Set<String> {
        var allowed: Set<String> = []
        for options in request.optionsBySign {
            for option in options.prefix(mostOptionsPerSign) {
                for word in SignWordNames.displayText(for: option.label).split(separator: " ") { allowed.insert(comparable(String(word))) }
                if let meaning = basicMeaning(of: option.label, language: request.language) {
                    for word in meaning.split(separator: " ") { allowed.insert(comparable(String(word))) }
                }
            }
        }
        return allowed
    }

    /// The basic word a label stands for ("push" → "press"), nil when it isn't a basic.
    static func basicMeaning(of label: String, language: SignLanguage) -> String? {
        (language == .asl ? SignBasicWords.americanLabels : SignBasicWords.indianLabels)[label]
    }

    static func comparable(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}
