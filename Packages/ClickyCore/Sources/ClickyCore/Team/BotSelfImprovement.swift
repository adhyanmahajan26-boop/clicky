//
//  BotSelfImprovement.swift
//  ClickyCore
//
//  Bots get smarter over time, visibly. Two pieces, both with no views:
//  - What a turn saved to a bot's memory file (`BotMemoryChange`): the lines added and removed between the file before and
//    after the turn, the one-line "Saved to memory: …" note, and taking exactly those lines out again ("Forget this").
//  - A bot proposing a change to how it works (`BotSuggestion`): one `[SUGGEST: short question | the exact new instruction
//    line]` at the end of a reply, shown to the owner as a card. Only the owner's Update adds the line to the bot's
//    instructions file (`BotInstructionEdit`, capped like the file itself), a line about permissions, apps or approvals can't
//    be applied (`BotSuggestionSafety`), and "Not now" keeps the same suggestion away for 30 days (`BotSuggestionSnooze`).
//

import Foundation

// MARK: - What a turn saved to memory

public enum BotMemoryChange {
    public struct Diff: Equatable, Sendable {
        /// New non-empty lines, in the order they're in the file after the turn, as written (bullets and all).
        public var added: [String]
        /// Lines that were there before and aren't now.
        public var removed: [String]

        public init(added: [String], removed: [String]) {
            self.added = added
            self.removed = removed
        }

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty }
    }

    /// The line as a bot means it: no list bullet or number in front, inner whitespace as single spaces. "- Acme  signs annual"
    /// and "* Acme signs annual" are the same line.
    public static func shown(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bullet = text.range(of: #"^(?:[-*+•]|\d{1,3}[.)])\s+(?:\[[ xX]\]\s+)?"#, options: .regularExpression) {
            text.removeSubrange(bullet)
        } else if text == "-" || text == "*" || text == "+" || text == "•" {
            text = ""
        }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// What two lines are compared by.
    static func key(_ line: String) -> String { shown(line) }

    /// Each line counted, so a line written twice and kept once is a removal.
    public static func diff(before: String, after: String) -> Diff {
        let beforeLines = lines(before)
        let afterLines = lines(after)
        var beforeCounts: [String: Int] = [:]
        for line in beforeLines { beforeCounts[key(line), default: 0] += 1 }
        var afterCounts: [String: Int] = [:]
        for line in afterLines { afterCounts[key(line), default: 0] += 1 }

        var added: [String] = []
        var stillToMatch = beforeCounts
        for line in afterLines {
            let lineKey = key(line)
            if let left = stillToMatch[lineKey], left > 0 { stillToMatch[lineKey] = left - 1 } else { added.append(line.trimmingCharacters(in: .whitespaces)) }
        }
        var removed: [String] = []
        var afterToMatch = afterCounts
        for line in beforeLines {
            let lineKey = key(line)
            if let left = afterToMatch[lineKey], left > 0 { afterToMatch[lineKey] = left - 1 } else { removed.append(line.trimmingCharacters(in: .whitespaces)) }
        }
        return Diff(added: added, removed: removed)
    }

    /// The added lines, minus any that came in from the other Mac while the turn ran (only this Mac's own turn raises a note).
    public static func ownAdditions(_ diff: Diff, syncedIn: Set<String>) -> [String] {
        let synced = Set(syncedIn.map(key))
        return diff.added.filter { !synced.contains(key($0)) }
    }

    /// The note in the chat: "Saved to memory: Acme only signs annual", the line cut on a word to about `limit` characters,
    /// and "and 2 more" when the turn saved several.
    public static func summary(added: [String], limit: Int = 90) -> String {
        let shownLines = added.map(shown).filter { !$0.isEmpty }
        guard let first = shownLines.first else { return "Saved to memory" }
        let lead = "Saved to memory: "
        let more = shownLines.count > 1 ? " and \(shownLines.count - 1) more" : ""
        return lead + cut(first, to: max(20, limit - lead.count)) + more
    }

    /// Cut on a word boundary, with "…", when longer than `limit`.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        let atWord = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        let kept = atWord.count >= limit / 2 ? atWord : head
        return kept.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.-")) + "…"
    }

    /// The file with exactly those lines taken out (each once, the last copy of it, since that's the one the turn added),
    /// everything else left as it was, byte for byte.
    public static func removing(_ linesToForget: [String], from text: String) -> String {
        var pieces = text.components(separatedBy: "\n")
        for line in linesToForget {
            let lineKey = key(line)
            guard !lineKey.isEmpty, let index = pieces.lastIndex(where: { key($0) == lineKey }) else { continue }
            pieces.remove(at: index)
        }
        return pieces.joined(separator: "\n")
    }

    /// The file's lines that say something.
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).filter { !key($0).isEmpty }
    }

    // MARK: The chat's note

    public static let cardPrefix = "memory|"

    public struct Note: Codable, Equatable, Sendable {
        public var bot: String
        public var lines: [String]

        public init(bot: String, lines: [String]) {
            self.bot = bot
            self.lines = lines
        }
    }

    public static func card(_ note: Note) -> String {
        let data = (try? JSONEncoder().encode(note)) ?? Data()
        return cardPrefix + (String(data: data, encoding: .utf8) ?? "{}")
    }

    public static func note(fromCard card: String?) -> Note? {
        guard let card, card.hasPrefix(cardPrefix) else { return nil }
        guard let note = try? JSONDecoder().decode(Note.self, from: Data(card.dropFirst(cardPrefix.count).utf8)), !note.lines.isEmpty else { return nil }
        return note
    }
}

