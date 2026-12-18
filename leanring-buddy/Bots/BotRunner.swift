//
//  BotRunner.swift
//  leanring-buddy
//
//  Runs one bot turn on its engine: Claude Code (`claude -p`, streamed) or
//  OpenCode (`opencode run --format json`). The engine keeps the
//  conversation in its own session, so a follow-up only sends the new
//  message. On Claude a bot may only use reading tools, its own memory
//  file and the connectors of its apps; anything else is refused, since
//  nobody is there to approve it.
//

import ClickyCore
import Darwin
import Foundation

enum BotRunnerError: LocalizedError {
    case notInstalled(String)
    case failed(String)
    case freeLimit
    /// A subscription engine's usage limit (Codex / Cursor); the message says when it resets.
    case usageLimit(String)
    /// The engine doesn't have this session any more (it's on the other Mac, or was cleaned up).
    case lostSession
    /// An engine kept failing the way that passes: the turn goes to the stand-in brain instead (`BotFailover`, `standInEngine`).
    case engineDown(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let engine): return "\(engine) isn't installed on this Mac. Install it from Settings \u{203A} Harnesses, or move this bot to another brain in its settings."
        case .failed(let message): return message
        case .freeLimit: return "OpenCode's free models have hit their usage limit."
        case .usageLimit(let message): return message
        case .lostSession: return "The engine has lost this chat's session."
        case .engineDown(let message): return message
        }
    }
}

/// Claude sessions of the Haiku stand-in, by bot and OpenCode session (kept while Theo runs).
final class FallbackSessions: @unchecked Sendable {
    static let shared = FallbackSessions()
    private let lock = NSLock()
    private var sessions: [String: String] = [:]
    func get(_ key: String) -> String? { lock.withLock { sessions[key] } }
    func set(_ key: String, _ value: String) { lock.withLock { sessions[key] = value } }
}

/// The engine process behind each bot's reply in progress, so a reply can be stopped.
final class BotProcesses: @unchecked Sendable {
    static let shared = BotProcesses()
    private let lock = NSLock()
    private struct Running {
        let token: ObjectIdentifier
        let isRunning: () -> Bool
        let stop: () -> Void
    }
    private var running: [String: Running] = [:]
    /// Replies running over the API have a task instead of a process.
    private var tasks: [String: Task<(text: String, session: String?), Error>] = [:]

    func setTask(_ botID: String, _ task: Task<(text: String, session: String?), Error>?) { lock.withLock { tasks[botID] = task } }

    func set(_ botID: String, _ process: Process) {
        lock.withLock { running[botID] = Running(token: ObjectIdentifier(process), isRunning: { process.isRunning }, stop: { process.terminate() }) }
    }
    /// An engine in its own process group: stopping it takes everything it started with it, even what ignores SIGTERM.
    func set(_ botID: String, _ child: ChildProcess, executable: String) {
        lock.withLock {
            running[botID] = Running(token: ObjectIdentifier(child), isRunning: { !child.isFinished }, stop: { child.cancel() })
            groups[ObjectIdentifier(child)] = (child.processGroupIdentifier, Self.startTime(of: child.processGroupIdentifier) ?? 0)
            writeGroupsLocked()
        }
    }
    func remove(_ botID: String, _ object: AnyObject) {
        lock.withLock {
            if running[botID]?.token == ObjectIdentifier(object) { running[botID] = nil }
            if groups.removeValue(forKey: ObjectIdentifier(object)) != nil { writeGroupsLocked() }
        }
    }

    // MARK: Engines left behind by a crash

    /// The engine process groups running now, on disk, so the next launch can end any that a crash left behind
    /// (they would otherwise run to the end of their task, using the owner's subscription with nobody listening).
    private var groups: [ObjectIdentifier: (pgid: pid_t, started: UInt64)] = [:]
    static var groupsFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Theo/engines-running.json")
    }

    private func writeGroupsLocked() {
        let boot = Self.bootTime
        let list = groups.values.map { ["pgid": Int($0.pgid), "started": $0.started, "boot": boot] as [String: Any] }
        if let data = try? JSONSerialization.data(withJSONObject: list) { try? data.write(to: Self.groupsFile, options: .atomic) }
    }

    /// When the Mac last started up (seconds since 1970). Process ids from before a restart mean nothing after it.
    static var bootTime: UInt64 {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var name: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, 2, &boot, &size, nil, 0) == 0 else { return 0 }
        return UInt64(boot.tv_sec)
    }

    /// The processes in a process group right now.
    static func members(ofGroup pgid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 512)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return Array(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size)).filter { $0 > 0 }
    }

    /// When a process started (seconds since 1970), so a process id that's been reused since is never mistaken for it.
    static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }

    /// At launch: any engine group from before that's still running is ended. Only a process that started at the
    /// recorded time is touched, never a later one that got the same id. Returns how many were ended.
    @discardableResult static func endLeftovers() -> Int {
        guard let data = try? Data(contentsOf: groupsFile),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return 0 }
        var ended = 0
        let boot = bootTime
        for entry in list {
            guard let pgid = (entry["pgid"] as? Int).map(pid_t.init), pgid > 1,
                  let started = (entry["started"] as? NSNumber)?.uint64Value, started > 0 else { continue }
            // After a restart of the Mac every id in the file belongs to something else.
            if let recordedBoot = (entry["boot"] as? NSNumber)?.uint64Value, recordedBoot != boot { continue }
            if let leaderStarted = startTime(of: pgid) {
                // The engine itself is still running: only if it's the same process, never a later one with that id.
                guard leaderStarted == started else { continue }
            } else {
                // The engine is gone (a CLI exits when Theo's end of its output pipe closes) but what it started can live on
                // in its group: tools, servers. While any of them is alive macOS gives no new process that id, so the
                // group is still the engine's. Only processes that started after the engine are counted.
                guard entry["boot"] != nil,
                      members(ofGroup: pgid).contains(where: { (startTime(of: $0) ?? 0) >= started }) else { continue }
            }
            if killpg(pgid, SIGKILL) == 0 { ended += 1 }
        }
        try? FileManager.default.removeItem(at: groupsFile)
        return ended
    }
    /// Stops the bot's reply; false when nothing was running.
    /// When Stop was last pressed for each bot, so a turn waiting to retry doesn't start again after it.
    private var stoppedAt: [String: Date] = [:]
    func wasStopped(_ botID: String, since: Date) -> Bool { lock.withLock { (stoppedAt[botID] ?? .distantPast) >= since } }

    @discardableResult func stop(_ botID: String) -> Bool {
        lock.withLock { stoppedAt[botID] = Date() }
        if let task = lock.withLock({ tasks.removeValue(forKey: botID) }) {
            task.cancel()
            return true
        }
        guard let process = lock.withLock({ running.removeValue(forKey: botID) }), process.isRunning() else { return false }
        process.stop()
        return true
    }
}

