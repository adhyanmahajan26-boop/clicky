//
//  CodingThreadIndex.swift
//  ClickyCore
//
//  The owner's coding projects and the threads each coding agent already has in them, on both Macs, so Vello can say "continue
//  'Fix login redirect' in clicky on Claude Code?" without being told where. Built from small records (an id, a folder, a title, a
//  date): the app reads only file names, dates and the first lines a title needs, never whole transcripts. Everything here is pure.
//

import Foundation

/// One existing thread of a coding agent, as the index keeps it.
public struct CodingThreadRecord: Codable, Equatable, Hashable, Sendable {
    /// "claude", "codex", "antigravity", or another harness id.
    public var harness: String
    /// What the agent resumes it by.
    public var threadID: String
    /// The folder it works in.
    public var folder: String
    /// Its title, or the first thing the owner asked in it, cut to `titleLimit` characters.
    public var title: String
    public var lastUsed: Date
    /// The Mac it lives on (`LinkedMac.id`) and that Mac's name.
    public var macID: String
    public var macName: String

    public static let titleLimit = 80

    public init(harness: String, threadID: String, folder: String, title: String, lastUsed: Date, macID: String, macName: String) {
        self.harness = harness
        self.threadID = threadID
        self.folder = folder
        self.title = CodingThreadRecord.cut(title, to: Self.titleLimit)
        self.lastUsed = lastUsed
        self.macID = macID
        self.macName = macName
    }

    /// One line, no markup, at most `limit` characters.
    public static func cut(_ text: String, to limit: Int) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespaces)
        guard oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// The id as the prompt block shows it: the first 8 characters are enough to tell a project's threads apart.
    public var shortID: String { String(threadID.prefix(CodingThreadIndex.shortIDLength)) }
}

/// A project is a folder on one Mac, with its threads across agents, newest first.
public struct CodingProject: Equatable, Sendable, Identifiable {
    public var folder: String
    public var macID: String
    public var macName: String
    /// Its last path component, or "parent/name" when another project has the same last component.
    public var name: String
    public var threads: [CodingThreadRecord]
    public var id: String { macID + "|" + folder }
    public var lastUsed: Date { threads.first?.lastUsed ?? .distantPast }
    public var agents: [String] {
        var seen: [String] = []
        for thread in threads where !seen.contains(thread.harness) { seen.append(thread.harness) }
        return seen
    }
}

/// What the owner's words most likely mean.
public struct CodingThreadGuess: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case thread, newThread, unsure }

    public var kind: Kind
    public var project: CodingProject?
    public var thread: CodingThreadRecord?
    /// The agent for a new thread.
    public var harness: String?
    /// 0 to 1.
    public var confidence: Double
    /// Why, in plain words, for the card and the test inbox.
    public var reason: String
    /// The next best threads, newest first among equals: what the card offers when the guess is wrong or unsure.
    public var candidates: [CodingThreadRecord]
    public var candidateProjects: [CodingProject]
}

public struct CodingThreadIndex: Equatable, Sendable {
    public static let shortIDLength = 8
    public static let defaultCharacterCap = 1_800
    public static let defaultProjectCap = 20
    public static let defaultThreadsPerProject = 3
    /// The app reads the stores again at most this often, unless asked.
    public static let refreshSeconds: TimeInterval = 60

    /// Most recently used first.
    public var projects: [CodingProject]

