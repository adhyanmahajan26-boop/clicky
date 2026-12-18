//
//  CallSaidHistory.swift
//  ClickyCore
//
//  What Vello said on a call, newest last, for the call window's Repeat button: the last 20 sentences, its own and the
//  lines the owner typed in Speak mode. A line is kept as written (the transcript's text); the voice gets it again
//  through the same path as any line, so it sounds in whichever voice is on now.
//

import Foundation

public struct CallSaidHistory: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let text: String
        /// Typed by the owner in Speak mode, not written by the brain.
        public let wasTyped: Bool
        public let at: Date

        public init(id: UUID = UUID(), text: String, wasTyped: Bool, at: Date = Date()) {
            self.id = id
            self.text = text
            self.wasTyped = wasTyped
            self.at = at
        }
    }

    public static let limit = 20

    public private(set) var entries: [Entry] = []

    public init() {}

    /// Keeps a said line. Nothing with no letters ("…", an emoji), and the same line twice in a row only once (a repeat
    /// said again isn't a new line). The oldest goes once there are more than `limit`.
    @discardableResult
    public mutating func add(_ text: String, wasTyped: Bool, at: Date = Date()) -> Entry? {
        let line = Self.cleaned(text)
        guard line.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }
        if let last = entries.last, last.text == line { return nil }
        let entry = Entry(text: line, wasTyped: wasTyped, at: at)
        entries.append(entry)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        return entry
    }

    public func entry(_ id: UUID) -> Entry? { entries.first { $0.id == id } }

    /// Newest first, as the Repeat menu lists them.
    public var newestFirst: [Entry] { entries.reversed() }

    /// One line: runs of spaces and line breaks become one space, ends trimmed.
    public static func cleaned(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// What the Repeat menu shows for a line: up to `width` characters, cut at a word with "…".
    public static func menuTitle(_ text: String, width: Int = 70) -> String {
        guard text.count > width else { return text }
        let cut = String(text.prefix(width))
        let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        return atWord + "…"
    }
}

/// Speak mode: the owner types, Vello says it word for word. What the brain is told afterwards, so the conversation
/// knows those words were said in its voice.
public enum CallTypedLine {
    public static func brainNote(_ said: [String], owner: String) -> String? {
        let lines = said.map(CallSaidHistory.cleaned).filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let quoted = lines.map { "\"\($0)\"" }.joined(separator: " ")
        return "(Since your last answer you also said, in your own voice, words \(owner) typed for you: \(quoted). Treat them as said by you; "
            + "don't repeat them.)"
    }
}
