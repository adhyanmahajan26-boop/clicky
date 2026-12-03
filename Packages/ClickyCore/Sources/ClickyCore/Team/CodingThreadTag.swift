//
//  CodingThreadTag.swift
//  ClickyCore
//
//  [THREAD: <project> | <agent> | <thread id or "new"> | <the prompt to send>]: Vello's one line for coding work that goes into one of the
//  owner's projects, continuing a thread there or starting a new one. The line is never shown or spoken: the app turns it into a confirm
//  card, and only the owner's yes sends anything.
//

import Foundation

public struct CodingThreadOrder: Equatable, Sendable {
    public var project: String
    public var agent: String
    /// Nil for "new".
    public var threadID: String?
    public var prompt: String

    public init(project: String, agent: String, threadID: String?, prompt: String) {
        self.project = project
        self.agent = agent
        self.threadID = threadID
        self.prompt = prompt
    }

    /// The agent's harness id, from the name Vello wrote ("Claude Code", "codex", …). Nil for one Vello doesn't know.
    public var harness: String? {
        let lowered = agent.trimmingCharacters(in: .whitespaces).lowercased()
        if let named = CodingThreadIndex.agentNamed(in: lowered) { return named }
        return ["claude", "codex", "antigravity", "gemini", "cursor", "opencode", "grok", "t3"].contains(lowered) ? lowered : nil
    }
}

/// What a [THREAD:] line means against the index.
public enum CodingThreadResolution: Equatable, Sendable {
    case existing(CodingProject, CodingThreadRecord)
    case new(CodingProject, harness: String)
    case unknownProject(String)
    case unknownThread(CodingProject, String)
    case unknownAgent(String)
}

public enum CodingThreadTag {
    private static let head = try! NSRegularExpression(pattern: #"(?i)\[\s*THREAD\s*:"#)

    /// Takes every [THREAD: …] line out of the text; the first well-formed one is the order. A line that never closes is cut to its
    /// end of line, so a broken tag still never shows.
    public static func extract(from text: String) -> (text: String, order: CodingThreadOrder?) {
        var remaining = text
        var order: CodingThreadOrder?
        while let match = head.firstMatch(in: remaining, range: NSRange(remaining.startIndex..., in: remaining)),
              let range = Range(match.range, in: remaining) {
            let bodyStart = range.upperBound
            let end = closingBracket(in: remaining, from: bodyStart)
            let bodyEnd = end ?? (remaining[bodyStart...].firstIndex(of: "\n") ?? remaining.endIndex)
            if end != nil, order == nil { order = parse(body: String(remaining[bodyStart..<bodyEnd])) }
            let removeEnd = end.map { remaining.index(after: $0) } ?? bodyEnd
            remaining.removeSubrange(range.lowerBound..<removeEnd)
        }
        return (tidied(remaining), order)
    }

    /// The `]` that closes a tag, skipping any [ … ] pairs inside its prompt.
    static func closingBracket(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var index = start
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

    /// "project | agent | id or new | prompt". The prompt is everything after the third bar, bars and all.
    public static func parse(body: String) -> CodingThreadOrder? {
        let parts = body.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 4, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty, !parts[3].isEmpty else { return nil }
        let placeholders = ["<project name>", "project name", "<agent>", "<the prompt to send>", "the prompt to send"]
        guard !placeholders.contains(parts[0].lowercased()), !placeholders.contains(parts[3].lowercased()) else { return nil }
        let thread = parts[2].trimmingCharacters(in: CharacterSet(charactersIn: "\"'`<>"))
        let isNew = ["new", "none", "-", "new thread"].contains(thread.lowercased())
        return CodingThreadOrder(project: parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\"'`")), agent: parts[1],
                                 threadID: isNew ? nil : thread, prompt: parts[3])
    }

    /// While a reply streams in: nothing from "[THREAD" on until it closes, and a half-typed "[THR" at the very end stays hidden too.
    public static func withoutTags(streaming text: String) -> String {
        var shown = text
        while let match = head.firstMatch(in: shown, range: NSRange(shown.startIndex..., in: shown)), let range = Range(match.range, in: shown) {
            if let end = closingBracket(in: shown, from: range.upperBound) {
                shown.removeSubrange(range.lowerBound...end)
            } else {
                shown.removeSubrange(range.lowerBound...)
            }
        }
        if let partial = shown.range(of: #"(?i)\[\s*(?:T|TH|THR|THRE|THREA|THREAD)?\s*$"#, options: .regularExpression) { shown.removeSubrange(partial) }
        return shown
    }

    private static func tidied(_ text: String) -> String {
        text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The order against the index: a project and thread that are really there, or what's wrong. Never a made-up project or id.
    public static func resolve(_ order: CodingThreadOrder, in index: CodingThreadIndex) -> CodingThreadResolution {
        guard let project = index.project(named: order.project) else { return .unknownProject(order.project) }
        if let threadID = order.threadID {
            guard let thread = index.thread(threadID, in: project) else { return .unknownThread(project, threadID) }
            return .existing(project, thread)
        }
        guard let harness = order.harness ?? project.threads.first?.harness else { return .unknownAgent(order.agent) }
        return .new(project, harness: harness)
    }
}