enum BotRunner {
    /// The longest one bot turn may take. A test profile can shorten it (`test.bots.turnLimit`) to test a stuck engine.
    static var turnLimitSeconds: Double {
        if TheoProfile.isTest, let limit = UserDefaults.standard.object(forKey: "test.bots.turnLimit") as? Double, limit > 0 { return limit }
        return 420
    }

    /// The engine a bot runs. A test profile can swap in a stand-in program (`test.engine.claude` or `test.engine.opencode`) to test
    /// an engine that crashes, hangs or talks nonsense, without touching the real one.
    static func executable(for provider: BrainProvider) -> URL? {
        if TheoProfile.isTest, let path = UserDefaults.standard.string(forKey: "test.engine.\(provider.rawValue)"), !path.isEmpty {
            return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        return BrainCLIRunner.locateExecutable(for: provider)
    }

    /// Where bots run: the folder that holds their memory files, so reading and keeping memory never needs a permission nobody is there to
    /// give. Theo's own folder: ~/.t3 belongs to T3 Code.
    static var workspace: URL { BotMemory.root }

    /// An engine's words for "that session doesn't exist".
    static func saysSessionIsLost(_ text: String) -> Bool {
        text.range(of: #"(?i)no conversation found|session[^\n]{0,60}not found|no such session|unknown session|could not find (the )?session|no (saved )?session|invalid session|valid session|thread[^\n]{0,40}not found"#, options: .regularExpression) != nil
    }

    /// Theo's MCP tools a bot may use on its own.
    static let theoBotTools = ["claudia_research", "claudia_app", "claudia_attachments", "claudia_status"]

    /// The Claude tools a bot may use without asking: reading and the web, its memory file, and the
    /// connectors of its own apps.
    /// Reading is confined the way writing is: its own memory folder, the project folders coding runs use, and whatever the owner's own
    /// words named this turn (`readable`, from BotReadScope). The shared guide beside the memory folders is in the engine's working folder,
    /// which it may always read; the other bots' folders there are denied (`otherBotsFolders`).
    /// `recall`: its own saved chats (with the owner, its groups, its private threads), which it may search but never write.
    /// `hubPlan`: this turn's apps. A claude-account app the plan routes directly keeps Claude Code's own tools (as before the hub);
    /// the hub's apps come through its own server (`mcp__theo_apps`); an app the hub doesn't have yet (no helper, or not moved into
    /// it) keeps the route it had before the hub.
    static func claudeAllowedTools(for bot: NativeBot, readable: [String] = [], recall: [String] = [], hubPlan: ConnectorHubTurnPlan = .nothing) -> [String] {
        // Two slashes: an absolute path, in Claude Code's permission rules.
        let memoryFolder = "/" + BotMemory.file(botID: bot.id).deletingLastPathComponent().path + "/**"
        let projects = "/" + BotsT3.projectsFolder.path + "/**"
        var tools = ["WebSearch", "WebFetch", "Edit(\(memoryFolder))", "Write(\(memoryFolder))"]
        for place in [memoryFolder, projects] { tools += ["Read(\(place))", "Grep(\(place))", "Glob(\(place))"] }
        // Clicky's Memory helper reads Clicky's log (read only): without it the read lock left it guessing from an old session.
        if BotMemory.isClickyMemoryHelper(bot) {
            let log = "/" + BotMemory.clickyLogFolder.path + "/**"
            tools += ["Read(\(log))", "Grep(\(log))", "Glob(\(log))"]
        }
        tools += BotReadScope.readRules(for: readable)
        tools += recall.flatMap { ["Read(/\($0))", "Grep(/\($0))"] }
        let hubAppIDs = Set(ConnectorHub.isAvailable ? ConnectorHub.cachedApps.map(\.id) : [])
        for connector in BotConnectors.known where bot.apps.contains(connector.id) {
            if connector.id == "theo" {
                // Research, notes and the app bridge; never the screen or Theo's voice, with nobody watching.
                tools += theoBotTools.map { "mcp__plugin_theo_theo__\($0)" }
            } else if let direct = hubPlan.directClaudeApps.first(where: { $0.app.id == connector.id }), let server = direct.app.server {
                tools.append(ClaudeDirectRoute.toolPrefix(forServer: server))
            } else if hubAppIDs.contains(connector.id) {
                // Through the hub's server, below, or not at all when it's switched off.
                continue
            } else if let prefix = connector.claudeToolPrefix {
                tools.append(prefix)
            }
        }
        if hubPlan.usesHub { tools.append(ConnectorHubWiring.claudeAllowRule) }
        if bot.primary { tools += ownBotReadRules() }
        return tools
    }

    /// Vello's own bot reads (never writes) its own records, so "what did the accountant say yesterday" or "how far did that coding
    /// thread get" doesn't end in "I'm not allowed to read there": every saved chat (bots, groups, private threads), the bots'
    /// logs, Claude Code's thread transcripts, the screenshots folders, and it can look at the screen. Nothing else opens up:
    /// keys, Theo's settings files and the other records stay denied (`secretReadRules`).
    static func ownBotReadRules() -> [String] {
        let home = claudeHome
        let theo = BotMemory.root.deletingLastPathComponent().path
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clicky").path
        let folders = ["/\(theo)/chats", "/\(home)/.claude/projects", "/\(logs)/turns",
                       "/\(home)/Desktop/Vello Screenshots", "/\(home)/Desktop/Clicky Screenshots"]
        var rules = folders.flatMap { ["Read(\($0)/**)", "Grep(\($0)/**)", "Glob(\($0)/**)"] }
        rules += ["Read(/\(logs)/bots-*.log)", "Grep(/\(logs)/bots-*.log)",
                  // macOS's own screenshots ("Screenshot 2026-12-05 at 10.02.11.png"), wherever they're saved.
                  "Read(/\(screenshotFolder)/Screenshot*)", "Read(/\(screenshotFolder)/Screen Shot*)",
                  "mcp__plugin_theo_theo__claudia_see_screen", "mcp__plugin_theo_theo__claudia_thread_summary", "mcp__plugin_theo_theo__claudia_read_page",
                  // Draws only (a glowing box held a few seconds): Vello shows the owner what it means on their screen.
                  "mcp__plugin_theo_theo__vello_highlight", "mcp__plugin_theo_theo__vello_clear_highlights"]
        return rules
    }

    /// The home Claude Code keeps its folders in (a test profile runs engines with the owner's real home).
    static var claudeHome: String { ProcessInfo.processInfo.environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path }

    /// Where macOS saves screenshots: the owner's choice, else the Desktop.
    static var screenshotFolder: String {
        let chosen = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
        return chosen.flatMap { $0.isEmpty ? nil : $0 } ?? claudeHome + "/Desktop"
    }

    /// The folder Claude Code saves a session's big tool results in: a mail attachment or a PDF a bot fetched lands there as a file
    /// the bot couldn't open before (ClickyCore `AttachmentText`). Only this session's own folder.
    static func toolResultsRule(session: String) -> [String] {
        let slug = workspace.path.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let folder = "/\(claudeHome)/.claude/projects/\(slug)/\(session)/tool-results"
        return ["Read(\(folder)/**)", "Grep(\(folder)/**)"]
    }

    /// Files no bot reads, whatever a page or another bot talks it into: sign-ins and keys, shell history, the browser's and Mail's
    /// stores, and Theo's own records of every chat (bots, chats, routines, groups). A bot can read the web and send requests to any
    /// address (WebFetch), so anything it can read it could send out. Deny rules win over the allowed Read.
    /// Every other bot's memory folder: the engine's working folder holds them all, and a working folder is readable without a rule.
    static func otherBotsFolders(than botID: String) -> [String] {
        let root = BotMemory.root
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        // The shared skills folder (with its copies of each bot's skills) is for every bot.
        return folders.filter { $0.lastPathComponent != botID && $0.lastPathComponent != BotSkills.sharedFolder.lastPathComponent
            && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { "Read(/\($0.path)/**)" }
    }

    /// `recall`: the saved chats this bot may search. Every other file in the chats folder is denied one by one, since a deny rule
    /// wins over any allow and can't make an exception for them.
    static func secretReadRules(recall: [String] = [], ownBot: Bool = false) -> [String] {
        let home = ["~/.ssh/**", "~/.aws/**", "~/.gnupg/**", "~/.config/gh/**", "~/.config/gcloud/**", "~/.azure/**", "~/.kube/**",
                    "~/.docker/config.json", "~/.netrc", "~/.npmrc", "~/.pypirc", "~/.git-credentials", "~/.zsh_history", "~/.bash_history",
                    "~/.claude.json", "~/.claude/.credentials.json", "~/.clicky/**", "~/.codex/auth.json", "~/.grok/**", "~/.gemini/**", "~/.cursor/**",
                    "~/.local/share/opencode/auth.json", "~/Library/Keychains/**", "~/Library/Cookies/**", "~/Library/Mail/**",
                    "~/Library/Messages/**", "~/Library/Application Support/Google/Chrome/**"]
        // Theo's own records sit beside the bots' memory folders: absolute paths, since a test profile keeps them under its own home.
        let theo = BotMemory.root.deletingLastPathComponent().path
        let chats = BotMemory.root.deletingLastPathComponent().appendingPathComponent("chats", isDirectory: true)
        let mine = Set(recall.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let others = ((try? FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil)) ?? [])
            .map(\.standardizedFileURL.path).filter { !mine.contains($0) }
        let chatRules = ownBot ? [] : (mine.isEmpty ? ["/\(theo)/chats/**"] : others.flatMap { ["/\($0)", "/\($0)/**"] })
        let records = chatRules +
            ["/\(theo)/*.json", "/\(theo)/*.json.*", "/\(theo)/*.lastgood",
             // The other Mac's copies of every bot's memory, kept for the three-way merge.
             "/\(theo)/link-memory/**",
             // The connector hub's sign-ins, tickets and state (crossplatform/docs/CONNECTORS.md).
             "/\(theo)/Connectors/**"]
        let anywhere = ["//**/.env", "//**/.env.*"]
        return (home + records + anywhere).map { "Read(\($0))" }
    }

    /// Connector tools a bot never runs on its own, since nobody is there to say yes: sending, replying,
    /// forwarding, deleting, sharing, spam and cancelling. Drafts and new pages are fine.
    static let irreversibleTools = ConnectorBridge.writeTools.filter { name in
        ["send", "reply", "forward", "trash", "delete", "spam", "share", "cancel", "clear"].contains { name.contains($0) }
    } + ["CronCreate", "CronDelete", "CronList", "ScheduleWakeup", "RemoteTrigger", "Skill",
         // Helpers inside a turn: they run under the same rules, but nothing counts them, so one turn could start any number.
         "Agent", "Task"]

    /// What a Claude bot may not run this turn: the tools nobody approves, less those of a claude.ai app the owner gave it in full
    /// (only on a turn from the owner's own words), plus the writing tools its level for each claude.ai app doesn't allow.
    static func claudeDeniedConnectorTools(hubPlan: ConnectorHubTurnPlan) -> [String] {
        let fullPrefixes = hubPlan.directClaudeApps.filter { $0.level == .full }.compactMap { $0.app.server.map(ClaudeDirectRoute.toolPrefix(forServer:)) }
        let standing = irreversibleTools.filter { tool in !fullPrefixes.contains { tool.hasPrefix($0 + "__") } }
        let byLevel = hubPlan.directClaudeApps.flatMap { ClaudeDirectRoute.deniedTools(for: $0.app, level: $0.level) }
        return standing + byLevel.filter { !standing.contains($0) }
    }

    /// Runs the turn; `onText` gets the reply so far as it streams in.
    /// `ownerAsked`: the turn came from the owner's own words. Only then may a bot's apps do everything their level says (connector
    /// hub tickets); a routine, another bot or the local API reads and drafts at most, and never sends, shares or deletes.
    static func run(bot: NativeBot, prompt: String, session: String?, team: [NativeBot], readable: [String] = [], recall: [String] = [],
                    ownerAsked: Bool = false, onText: @escaping @MainActor (String) -> Void) async throws -> (text: String, session: String?) {
        // A test profile can make an engine count as signed out (`test.engines.missing`): local turns see it too, with the
        // same words a signed-out engine gives, not only the turns that would go to the other Mac.
        if TheoProfile.isTest, UserDefaults.standard.stringArray(forKey: "test.engines.missing")?.contains(bot.provider) == true {
            throw BotRunnerError.failed("\(HarnessCatalog.label(bot.provider)) isn't signed in. Sign in, then try again.")
        }
        do {
            let first = try await runWithFailover(bot: bot, prompt: prompt, session: session, team: team, readable: readable, recall: recall, ownerAsked: ownerAsked, onText: onText)
            // An app still loading at the start (a claude.ai connector, or a hub app whose server was slow) looks "disconnected" to the
            // bot, on any brain: one more go, a little later.
            let names = BotConnectors.known.filter { connector in
                bot.apps.contains(connector.id) && !connector.isSkill && (connector.hub != nil || connector.claudeServer?.hasPrefix("claude.ai") == true)
            }.map(\.name)
            let missing = ConnectorClaims.saysMissing(first.text, names: names)
            guard !missing.isEmpty, !Task.isCancelled else { return first }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled,
                  let second = try? await runOnEngine(bot: bot, prompt: ConnectorClaims.retryNote(missing), session: first.session ?? session, team: team, readable: readable, recall: recall, ownerAsked: ownerAsked, onText: onText),
                  !second.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return first }
            return second
        } catch let error as BotRunnerError {
            // OpenCode's free models are used up for now, or another engine kept failing (overloaded, rate-limited, down):
            // this turn runs on the owner's chosen stand-in brain, or on Claude Code when it's here, so the bot still answers.
            // Its own session stays for when that engine is back. With no stand-in, the engine's own error stands.
            let why: String
            switch error {
            case .freeLimit: why = "OpenCode's free models hit their usage limit"
            case .engineDown(let message): why = "\(HarnessCatalog.label(bot.provider)) kept failing (\(message.prefix(80)))"
            default: throw error
            }
            guard let standInChoice = standInEngine(for: bot) else {
                throw BotRunnerError.failed("\(why). No other brain is set up to stand in: pick one in Settings \u{203A} Pointer Assistant (Stand-in for bots), or try again later.")
            }
            var standIn = bot
            standIn.provider = standInChoice.provider
            standIn.model = standInChoice.model
            standIn.effort = nil
            standIn.thinking = nil
            standIn.fast = nil
            // A stand-in gets the persona its own way (Claude: the system prompt); drop the copy an OpenCode first message carries.
            var standInPrompt = prompt
            if let range = prompt.range(of: "\n\n---\n\n"), prompt.hasPrefix(bot.personaHead) {
                standInPrompt = String(prompt[range.upperBound...])
            }
            // The stand-in keeps its own session per engine session, so follow-ups keep their context. The key carries the
            // stand-in's engine, so a session from one brain is never resumed on another.
            let key = "\(bot.id)#\(session ?? "new")" + (standInChoice.provider == "claude" ? "" : "#\(standInChoice.provider)")
            let standInSession = FallbackSessions.shared.get(key)
            let result = try await runOnEngine(bot: standIn, prompt: standInPrompt, session: standInSession, team: team, readable: readable, recall: recall, ownerAsked: ownerAsked, onText: onText)
            if let standInSessionNow = result.session { FallbackSessions.shared.set(key, standInSessionNow) }
            return (result.text + "\n\n_(\(why), so this reply came from \(BotModels.label(standInChoice.model, on: standInChoice.provider)).)_", session)
        }
    }

    /// Who stands in for a bot whose engine keeps failing: the owner's chosen stand-in brain (`v3.bots.standInBrain`)
    /// when it runs here, else Claude Code when it's installed and signed in, else nobody (ClickyCore `EngineStandIn`).
    static func standInEngine(for bot: NativeBot) -> BotEngineChoice? {
        EngineStandIn.pick(failingEngine: bot.provider, chosen: UserDefaults.standard.string(forKey: EngineStandIn.settingKey),
                           inventory: BrainAvailability.inventory, claudeModel: standInModel)
    }

    static let fallbackModel = "claude-haiku-5-5"
    /// The Claude model that stands in for another engine: the first of the fallback chain when one is set, else Haiku.
    static var standInModel: String {
        guard let first = configuredFallbacks?.first, first != "off", !first.isEmpty else { return fallbackModel }
        return first
    }

    /// OpenCode logs "Free usage limit reached" and keeps retrying without printing anything, so a turn
    /// would sit there until the time limit. This checks its log for that error since `start`.
    static func openCodeHitFreeLimit(since start: Date) -> Bool {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/opencode/log/opencode.log")
        guard let handle = try? FileHandle(forReadingFrom: log) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        let since = ISO8601DateFormatter().string(from: start)
        return tail.split(separator: "\n").contains { line in
            guard line.contains("Free usage limit reached"), let stamp = line.split(separator: " ").first?
                .replacingOccurrences(of: "timestamp=", with: "") else { return false }
            return String(stamp.prefix(19)) >= String(since.prefix(19))
        }
    }

    // MARK: Instructions a resumed session hasn't heard (ClickyCore `BotPersonaRefresh`)

    /// Bump when Theo's own wording of what bots are told changes, so sessions that began before an update hear the new wording.
    static let personaRevision = "2026-12-03-shopping-checkout"
    static let sessionFingerprintsKey = "v3.bots.sessionFingerprints"
    static let maximumRememberedSessions = 400
    /// Tests use a suite of their own: hosted unit tests run with the owner's real preferences.
    nonisolated(unsafe) static var sessionFingerprintDefaults = UserDefaults.standard

    /// What a session was told is decided by these: Theo's wording, and the bot's own instructions, job and apps.
    static func personaFingerprint(_ bot: NativeBot) -> String {
        BotPersonaRefresh.fingerprint([personaRevision, bot.personaHead, bot.description, bot.apps.joined(separator: ",")])
    }

    /// The fingerprint each engine session was last told, newest last, in this profile's own defaults.
    static func rememberedFingerprint(of session: String) -> String? {
        let remembered = sessionFingerprintDefaults.array(forKey: sessionFingerprintsKey) as? [[String]] ?? []
        return remembered.last { $0.count == 2 && $0[0] == session }?[1]
    }

    static func remember(fingerprint: String, for session: String) {
        var remembered = (sessionFingerprintDefaults.array(forKey: sessionFingerprintsKey) as? [[String]] ?? []).filter { $0.first != session }
        remembered.append([session, fingerprint])
        sessionFingerprintDefaults.set(Array(remembered.suffix(maximumRememberedSessions)), forKey: sessionFingerprintsKey)
    }

    /// The MCP servers a Claude bot's turn needs connected before it starts: its claude.ai apps routed straight to Claude Code, the
    /// known claude.ai apps the hub doesn't carry, and the hub's own server when the turn uses it. Vello's own plugin starts locally.
    static func claudeNeededServers(for bot: NativeBot, hubPlan: ConnectorHubTurnPlan) -> [String] {
        let hubAppIDs = Set(ConnectorHub.isAvailable ? ConnectorHub.cachedApps.map(\.id) : [])
        var servers: [String] = []
        for connector in BotConnectors.known where bot.apps.contains(connector.id) && !connector.isSkill && connector.id != "theo" {
            if let direct = hubPlan.directClaudeApps.first(where: { $0.app.id == connector.id }), let server = direct.app.server {
                servers.append(server)
            } else if hubAppIDs.contains(connector.id) {
                continue
            } else if let server = connector.claudeServer, server.hasPrefix("claude.ai") {
                servers.append(server)
            }
        }
        if hubPlan.usesHub { servers.append(ConnectorHubWiring.serverName) }
        var seen = Set<String>()
        return servers.filter { seen.insert($0).inserted }
    }

    /// Which of Claude Code's servers are connected right now, read from the start line of a run that is stopped right there,
    /// before any model is asked. Nil when Claude Code isn't here or said nothing within the wait.
    static func probeClaudeServers() async -> [String: ConnectorTurnHealth.ServerState]? {
        guard let executable = executable(for: .claude) else { return nil }
        var environment = ProcessInfo.processInfo.environment
        scrubClaudeEnvironment(&environment)
        environment.merge(ConnectorTurnHealth.environment) { _, new in new }
        environment["NO_COLOR"] = "1"
        let (lines, sink) = AsyncStream<String>.makeStream()
        guard let child = try? ChildProcess.launch(executable: executable.path,
                                                   arguments: ["-p", "--output-format", "stream-json", "--verbose", "--model", fallbackModel,
                                                               "--permission-mode", "dontAsk", "--no-session-persistence", "--tools", "", "--", "."],
                                                   environment: environment, workingDirectory: workspace.path, timeouts: .total(45),
                                                   captureLimit: 64 * 1024, onStdoutLine: { line in sink.yield(String(decoding: line, as: UTF8.self)) }) else {
            sink.finish()
            return nil
        }
        let waiter = Task.detached { _ = await child.waitForExit(); sink.finish() }
        defer { waiter.cancel() }
        var found: [String: ConnectorTurnHealth.ServerState]?
        for await line in lines {
            if let event = BotStreamParser.object(line), let servers = ConnectorTurnHealth.servers(fromInitEvent: event) {
                found = servers
                break
            }
        }
        child.cancel()
        return found
    }

    /// Claude Code ignores a new --append-system-prompt on --resume, so a session that began with other instructions (or before Theo
    /// kept a record) gets the current ones at the top of this turn's message, once. A new session is told them as its system prompt.
    static func promptForClaude(bot: NativeBot, team: [NativeBot], prompt: String, session: String?, newSession: String?) -> String {
        let fingerprint = personaFingerprint(bot)
        if let newSession {
            remember(fingerprint: fingerprint, for: newSession)
            return prompt
        }
        guard let session, BotPersonaRefresh.needsRefresh(storedFingerprint: rememberedFingerprint(of: session), currentFingerprint: fingerprint) else {
            return prompt
        }
        remember(fingerprint: fingerprint, for: session)
        return BotPersonaRefresh.refreshedPrompt(prompt, persona: BotPrompts.persona(bot: bot, team: team))
    }

    static func runOnEngine(bot: NativeBot, prompt: String, session: String?, team: [NativeBot], readable: [String] = [], recall: [String] = [],
                                    ownerAsked: Bool = false, onText: @escaping @MainActor (String) -> Void) async throws -> (text: String, session: String?) {
        if bot.provider.hasPrefix("api:") { return try await runAPI(bot: bot, prompt: prompt, session: session, team: team, ownerAsked: ownerAsked, onText: onText) }
        // Theo's connector hub for this turn: a ticket for the bot's apps that go through it (only those, at its level for each),
        // and the hub as an MCP server the brain starts. The ticket is deleted when the turn ends, which stops its apps at once.
        let hubPlan = await ConnectorHub.turnPlan(for: bot, ownerAsked: ownerAsked)
        // Cursor, Gemini and Grok find the hub's server in a file their runs share, so one of their turns with apps runs at a time.
        let hubConfigIsShared = hubPlan.usesHub && ["cursor", "gemini", "grok"].contains(bot.provider)
        if hubConfigIsShared { await HubSharedConfigTurns.shared.begin(bot.provider) }
        defer { if hubConfigIsShared { HubSharedConfigTurns.shared.end(bot.provider) } }
        var hubTicket: URL?
        if hubPlan.usesHub {
            hubTicket = try? ConnectorHub.issueTicket(botID: bot.id, apps: hubPlan.ticketApps, ownerAsked: ownerAsked, expiresIn: turnLimitSeconds + 120,
                                                      fileName: bot.provider == "grok" ? grokHubTicketName : nil)
        }
        let issuedTicket = hubTicket
        defer { ConnectorHub.revokeTicket(issuedTicket) }
        let hubLaunch = hubTicket.flatMap { ConnectorHub.serverLaunch(ticket: $0) }
        if let result = try await runHarnessEngine(bot: bot, prompt: prompt, session: session, team: team, hubLaunch: hubLaunch, onText: onText) { return result }
        if bot.provider == "grok" { return try await runGrok(bot: bot, prompt: prompt, session: session, team: team, hubPlan: hubPlan, hubLaunch: hubLaunch) }
        let isClaude = bot.provider == "claude"
        let provider: BrainProvider = isClaude ? .claude : .opencode
        guard let executable = executable(for: provider) else {
            throw BotRunnerError.notInstalled(provider.displayName)
        }
        var arguments: [String]
        var newSessionID: String?
        if isClaude {
            // A new session's id is chosen here, so its own tool-results folder can be named in the rules below.
            if session == nil { newSessionID = UUID().uuidString.lowercased() }
            let turnSession = session ?? newSessionID ?? ""
            arguments = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                         "--model", bot.model]
            // The hub's server for this turn only, beside the owner's own servers (never instead of them).
            if let hubLaunch { arguments += ["--mcp-config", ConnectorHubWiring.claudeMCPConfig(hubLaunch)] }
            arguments += [
                         // Only the allowed tools run: the user's own permission mode (auto) mustn't widen it.
                         "--permission-mode", "dontAsk",
                         "--append-system-prompt", BotPrompts.persona(bot: bot, team: team),
                         "--allowedTools"] + claudeAllowedTools(for: bot, readable: readable, recall: recall, hubPlan: hubPlan) +
                         toolResultsRule(session: turnSession) +
                         ["--disallowedTools"] + claudeDeniedConnectorTools(hubPlan: hubPlan) + secretReadRules(recall: recall, ownBot: bot.primary) +
                         // Bash outright: Claude Code lets read-only commands (ls, cat, grep) run in the working folder without a rule.
                         ["Bash"] + otherBotsFolders(than: bot.id)
            if let effort = bot.effort, !effort.isEmpty { arguments += ["--effort", effort] }
            var settings: [String: Any] = [:]
            if let thinking = bot.thinking { settings["alwaysThinkingEnabled"] = thinking }
            // Fast mode only runs on Opus and Fable (ClickyCore `ClaudeFastMode`). Asked for on another model, Claude Code would
            // either ignore it or move the turn to Opus, so it's left off there.
            if let fast = bot.fast { settings["fastMode"] = fast && ClaudeFastMode.supports(model: bot.model) }
            // A PDF or spreadsheet a tool saved (a mail attachment, a Drive file, a fetched PDF) comes back as text beside the
            // tool's answer: the app itself pulls it out (`--attachment-text-hook`, ClickyCore `AttachmentText`).
            if let app = Bundle.main.executablePath { settings["hooks"] = AttachmentText.hookSettings(executablePath: app) }
            if !settings.isEmpty, let data = try? JSONSerialization.data(withJSONObject: settings, options: .sortedKeys),
               let json = String(data: data, encoding: .utf8) {
                arguments += ["--settings", json]
            }
            if let session { arguments += ["--resume", session] } else if let newSessionID {
                arguments += ["--session-id", newSessionID]
            }
            arguments += ["--", promptForClaude(bot: bot, team: team, prompt: prompt, session: session, newSession: newSessionID)]
        } else {
            arguments = ["run", "-m", bot.model, "--format", "json", "--dir", workspace.path]
            if let effort = bot.effort, !effort.isEmpty { arguments += ["--variant", effort] }
            if let session { arguments += ["-s", session] }
            arguments += [prompt]
        }

        var environment = ProcessInfo.processInfo.environment
        scrubClaudeEnvironment(&environment)
        environment["NO_COLOR"] = "1"
        environment["PWD"] = workspace.path
        environment.merge(HarnessCatalog.apiKeyEnvironment(for: bot.provider)) { _, new in new }
        // OpenCode merges this into its config for this run only: the hub's server, beside the owner's own.
        if !isClaude, let hubLaunch { environment["OPENCODE_CONFIG_CONTENT"] = ConnectorHubWiring.openCodeConfigContent(hubLaunch) }
        let errorLog = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Clicky/bots-\(provider.rawValue).log")
        try? FileManager.default.createDirectory(at: errorLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Claude Code waits for the bot's apps before it starts the turn (ClickyCore `ConnectorTurnHealth`): a claude.ai connector
        // that took longer than five seconds used to drop out of the turn without a word, and the bot answered "Gmail isn't available".
        let neededServers = isClaude ? claudeNeededServers(for: bot, hubPlan: hubPlan) : []
        if !neededServers.isEmpty { environment.merge(ConnectorTurnHealth.environment) { _, new in new } }
        var connectorAttempt = 0
        var parser = BotStreamParser(isClaude: isClaude)
        var ended: ChildProcessResult
        var limitCheck: Task<Bool, Never>
        startTurn: while true {
        // Its own process group, so a stop or the time limit takes down everything the engine started (tools, MCP servers),
        // escalating to SIGKILL when something ignores SIGTERM, and nothing left over can hold the turn open.
        let (lineStream, lineSink) = AsyncStream<String>.makeStream()
        let child: ChildProcess
        do {
            child = try ChildProcess.launch(executable: executable.path, arguments: arguments, environment: environment,
                                            workingDirectory: workspace.path, timeouts: .total(turnLimitSeconds),
                                            // The reply is built from the lines; only stderr's tail is read afterwards. An engine that
                                            // floods for the whole turn limit mustn't also pile up its output in memory a second time.
                                            captureLimit: 256 * 1024) { line in
                lineSink.yield(String(decoding: line, as: UTF8.self))
            }
        } catch {
            lineSink.finish()
            throw BotRunnerError.failed("\(provider.displayName) couldn't start: \(error)")
        }
        BotProcesses.shared.set(bot.id, child, executable: executable.path)
        defer { BotProcesses.shared.remove(bot.id, child) }
        let finished = Task.detached { () -> ChildProcessResult in
            let result = await child.waitForExit()
            lineSink.finish()
            return result
        }
        let started = Date()
        limitCheck = Task.detached {
            guard !isClaude else { return false }
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if child.isFinished { return false }
                if openCodeHitFreeLimit(since: started) {
                    child.cancel()
                    return true
                }
            }
            return false
        }

        parser = BotStreamParser(isClaude: isClaude)
        // The live bubble redraws at most 20 times a second: an engine that floods text can't swamp the main thread,
        // whose work per redraw grows with the length of the reply.
        // The bubble shows at most the first 20,000 characters while it streams, so the cost of a redraw stays bounded too.
        func live(_ text: String) -> String { text.utf8.count > 20_000 ? String(text.prefix(20_000)) : text }
        var lastShown = Date.distantPast
        var gap: TimeInterval = 0.05
        var unshown = false
        var startChecked = neededServers.isEmpty
        var startAgainAfter: Double?
        for await line in lineStream {
            if !startChecked, let event = BotStreamParser.object(line), let servers = ConnectorTurnHealth.servers(fromInitEvent: event) {
                startChecked = true
                let botID = bot.id
                await MainActor.run { ConnectorHealth.shared.noteServers(botID: botID, servers: servers) }
                let missing = ConnectorTurnHealth.missing(needed: neededServers, servers: servers)
                switch ConnectorTurnHealth.decision(missing: missing, attempt: connectorAttempt) {
                case .goAhead:
                    break
                case .relaunch(let wait):
                    // Stopped at its start line, before the model is asked: nothing is spent, and the turn starts again.
                    startAgainAfter = wait
                    child.cancel()
                case .goAheadWithout(let servers, let needsSignIn):
                    // The turn goes on without them, and the owner is asked to reconnect them.
                    await MainActor.run { ConnectorHealth.shared.noteDrop(bot: bot, servers: servers, needsSignIn: needsSignIn, room: nil) }
                }
                if startAgainAfter != nil { break }
            }
            guard parser.consume(line) else { continue }
            guard Date().timeIntervalSince(lastShown) >= gap else { unshown = true; continue }
            let began = Date()
            unshown = false
            await onText(live(parser.text))
            lastShown = Date()
            // Never more than a fifth of the time on redraws, however slow they get.
            gap = max(0.05, lastShown.timeIntervalSince(began) * 4)
        }
        if let wait = startAgainAfter {
            _ = await finished.value
            limitCheck.cancel()
            connectorAttempt += 1
            // Waiting counts as running, so the owner's stop ends the wait too.
            let pause = Task<(text: String, session: String?), Error> {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                return ("", nil)
            }
            BotProcesses.shared.setTask(bot.id, pause)
            let waited = (try? await pause.value) != nil
            BotProcesses.shared.setTask(bot.id, nil)
            guard waited, !Task.isCancelled else { throw BotRunnerError.failed("Stopped.") }
            // A new session's id is taken the moment it starts, so the next start gets its own.
            if let old = newSessionID {
                let id = UUID().uuidString.lowercased()
                newSessionID = id
                arguments = arguments.map { $0.replacingOccurrences(of: old, with: id) }
                remember(fingerprint: personaFingerprint(bot), for: id)
            }
            continue startTurn
        }
        if unshown { await onText(live(parser.text)) }
        ended = await finished.value
        break startTurn
        }
        // Every turn the engine reported on counts, a failed one too: it was paid for.
        let used = parser.usage
        await MainActor.run { BotUsage.shared.record(botID: bot.id, usage: used) }
        let errorText = ended.standardErrorText
        if !errorText.isEmpty {
            if !FileManager.default.fileExists(atPath: errorLog.path) { FileManager.default.createFile(atPath: errorLog.path, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: errorLog) {
                handle.seekToEndOfFile()
                handle.write(Data(String(errorText.suffix(20_000)).utf8))
                try? handle.close()
            }
        }
        if parser.text.isEmpty, await limitCheck.value { throw BotRunnerError.freeLimit }
        limitCheck.cancel()
        if ended.endReason == .totalTimeout {
            let minutes = Int((turnLimitSeconds / 60).rounded())
            let limit = minutes >= 1 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : "\(Int(turnLimitSeconds)) seconds"
            guard !parser.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BotRunnerError.failed("\(provider.displayName) didn't finish within \(limit), so Vello stopped it.")
            }
            return (parser.text + "\n\n_(Cut off: this reply didn't finish within \(limit), so Vello stopped it.)_", parser.sessionID ?? newSessionID ?? session)
        }
        if let error = parser.error, parser.text.isEmpty {
            // The engine's own words are often only on stderr ("--resume requires a valid session ID"), with a bare error result on stdout.
            let lastError = errorText.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if session != nil, saysSessionIsLost(error) || saysSessionIsLost(String(errorText.suffix(4000))) { throw BotRunnerError.lostSession }
            throw BotRunnerError.failed(error == "Claude reported an error." && !lastError.isEmpty ? "Claude reported an error: \(lastError.prefix(300))" : error)
        }
        let status = ended.exitStatus ?? -1
        if parser.text.isEmpty && status != 0 {
            if session != nil, saysSessionIsLost(String(errorText.suffix(4000))) { throw BotRunnerError.lostSession }
            throw BotRunnerError.failed("\(provider.displayName) stopped (\(ended.terminatingSignal.map { "signal \($0)" } ?? "exit \(status)")). " +
                                        "Details are in ~/Library/Logs/Clicky/bots-\(provider.rawValue).log.")
        }
        return (parser.text, parser.sessionID ?? newSessionID ?? session)
    }
}

extension BotRunner {
    /// A bot on the owner's API key: stoppable like a process, and held to the same time limit. Its tools (memory folder, apps)
    /// run inside the turn, so the limit covers them too.
    static func runAPI(bot: NativeBot, prompt: String, session: String?, team: [NativeBot], ownerAsked: Bool,
                       onText: @escaping @MainActor (String) -> Void) async throws -> (text: String, session: String?) {
        let task = Task { try await APIChat.runBot(bot: bot, prompt: prompt, session: session, team: team, ownerAsked: ownerAsked, onText: onText) }
        BotProcesses.shared.setTask(bot.id, task)
        let watchdog = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(turnLimitSeconds * 1_000_000_000))
            task.cancel()
        }
        defer {
            watchdog.cancel()
            BotProcesses.shared.setTask(bot.id, nil)
        }
        return try await task.value
    }

    /// Grok's CLI (grok.com sign-in), headless: one JSON reply per turn, continued with --resume.
    static var grokExecutable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [".grok/bin/grok", ".local/bin/grok"].map { home.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Adds Theo's MCP server to Grok's own config (~/.grok/config.toml), once. A project config isn't
    /// enough: Grok only loads a folder's servers once that folder is trusted, which needs a person.
    static func ensureGrokTheoServer() {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/config.toml")
        let current = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        guard !current.contains("[mcp_servers.theo]") else { return }
        let executable = ClaudiaT3Integration.executablePath
        let entry = "\n[mcp_servers.theo]\ncommand = \"\(executable)\"\nargs = [\"--mcp\"]\nenabled = true\n"
        try? (current + entry).write(to: config, atomically: true, encoding: .utf8)
    }

    /// Grok may read and search the web, nothing else, since nobody is there to approve more.
    static let grokTools = "web_search,web_fetch,read_file,grep,list_dir"

    /// Grok only takes MCP servers from its own config, so the hub's entry there names a ticket file that only exists while one of
    /// its turns runs (one at a time: `HubSharedConfigTurns`).
    static let grokHubTicketName = "grok-turn.json"

    /// Grok's own config. A test profile writes its own copy instead: its home shares ~/.grok with the owner's.
    static var grokConfigFile: URL {
        if TheoProfile.isTest { return TheoProfile.testHome.appendingPathComponent("theo-test-grok-config.toml") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/config.toml")
    }

    /// Adds the hub's server to Grok's config, once, or puts it right when Theo has moved. The owner's own Grok sessions see it too;
    /// with no Grok bot turn running it has no ticket and doesn't start.
    static func ensureGrokHubServer(_ launch: HubServerLaunch) {
        let config = grokConfigFile
        let current = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        let block = ConnectorHubWiring.grokConfigBlock(launch)
        guard !current.contains(block) else { return }
        // Drop an older entry of ours (from before Theo moved), then add the current one.
        var kept: [Substring] = []
        var insideOurEntry = false
        let header = "[mcp_servers.\(ConnectorHubWiring.serverName)"
        for line in current.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { insideOurEntry = trimmed.hasPrefix(header + "]") || trimmed.hasPrefix(header + ".") }
            if !insideOurEntry { kept.append(line) }
        }
        var updated = kept.joined(separator: "\n")
        while updated.hasSuffix("\n\n") { updated.removeLast() }
        try? FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (updated + block).write(to: config, atomically: true, encoding: .utf8)
    }

    static func runGrok(bot: NativeBot, prompt: String, session: String?, team: [NativeBot], hubPlan: ConnectorHubTurnPlan = .nothing,
                        hubLaunch: HubServerLaunch? = nil) async throws -> (text: String, session: String?) {
        guard let executable = grokExecutable else { throw BotRunnerError.notInstalled("Grok") }
        let fullPrompt = session == nil ? BotPrompts.persona(bot: bot, team: team) + "\n\n" + prompt : prompt
        var arguments = ["-p", fullPrompt, "-m", bot.model, "--output-format", "streaming-messages-json",
                         "--permission-mode", "dontAsk", "--tools", grokTools, "--no-subagents"]
        if let effort = bot.effort, !effort.isEmpty { arguments += ["--reasoning-effort", effort] }
        if !bot.apps.isEmpty {
            // Theo's MCP server (apps through claudia_app, research, screen) in the bots folder's Grok config.
            ensureGrokTheoServer()
            arguments += theoBotTools.flatMap { ["--allow", "mcp__theo__\($0)"] }
        }
        if let hubLaunch {
            // The hub's tools by name: Grok allows exact tool names. The hub still refuses what the ticket doesn't allow.
            ensureGrokHubServer(hubLaunch)
            for appID in hubPlan.ticketApps.keys.sorted() {
                let tools = (try? await ConnectorHub.tools(appID: appID)) ?? []
                arguments += tools.flatMap { ["--allow", "mcp__\(ConnectorHubWiring.serverName)__\($0.exposedName)"] }
            }
        }
        if let session { arguments += ["--resume", session] }
        let data: Data = try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = workspace
            var environment = ProcessInfo.processInfo.environment
            scrubClaudeEnvironment(&environment)
            environment["NO_COLOR"] = "1"
            environment["PWD"] = workspace.path
            environment.merge(HarnessCatalog.apiKeyEnvironment(for: "grok")) { _, new in new }
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            let errorLog = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clicky/bots-grok.log")
            if !FileManager.default.fileExists(atPath: errorLog.path) { FileManager.default.createFile(atPath: errorLog.path, contents: nil) }
            let errorHandle = try? FileHandle(forWritingTo: errorLog)
            errorHandle?.seekToEndOfFile()
            process.standardError = errorHandle ?? FileHandle.nullDevice
            defer { try? errorHandle?.close() }
            process.standardInput = FileHandle.nullDevice
            try process.run()
            BotProcesses.shared.set(bot.id, process)
            defer { BotProcesses.shared.remove(bot.id, process) }
            let watchdog = Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(turnLimitSeconds * 1_000_000_000))
                if process.isRunning { process.terminate() }
            }
            defer { watchdog.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data
        }.value
        // Only the final message is the reply; the notes Grok writes between tool calls are left out.
        var text: String?
        var newSession = session
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let id = event["session_id"] as? String { newSession = id }
            if event["type"] as? String == "result", event["is_error"] as? Bool != true { text = event["result"] as? String }
        }
        guard let text, !text.isEmpty else {
            let output = String(decoding: data.suffix(4000), as: UTF8.self)
            if session != nil, saysSessionIsLost(output) { throw BotRunnerError.lostSession }
            // Its sign-in instructions aren't for the chat.
            if output.contains("grok login") { throw BotRunnerError.failed("Grok isn't signed in on this Mac. Sign in from Settings › Harnesses.") }
            throw BotRunnerError.failed("Grok didn't answer: \(EngineFailureText.grok(output) ?? String(decoding: data.suffix(200), as: UTF8.self))")
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), newSession)
    }

    /// The output's lines as they arrive. A bot turn can wait minutes (Theo waiting on Clicky's research),
    /// so it reads on the file handle's own callbacks rather than `bytes`, whose blocking reads would
    /// hold up the research helpers' readers in the meantime.
    static func lines(of handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let pending = PendingLine()
            handle.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    if let last = pending.finish() { continuation.yield(last) }
                    continuation.finish()
                    return
                }
                for line in pending.append(chunk) { continuation.yield(line) }
            }
        }
    }

    private final class PendingLine: @unchecked Sendable {
        private var buffer = Data()

        func append(_ chunk: Data) -> [String] {
            buffer.append(chunk)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }

        func finish() -> String? {
            defer { buffer.removeAll() }
            return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
        }
    }
}

