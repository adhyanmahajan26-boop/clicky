//
//  CodingThreadTranscripts.swift
//  leanring-buddy
//
//  Finds a Claude Code or Codex thread's transcript on this Mac and sums it up (ClickyCore `CodingThreadSummary`), for the
//  `claudia_thread_summary` tool. Read only: nothing is written or moved.
//

import ClickyCore
import Foundation

enum CodingThreadTranscripts {
    /// The most of a transcript read: its first part (the request) and its newest part (where it got to).
    static let headBytes = 2 * 1024 * 1024
    static let tailBytes = 12 * 1024 * 1024

    static var home: String { ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory() }

    static func summary(agent: String?, id rawID: String) -> (ok: Bool, text: String) {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard id.count >= 4, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else {
            return (false, "Give the thread's id (at least its first 4 characters) from the list of coding threads.")
        }
        let wanted = agent?.lowercased()
        var found: [(harness: String, file: URL)] = []
        if wanted == nil || wanted == "claude" { found += claudeFiles(matching: id).map { ("claude", $0) } }
        if wanted == nil || wanted == "codex" { found += codexFiles(matching: id).map { ("codex", $0) } }
        if let wanted, !["claude", "codex"].contains(wanted) {
            return (false, "Only Claude Code and Codex threads can be summed up on this Mac so far.")
        }
        guard !found.isEmpty else {
            return (false, "No \(wanted.map { $0 == "codex" ? "Codex" : "Claude Code" } ?? "Claude Code or Codex") thread with id \(id) is on this Mac. If the list says it's on the other Mac, it can only be read there.")
        }
        guard found.count == 1 else {
            return (false, "More than one thread starts with \(id): " + found.prefix(5).map { $0.file.deletingPathExtension().lastPathComponent }.joined(separator: ", ") + ". Give more of the id.")
        }
        let (harness, file) = found[0]
        let lines = readLines(file)
        let threadID = harness == "claude" ? file.deletingPathExtension().lastPathComponent : codexID(from: file) ?? id
        let summary = harness == "claude" ? CodingThreadSummary.fromClaude(lines: lines, threadID: threadID) : CodingThreadSummary.fromCodex(lines: lines, threadID: threadID)
        return (true, summary.text())
    }

    /// `~/.claude/projects/<folder>/<id>.jsonl`.
    static func claudeFiles(matching id: String) -> [URL] {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".claude/projects", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var matches: [URL] = []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in files where name.hasSuffix(".jsonl") && name.lowercased().hasPrefix(id) {
                matches.append(folder.appendingPathComponent(name))
            }
        }
        // The same session can be copied into two folders (a worktree): the newest copy.
        var newestByName: [String: URL] = [:]
        for url in matches {
            let name = url.lastPathComponent
            if let kept = newestByName[name], modified(kept) >= modified(url) { continue }
            newestByName[name] = url
        }
        return Array(newestByName.values)
    }

    /// `~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`.
    static func codexFiles(matching id: String) -> [URL] {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".codex/sessions", isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var matches: [URL] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
            if let threadID = codexID(from: url), threadID.lowercased().hasPrefix(id) { matches.append(url) }
        }
        return matches
    }

    /// The UUID at the end of a rollout's name.
    static func codexID(from file: URL) -> String? {
        let name = file.deletingPathExtension().lastPathComponent
        guard let range = name.range(of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) else { return nil }
        return String(name[range])
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Its lines: the whole file when it's small, else its head and its tail.
    static func readLines(_ file: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = Int((try? handle.seekToEnd()) ?? 0)
        try? handle.seek(toOffset: 0)
        if size <= headBytes + tailBytes {
            return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self).components(separatedBy: "\n")
        }
        let head = String(decoding: handle.readData(ofLength: headBytes), as: UTF8.self).components(separatedBy: "\n").dropLast()
        try? handle.seek(toOffset: UInt64(size - tailBytes))
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self).components(separatedBy: "\n").dropFirst()
        return Array(head) + Array(tail)
    }
}