    /// `folderExists`: folders that are gone are dropped. `isDenied`: Vello's own source and bots' memory folders aren't projects.
    public init(records: [CodingThreadRecord], folderExists: (String) -> Bool = { _ in true }, isDenied: (String) -> Bool = { _ in false }) {
        var byProject: [String: [CodingThreadRecord]] = [:]
        var seen = Set<String>()
        var verdicts: [String: Bool] = [:]
        for record in records {
            let folder = Self.standardized(record.folder)
            guard !folder.isEmpty, folder != "/" else { continue }
            let keep: Bool
            if let known = verdicts[record.macID + "|" + folder] { keep = known } else {
                // The other Mac's folders can't be checked from here: it only sent ones that exist there.
                keep = !isDenied(folder) && folderExists(folder)
                verdicts[record.macID + "|" + folder] = keep
            }
            guard keep, seen.insert(record.harness + "|" + record.threadID + "|" + record.macID).inserted else { continue }
            var cleaned = record
            cleaned.folder = folder
            byProject[record.macID + "|" + folder, default: []].append(cleaned)
        }
        var built = byProject.map { _, threads -> CodingProject in
            let sorted = threads.sorted(by: Self.newestFirst)
            return CodingProject(folder: sorted[0].folder, macID: sorted[0].macID, macName: sorted[0].macName, name: Self.lastComponent(sorted[0].folder), threads: sorted)
        }
        // Two folders with the same name are told apart by their parent.
        let nameCounts = Dictionary(grouping: built, by: { $0.name.lowercased() }).mapValues { Set($0.map(\.folder)).count }
        for index in built.indices where (nameCounts[built[index].name.lowercased()] ?? 0) > 1 {
            let parent = Self.lastComponent((built[index].folder as NSString).deletingLastPathComponent)
            built[index].name = parent.isEmpty ? built[index].name : parent + "/" + built[index].name
        }
        projects = built.sorted { left, right in
            if left.lastUsed != right.lastUsed { return left.lastUsed > right.lastUsed }
            return left.id < right.id
        }
    }

    static func newestFirst(_ left: CodingThreadRecord, _ right: CodingThreadRecord) -> Bool {
        if left.lastUsed != right.lastUsed { return left.lastUsed > right.lastUsed }
        return (left.harness, left.threadID) < (right.harness, right.threadID)
    }

    static func standardized(_ path: String) -> String {
        var result = (path as NSString).standardizingPath
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    static func lastComponent(_ path: String) -> String { (path as NSString).lastPathComponent }

    public var allThreads: [CodingThreadRecord] { projects.flatMap(\.threads).sorted(by: Self.newestFirst) }

    /// The records worth sending to the other Mac: the same caps as the prompt block, so the snapshot stays small.
    public func compactRecords(maximumProjects: Int = defaultProjectCap, threadsPerProject: Int = defaultThreadsPerProject) -> [CodingThreadRecord] {
        projects.prefix(maximumProjects).flatMap { $0.threads.prefix(threadsPerProject) }
    }

    // MARK: Lookup

    /// A project by the name the block shows, or its folder's last component, or its path; any case.
    public func project(named name: String) -> CodingProject? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        return projects.first { $0.name.lowercased() == wanted }
            ?? projects.first { Self.lastComponent($0.folder).lowercased() == wanted }
            ?? projects.first { $0.folder.lowercased() == Self.standardized((wanted as NSString).expandingTildeInPath).lowercased() }
            // A name said or spelt differently ("Valyonics" for "vellionix"): a clear fuzzy winner only (ClickyCore `FuzzyNames`).
            ?? FuzzyNames.best(wanted, among: projects, name: { Self.lastComponent($0.folder) })
    }

    /// A thread in that project by its id or the short id the block shows.
    public func thread(_ idOrShortID: String, in project: CodingProject) -> CodingThreadRecord? {
        let wanted = idOrShortID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard wanted.count >= 4 else { return nil }
        if let exact = project.threads.first(where: { $0.threadID.lowercased() == wanted }) { return exact }
        let prefixed = project.threads.filter { $0.threadID.lowercased().hasPrefix(wanted) }
        return prefixed.count == 1 ? prefixed[0] : nil
    }

    // MARK: The prompt block

    public static let blockHeading = "Your owner's coding projects and recent threads"

