//
//  SpaceCarryOver.swift
//  ClickyCore
//
//  The Space so far, for a new brain (1 Dec). Every call start, app restart or switch of brain started Claude with no
//  memory, and in a Space where that happened every few minutes the bot lost the thread ("troubled replying, maintaining
//  context"). The last lines heard and said are kept, and a new brain gets them once, with its first turn, when the Space
//  is still the same one (the last line under 30 minutes old).
//

import Foundation

public struct SpaceCarryOver: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// Who said it as read off the screen; nil for someone unread. Unused for the bot's own lines.
        public var speaker: String?
        public var text: String
        public var isTheBot: Bool
        public var at: Double

        public init(speaker: String?, text: String, isTheBot: Bool, at: Double) {
            self.speaker = speaker
            self.text = text
            self.isTheBot = isTheBot
            self.at = at
        }
    }

    public static let keptLines = 20
    public static let longestLineCharacters = 300
    /// Older than this, it's another Space (or the same one long after): a new brain starts fresh.
    public static let sameSpaceSeconds: Double = 30 * 60

    public private(set) var lines: [Line] = []

    public init(lines: [Line] = []) { self.lines = lines }

    public mutating func add(speaker: String?, text: String, isTheBot: Bool, at time: Double) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        lines.append(Line(speaker: speaker, text: String(cleaned.prefix(Self.longestLineCharacters)), isTheBot: isTheBot, at: time))
        if lines.count > Self.keptLines { lines.removeFirst(lines.count - Self.keptLines) }
    }

    /// Still the same Space: something was heard or said in the last 30 minutes.
    public func isFresh(at time: Double) -> Bool {
        guard let last = lines.last else { return false }
        return time - last.at < Self.sameSpaceSeconds
    }

    /// What goes once to a new brain, ahead of its first turn. `label` turns a speaker's name into what the brain may see
    /// (a persona that hides names); without it, the name as read.
    public func note(at time: Double, label: ((String?) -> String)? = nil) -> String? {
        guard isFresh(at: time), !lines.isEmpty else { return nil }
        let shown = lines.map { line -> String in
            if line.isTheBot { return "You: " + line.text }
            let who = label?(line.speaker) ?? line.speaker ?? "Someone"
            return who + ": " + line.text
        }
        return "(You were restarted a moment ago. This is the same X Space; here is what was said just before, so you keep the thread. "
            + "It's context only: don't answer it again or mention the restart.\n" + shown.joined(separator: "\n") + ")"
    }
}