/// Cursor, Gemini and Grok read the hub's MCP server from a file all their runs share (Cursor's `.cursor/mcp.json` and Gemini's
/// `.gemini/settings.json` in the bots folder, Grok's own config), so only one of their turns with apps runs at a time: another
/// waits for it, and gets its own ticket.
@MainActor
final class HubSharedConfigTurns {
    static let shared = HubSharedConfigTurns()
    private var busyEngines: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func begin(_ engine: String) async {
        guard busyEngines.contains(engine) else {
            busyEngines.insert(engine)
            return
        }
        // Handed over by `end`: the engine stays busy, now for this turn.
        await withCheckedContinuation { continuation in waiting[engine, default: []].append(continuation) }
    }

    func end(_ engine: String) {
        if var queue = waiting[engine], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[engine] = queue
            next.resume()
        } else {
            busyEngines.remove(engine)
        }
    }
}

/// Reads an engine's JSON lines into the reply text. Only what the bot says is kept: reasoning,
/// tool calls and command output are skipped.
struct BotStreamParser {
    let isClaude: Bool
    private(set) var text = ""
    private(set) var sessionID: String?
    private(set) var error: String?
    /// What the turn used, when the engine said (ClickyCore `BotTurnUsage`).
    private(set) var usage: BotTurnUsage?
    /// A Claude reply can span several assistant messages around tool calls.
    private var messageHasText = false