    /// The compact block for Vello's prompt: projects most recently used first, up to `threadsPerProject` threads each, one line each,
    /// never over `characterCap`. The same index always gives the same text.
    public func promptBlock(thisMacID: String, characterCap: Int = defaultCharacterCap, maximumProjects: Int = defaultProjectCap,
                            threadsPerProject: Int = defaultThreadsPerProject, now: Date = Date()) -> String {
        let heading = Self.blockHeading + " (newest first; a thread line is: agent, id, title, last used):"
        guard !projects.isEmpty else { return Self.blockHeading + ": none found yet." }
        var lines = [heading]
        var used = heading.count
        projectLoop: for project in projects.prefix(maximumProjects) {
            let place = project.macID == thisMacID ? "" : " (on \(project.macName))"
            let projectLine = "- \(project.name)\(place)"
            guard used + 1 + projectLine.count <= characterCap else { break }
            lines.append(projectLine)
            used += 1 + projectLine.count
            for thread in project.threads.prefix(threadsPerProject) {
                let threadLine = "  \(thread.harness) \(thread.shortID) \"\(CodingThreadRecord.cut(thread.title, to: 50))\" \(Self.age(of: thread.lastUsed, now: now))"
                guard used + 1 + threadLine.count <= characterCap else { break projectLoop }
                lines.append(threadLine)
                used += 1 + threadLine.count
            }
        }
        return lines.joined(separator: "\n")
    }

