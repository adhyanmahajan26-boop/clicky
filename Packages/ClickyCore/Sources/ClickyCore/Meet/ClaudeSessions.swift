//
//  ClaudeSessions.swift
//  ClickyCore
//
//  What the owner's Claude sessions are doing, for Vello to tell them on a call or in a meeting ([SESSIONS]). Claude Code
//  (the terminal, the Claude app's Code tab and every harness run on it) writes each session as a JSON-lines file under
//  ~/.claude/projects/<folder>/<session id>.jsonl, one line per message. The app reads the end of each file that changed
//  lately; this file turns those lines into a short digest per session and the words the brain is given. Nothing is sent
//  anywhere and nothing is written.
//

import Foundation

/// One session, as far as the end of its file tells.
public struct ClaudeSessionDigest: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        /// In the middle of a turn: a tool running or a reply being written.
        case working
        /// Its turn ended: it answered and waits for the next message.
        case finishedTurn
        /// Asked for permission or a choice and waits for the owner.
        case waitingForOwner
        /// Nothing for a while.
        case idle
    }

    public var sessionID: String
    public var folder: String
    public var status: Status
    public var lastActivity: Date?
    /// The owner's last message in it, cut short.
    public var lastAsk: String
    /// Its last words, cut short.
    public var lastWords: String
    /// The tool it last used ("Bash", "Edit"…).
    public var lastTool: String
    /// A title Claude Code gave the session, when there is one.
    public var title: String

    public init(sessionID: String, folder: String, status: Status, lastActivity: Date?, lastAsk: String, lastWords: String, lastTool: String, title: String) {
        self.sessionID = sessionID
        self.folder = folder
        self.status = status
        self.lastActivity = lastActivity
        self.lastAsk = lastAsk
        self.lastWords = lastWords
        self.lastTool = lastTool
        self.title = title
    }
}

public enum ClaudeSessions {
    /// Files changed this recently are read.
    public static let recentHours = 12.0
    /// At most this many sessions are reported, newest first.
    public static let mostSessions = 12
    /// A file changed this recently with a turn under way is still working.
    public static let workingSeconds = 120.0
    /// How much of a file's end is read.
    public static let tailBytes = 256 * 1024
    static let longestQuote = 220

