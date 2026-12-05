//
//  CodingThreadSummary.swift
//  ClickyCore
//
//  What a Claude Code or Codex thread is about and where it got to, read from its transcript without changing anything. Vello's
//  prompt only lists thread titles (CodingThreadIndex), so "how far did the sign language thread get?" got a guess. Vello now asks
//  for a summary (the `claudia_thread_summary` tool): the first request, the newest exchanges, the files it edited, the commands it
//  ran and how the last turn ended. Pure: the app finds the file and hands its lines here.
//

import Foundation

public struct CodingThreadSummary: Equatable, Sendable {
    public struct Exchange: Equatable, Sendable {
        public var role: String
        public var text: String
        public var at: Date?
    }

    public var harness: String
    public var threadID: String
    public var folder: String?
    public var title: String?
    public var started: Date?
    public var lastActive: Date?
    public var ownerMessages = 0
    public var agentMessages = 0
    public var firstRequest: String?
    /// The newest owner and agent messages, oldest first.
    public var recent: [Exchange] = []
    /// Files it wrote or edited, most recent last, each once.
    public var filesEdited: [String] = []
    /// Shell commands it ran, the last few.
    public var commands: [String] = []
    /// Tool errors it hit, the last few.
    public var errors: [String] = []
    public var toolCalls = 0

    public static let recentLimit = 8
    public static let messageCharacterLimit = 700
    public static let summaryCharacterCap = 7_000

    public init(harness: String, threadID: String) {
        self.harness = harness
        self.threadID = threadID
    }

    // MARK: Reading a transcript

    static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static let dateReader: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return dateReader.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// Text that is the harness's own plumbing, not something the owner said: command wrappers, reminders, interrupts.
    static func isPlumbing(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("<command-") || trimmed.hasPrefix("<local-command") || trimmed.hasPrefix("<system-reminder>")
            || trimmed.hasPrefix("[Request interrupted") || trimmed.hasPrefix("Caveat:") || trimmed.hasPrefix("<environment_context>")
            || trimmed.hasPrefix("<user_instructions>") || trimmed.hasPrefix("# AGENTS.md") || trimmed.hasPrefix("<permissions")
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        let squeezed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return squeezed.count > limit ? String(squeezed.prefix(limit - 1)) + "\u{2026}" : squeezed
    }

    mutating func noteMessage(role: String, text: String, at: Date?) {
        guard !Self.isPlumbing(text) else { return }
        if role == "owner" {
            ownerMessages += 1
            if firstRequest == nil { firstRequest = Self.cut(text, 1_200) }
        } else {
            agentMessages += 1
        }
        recent.append(Exchange(role: role, text: Self.cut(text, Self.messageCharacterLimit), at: at))
        if recent.count > Self.recentLimit { recent.removeFirst(recent.count - Self.recentLimit) }
    }

    mutating func noteTool(name: String, input: [String: Any]) {
        toolCalls += 1
        let lowered = name.lowercased()
        if ["edit", "write", "multiedit", "notebookedit", "apply_patch"].contains(lowered) || lowered.hasSuffix("apply_patch") {
            if let path = (input["file_path"] ?? input["path"] ?? input["notebook_path"]) as? String { noteFile(path) }
            if let patch = input["input"] as? String ?? input["patch"] as? String {
                for line in patch.split(separator: "\n") where line.hasPrefix("*** Update File: ") || line.hasPrefix("*** Add File: ") {
                    noteFile(String(line.split(separator: ":", maxSplits: 1)[1]).trimmingCharacters(in: .whitespaces))
                }
            }
        }
        if ["bash", "shell", "exec_command", "local_shell"].contains(lowered) || lowered.hasSuffix("shell") {
            let command = input["command"] as? String ?? (input["command"] as? [String])?.joined(separator: " ") ?? input["cmd"] as? String
            if let command {
                commands.append(Self.cut(command, 160))
                if commands.count > 6 { commands.removeFirst(commands.count - 6) }
            }
        }
    }

    mutating func noteFile(_ path: String) {
        filesEdited.removeAll { $0 == path }
        filesEdited.append(path)
        if filesEdited.count > 25 { filesEdited.removeFirst(filesEdited.count - 25) }
    }

    mutating func noteError(_ text: String) {
        errors.append(Self.cut(text, 240))
        if errors.count > 4 { errors.removeFirst(errors.count - 4) }
    }

    mutating func noteTime(_ at: Date?) {
        guard let at else { return }
        if started == nil || at < started! { started = at }
        if lastActive == nil || at > lastActive! { lastActive = at }
    }