    init(isClaude: Bool) { self.isClaude = isClaude }

    /// One JSON line as an object, or nil.
    static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Returns true when the reply text changed.
    mutating func consume(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return false }
        return isClaude ? consumeClaude(type, event) : consumeOpenCode(type, event)
    }

    private mutating func consumeClaude(_ type: String, _ event: [String: Any]) -> Bool {
        if let id = event["session_id"] as? String { sessionID = id }
        switch type {
        case "stream_event":
            guard let inner = event["event"] as? [String: Any], let innerType = inner["type"] as? String else { return false }
            if innerType == "message_start" {
                messageHasText = false
                return false
            }
            guard innerType == "content_block_delta",
                  let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let chunk = delta["text"] as? String, !chunk.isEmpty else { return false }
            if !messageHasText && !text.isEmpty { text += "\n\n" }
            messageHasText = true
            text += chunk
            return true
        case "result":
            if let used = BotTurnUsage.fromClaudeResult(event) { usage = used }
            if event["is_error"] as? Bool == true {
                error = event["result"] as? String ?? "Claude reported an error."
                return false
            }
            if text.isEmpty, let result = event["result"] as? String {
                text = result
                return true
            }
            return false
        default:
            return false
        }
    }

    private mutating func consumeOpenCode(_ type: String, _ event: [String: Any]) -> Bool {
        if let id = event["sessionID"] as? String { sessionID = id }
        switch type {
        case "text":
            guard let part = event["part"] as? [String: Any], let chunk = part["text"] as? String else { return false }
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            text += (text.isEmpty ? "" : "\n\n") + trimmed
            return true
        case "error":
            let detail = (event["error"] as? [String: Any]).flatMap {
                ($0["data"] as? [String: Any])?["message"] as? String ?? $0["message"] as? String
            }
            error = detail ?? "OpenCode reported an error."
            return false
        case "step_finish":
            if let step = BotTurnUsage.fromOpenCodeStep(event) { usage = (usage ?? BotTurnUsage()) + step }
            return false
        default:
            return false
        }
    }
}
