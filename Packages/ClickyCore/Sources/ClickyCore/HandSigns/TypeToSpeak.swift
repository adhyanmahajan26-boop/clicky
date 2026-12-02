//
//  TypeToSpeak.swift
//  ClickyCore
//
//  Type to speak, for someone who can't speak: they type a line (or pick a saved phrase) and Vello says it out loud,
//  the same way Speak for me says a sign's phrase. This is the pure part: cleaning what was typed and the book of
//  saved phrases (`v5.handSigns.typeToSpeak.phrases`, a JSON array of strings). Nothing here plays sound.
//

import Foundation

/// What gets said for a typed line: spaces and line breaks squeezed to single spaces, cut to a length a voice can say
/// in one go. Nil when nothing is left to say.
public enum TypedSpeech {
    /// Longer than anyone types to say at once, short enough that a slip of the paste key can't read out a document.
    public static let mostCharactersSaidAtOnce = 400

    public static func wordsToSay(_ typedText: String) -> String? {
        let words = typedText.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let joinedWords = words.joined(separator: " ")
        guard !joinedWords.isEmpty else { return nil }
        return String(joinedWords.prefix(mostCharactersSaidAtOnce))
    }
}

/// The phrases someone saves to say with one click. Order is theirs (newest at the end); the same phrase in another
/// case or spacing is not saved twice.
public struct SpokenPhraseBook: Equatable, Sendable {
    /// Enough for a day's set phrases; past this a new one is refused rather than an old one dropped without asking.
    public static let mostPhrases = 40
    /// A saved phrase is a line, not a speech.
    public static let longestPhraseCharacters = 200

    /// What someone who has never saved a phrase starts with: the lines people who can't speak use most.
    public static let startingPhrases = [
        "Yes",
        "No",
        "Thank you",
        "Please wait, I'm typing",
        "I can't speak, but I can hear you",
        "Could you write that down for me?"
    ]

    public enum SaveOutcome: Equatable, Sendable {
        case saved
        case nothingToSave
        case alreadySaved
        case bookIsFull
    }

    public private(set) var phrases: [String]

    /// Cleans and de-duplicates what it's given, keeping the first of each and at most `mostPhrases`.
    public init(phrases: [String] = []) {
        self.phrases = []
        for phrase in phrases where self.phrases.count < Self.mostPhrases {
            _ = save(phrase)
        }
    }

    public static var starting: SpokenPhraseBook { SpokenPhraseBook(phrases: startingPhrases) }

    /// A phrase as it is kept: one line, single spaces, at most `longestPhraseCharacters`. Empty when nothing is left.
    public static func cleaned(_ phrase: String) -> String {
        String((TypedSpeech.wordsToSay(phrase) ?? "").prefix(longestPhraseCharacters))
    }

    public func contains(_ phrase: String) -> Bool {
        let comparablePhrase = Self.comparable(Self.cleaned(phrase))
        return phrases.contains { Self.comparable($0) == comparablePhrase }
    }

    @discardableResult
    public mutating func save(_ phrase: String) -> SaveOutcome {
        let cleanedPhrase = Self.cleaned(phrase)
        guard !cleanedPhrase.isEmpty else { return .nothingToSave }
        guard !contains(cleanedPhrase) else { return .alreadySaved }
        guard phrases.count < Self.mostPhrases else { return .bookIsFull }
        phrases.append(cleanedPhrase)
        return .saved
    }

    public mutating func remove(_ phrase: String) {
        let comparablePhrase = Self.comparable(Self.cleaned(phrase))
        phrases.removeAll { Self.comparable($0) == comparablePhrase }
    }

    /// Saved as a JSON array of strings.
    public func encode() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: phrases),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    /// Nothing saved yet (nil) or unreadable: the starting phrases. A saved empty list stays empty, because that is
    /// someone who removed every phrase on purpose.
    public static func decode(_ json: String?) -> SpokenPhraseBook {
        guard let data = json?.data(using: .utf8),
              let savedPhrases = (try? JSONSerialization.jsonObject(with: data)) as? [String] else { return .starting }
        return SpokenPhraseBook(phrases: savedPhrases)
    }

    private static func comparable(_ phrase: String) -> String {
        phrase.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
    }
}
