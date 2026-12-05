//
//  TeamLedger.swift
//  ClickyCore
//
//  One shared record of facts for every bot: the team ledger. Bots kept their own copies of the same numbers in their memory files
//  and chats, and the copies drifted apart: on 5 Dec the mail manager said 75 Motocare invoices were held while the CEO's brief said
//  nine. Now a bot that learns a fact the others rely on writes one line at the end of its reply,
//
//      [LEDGER: held Motocare invoices = 77 | mail manager's 4 Dec route, list in held-motocare-invoices.md]
//
//  Vello takes the line out, keeps the newest value for that key (with who wrote it and when), and every bot's turn starts with the
//  ledger as it stands, marked as truer than anything it remembers. `[LEDGER: forget key]` removes a fact. Everything here is pure;
//  the app keeps the file (`Theo/Bots/ledger.json`).
//

import Foundation

public struct TeamLedgerEntry: Codable, Equatable, Sendable {
    /// The key as the bot wrote it the last time ("held Motocare invoices").
    public var key: String
    public var value: String
    /// Where the value came from, when the bot said.
    public var source: String?
    /// The bot's name.
    public var by: String
    public var at: Date
    /// The value before this one, and who set it, when it changed.
    public var previousValue: String?
    public var previousBy: String?

    public init(key: String, value: String, source: String? = nil, by: String, at: Date, previousValue: String? = nil, previousBy: String? = nil) {
        self.key = key
        self.value = value
        self.source = source
        self.by = by
        self.at = at
        self.previousValue = previousValue
        self.previousBy = previousBy
    }
}

public enum TeamLedgerChange: Equatable, Sendable {
    case set(key: String, value: String, source: String?)
    case forget(key: String)
}

public struct TeamLedger: Codable, Equatable, Sendable {
    /// By normalised key.
    public var entries: [String: TeamLedgerEntry]
    /// Every change, oldest first, at most `historyLimit`.
    public var history: [TeamLedgerEntry]

    public static let historyLimit = 300
    public static let entryLimit = 120
    public static let valueLimit = 400
    /// How much of the ledger goes into a turn.
    public static let promptCharacterCap = 3_000

    public init(entries: [String: TeamLedgerEntry] = [:], history: [TeamLedgerEntry] = []) {
        self.entries = entries
        self.history = history
    }

