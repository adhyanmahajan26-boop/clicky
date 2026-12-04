//
//  ClaudeSessionsReader.swift
//  leanring-buddy
//
//  What the owner's Claude sessions are doing, for Vello's [SESSIONS] line on a call or in a meeting. Reads the end of
//  each Claude Code session file changed in the last hours (~/.claude/projects/<folder>/<id>.jsonl: the terminal, the
//  Claude app's Code tab and every harness run on it write there), and, when the Claude app is open, the words in its
//  sidebar through Accessibility. Read only: nothing is written, sent or clicked. Rules in ClickyCore `Meet/ClaudeSessions.swift`.
//

import AppKit
import ApplicationServices
import ClickyCore
import Foundation

nonisolated enum ClaudeSessionsReader {
    static let claudeAppBundleID = "com.anthropic.claudefordesktop"

    /// The report the brain is given, built off the main thread.
    static func report(now: Date = Date()) async -> String {
        let projectsFolder = projectsFolderURL
        let sessions = await Task.detached(priority: .userInitiated) { readSessions(projectsFolder: projectsFolder, now: now) }.value
        let pids = await MainActor.run { NSRunningApplication.runningApplications(withBundleIdentifier: claudeAppBundleID).map(\.processIdentifier) }
        let sidebar = await Task.detached(priority: .userInitiated) { readClaudeAppSidebar(processIDs: pids) }.value
        return ClaudeSessions.report(sessions, claudeAppSidebar: sidebar, now: now)
    }

    /// ~/.claude/projects, or the test profile's own home's.
    static var projectsFolderURL: URL {
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        return home.appendingPathComponent("projects", isDirectory: true)
    }

    static func readSessions(projectsFolder: URL, now: Date) -> [ClaudeSessionDigest] {
        let fileManager = FileManager.default
        guard let folders = try? fileManager.contentsOfDirectory(at: projectsFolder, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var candidates: [(url: URL, folderName: String, modified: Date)] = []
        let oldest = now.addingTimeInterval(-ClaudeSessions.recentHours * 3_600)
        for folder in folders {
            guard let files = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, modified >= oldest else { continue }
                candidates.append((file, folder.lastPathComponent, modified))
            }
        }
        return candidates.sorted { $0.modified > $1.modified }.prefix(ClaudeSessions.mostSessions).map { candidate in
            ClaudeSessions.digest(tailLines: tailLines(of: candidate.url), sessionID: candidate.url.deletingPathExtension().lastPathComponent,
                                  fallbackFolder: ClaudeSessions.folder(fromProjectDirectoryName: candidate.folderName),
                                  fileModified: candidate.modified, now: now)
        }
    }

    /// The whole lines in the last `tailBytes` of a file.
    static func tailLines(of url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(ClaudeSessions.tailBytes) ? size - UInt64(ClaudeSessions.tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) ?? String(data: data.dropFirst(), encoding: .utf8) else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        // The first line was cut where the read started.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    /// The words in the Claude app's sidebar (its left 320 points): session names and their states.
    static func readClaudeAppSidebar(processIDs: [pid_t]) -> [String] {
        guard let pid = processIDs.first else { return [] }
        let app = AXUIElementCreateApplication(pid)
        // An Electron app: only AXManualAccessibility, never AXEnhancedUserInterface (it tears the tree down).
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = MeetPageReader.elements(kAXWindowsAttribute, of: app).first else { return [] }
        let windowLeft = position(of: window)?.x ?? 0
        var words: [String] = []
        var visited = 0
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 40, visited < 6_000, words.count < 60 else { return }
            visited += 1
            let role = MeetPageReader.string(kAXRoleAttribute, of: element) ?? ""
            if role == "AXStaticText" || role == "AXLink" || role == "AXButton" {
                let label = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                    .compactMap { MeetPageReader.string($0, of: element) }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
                if !label.isEmpty, let x = position(of: element)?.x, x - windowLeft < 320, !words.contains(label) { words.append(label) }
            }
            for child in MeetPageReader.elements(kAXChildrenAttribute, of: element) { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return words
    }

    private static func position(of element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }
}