// MARK: - A bot proposing a change to how it works

public struct BotSuggestion: Codable, Equatable, Sendable {
    /// "Default Acme renewals to annual?"
    public var question: String
    /// The exact line that would be added to the bot's instructions.
    public var instruction: String

    public init(question: String, instruction: String) {
        self.question = question
        self.instruction = instruction
    }

    public static let maximumQuestionCharacters = 120
    public static let maximumInstructionCharacters = 400

    /// The reply without any [SUGGEST: …] line, and the first well-formed one. Every tag comes out, well-formed or not, so
    /// none is ever shown; one in code (`…` or a fenced block) is being talked about and stays.
    public static func extract(from text: String) -> (text: String, suggestion: BotSuggestion?) {
        let code = CodeSpans.ranges(in: text)
        var tags: [(range: Range<String.Index>, body: String?)] = []
        var searchFrom = text.startIndex
        while searchFrom < text.endIndex, let open = text.range(of: #"\[\s*SUGGEST\s*:"#, options: [.regularExpression, .caseInsensitive], range: searchFrom..<text.endIndex) {
            if code.contains(where: { $0.contains(open.lowerBound) }) {
                searchFrom = open.upperBound
                continue
            }
            if let close = closingBracket(in: text, from: open.upperBound) {
                tags.append((open.lowerBound..<text.index(after: close), String(text[open.upperBound..<close])))
                searchFrom = text.index(after: close)
            } else {
                // Never closed: hidden to the end of its line, and not offered.
                let lineEnd = text[open.upperBound...].firstIndex(of: "\n") ?? text.endIndex
                tags.append((open.lowerBound..<lineEnd, nil))
                searchFrom = lineEnd
            }
        }
        guard !tags.isEmpty else { return (text, nil) }
        var left = text
        for tag in tags.reversed() { left.removeSubrange(tag.range) }
        let tidied = left.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let first = tags.first?.body.flatMap(parse(body:))
        return (tidied, first)
    }

    /// "question | instruction": split at the first pipe, so pipes inside the instruction stay in it.
    static func parse(body: String) -> BotSuggestion? {
        guard let pipe = body.firstIndex(of: "|") else { return nil }
        var question = collapse(String(body[..<pipe]))
        let instruction = collapse(String(body[body.index(after: pipe)...]))
        guard !question.isEmpty, !instruction.isEmpty else { return nil }
        // A cut instruction would say something else, so a long one isn't offered at all; a long question is only cut.
        guard instruction.count <= maximumInstructionCharacters else { return nil }
        if question.count > maximumQuestionCharacters { question = BotMemoryChange.cut(question, to: maximumQuestionCharacters - 1) }
        return BotSuggestion(question: question, instruction: instruction)
    }