    static func age(of date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 3600 { return "\(max(1, seconds / 60))m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }

    // MARK: Matching the owner's words

    /// The agents by the names people say. A name said in the words wins.
    public static let agentNames: [(words: [String], harness: String)] = [
        (["claude code", "claude"], "claude"),
        (["codex"], "codex"),
        (["antigravity", "anti gravity"], "antigravity"),
        (["gemini"], "gemini"),
        (["cursor"], "cursor"),
        (["opencode", "open code"], "opencode"),
    ]

    public static func agentNamed(in words: String) -> String? {
        let lowered = " " + words.lowercased() + " "
        for agent in agentNames where agent.words.contains(where: { lowered.contains(" " + $0 + " ") || lowered.contains(" " + $0 + ",") || lowered.contains(" " + $0 + ".") }) {
            return agent.harness
        }
        return nil
    }

    /// "a new thread", "new chat", "from scratch", "fresh session": always a new thread.
    public static func asksForNewThread(_ words: String) -> Bool {
        let lowered = words.lowercased()
        return ["new thread", "new chat", "new session", "new conversation", "from scratch", "fresh thread", "fresh chat", "fresh session", "start over"].contains { lowered.contains($0) }
    }

    private static let stopWords: Set<String> = ["the", "and", "for", "with", "that", "this", "into", "from", "can", "you", "please", "just", "fix", "add", "make",
                                                 "thread", "chat", "project", "repo", "code", "claude", "codex", "antigravity", "new", "continue", "carry", "keep",
                                                 "going", "work", "working", "our", "your", "my", "its", "about", "also", "some", "there", "then", "them", "what",
                                                 "when", "where", "which", "should", "would", "could", "need", "want", "let", "lets", "get", "got", "one", "all", "now"]

    /// Lowercased word stems worth comparing: three letters or more, without common words.
    static func tokens(_ text: String) -> Set<String> {
        let pieces = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(pieces.filter { $0.count >= 3 && !stopWords.contains($0) }.map(stem))
    }

    static func stem(_ word: String) -> String {
        for ending in ["ing", "ed", "es", "s"] where word.count > ending.count + 3 && word.hasSuffix(ending) {
            return String(word.dropLast(ending.count))
        }
        return word
    }

    /// The project named in the words: its whole name as a word (or with - and _ as spaces) scores high, each of its name's tokens a little.
    func projectScore(_ project: CodingProject, words: String, wordTokens: Set<String>) -> Int {
        let lowered = " " + words.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "/" ? $0 : " " } + " "
        let name = Self.lastComponent(project.folder).lowercased()
        var score = 0
        if lowered.contains(" " + name + " ") || lowered.contains(" " + project.name.lowercased() + " ") { score += 10 }
        let spaced = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        if spaced != name, lowered.contains(" " + spaced + " ") { score += 10 }
        let nameTokens = Self.tokens(spaced)
        if score == 0, !nameTokens.isEmpty { score += 3 * nameTokens.intersection(wordTokens).count }
        // Said or spelt differently ("Valyonics" for "vellionix"): a near match on one of the words counts almost as much as the name.
        if score == 0, name.count >= FuzzyNames.shortestFuzzyName, FuzzyNames.bestWordScore(spaced, words) >= FuzzyNames.sameNameThreshold { score += 8 }
        return score
    }

    /// What the owner's words most likely mean: a thread to continue, a new thread in a project, or unsure with the best few.
    public func match(_ words: String) -> CodingThreadGuess {
        let wordTokens = Self.tokens(words)
        let agent = Self.agentNamed(in: words)
        let forcesNew = Self.asksForNewThread(words)
        let projectScores = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, projectScore($0, words: words, wordTokens: wordTokens)) })
        let rankedProjects = projects.enumerated().sorted { left, right in
            let leftScore = projectScores[left.element.id] ?? 0, rightScore = projectScores[right.element.id] ?? 0
            if leftScore != rightScore { return leftScore > rightScore }
            return left.offset < right.offset
        }.map(\.element)
        let bestProject = rankedProjects.first.flatMap { (projectScores[$0.id] ?? 0) > 0 ? $0 : nil }

        // Every thread, scored by its project being named and its title's words, then the agent named. Recency breaks ties.
        struct Scored { var thread: CodingThreadRecord; var project: CodingProject; var titleScore: Int; var total: Int }
        var scored: [Scored] = []
        for project in projects {
            let projectPart = projectScores[project.id] ?? 0
            for thread in project.threads {
                if let agent, thread.harness != agent { continue }
                let titleScore = 2 * Self.tokens(thread.title).intersection(wordTokens).count
                scored.append(Scored(thread: thread, project: project, titleScore: titleScore, total: projectPart + titleScore))
            }
        }
        scored.sort { left, right in
            if left.total != right.total { return left.total > right.total }
            return Self.newestFirst(left.thread, right.thread)
        }
        let candidates = Array(scored.prefix(5).map(\.thread))
        let candidateProjects = Array(rankedProjects.prefix(5))

        if forcesNew {
            guard let bestProject else {
                return CodingThreadGuess(kind: .unsure, project: nil, thread: nil, harness: agent, confidence: 0,
                                         reason: "Asked for a new thread, but no project was named.", candidates: candidates, candidateProjects: candidateProjects)
            }
            return CodingThreadGuess(kind: .newThread, project: bestProject, thread: nil, harness: agent ?? bestProject.threads.first?.harness, confidence: 0.9,
                                     reason: "Asked for a new thread; \"\(bestProject.name)\" is named.", candidates: Array(bestProject.threads.prefix(5)), candidateProjects: candidateProjects)
        }
        if let best = scored.first, best.titleScore >= 2 {
            let runnerUp = scored.dropFirst().first
            let clear = runnerUp.map { best.total > $0.total } ?? true
            let projectNamed = (projectScores[best.project.id] ?? 0) > 0
            let confidence = min(1, Double(best.total) / 12) * (clear ? 1 : 0.6)
            let reason = (projectNamed ? "\"\(best.project.name)\" is named and " : "") + "the words match the thread \"\(best.thread.title)\"" +
                (clear ? "." : "; another thread matches as well, so the newest goes first.")
            return CodingThreadGuess(kind: .thread, project: best.project, thread: best.thread, harness: best.thread.harness, confidence: confidence,
                                     reason: reason, candidates: candidates, candidateProjects: candidateProjects)
        }
        if let bestProject {
            return CodingThreadGuess(kind: .newThread, project: bestProject, thread: nil, harness: agent ?? bestProject.threads.first?.harness, confidence: 0.6,
                                     reason: "\"\(bestProject.name)\" is named, but no thread there matches the words.",
                                     candidates: Array(bestProject.threads.filter { agent == nil || $0.harness == agent }.prefix(5)), candidateProjects: candidateProjects)
        }
        return CodingThreadGuess(kind: .unsure, project: nil, thread: nil, harness: agent, confidence: 0,
                                 reason: "No project or thread matches the words.", candidates: candidates, candidateProjects: candidateProjects)
    }

    /// Whether the index should be read again: never built, asked for, or older than `refreshSeconds`.
    public static func needsRefresh(builtAt: Date?, now: Date = Date(), asked: Bool = false) -> Bool {
        guard let builtAt else { return true }
        return asked || now.timeIntervalSince(builtAt) >= refreshSeconds
    }
}