    /// A Claude Code transcript (`~/.claude/projects/<folder>/<id>.jsonl`).
    public static func fromClaude(lines: [String], threadID: String) -> CodingThreadSummary {
        var summary = CodingThreadSummary(harness: "claude", threadID: threadID)
        for line in lines {
            guard let event = object(line) else { continue }
            let at = date(event["timestamp"])
            if let cwd = event["cwd"] as? String, summary.folder == nil { summary.folder = cwd }
            if event["type"] as? String == "summary", let text = event["summary"] as? String { summary.title = text }
            if event["type"] as? String == "custom-title" || event["type"] as? String == "ai-title", let text = event["title"] as? String ?? event["customTitle"] as? String ?? event["aiTitle"] as? String { summary.title = text }
            guard let type = event["type"] as? String, type == "user" || type == "assistant", let message = event["message"] as? [String: Any] else { continue }
            if event["isMeta"] as? Bool == true || event["isSidechain"] as? Bool == true { continue }
            summary.noteTime(at)
            let role = type == "user" ? "owner" : "agent"
            if let text = message["content"] as? String {
                summary.noteMessage(role: role, text: text, at: at)
                continue
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            var words: [String] = []
            for block in blocks {
                switch block["type"] as? String {
                case "text": if let text = block["text"] as? String { words.append(text) }
                case "tool_use": summary.noteTool(name: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
                case "tool_result":
                    if block["is_error"] as? Bool == true {
                        let content = block["content"] as? String ?? ((block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? "")
                        summary.noteError(content)
                    }
                default: break
                }
            }
            let joined = words.joined(separator: "\n")
            if !joined.isEmpty { summary.noteMessage(role: role, text: joined, at: at) }
        }
        return summary
    }

    /// A Codex rollout (`~/.codex/sessions/YYYY/MM/DD/rollout-…-<id>.jsonl`).
    public static func fromCodex(lines: [String], threadID: String) -> CodingThreadSummary {
        var summary = CodingThreadSummary(harness: "codex", threadID: threadID)
        for line in lines {
            guard let event = object(line), let payload = event["payload"] as? [String: Any] else { continue }
            let at = date(event["timestamp"])
            let type = event["type"] as? String
            if type == "session_meta" || type == "turn_context", summary.folder == nil, let cwd = payload["cwd"] as? String { summary.folder = cwd }
            guard type == "response_item" else { continue }
            summary.noteTime(at)
            switch payload["type"] as? String {
            case "message":
                guard let role = payload["role"] as? String, role == "user" || role == "assistant" else { continue }
                let text = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                summary.noteMessage(role: role == "user" ? "owner" : "agent", text: text, at: at)
            case "function_call", "custom_tool_call", "local_shell_call":
                var input: [String: Any] = [:]
                if let arguments = payload["arguments"] as? String, let parsed = object(arguments) { input = parsed }
                if let raw = payload["input"] as? String { input["input"] = raw }
                if let action = payload["action"] as? [String: Any] { input.merge(action) { left, _ in left } }
                summary.noteTool(name: payload["name"] as? String ?? (payload["type"] as? String == "local_shell_call" ? "local_shell" : ""), input: input)
            case "function_call_output", "custom_tool_call_output":
                let output = payload["output"] as? String ?? ((payload["output"] as? [String: Any])?["content"] as? String ?? "")
                if output.range(of: #"(?i)"exit_code":\s*[1-9]|exit code: [1-9]|error:"#, options: .regularExpression) != nil { summary.noteError(output) }
            default:
                break
            }
        }
        return summary
    }

    // MARK: Words for Vello

    public func text(now: Date = Date(), characterCap: Int = summaryCharacterCap) -> String {
        var lines: [String] = []
        let agent = harness == "claude" ? "Claude Code" : harness == "codex" ? "Codex" : harness
        lines.append("\(agent) thread \(threadID)" + (title.map { ": \"\($0)\"" } ?? ""))
        if let folder { lines.append("Folder: \(folder)") }
        if let started, let lastActive {
            lines.append("Started \(CodingThreadIndex.age(of: started, now: now)) ago, last active \(CodingThreadIndex.age(of: lastActive, now: now)) ago. " +
                         "\(ownerMessages) message\(ownerMessages == 1 ? "" : "s") from the owner, \(agentMessages) from the agent, \(toolCalls) tool call\(toolCalls == 1 ? "" : "s").")
        }
        if let firstRequest { lines.append("First request: \(firstRequest)") }
        if !filesEdited.isEmpty { lines.append("Files it edited (newest last): " + filesEdited.suffix(15).joined(separator: ", ")) }
        if !commands.isEmpty { lines.append("Last commands: " + commands.joined(separator: " ; ")) }
        if !errors.isEmpty { lines.append("Errors it hit lately: " + errors.joined(separator: " | ")) }
        if !recent.isEmpty {
            lines.append("Newest messages, oldest first:")
            for exchange in recent { lines.append("- \(exchange.role == "owner" ? "Owner" : "Agent"): \(exchange.text)") }
        }
        if let last = recent.last {
            lines.append(last.role == "agent" ? "The agent spoke last, so the thread is waiting for the owner." : "The owner spoke last: the agent may still be working, or stopped before answering.")
        }
        var text = lines.joined(separator: "\n")
        if text.count > characterCap { text = String(text.prefix(characterCap - 1)) + "\u{2026}" }
        return text
    }
}