    /// A key as it's compared: its words, lowercased, without filler, in alphabetical order, so "held Motocare invoices" and
    /// "Motocare invoices held" are the same fact.
    public static func normalisedKey(_ key: String) -> String {
        let filler: Set<String> = ["the", "a", "an", "of", "for", "in", "on", "to", "and", "number", "count", "total"]
        let words = key.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty && !filler.contains($0) }
        return Array(Set(words)).sorted().joined(separator: " ")
    }

    // MARK: The tag

    static let tag = try! NSRegularExpression(pattern: #"(?im)^[ \t]*\[LEDGER:\s*([^\]\n]+)\][ \t]*$\n?"#)

    /// The ledger lines in a reply and the reply without them. A line in code stays as it is.
    public static func extract(from text: String) -> (text: String, changes: [TeamLedgerChange]) {
        let taken = BotTagWords.take(tag, from: text)
        return (taken.text, taken.bodies.compactMap(change(from:)))
    }

    /// "key = value | source" or "forget key".
    public static func change(from body: String) -> TeamLedgerChange? {
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("forget ") {
            let key = String(trimmed.dropFirst("forget ".count)).trimmingCharacters(in: .whitespaces)
            return normalisedKey(key).isEmpty ? nil : .forget(key: key)
        }
        guard let equals = trimmed.firstIndex(of: "=") else { return nil }
        let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
        var rest = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        var source: String?
        if let bar = rest.firstIndex(of: "|") {
            source = rest[rest.index(after: bar)...].trimmingCharacters(in: .whitespaces)
            rest = rest[..<bar].trimmingCharacters(in: .whitespaces)
        }
        guard !normalisedKey(key).isEmpty else { return nil }
        if rest.isEmpty { return .forget(key: key) }
        return .set(key: String(key.prefix(80)), value: String(rest.prefix(valueLimit)), source: source.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) })
    }

    /// A reply still streaming, with its ledger lines hidden, even half written.
    public static func withoutTags(streaming text: String) -> String {
        var left = extract(from: text).text
        if let open = left.range(of: #"(?i)\[\s*(?:L|LE|LED|LEDG|LEDGE|LEDGER)(?:\s*:[^\]]*)?$"#, options: .regularExpression) { left.removeSubrange(open) }
        return left
    }

    // MARK: Changing it

    /// Applies a bot's changes. Returns the facts whose value changed (for a note in the chat).
    @discardableResult
    public mutating func apply(_ changes: [TeamLedgerChange], by botName: String, at date: Date) -> [TeamLedgerEntry] {
        var changed: [TeamLedgerEntry] = []
        for change in changes {
            switch change {
            case .set(let key, let value, let source):
                let normal = Self.normalisedKey(key)
                let before = entries[normal]
                if let before, before.value == value, before.source == source {
                    // Said again: only when and by whom move on.
                    entries[normal]?.at = date
                    entries[normal]?.by = botName
                    continue
                }
                let entry = TeamLedgerEntry(key: key, value: value, source: source, by: botName, at: date,
                                            previousValue: before?.value, previousBy: before?.by)
                entries[normal] = entry
                history.append(entry)
                changed.append(entry)
            case .forget(let key):
                let normal = Self.normalisedKey(key)
                guard let before = entries.removeValue(forKey: normal) else { continue }
                let entry = TeamLedgerEntry(key: before.key, value: "(forgotten)", source: nil, by: botName, at: date, previousValue: before.value, previousBy: before.by)
                history.append(entry)
                changed.append(entry)
            }
        }
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        if entries.count > Self.entryLimit {
            // The facts nobody has touched longest go first.
            let oldest = entries.sorted { $0.value.at < $1.value.at }.prefix(entries.count - Self.entryLimit).map(\.key)
            for key in oldest { entries[key] = nil }
        }
        return changed
    }

    // MARK: The prompt

    /// How to use it, for every bot's instructions.
    public static let howTo = """
    The team ledger is the one shared record of facts for every bot (counts, totals, statuses, what's waiting on whom). It comes at \
    the start of each turn. It is newer and truer than your memory file, your chat or what another bot told you earlier: when they \
    disagree, the ledger wins, and say so if you had told someone otherwise. When you learn a fact other bots rely on, or a number \
    in it changes, end your reply with one line per fact: [LEDGER: short key = value | where it came from]. Use the same key as the \
    ledger when it's there. [LEDGER: forget key] removes a fact that no longer holds. Never put keys, passwords or card numbers in it.
    """

    /// The ledger for a turn: newest facts first, one line each, at most `characterCap` characters.
    public func promptBlock(now: Date = Date(), characterCap: Int = promptCharacterCap) -> String {
        let heading = "Team ledger (shared facts, newest first; truer than your memory):"
        guard !entries.isEmpty else { return heading + " empty so far." }
        var lines = [heading]
        var used = heading.count
        for entry in entries.values.sorted(by: { $0.at > $1.at }) {
            var line = "- \(entry.key) = \(entry.value) (\(entry.by), \(Self.age(entry.at, now: now)))"
            if let source = entry.source { line += " [\(source)]" }
            guard used + 1 + line.count <= characterCap else {
                lines.append("- … \(entries.count - (lines.count - 1)) older facts left out.")
                break
            }
            lines.append(line)
            used += 1 + line.count
        }
        return lines.joined(separator: "\n")
    }

    static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 3600 { return "\(max(1, seconds / 60))m ago" }
        if seconds < 86400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86400)d ago"
    }

    /// A note for the chat when a bot changed a fact another bot had set to something else, so a contradiction is seen.
    public static func contradictionNote(_ changed: [TeamLedgerEntry]) -> String? {
        let overruled = changed.filter { entry in
            guard let before = entry.previousValue, let previousBy = entry.previousBy else { return false }
            return previousBy != entry.by && before != "(forgotten)" && entry.value != "(forgotten)"
        }
        guard !overruled.isEmpty else { return nil }
        let parts = overruled.map { "\($0.key): \($0.value) (was \($0.previousValue ?? "") from \($0.previousBy ?? "another bot"))" }
        return "Team ledger updated: " + parts.joined(separator: "; ") + "."
    }
}