// MARK: - Reading the stores (the app reads the files; these read their text)

public enum CodingThreadFiles {
    private static func object(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    private static func rows(_ json: String) -> [[String: Any]] {
        guard let start = json.firstIndex(of: "[") else { return [] }
        return ((try? JSONSerialization.jsonObject(with: Data(json[start...].utf8))) as? [[String: Any]]) ?? []
    }

    /// The folder a Claude Code session works in: its own `cwd` (the encoded folder name can't be decoded back for certain).
    public static func claudeFolder(lines: [String]) -> String? {
        for line in lines where line.contains("\"cwd\"") {
            guard let event = object(line), let cwd = event["cwd"] as? String else { continue }
            return (event["relocatedCwd"] as? String) ?? cwd
        }
        return nil
    }

    /// The rows of ~/.codex/state_*.sqlite's `threads` with their folder, as sqlite3's -json prints them.
    public static func codexThreads(sqliteJSON: String) -> [(id: String, folder: String, title: String, updatedAt: Date)] {
        rows(sqliteJSON).compactMap { row in
            guard let id = row["id"] as? String, let cwd = row["cwd"] as? String, !cwd.isEmpty else { return nil }
            let title = (row["title"] as? String).flatMap { HarnessChatText.title(from: $0, limit: CodingThreadRecord.titleLimit) }
                ?? (row["first_user_message"] as? String).flatMap { HarnessChatText.title(from: $0, limit: CodingThreadRecord.titleLimit) } ?? "Untitled chat"
            let updated = (row["updated_at_ms"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
            return (id, cwd, title, updated)
        }
    }

    /// Antigravity's conversation_summaries rows (conversation_id, title, preview, last_modified_time, workspace_uris), as sqlite3's -json
    /// prints them. A conversation with no workspace folder has no project, and isn't listed.
    public static func antigravityConversations(sqliteJSON: String) -> [(id: String, folder: String, title: String, updatedAt: Date)] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return rows(sqliteJSON).compactMap { row in
            guard let id = row["conversation_id"] as? String, let urisText = row["workspace_uris"] as? String,
                  let uris = (try? JSONSerialization.jsonObject(with: Data(urisText.utf8))) as? [String],
                  let first = uris.compactMap({ URL(string: $0) }).first(where: \.isFileURL) else { return nil }
            let given = (row["title"] as? String).flatMap { $0.isEmpty ? nil : HarnessChatText.title(from: $0, limit: CodingThreadRecord.titleLimit) }
            let preview = (row["preview"] as? String).flatMap { $0.isEmpty ? nil : HarnessChatText.title(from: $0, limit: CodingThreadRecord.titleLimit) }
            return (id, first.path, given ?? preview ?? "Untitled conversation", antigravityDate(row["last_modified_time"] as? String, formatter: formatter) ?? .distantPast)
        }
    }

    /// "2026-07-08 15:43:21.406307+00:00".
    static func antigravityDate(_ text: String?, formatter: DateFormatter) -> Date? {
        guard let text else { return nil }
        let trimmed = text.replacingOccurrences(of: "+00:00", with: "")
        let whole = trimmed.split(separator: ".").first.map(String.init) ?? trimmed
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: whole)
    }
}
