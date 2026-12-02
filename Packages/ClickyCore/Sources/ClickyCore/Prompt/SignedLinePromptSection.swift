//
//  SignedLinePromptSection.swift
//  ClickyCore
//
//  What Vello's brain is told on top of a turn whose words came from Sign to text, and only then: the words are sign
//  glosses from a camera reader, so read the intent; ask one yes/no question when unsure; answer in short written words
//  (the person may not hear); "this", "that" and "here" mean what the pointer is on. It goes with that one turn (not in
//  the bots' standing instructions), so the bots' wording and `personaRevision` don't change. It goes in the brain's
//  prompt only, never in the owner's words that action tiers read (its examples name no app a tier rule looks for).
//  Pure Foundation.
//

import Foundation

/// Where the brain that gets the signed line stands, which decides how it learns what the pointer is on.
public enum SignedLineBrainPlace: String, Sendable, CaseIterable {
    /// Vello's chat: it reaches the screen through Pointer Assistant ([CLICKY: …]), which sees the screen and pointer.
    case velloChat
    /// A brain that is given the screen itself, with where the cursor is and what it's over (Pointer Assistant, or
    /// Vello on a call with hands).
    case seesTheScreen
}

public enum SignedLinePromptSection {
    /// The words on top of a signed turn. `confirmedByYes`: the reader was unsure and the person said yes to this
    /// reading on the hand sign panel, so it's what they meant and isn't asked about again.
    public static func text(language: SignLanguage, place: SignedLineBrainPlace, confirmedByYes: Bool) -> String {
        var sentences: [String] = [
            "This message was signed, not typed or spoken: a camera reader turned \(language.fullName) into sign glosses " +
                "(sign words in signing order, like ME WANT OPEN NOTES), and it can miss or misread words.",
            "Read what they mean, not the exact words."
        ]
        if confirmedByYes {
            sentences.append("The reader wasn't sure, so it asked them, and they said yes to these words: take them as meant.")
        } else {
            sentences.append("If you can't tell what they want, ask one short yes/no question (like \"Open Notes?\") and do nothing until they say yes.")
        }
        sentences.append("Answer in short, plain written words on screen: they may not hear, so never rely on voice alone.")
        switch place {
        case .velloChat:
            sentences.append("\"This\", \"that\" and \"here\" mean what their pointer is on: keep those words as they are in a [CLICKY: …] line, " +
                             "since Pointer Assistant sees the screen and the pointer.")
        case .seesTheScreen:
            sentences.append("\"This\", \"that\" and \"here\" mean what their pointer is on: the cursor line of the screen you're given says what it's over.")
        }
        return sentences.joined(separator: " ")
    }
}

/// Which turns get the section: Sign to text names the message it is about to send, and the brain's turn for exactly
/// that message takes the section, once. Typed and spoken messages never match, so they never get it; a note nobody
/// took is dropped after `lastsSeconds`.
public struct SignedLineTurnNotes: Sendable {
    public static let lastsSeconds: TimeInterval = 300
    private var waiting: [(message: String, section: String, at: Date)] = []

    public init() {}

    /// Sign to text is about to send `message`; its turn should carry `section`.
    public mutating func expect(section: String, forMessage message: String, at now: Date = Date()) {
        waiting.removeAll { now.timeIntervalSince($0.at) > Self.lastsSeconds || $0.message == message }
        waiting.append((message.trimmingCharacters(in: .whitespacesAndNewlines), section, now))
    }

    /// The section for this turn's message when it came from signing (taken, so it's used once); nil otherwise.
    public mutating func take(forMessage message: String, at now: Date = Date()) -> String? {
        waiting.removeAll { now.timeIntervalSince($0.at) > Self.lastsSeconds }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = waiting.firstIndex(where: { $0.message == trimmed }) else { return nil }
        return waiting.remove(at: index).section
    }

    /// The turn's prompt with the section on top, as the other per-turn notes are: "(section)\n\n" + prompt.
    public static func prompt(_ prompt: String, withSection section: String?) -> String {
        guard let section, !section.isEmpty else { return prompt }
        return "(\(section))\n\n" + prompt
    }
}

// MARK: - What goes on

/// A signed line on its way to Vello, Pointer Assistant or the app in front, made only from the gate's `.send` or a
/// yes (`confirmedByYes`): the plain words, the message for a brain, and the prompt section its turn carries.
public struct SignedLineDelivery: Equatable, Sendable {
    public let line: SignedLine
    public let language: SignLanguage
    public let confirmedByYes: Bool

    public init(line: SignedLine, language: SignLanguage, confirmedByYes: Bool) {
        self.line = line
        self.language = language
        self.confirmedByYes = confirmedByYes
    }

    /// The words alone, for the app in front.
    public var plainText: String { line.plainText }

    /// The words with the note on how they were read, for a brain.
    public var messageForBrain: String { line.messageForBrain(language: language) }

    /// The section on top of the brain's turn.
    public func promptSection(place: SignedLineBrainPlace) -> String {
        SignedLinePromptSection.text(language: language, place: place, confirmedByYes: confirmedByYes)
    }
}