    /// The digest of one session from the last lines of its file. `fileModified`: the file's change time.
    public static func digest(tailLines: [String], sessionID: String, fallbackFolder: String, fileModified: Date?, now: Date) -> ClaudeSessionDigest {
        var folder = ""
        var lastAsk = ""
        var lastWords = ""
        var lastTool = ""
        var title = ""
        var lastTimestamp: Date?
        /// What the last message was: the assistant's text with no tool, a tool call, a tool's result, or the owner's words.
        var lastKind = ""
        let isoWithFraction = ISO8601DateFormatter()
        isoWithFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()

        for line in tailLines {
            guard let data = line.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let type = object["type"] as? String ?? ""
            if type == "summary", let summary = object["summary"] as? String { title = summary }
            if type == "custom-title" || type == "ai-title", let text = (object["customTitle"] ?? object["aiTitle"] ?? object["title"]) as? String { title = text }
            if let cwd = object["cwd"] as? String, !cwd.isEmpty { folder = cwd }
            if let stamp = object["timestamp"] as? String {
                lastTimestamp = isoWithFraction.date(from: stamp) ?? isoPlain.date(from: stamp) ?? lastTimestamp
            }
            guard type == "user" || type == "assistant", let message = object["message"] as? [String: Any] else { continue }
            let content = message["content"]
            if type == "user" {
                if let text = content as? String {
                    if isOwnersOwnWords(text) {
                        lastAsk = quote(text)
                        lastKind = "ask"
                    }
                } else if let blocks = content as? [[String: Any]] {
                    if blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
                        lastKind = "toolResult"
                    } else {
                        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " ")
                        if isOwnersOwnWords(text) {
                            lastAsk = quote(text)
                            lastKind = "ask"
                        }
                    }
                }
            } else {
                let blocks = content as? [[String: Any]] ?? []
                let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " ")
                let tools = blocks.compactMap { $0["type"] as? String == "tool_use" ? $0["name"] as? String : nil }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastWords = quote(text) }
                if let tool = tools.last {
                    lastTool = tool
                    lastKind = isAQuestionForTheOwner(tool) ? "question" : "toolCall"
                } else if !text.isEmpty {
                    lastKind = "answer"
                }
            }
        }

        let lastActivity = [lastTimestamp, fileModified].compactMap { $0 }.max()
        let secondsSince = lastActivity.map { now.timeIntervalSince($0) } ?? .infinity
        let status: ClaudeSessionDigest.Status
        switch lastKind {
        case "question":
            status = .waitingForOwner
        case "toolCall", "toolResult", "ask":
            status = secondsSince <= workingSeconds ? .working : (lastKind == "toolCall" ? .waitingForOwner : .idle)
        case "answer":
            status = secondsSince <= 30 * 60 ? .finishedTurn : .idle
        default:
            status = .idle
        }
        return ClaudeSessionDigest(sessionID: sessionID, folder: folder.isEmpty ? fallbackFolder : folder, status: status, lastActivity: lastActivity,
                                   lastAsk: lastAsk, lastWords: lastWords, lastTool: lastTool, title: title)
    }

    /// The owner's own words, not a system note, a command's output or a reminder Claude Code put in the user's turn.
    static func isOwnersOwnWords(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("<") || trimmed.hasPrefix("Caveat:") || trimmed.hasPrefix("[Request interrupted") { return false }
        return true
    }

    /// Tools that stop and ask the owner something.
    static func isAQuestionForTheOwner(_ tool: String) -> Bool {
        ["AskUserQuestion", "ExitPlanMode", "request_decision"].contains(tool)
    }

    static func quote(_ text: String) -> String {
        let flattened = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flattened.count > longestQuote ? String(flattened.prefix(longestQuote)) + "…" : flattened
    }

    /// The folder Claude Code's projects folder name stands for: "-Users-me-Code-app" → "/Users/me/Code/app" (a guess, since
    /// a "-" in a folder name looks the same; the session's own `cwd` wins when it has one).
    public static func folder(fromProjectDirectoryName name: String) -> String {
        name.hasPrefix("-") ? name.replacingOccurrences(of: "-", with: "/") : name
    }

    /// What the brain is given: one paragraph per session, newest first, plus the Claude app's sidebar when it was read.
    public static func report(_ sessions: [ClaudeSessionDigest], claudeAppSidebar: [String], now: Date) -> String {
        var parts: [String] = []
        if sessions.isEmpty {
            parts.append("No Claude Code session on this Mac did anything in the last \(Int(recentHours)) hours.")
        }
        for session in sessions.sorted(by: { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }).prefix(mostSessions) {
            let folderName = (session.folder as NSString).lastPathComponent
            var line = "- \(folderName.isEmpty ? "a session" : folderName)"
            if !session.title.isEmpty { line += " (\(quote(session.title)))" }
            line += ": " + statusWords(session.status)
            if let lastActivity = session.lastActivity { line += ", last active " + ago(now.timeIntervalSince(lastActivity)) }
            if !session.lastTool.isEmpty, session.status == .working { line += ", now using \(session.lastTool)" }
            line += "."
            if !session.lastAsk.isEmpty { line += " Last asked: \"\(session.lastAsk)\"" }
            if !session.lastWords.isEmpty { line += " Its latest words: \"\(session.lastWords)\"" }
            parts.append(line)
        }
        let sidebar = claudeAppSidebar.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !sidebar.isEmpty {
            parts.append("The Claude app's sidebar shows: " + sidebar.prefix(30).joined(separator: " · "))
        }
        return parts.joined(separator: "\n")
    }

    static func statusWords(_ status: ClaudeSessionDigest.Status) -> String {
        switch status {
        case .working: return "working right now"
        case .finishedTurn: return "finished and waiting for the next message"
        case .waitingForOwner: return "waiting for the owner to answer or allow something"
        case .idle: return "idle"
        }
    }

    static func ago(_ seconds: TimeInterval) -> String {
        if seconds < 90 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) minutes ago" }
        let hours = Int(seconds / 3_600)
        return hours == 1 ? "an hour ago" : "\(hours) hours ago"
    }
}