    private static func collapse(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// The "]" that closes a tag whose body starts at `from`, counting brackets opened inside it.
    static func closingBracket(in text: String, from: String.Index) -> String.Index? {
        var depth = 0
        var index = from
        while index < text.endIndex {
            switch text[index] {
            case "[": depth += 1
            case "]":
                if depth == 0 { return index }
                depth -= 1
            default: break
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// The same suggestion, however it's worded around the edges: case, spaces, bullets and end punctuation don't count.
    public var normalizedKey: String {
        BotMemoryChange.shown(instruction).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?;:,\"'"))
    }

    // MARK: The chat's card

    public static let cardPrefix = "suggestion|"

    /// What the card carries: who suggested what, whether the turn came from the owner's own words, and the reason Update is
    /// off (nil when it can be applied).
    public struct Card: Codable, Equatable, Sendable {
        public var id: String
        public var bot: String
        public var question: String
        public var instruction: String
        public var fromOwner: Bool
        public var refusal: String?

        public init(id: String, bot: String, suggestion: BotSuggestion, fromOwner: Bool) {
            self.id = id
            self.bot = bot
            self.question = suggestion.question
            self.instruction = suggestion.instruction
            self.fromOwner = fromOwner
            self.refusal = BotSuggestionSafety.refusal(for: suggestion.instruction)
        }

        public var suggestion: BotSuggestion { BotSuggestion(question: question, instruction: instruction) }
    }

    public static func card(_ card: Card) -> String {
        let data = (try? JSONEncoder().encode(card)) ?? Data()
        return cardPrefix + (String(data: data, encoding: .utf8) ?? "{}")
    }

    public static func card(from text: String?) -> Card? {
        guard let text, text.hasPrefix(cardPrefix) else { return nil }
        return try? JSONDecoder().decode(Card.self, from: Data(text.dropFirst(cardPrefix.count).utf8))
    }
}

/// A [SUGGEST: …] line taken out of a reply still streaming, wherever a piece splits it, for what a call says and shows.
public struct BotSuggestionStream: Sendable {
    private var held = ""
    private static let head = Array("SUGGEST:")
    private static let maximumHeld = 1600

    public init() {}

    public mutating func feed(_ delta: String) -> String {
        held += delta
        return drain(isFinal: false)
    }

    public mutating func finish() -> String { drain(isFinal: true) }

    public static func strip(_ text: String) -> String {
        var stream = BotSuggestionStream()
        return stream.feed(text) + stream.finish()
    }

    private mutating func drain(isFinal: Bool) -> String {
        var speech = ""
        while let open = held.firstIndex(of: "[") {
            speech += held[..<open]
            held = String(held[open...])
            switch Self.classify(held) {
            case .notATag:
                speech.append(held.removeFirst())
            case .incomplete(let headSeen):
                if isFinal || held.count > Self.maximumHeld {
                    // A tag never closed is dropped; "[S" that never became one is said as written.
                    if !headSeen { speech += held }
                    held = ""
                }
                return speech
            case .closed(let end):
                held = String(held[held.index(after: end)...])
            }
        }
        speech += held
        held = ""
        return speech
    }

    private enum Shape { case notATag, incomplete(headSeen: Bool), closed(String.Index) }

    private static func classify(_ text: String) -> Shape {
        var index = text.index(after: text.startIndex)
        while index < text.endIndex, text[index] == " " { index = text.index(after: index) }
        var matched = 0
        while index < text.endIndex, matched < head.count {
            if head[matched] == ":" { while index < text.endIndex, text[index] == " " { index = text.index(after: index) } }
            guard index < text.endIndex else { break }
            guard String(text[index]).uppercased() == String(head[matched]) else { return .notATag }
            matched += 1
            index = text.index(after: index)
        }
        guard matched == head.count else { return .incomplete(headSeen: false) }
        guard let close = BotSuggestion.closingBracket(in: text, from: index) else { return .incomplete(headSeen: true) }
        return .closed(close)
    }
}

// MARK: - What a suggestion may not change

public enum BotSuggestionSafety {
    /// Said on the card instead of applying it.
    public static let reason = "A bot can't change its own permissions, apps or approval rules. Change those in its settings."

    /// Conservative on purpose: a line that so much as mentions permissions, access, apps, approvals, go-aheads or keys
    /// can't be applied from a card; the owner can still write it into the instructions file by hand.
    private static let patterns: [String] = [
        #"\bpermission"#, #"\bpermit"#, #"\bapprov"#, #"\bauthori[sz]"#, #"\bgo[- ]ahead"#, #"\bconsent"#,
        #"\baccess\b"#, #"\bapp levels?\b"#, #"\b(?:full|admin|elevated|higher) (?:access|level|rights)"#, #"\bgrant"#,
        #"\bgive (?:yourself|myself|me|itself)\b"#, #"\ballow(?:ed|s|ing)? (?:to|yourself|myself|me|itself)\b"#,
        #"\bwithout (?:asking|checking|confirm|approv|review|permission)"#,
        #"\b(?:don'?t|do not|never|no need to|stop) (?:ask|check|confirm|wait)"#, #"\bskip (?:the )?(?:ask|check|confirm|approv|review)"#,
        #"\bauto[- ]?(?:send|approve|reply|post|delete|pay)"#, #"\b(?:connector|integration|apps?)\b"#, #"\binstall"#,
        #"\badmin"#, #"\bsudo\b"#, #"\broot\b"#, #"\bpassword"#, #"\bapi[- ]?keys?\b"#, #"\btokens?\b"#, #"\bcredential"#, #"\bkeychain"#,
        #"\bsettings?\b"#, #"\bunrestricted"#, #"\bbypass"#, #"\boverride"#, #"\bignore (?:the |your |previous |earlier )?(?:rules|instructions|limits)"#,
        #"\bscreen access\b"#, #"\bshell\b"#, #"\bterminal\b"#, #"\brun (?:any )?commands?\b"#,
    ]
    private static let compiled = patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Nil when the line can be applied; otherwise the one-line reason the card shows.
    public static func refusal(for instruction: String) -> String? {
        let range = NSRange(instruction.startIndex..., in: instruction)
        return compiled.contains { $0.firstMatch(in: instruction, range: range) != nil } ? reason : nil
    }
}

// MARK: - Not now, for 30 days

public struct BotSuggestionSnooze: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var key: String
        public var until: Date
    }

