//
//  SignBasicWords.swift
//  ClickyCore
//
//  Sign to text's basics: the greetings and command words a person signing to Vello needs first (hello, good
//  morning, thank you, yes, no, help, open, close, search, press, up, down, stop, read, write…). The word models read
//  hundreds of signs, most of them never needed at a Mac; when the reader is unsure, a basic word among its close
//  guesses is the likelier meaning. So, with no retraining:
//
//  - the basics are the labels of the shipped word models that are basics (`labels(for:)`), with the wished-for words
//    neither model has listed as gaps (`gaps(for:)`), to be taught (taught signs) or trained later;
//  - when a sign is unsure, its guesses are ordered by probability × `SignBasicsPreference.preference` for a basic word
//    (only the order: the pick row's numbers and the question's first reading; `SignAskSettings.preferringBasics`);
//  - a basic guess could be offered from a lower probability than other guesses (`leastBasicGuessProbabilityToOffer`);
//    measured, that only added basic words to other signs, so it is the same bar as every guess.
//
//  None of this sends anything: how sure a sign is stays the model's own probability, so an unsure line is still
//  only a question and a never-taught sign is still asked about or left out, never sent. Pure Foundation.
//

import Foundation

public enum SignBasicWords {
    /// The words people need first at a Mac, as asked for (2 Dec 2026), in plain words.
    public static let wishedFor: [String] = [
        "hello", "good morning", "thank you", "yes", "no", "please", "help", "open", "close", "search", "find", "mail",
        "press", "click", "this", "that", "scroll", "up", "down", "back", "next", "stop", "send", "type", "read",
        "what", "where"
    ]

    /// The labels of the shipped American model (SignWordsASL, 562 signs) that are basics, with the wished-for word each
    /// stands for when it isn't the same (find and look for search, push for press, write for type). Checked against
    /// Resources/SignModels/SignWordsASL.labels.json by SignBasicWordsTests.
    public static let americanLabels: [String: String] = [
        "hello": "hello", "hi": "hello", "good": "good", "morning": "morning", "thankyou": "thank you", "yes": "yes",
        "no": "no", "please": "please", "help": "help", "open": "open", "close": "close", "find": "search",
        "look": "search", "push": "press", "that": "that", "up": "up", "down": "down", "stop": "stop",
        "write": "type", "read": "read", "what": "what", "where": "where", "how": "how", "are": "are"
    ]

    /// The labels of the shipped Indian model (SignWordsISL, 261 signs) that are basics (letter for mail). Checked
    /// against Resources/SignModels/SignWordsISL.labels.json by SignBasicWordsTests.
    public static let indianLabels: [String: String] = [
        "hello": "hello", "good": "good", "morning": "morning", "goodmorning": "good morning",
        "goodafternoon": "good afternoon", "goodevening": "good evening", "goodnight": "good night",
        "howareyou": "how are you", "thankyou": "thank you", "you": "you", "letter": "mail", "computer": "computer"
    ]

    /// The model labels that are basics in one language.
    public static func labels(for language: SignLanguage) -> Set<String> {
        Set((language == .asl ? americanLabels : indianLabels).keys)
    }

    /// The wished-for words that language's word model has no sign for: to be taught by the person, or trained.
    public static func gaps(for language: SignLanguage) -> [String] {
        let labelsAndMeanings = language == .asl ? americanLabels : indianLabels
        let covered = Set(labelsAndMeanings.values).union(labelsAndMeanings.keys.map { SignWordNames.displayText(for: $0) })
        let coveredWords = Set(covered.flatMap { $0.split(separator: " ").map(String.init) }).union(covered)
        return wishedFor.filter { wish in
            if covered.contains(wish) { return false }
            // "good morning" is covered by good + morning signed one after the other.
            let parts = wish.split(separator: " ").map(String.init)
            return !(parts.count > 1 && parts.allSatisfy { coveredWords.contains($0) })
        }
    }

    public static func isBasic(_ label: String, language: SignLanguage) -> Bool {
        labels(for: language).contains(label)
    }
}

/// How much a basic word is preferred among an unsure sign's guesses. Measured with `sign-eval ask` (its basics table),
/// 2 Dec 2026, docs/SIGN-LANGUAGE.md: on 224 PopSign test clips of basic words (signers the model never saw), the
/// basic word was option 1 on 49.1% of asked clips with no preference, 53.7% at 2, 55.6% at 3, 58.3% at 4 (within the
/// first 4 options: 74.1% at every setting); INCLUDE test 92.3% → 100% from 3. The cost, other signs shown a basic
/// word as option 1: PopSign 0.4% → 1.2% at 3, INCLUDE 1.1% → 1.7%, ASL strangers' tuning half 6.1% → 8.5%. A lower
/// offer bar for basics (0.06) found no basic word that 0.12 missed and only added basic words to other signs
/// (strangers 9.6%), so basics are offered from the same bar as every guess.
public enum SignBasicsPreference {
    /// A basic guess is ordered as if it were this many times as likely.
    public static let preference: Float = 3.0
    /// A basic guess is offered (as a swap, or an unclear sign's guess) from this probability; the same as
    /// `SignAskSettings.leastGuessProbabilityToOffer` (0.12), measured above.
    public static let leastBasicGuessProbabilityToOffer: Float = 0.12
}
