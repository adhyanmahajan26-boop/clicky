//
//  CodingThreadSources.swift
//  leanring-buddy
//
//  Every coding thread on this Mac, across folders, for Vello's index of the owner's projects (ClickyCore `CodingThreadIndex`).
//  Read-only, and cheap: Claude Code's session files by name and date with only their first and last few KB read for a title and
//  folder, Codex's own thread list (its session files when that can't be read), and Antigravity's conversation list. Nothing here runs
//  an agent or asks its CLI anything. A test profile reads its own home's stores, never the owner's.
//

import ClickyCore
import Foundation

enum CodingThreadSources {
    /// How many of Claude Code's project folders, and sessions in each, are read: the newest. The rest can't make the prompt block anyway.
    static let claudeFolderLimit = 60
    static let claudeSessionsPerFolder = 4
    static let codexRowLimit = 300
    static let antigravityRowLimit = 200
    private static let sqlite = URL(fileURLWithPath: "/usr/bin/sqlite3")

    /// Where the stores are: the owner's home, or a test profile's own.
    static var home: URL {
        TheoProfile.isTest ? TheoProfile.testHome : URL(fileURLWithPath: TheoProfile.realHome, isDirectory: true)
    }

    /// Off the main thread: a few hundred small reads.
    static func read(home: URL, macID: String, macName: String) -> [CodingThreadRecord] {
        let found = claude(home: home) + codex(home: home) + antigravity(home: home)
        var existing: [String: Bool] = [:]
        return found.compactMap { harness, id, folder, title, updated in
            let keep: Bool
            if let known = existing[folder] { keep = known } else {
                var isFolder: ObjCBool = false
                keep = FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue && !isDenied(folder)
                existing[folder] = keep
            }
            guard keep else { return nil }
            return CodingThreadRecord(harness: harness, threadID: id, folder: folder, title: title, lastUsed: updated, macID: macID, macName: macName)
        }
    }

    /// Vello's own source checkout, the home folder itself and Vello's data folder (bots' memory) aren't projects.
    static func isDenied(_ folder: String) -> Bool {
        if folder == TheoProfile.realHome || folder == home.path { return true }
        if folder.contains("/Library/Application Support/Theo") { return true }
        return CodeRepoDenylist.isDeniedLocalRoot(folder)
    }

    private typealias Found = (harness: String, id: String, folder: String, title: String, updated: Date)

    // MARK: Claude Code

    private static func claude(home: URL) -> [Found] {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let folders = newest(in: projects, limit: claudeFolderLimit) { $0.hasDirectoryPath || !$0.lastPathComponent.contains(".") }
        var found: [Found] = []
        for folder in folders {
            for file in newest(in: folder, limit: claudeSessionsPerFolder, where: { $0.pathExtension == "jsonl" }) {
                let modified = modificationDate(file)
                let lines = startAndEndLines(of: file)
                guard let cwd = CodingThreadFiles.claudeFolder(lines: lines),
                      let chat = HarnessChatFiles.claudeSession(id: file.deletingPathExtension().lastPathComponent, lines: lines, modifiedAt: modified) else { continue }
                found.append(("claude", chat.id, cwd, chat.title, modified))
            }
        }
        return found
    }

    // MARK: Codex

    private static func codex(home: URL) -> [Found] {
        let codex = home.appendingPathComponent(".codex", isDirectory: true)
        let manager = FileManager.default
        // Its own list, when it can be read. The number in the file's name is a version.
        if let store = ((try? manager.contentsOfDirectory(atPath: codex.path)) ?? []).filter({ $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }).sorted().last {
            let query = "select id, cwd, title, first_user_message, updated_at_ms from threads where archived = 0 and cwd != '' order by updated_at_ms desc limit \(codexRowLimit);"
            let rows = CodingThreadFiles.codexThreads(sqliteJSON: HarnessChats.output(of: sqlite, ["-readonly", "-json", codex.appendingPathComponent(store).path, query]))
            if !rows.isEmpty { return rows.map { ("codex", $0.id, $0.folder, $0.title, $0.updatedAt) } }
        }
        // Its session files otherwise: the newest few hundred, their first lines only.
        let titles = HarnessChatFiles.codexTitles(indexLines: (try? String(contentsOf: codex.appendingPathComponent("session_index.jsonl"), encoding: .utf8))?.components(separatedBy: "\n") ?? [])
        guard let walker = manager.enumerator(at: codex.appendingPathComponent("sessions", isDirectory: true), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var rollouts: [(URL, Date)] = []
        for case let file as URL in walker where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
            rollouts.append((file, modificationDate(file)))
        }
        var found: [Found] = []
        for (file, modified) in rollouts.sorted(by: { $0.1 > $1.1 }).prefix(200) {
            let lines = firstLines(of: file, keeping: 64_000)
            guard let first = lines.first, let meta = HarnessChatFiles.codexMeta(firstLine: first) else { continue }
            let title = titles[meta.id].flatMap { HarnessChatText.title(from: $0, limit: CodingThreadRecord.titleLimit) } ?? HarnessChatFiles.codexFirstAsk(lines: lines) ?? "Untitled chat"
            found.append(("codex", meta.id, meta.cwd, title, modified))
        }
        return found
    }

    // MARK: Antigravity

    /// Its conversation list. Antigravity has no command that takes a prompt into a conversation, so these are listed for picking, and
    /// "continue" opens the project in the app (CodingThreads.openInAntigravity).
    private static func antigravity(home: URL) -> [Found] {
        let store = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: store.path) else { return [] }
        let query = "select conversation_id, title, preview, last_modified_time, workspace_uris from conversation_summaries where parent_conversation_id = '' " +
            "and workspace_uris != '' order by last_modified_time desc limit \(antigravityRowLimit);"
        return CodingThreadFiles.antigravityConversations(sqliteJSON: HarnessChats.output(of: sqlite, ["-readonly", "-json", store.path, query]))
            .map { ("antigravity", $0.id, $0.folder, $0.title, $0.updatedAt) }
    }

    // MARK: Reading

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    private static func newest(in directory: URL, limit: Int, where keep: (URL) -> Bool) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter(keep).map { ($0, modificationDate($0)) }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// The first and last 32 KB of a transcript: its folder is near the start, a given title can be at either end.
    private static func startAndEndLines(of file: URL, keeping bytes: Int = 32_768) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard size > UInt64(bytes * 2) else { return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self).components(separatedBy: "\n") }
        var lines = String(decoding: (try? handle.read(upToCount: bytes)) ?? Data(), as: UTF8.self).components(separatedBy: "\n")
        lines.removeLast()
        try? handle.seek(toOffset: size - UInt64(bytes))
        var tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self).components(separatedBy: "\n")
        tail.removeFirst()
        return lines + tail
    }

    private static func firstLines(of file: URL, keeping maximumBytes: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maximumBytes)) ?? Data()
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if data.count == maximumBytes { lines.removeLast() }
        return lines
    }
}