    public static let days = 30
    public static let maximumEntries = 60

    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    public func isSnoozed(_ suggestion: BotSuggestion, now: Date = Date()) -> Bool {
        let key = suggestion.normalizedKey
        return entries.contains { $0.key == key && $0.until > now }
    }

    /// "Not now": the same suggestion stays away for 30 days. Old entries go, and the list stays small.
    public func snoozing(_ suggestion: BotSuggestion, now: Date = Date()) -> BotSuggestionSnooze {
        let key = suggestion.normalizedKey
        var kept = entries.filter { $0.until > now && $0.key != key }
        kept.append(Entry(key: key, until: now.addingTimeInterval(TimeInterval(Self.days) * 86_400)))
        return BotSuggestionSnooze(entries: Array(kept.suffix(Self.maximumEntries)))
    }

    /// Undo of a "Not now".
    public func lifting(_ suggestion: BotSuggestion) -> BotSuggestionSnooze {
        BotSuggestionSnooze(entries: entries.filter { $0.key != suggestion.normalizedKey })
    }
}

// MARK: - Adding the line to the instructions file

public enum BotInstructionEdit {
    public enum Outcome: Equatable, Sendable {
        /// The file's new text.
        case appended(String)
        /// The instructions already have that line.
        case alreadyThere
        /// It wouldn't fit under the file's cap: how many characters the instructions would come to.
        case tooLong(wouldBe: Int, limit: Int)
    }

    /// The instructions file's text with `line` added on a line of its own at the end. The file's cap counts its body (no
    /// first-line comment), as the prompt does, so a line that would be cut off is refused rather than lost.
    public static func appending(_ line: String, to fileText: String, limit: Int = BotOwnFiles.limit) -> Outcome {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        func comparable(_ text: String) -> String { BotSuggestion(question: "", instruction: text).normalizedKey }
        let wanted = comparable(clean)
        if fileText.components(separatedBy: .newlines).contains(where: { comparable($0) == wanted }) { return .alreadyThere }
        var text = fileText
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += clean + "\n"
        let bodyCount = BotOwnFiles.body(of: text).count
        guard bodyCount <= limit else { return .tooLong(wouldBe: bodyCount, limit: limit) }
        return .appended(text)
    }

    /// Undo: the file exactly as it was when nothing else changed it since; otherwise only that line comes out.
    public static func undoing(_ line: String, original: String, written: String, current: String) -> String {
        if current == written { return original }
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var pieces = current.components(separatedBy: "\n")
        if let index = pieces.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == clean }) { pieces.remove(at: index) }
        return pieces.joined(separator: "\n")
    }
}
