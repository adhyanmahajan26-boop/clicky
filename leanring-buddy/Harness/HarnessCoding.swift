//
//  HarnessCoding.swift
//  leanring-buddy
//
//  The coding hand-off through a harness's own CLI instead of T3 Code. With a coding target of claude,
//  codex, cursor, opencode, grok or gemini, BotsT3.submit lands here: the harness's interactive CLI starts
//  in a real terminal inside Theo (a SwiftTerm TerminalSession the user can watch, type into and pop out), the
//  prompt is pasted in, and the run is tracked by watching the screen and the harness's transcript. tmux is
//  used only when it is installed and the user turned "use tmux" on. If the terminal can't start, the harness
//  runs headless with write access in the project folder. Runs are T3Run values like T3 Code's, so BotsStore, the room
//  cards and BotsT3.report work unchanged.
//
//  Run ids: "term:<uuid>", "tmux:<session>" or "headless:<uuid>".
//

import ClickyCore
import AppKit
import Foundation

enum HarnessCoding {
    /// A run that went through a harness CLI (T3 Code runs have no `harness`).
    static func owns(_ run: T3Run) -> Bool { run.harness != nil }

    static var tmux: URL? { HarnessCatalog.locate(binary: "tmux") }

    /// Whether coding runs go through tmux (when installed) instead of Theo's own terminal. Off by default.
    static var useTmux: Bool {
        get { UserDefaults.standard.bool(forKey: "theo.coding.useTmux") }
        set { UserDefaults.standard.set(newValue, forKey: "theo.coding.useTmux") }
    }

    // MARK: Command lines

    /// The interactive command for a coding run. Full access inside the project folder, since the user asked
    /// for this run and may not be watching: Claude accepts edits, Codex writes the workspace and asks for
    /// anything beyond it, Cursor/OpenCode auto-approve, Grok and Gemini accept edits.
    /// `gitFolder`: the repo's own .git, which sits outside a worktree. Codex's sandbox has to be able to write there, or it can't commit.
    /// `resume`: carries on that exact chat. Every harness's own flag, checked with its --help.
    /// `continues`: picks up the last conversation in that folder: only for an old run whose session was never recorded.
    /// `newSessionID`: a new chat's id, for the harnesses that take one (Claude Code, Gemini, Grok) or hand one out (Cursor), so a follow-up can name it.
    static func interactiveArguments(harness: String, model: String?, effort: String?, folder: String, gitFolder: String? = nil, continues: Bool = false, resume: String? = nil, newSessionID: String? = nil) -> [String] {
        var args: [String] = []
        if let resume {
            switch harness {
            case "claude", "cursor", "gemini", "grok": args += ["--resume", resume]
            case "codex": args += ["resume", resume]
            case "opencode": args += ["--session", resume]
            default: break
            }
        } else if continues {
            switch harness {
            case "claude", "cursor", "grok": args += ["--continue"]
            case "codex": args += ["resume", "--last"]
            case "gemini": args += ["--resume", "latest"]
            default: break
            }
        } else if let newSessionID {
            switch harness {
            case "claude", "gemini", "grok": args += ["--session-id", newSessionID]
            case "cursor": args += ["--resume", newSessionID]
            default: break
            }
        }
        switch harness {
        case "claude":
            if let model { args += ["--model", model] }
            if let effort { args += ["--effort", effort] }
            args += ["--permission-mode", "auto"]
        case "codex":
            if let model { args += ["-m", model] }
            if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
            args += ["-c", "check_for_update_on_startup=false", "--sandbox", "workspace-write", "-a", "never", "-C", folder]
            if let gitFolder { args += ["--add-dir", gitFolder] }
        case "cursor":
            if let model { args += ["--model", model] }
            args += ["--workspace", folder, "--force", "--trust"]
        case "opencode":
            if let model { args += ["-m", model] }
            args += ["--auto", folder]
        case "grok":
            if let model { args += ["-m", model] }
            if let effort { args += ["--reasoning-effort", effort] }
            args += ["--cwd", folder, "--permission-mode", "auto"]
        case "gemini":
            if let model { args += ["-m", model] }
            args += ["--approval-mode", "auto_edit"]
        default: break
        }
        return args
    }

    /// The headless (no tmux) command: the prompt is part of it. `resume`: carries on that exact chat. `newSessionID`: as in `interactiveArguments`.
    static func headlessArguments(harness: String, model: String?, effort: String?, folder: String, prompt: String, outFile: String, resume chat: String? = nil, newSessionID: String? = nil) -> [String] {
        var args: [String] = []
        // Cursor's own new chat is resumed like any other. The rest name theirs below.
        let resume = chat ?? (harness == "cursor" ? newSessionID : nil)
        let newChat = chat == nil && harness != "cursor" ? newSessionID.map { ["--session-id", $0] } ?? [] : []
        switch harness {
        case "claude":
            args = ["-p", "--output-format", "json", "--permission-mode", "auto"] + newChat
            if let resume { args += ["--resume", resume] }
            if let model { args += ["--model", model] }
            if let effort { args += ["--effort", effort] }
            args += ["--", prompt]
        case "codex":
            // `exec resume` has no -C or -s: the folder is the process's, the sandbox a config override.
            if let resume {
                args = ["exec", "resume", "--json", "--skip-git-repo-check"]
                if let model { args += ["-m", model] }
                if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
                args += ["-c", "check_for_update_on_startup=false", "-c", "sandbox_mode=\"workspace-write\"", "-o", outFile, "--", resume, prompt]
            } else {
                args = ["exec", "--json", "--skip-git-repo-check", "-C", folder]
                if let model { args += ["-m", model] }
                if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
                args += ["-c", "check_for_update_on_startup=false", "-s", "workspace-write", "-o", outFile, "--", prompt]
            }
        case "cursor":
            args = ["-p", "--output-format", "text", "--force", "--trust", "--workspace", folder]
            if let resume { args += ["--resume", resume] }
            if let model { args += ["--model", model] }
            args += [prompt]
        case "opencode":
            args = ["run", "--format", "json", "--dir", folder]
            if let resume { args += ["--session", resume] }
            if let model { args += ["-m", model] }
            if let effort { args += ["--variant", effort] }
            args += [prompt]
        case "grok":
            args = ["-p", prompt, "--output-format", "streaming-messages-json", "--permission-mode", "auto"] + newChat
            if let resume { args += ["--resume", resume] }
            if let model { args += ["-m", model] }
            if let effort { args += ["--reasoning-effort", effort] }
        case "gemini":
            args = ["-p", prompt, "--output-format", "json", "--approval-mode", "auto_edit"] + newChat
            if let resume { args += ["--resume", resume] }
            if let model { args += ["-m", model] }
        default: break
        }
        return args
    }

    /// The final reply from a headless run's stdout (and Codex's -o file).
    static func headlessReply(harness: String, stdout: String, outFile: String) -> String? {
        func object(_ text: String) -> [String: Any]? {
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
        }
        let reply: String?
        switch harness {
        case "claude": reply = object(stdout)?["result"] as? String
        case "gemini": reply = object(stdout)?["response"] as? String
        case "codex": reply = try? String(contentsOfFile: outFile, encoding: .utf8)
        case "cursor": reply = stdout
        case "opencode":
            var parser = BotStreamParser(isClaude: false)
            for line in stdout.split(separator: "\n") { _ = parser.consume(String(line)) }
            reply = parser.text
        case "grok":
            var last: String?
            for line in stdout.split(separator: "\n") {
                if let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                   event["type"] as? String == "result" { last = event["result"] as? String }
            }
            reply = last
        default: reply = nil
        }
        let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Starting

    /// A new run's place in the queue, for a harness that doesn't say which chat it made.
    private struct NewChatTurn: Sendable {
        var key: HarnessChatGate.Key
        var ticket: UUID
        /// The chats in the folder just before it started.
        var before: Set<String>
    }

    /// `onWaiting`: it has to wait for an earlier new run in the same folder to show its chat.
    static func start(harness: String, prompt: String, title: String, repo: URL?, modelChoice: String? = nil, effortChoice: String? = nil, newFolder: String? = nil,
                      onWaiting: (@MainActor @Sendable () -> Void)? = nil) async throws -> T3Run {
        guard let executable = HarnessCatalog.executable(for: harness) else {
            throw BotsT3Error.failed("\(HarnessCatalog.label(harness)) isn't installed on this Mac, so the coding run can't start there. Pick another coding target in Settings.")
        }
        // The coding target's model and effort are for that harness only; another one would refuse to start on them.
        let isCodingTarget = harness == HarnessPrefs.codingTarget
        let model = modelChoice ?? (isCodingTarget ? HarnessPrefs.codingModel : nil) ?? HarnessPrefs.defaultModel(harness) ?? (harness == "codex" ? codexPlanModel() : nil)
        let effort = effortChoice ?? (isCodingTarget ? HarnessPrefs.codingEffort : nil) ?? HarnessPrefs.defaultEffort(harness)
        let git = BotsT3.git
        var run: T3Run
        let workdir: URL
        var plainFolder = false
        var isNewProject = false
        var gitFolder: String?
        var topLevel: URL?
        if let repo { topLevel = await BotsT3.gitTopLevel(of: repo) }
        var hasRemote = false
        if let topLevel { hasRemote = await BotsT3.hasRemote(topLevel) }
        let placement = CodingPlacement.decide(folderNamed: repo != nil, isGitRepo: topLevel != nil, hasRemote: hasRemote)
        if let repo, placement == .inPlace {
            // A plain folder: the work happens right there, with no branch and nothing added to it.
            plainFolder = true
            workdir = repo
            run = T3Run(id: "", title: title, folder: repo.path)
        } else if let repo = topLevel, placement.hasOwnBranch {
            // A branch in its own worktree, like T3 Code's: Addy's checkout is never touched. A repo with no remote gets one
            // too; only the push and the draft pull request are left out.
            let branch = "theo/\(BotsT3.slug(title))-\(Int(Date().timeIntervalSince1970) % 100000)"
            let base = try await BotsT3.headCommit(in: repo)
            let trees = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Theo/worktrees", isDirectory: true)
            try FileManager.default.createDirectory(at: trees, withIntermediateDirectories: true)
            workdir = trees.appendingPathComponent("\(BotsT3.slug(title))-\(Int(Date().timeIntervalSince1970) % 100000)", isDirectory: true)
            try await BotsT3.shell(git, ["worktree", "add", "-b", branch, workdir.path, base], in: repo)
            run = T3Run(id: "", title: title, folder: repo.path, repo: repo.path, branch: branch, baseCommit: base)
            run.worktree = workdir.path
            run.baseBranch = await BotsT3.currentBranch(in: repo)
            if !placement.publishes { run.noRemote = true }
            gitFolder = repo.appendingPathComponent(".git").path
        } else {
            workdir = try await BotsT3.newGitProject(title: newFolder ?? title)
            BotsT3.saveBrief(prompt, title: title, engine: HarnessCatalog.label(harness))
            let base = try await BotsT3.shell(git, ["rev-parse", "HEAD"], in: workdir).trimmingCharacters(in: .whitespacesAndNewlines)
            run = T3Run(id: "", title: title, folder: workdir.path, baseCommit: base)
            isNewProject = true
        }
        run.harness = harness
        run.model = model ?? HarnessCatalog.label(harness)
        run.effort = effort ?? "default"
        run.prompt = prompt
        // Where a harness can be told a new chat's id, or hands one out, the run knows its chat from the start.
        var newSessionID = HarnessChatGate.takesNewChatID.contains(harness) ? UUID().uuidString.lowercased() : nil
        if harness == "cursor" { newSessionID = await cursorNewChat(executable: executable, folder: workdir) }
        run.sessionID = newSessionID
        // The others don't say, so a new run waits its turn in that folder, and its chat is the one that then appears there.
        var turn: NewChatTurn?
        if newSessionID == nil {
            let key = HarnessChatGate.Key(harness: harness, folder: workdir.path)
            let ticket = UUID()
            await NewChatTurns.shared.wait(key, ticket: ticket, onWaiting: onWaiting)
            turn = NewChatTurn(key: key, ticket: ticket, before: Set(await HarnessChats.list(harness: harness, folder: workdir.path).map(\.id)))
            run.startedAt = Date()
        }
        var message = BotsT3.forAgent((isNewProject ? BotsT3.newFolderNote(workdir) : "") + prompt + (isNewProject ? BotsT3.newFolderReminder : "") + (plainFolder ? BotsT3.plainFolderNote : BotsT3.deliveryNote(for: run)))
        if let branch = run.branch, let named = repo, let repo = topLevel {
            // The prompt names the project's own path; without this the agent goes there and works in Addy's checkout.
            message = "You are already in a git worktree of \(repo.path), at \(workdir.path), on branch \(branch). " +
                "Do all the work and commit here. Don't cd to \(repo.path) or change it, and don't switch branches.\n\n" +
                BotsT3.subfolderNote(named, in: repo) + message
        }

        do {
            // A saved key can't go through tmux without showing up in a process's arguments, so that run takes Theo's own terminal.
            if useTmux, let tmux, HarnessCatalog.apiKeyEnvironment(for: harness).isEmpty {
                let session = "theo-\(BotsT3.slug(title).prefix(30))-\(Int(Date().timeIntervalSince1970) % 100000)"
                let unset = HarnessCatalog.scrubbedVariableNames.flatMap { ["-u", $0] }
                let command = (["env"] + unset + [executable.path] +
                               interactiveArguments(harness: harness, model: model, effort: effort, folder: workdir.path, gitFolder: gitFolder, newSessionID: newSessionID)).map(quoted).joined(separator: " ")
                try await BotsT3.shell(tmux, ["new-session", "-d", "-s", session, "-c", workdir.path, "-x", "180", "-y", "50", command])
                run.id = "tmux:\(session)"
                try await deliver(message, to: session, tmux: tmux)
                PaneWatch.reset(session)
            } else if let terminal = await startTerminal(harness: harness, executable: executable, model: model, effort: effort, folder: workdir, title: title, gitFolder: gitFolder, newSessionID: newSessionID) {
                run.id = terminal.id
                await deliver(message, to: terminal, isFirstPrompt: true)
                PaneWatch.reset(terminal.id)
                PaneWatch.delivered(terminal.id)
            } else {
                run.id = "headless:\(UUID().uuidString.lowercased())"
                startHeadless(id: run.id, harness: harness, executable: executable, model: model, effort: effort, folder: workdir, prompt: message, newSessionID: newSessionID)
            }
        } catch {
            if let turn { await NewChatTurns.shared.leave(turn.key, ticket: turn.ticket) }
            throw error
        }
        if let turn { findNewChat(of: run.id, turn: turn, since: run.startedAt) }
        return run
    }

    /// Cursor hands out a new chat's id, filed under the folder it's asked in. Nil when it won't, and the run waits its turn like the others.
    private static func cursorNewChat(executable: URL, folder: URL) async -> String? {
        let text = await Task.detached { HarnessChats.output(of: executable, ["create-chat"], in: folder.path) }.value
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: id) == nil ? nil : id
    }

    /// Watches the folder for the chat a new run makes, and then lets the next one go. No chat in time, or more than one, means it can't be told, and it says so.
    private static func findNewChat(of runID: String, turn: NewChatTurn, since: Date) {
        Task.detached {
            await NewChatTurns.shared.started(turn.key, ticket: turn.ticket)
            let deadline = Date().addingTimeInterval(HarnessChatGate.waitSeconds)
            var found = HarnessNewChat.notYet
            while found == .notYet, Date() < deadline {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let chats = await HarnessChats.list(harness: turn.key.harness, folder: turn.key.folder)
                found = HarnessNewChat.find(before: turn.before, chats: chats, since: since.addingTimeInterval(-5))
            }
            await BotsStore.shared.noteChat(of: runID, found)
            await NewChatTurns.shared.leave(turn.key, ticket: turn.ticket)
        }
    }

    /// Carries on a chat this harness already has, in its own folder and terminal. `run` already says which folder and chat.
    static func continueChat(_ chatID: String, run original: T3Run, harness: String, message words: String, modelChoice: String?, effortChoice: String?) async throws -> T3Run {
        let message = BotsT3.forAgent(words)
        guard let executable = HarnessCatalog.executable(for: harness) else {
            throw BotsT3Error.failed("\(HarnessCatalog.label(harness)) isn't installed on this Mac, so that chat can't carry on here.")
        }
        var run = original
        let isCodingTarget = harness == HarnessPrefs.codingTarget
        // Its own model carries on with it unless one was asked for: a resumed chat doesn't need another.
        let model = modelChoice ?? (isCodingTarget ? HarnessPrefs.codingModel : nil)
        let effort = effortChoice ?? (isCodingTarget ? HarnessPrefs.codingEffort : nil)
        let folder = URL(fileURLWithPath: run.folder, isDirectory: true)
        run.harness = harness
        run.model = model ?? HarnessCatalog.label(harness)
        run.effort = effort ?? "default"
        // A finished run's agent stays open in its terminal, ready for a follow-up, and that can hold this very chat. A run still going is left alone.
        await closeFinishedTerminals(harness: harness, folder: run.folder)
        if useTmux, let tmux, HarnessCatalog.apiKeyEnvironment(for: harness).isEmpty {
            let session = "theo-\(BotsT3.slug(run.title).prefix(30))-\(Int(Date().timeIntervalSince1970) % 100000)"
            let unset = HarnessCatalog.scrubbedVariableNames.flatMap { ["-u", $0] }
            let command = (["env"] + unset + [executable.path] +
                           interactiveArguments(harness: harness, model: model, effort: effort, folder: folder.path, resume: chatID)).map(quoted).joined(separator: " ")
            try await BotsT3.shell(tmux, ["new-session", "-d", "-s", session, "-c", folder.path, "-x", "180", "-y", "50", command])
            run.id = "tmux:\(session)"
            try await deliver(message, to: session, tmux: tmux)
            PaneWatch.reset(session)
        } else if let terminal = await startTerminal(harness: harness, executable: executable, model: model, effort: effort, folder: folder, title: run.title, gitFolder: nil, resume: chatID) {
            run.id = terminal.id
            var screenBefore = ""
            guard await deliver(message, to: terminal, isFirstPrompt: true, beforeSending: { screenBefore = $0 }) else {
                let screen = await terminal.screenText()
                await TerminalSessions.shared.close(terminal.id)
                throw BotsT3Error.failed(isOpenElsewhereScreen(screen)
                    ? "That chat is open somewhere else. Close it there, then try again."
                    : "\(HarnessCatalog.label(harness)) is showing a question instead of the chat, so nothing went in. Try it in \(HarnessCatalog.label(harness)) itself.")
            }
            PaneWatch.reset(terminal.id, screenBefore: screenBefore)
            PaneWatch.delivered(terminal.id)
        } else {
            run.id = "headless:\(UUID().uuidString.lowercased())"
            startHeadless(id: run.id, harness: harness, executable: executable, model: model, effort: effort, folder: folder, prompt: message, resume: chatID)
        }
        return run
    }

    /// Codex's config can name a model the signed-in plan can't use, and the run then dies at once. With no model
    /// picked in Theo, that one is swapped for the first model the plan lists.
    static func codexPlanModel() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".codex/models_cache.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return nil }
        let listed = models.filter { $0["visibility"] as? String == "list" }.compactMap { $0["slug"] as? String }
        let config = (try? String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)) ?? ""
        let configured = config.split(separator: "\n").first { $0.hasPrefix("model =") || $0.hasPrefix("model=") }
            .map { $0.split(separator: "=", maxSplits: 1)[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
        if let configured, listed.contains(configured) { return nil }
        return listed.first
    }

    // MARK: In-app terminal

    @MainActor
    private static func startTerminal(harness: String, executable: URL, model: String?, effort: String?, folder: URL, title: String, gitFolder: String?, resume: String? = nil, newSessionID: String? = nil) async -> TerminalSession? {
        let id = "term:\(UUID().uuidString.lowercased())"
        let args = interactiveArguments(harness: harness, model: model, effort: effort, folder: folder.path, gitFolder: gitFolder, resume: resume, newSessionID: newSessionID)
        // No self-updates mid-run: OpenCode's update dialog swallowed the prompt.
        var environment = TerminalSession.defaultEnvironment()
        environment["OPENCODE_DISABLE_AUTOUPDATE"] = "true"
        environment.merge(HarnessCatalog.apiKeyEnvironment(for: harness)) { _, new in new }
        return TerminalSessions.shared.start(id: id, title: "\(HarnessCatalog.label(harness)) · \(title)", command: executable.path,
                                             arguments: args, environment: environment, workingDirectory: folder.path)
    }

    @MainActor
    private static func closeFinishedTerminals(harness: String, folder: String) {
        for other in BotsStore.shared.t3Runs where other.harness == harness && other.folder == folder && (other.phase == "done" || other.phase == "failed") {
            if TerminalSessions.shared.session(for: other.id) != nil { TerminalSessions.shared.close(other.id) }
        }
    }

    /// A fresh terminal under an existing run's id.
    @MainActor
    private static func restartTerminal(id: String, harness: String, executable: URL, model: String?, effort: String?, folder: URL, title: String, gitFolder: String?, resume: String?) -> TerminalSession? {
        var environment = TerminalSession.defaultEnvironment()
        environment["OPENCODE_DISABLE_AUTOUPDATE"] = "true"
        environment.merge(HarnessCatalog.apiKeyEnvironment(for: harness)) { _, new in new }
        return TerminalSessions.shared.start(id: id, title: "\(HarnessCatalog.label(harness)) · \(title)", command: executable.path,
                                             arguments: interactiveArguments(harness: harness, model: model, effort: effort, folder: folder.path, gitFolder: gitFolder, continues: resume == nil, resume: resume),
                                             environment: environment, workingDirectory: folder.path)
    }

    /// Stops a run's agent. The terminal stays readable until it's closed.
    @MainActor
    static func stop(_ run: T3Run) {
        if run.id.hasPrefix("term:") {
            TerminalSessions.shared.session(for: run.id)?.interrupt()
            TerminalSessions.shared.session(for: run.id)?.terminate()
        } else if run.id.hasPrefix("tmux:"), let tmux {
            let process = Process()
            process.executableURL = tmux
            process.arguments = ["kill-session", "-t", String(run.id.dropFirst(5))]
            try? process.run()
        } else if run.id.hasPrefix("headless:") {
            activeLock.withLock { activeProcesses[run.id] }?.terminate()
        }
    }

    /// Waits for the TUI to settle (answering a folder-trust question on the way), then pastes the text and presses Return.
    /// False when a question on the screen meant the text couldn't go in.
    /// `beforeSending`: the screen just before the text goes in. A resumed chat shows its old turns, and their "Worked for 1m" isn't this turn ending.
    @MainActor
    @discardableResult
    private static func deliver(_ text: String, to terminal: TerminalSession, isFirstPrompt: Bool, beforeSending: ((String) -> Void)? = nil) async -> Bool {
        var previous = ""
        var stable = 0
        var answeredTrust = 0
        var waited = 0
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard terminal.isRunning else { return false }
            let screen = terminal.screenText().trimmingCharacters(in: .whitespacesAndNewlines)
            stable = (screen == previous && screen.count > 20) ? stable + 1 : 0
            previous = screen
            if stable >= 2 {
                // Still starting up: a quiet screen isn't enough. Typed now, the prompt lands in the bare terminal and its Return is lost.
                if isFirstPrompt, !terminal.acceptsPaste, !isQuestionScreen(screen), waited < 25 { waited += 1; continue }
                if isFirstPrompt, answeredTrust < 3, answerTrustScreen(screen, terminal: terminal) {
                    answeredTrust += 1
                    stable = 0
                    // Cursor's screen is slow to go, and more presses would type into the composer.
                    if screen.contains("[a] Trust") { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                    continue
                }
                // A dialog over the composer (OpenCode's "Update Complete") would swallow the prompt. Before the first
                // prompt only: later those words can be in the agent's report, and Esc means something else then.
                if isFirstPrompt, screen.range(of: #"(?i)update complete"#, options: .regularExpression) != nil {
                    terminal.sendRaw("\u{1B}")
                    stable = 0
                    continue
                }
                break
            }
        }
        // Still on a question screen after all that: don't type the prompt into it.
        let final = terminal.screenText()
        if Self.isQuestionScreen(final) { return false }
        beforeSending?(final)
        await terminal.send(text: text)
        // Some TUIs (Codex) read the Return right after a paste as part of the paste, and the prompt sits unsent.
        for _ in 0..<3 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let screen = terminal.screenText()
            // A permission question that opened meanwhile isn't Theo's to answer.
            guard terminal.isRunning, !looksBusy(screen), !isQuestionScreen(screen) else { return true }
            terminal.pressEnter()
        }
        return true
    }

    /// Busy signs of each harness's TUI: a spinner line, "esc to interrupt", "generating".
    static func looksBusy(_ pane: String) -> Bool {
        let tail = pane.split(separator: "\n", omittingEmptySubsequences: false).suffix(14).joined(separator: "\n")
        return tail.range(of: #"(?i)esc.{0,6}interrupt|esc to cancel,\s*\d|ctrl\+c to (interrupt|stop|cancel)|working \(|generating…|running tool|⠋|⠙|⠹|⠸|⠼|⠴|⠦|⠧|⠇|⠏"#,
                          options: .regularExpression) != nil
    }

    /// The folder is one Theo made (or the repo Addy named) for this run, so a "trust this folder?" screen is
    /// answered yes: the highlighted choice moves to the option saying yes/trust, then Return.
    @MainActor
    @discardableResult
    static func answerTrustScreen(_ screen: String, terminal: TerminalSession) -> Bool {
        // The API key screen only shows when the owner asked for this harness to use their key.
        guard screen.range(of: #"(?i)do you trust|trust (this|the) (folder|directory|workspace)|you created or one you trust|allow .* to work in this folder|detected a custom api key"#,
                           options: .regularExpression) != nil else { return false }
        // Cursor's screen takes a key: "[a] Trust this workspace".
        if screen.contains("[a] Trust") {
            terminal.sendRaw("a")
            return true
        }
        let lines = screen.components(separatedBy: "\n")
        let options = lines.enumerated().filter { $0.element.range(of: #"^\s*(❯|>|›|\d\.|\s)\s*\S"#, options: .regularExpression) != nil
            && $0.element.range(of: #"(?i)\b(yes|no|trust|exit|quit|cancel)\b"#, options: .regularExpression) != nil }
        let cursor = options.first { $0.element.contains("❯") || $0.element.contains("›") || $0.element.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
        let yes = options.first { $0.element.range(of: #"(?i)\byes\b|i trust|trust this"#, options: .regularExpression) != nil }
        if let cursor, let yes {
            let steps = options.firstIndex { $0.offset == yes.offset }! - options.firstIndex { $0.offset == cursor.offset }!
            let key = steps >= 0 ? "\u{1B}[B" : "\u{1B}[A"
            for _ in 0..<abs(steps) { terminal.sendRaw(key) }
        }
        terminal.pressEnter()
        return true
    }

    /// A screen waiting on a choice (trust, permission, y/n): nothing should be typed into it.
    static func isQuestionScreen(_ screen: String) -> Bool {
        let tail = screen.split(separator: "\n", omittingEmptySubsequences: false).suffix(16).joined(separator: "\n")
        if tail.range(of: #"(?i)\(y/n\)|\[y/n\]|yes, proceed|allow once|approve this|enter to confirm|trust this folder|do you trust|esc to cancel(?!,\s*\d)"#,
                      options: .regularExpression) != nil { return true }
        if isOpenElsewhereScreen(tail) { return true }
        // "Do you want to…" in an agent's report is only words. A dialog offers the choices under it.
        return tail.range(of: #"(?i)do you want to"#, options: .regularExpression) != nil
            && tail.range(of: #"(?im)^\W*(1\.\s*yes|(❯|›|>)\s*(1\.\s*)?yes)\b"#, options: .regularExpression) != nil
    }

    /// Codex won't share a chat: "This conversation is open in another app. Close it there and press R to continue here."
    static func isOpenElsewhereScreen(_ screen: String) -> Bool {
        screen.range(of: #"(?i)conversation is open in another app|close it there and press r"#, options: .regularExpression) != nil
    }

    /// A harness's own line saying a turn ended ("✻ Baked for 19s", "─ Worked for 1m 12s ─"), not prose that happens to say so.
    static func finishLines(in text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.range(of: #"(?i)^\W*\w+ed for \d+\s?(h|m|min|s|sec)\b"#, options: .regularExpression) != nil }
    }

    // MARK: tmux

    private static func capture(_ session: String, tmux: URL, lines: Int = 60) async -> String? {
        try? await BotsT3.shell(tmux, ["capture-pane", "-p", "-t", session, "-S", "-\(lines)"], limit: 15)
    }

    /// Waits for the CLI's screen to settle (answering a folder-trust question on the way), then pastes the
    /// text and presses Enter.
    private static func deliver(_ text: String, to session: String, tmux: URL) async throws {
        var previous = ""
        var stable = 0
        var answeredTrust = 0
        for _ in 0..<36 {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let pane = await capture(session, tmux: tmux) else {
                throw BotsT3Error.failed("The \(session) terminal session closed right after it started. Run the harness once in Terminal to see why.")
            }
            let screen = pane.trimmingCharacters(in: .whitespacesAndNewlines)
            stable = (screen == previous && screen.count > 20) ? stable + 1 : 0
            previous = screen
            if stable >= 2 {
                // "Do you trust this folder?" defaults to yes; this folder is the one the user asked to work in.
                if answeredTrust < 2, screen.range(of: #"(?i)do you trust|trust (this|the) (folder|directory|workspace)"#, options: .regularExpression) != nil {
                    _ = try? await BotsT3.shell(tmux, ["send-keys", "-t", session, "Enter"])
                    answeredTrust += 1
                    stable = 0
                    continue
                }
                break
            }
        }
        let buffer = "\(session)-prompt"
        try await BotsT3.shell(tmux, ["load-buffer", "-b", buffer, "-"], stdin: text)
        try await BotsT3.shell(tmux, ["paste-buffer", "-p", "-d", "-b", buffer, "-t", session])
        try? await Task.sleep(nanoseconds: 800_000_000)
        try await BotsT3.shell(tmux, ["send-keys", "-t", session, "Enter"])
    }

    static func sendFollowup(_ words: String, to run: T3Run) async throws {
        let text = BotsT3.forAgent(words)
        // An agent waiting on a question gets just the answer, typed straight in.
        let answersQuestion = run.phase == "waiting"
        let label = HarnessCatalog.label(run.harness ?? "")
        if run.id.hasPrefix("term:") {
            let followUpMessage = text + BotsT3.followupNote(for: run)
            if let terminal = await TerminalSessions.shared.session(for: run.id), await terminal.isRunning {
                let before = await terminal.screenText()
                if answersQuestion {
                    await terminal.send(text: text)
                } else if !(await deliver(followUpMessage, to: terminal, isFirstPrompt: false)) {
                    throw BotsT3Error.failed("\(label) is showing a question on its screen, so that couldn't go in. Open it from the run's card to answer, then send it again.")
                }
                PaneWatch.reset(run.id, screenBefore: before)
                PaneWatch.delivered(run.id)
                return
            }
            // The terminal has gone (the agent exited, or Theo restarted): a new one on the same worktree and
            // branch carries on, so the follow-up lands on the same pull request.
            guard let harness = run.harness, let executable = HarnessCatalog.executable(for: harness) else {
                throw BotsT3Error.failed("\(HarnessCatalog.label(run.harness ?? "")) isn't installed any more.")
            }
            let folder = URL(fileURLWithPath: run.worktree ?? run.folder, isDirectory: true)
            // The run's own model when it had one (with none picked, run.model is only the harness's name).
            let model = run.model == HarnessCatalog.label(harness) ? (harness == "codex" ? codexPlanModel() : nil) : run.model
            let effort = run.effort == "default" ? nil : run.effort
            let gitFolder = run.repo.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(".git").path }
            // That run's own session, by id. Only a run from before sessions were recorded falls back on the newest in the folder.
            var session = run.sessionID
            if session == nil, run.chatUnknown == true {
                throw BotsT3Error.failed("Vello couldn't tell which \(label) chat this run made, and its terminal has closed, so this can't carry on by itself. Start a new run in that folder and pick the chat from its Chat menu.")
            }
            if session == nil { session = await HarnessChats.session(startedFor: run) }
            guard let terminal = await restartTerminal(id: run.id, harness: harness, executable: executable, model: model, effort: effort, folder: folder, title: run.title, gitFolder: gitFolder, resume: session) else {
                throw BotsT3Error.failed("The \(HarnessCatalog.label(harness)) terminal couldn't start.")
            }
            var screenBefore = ""
            if !(await deliver(followUpMessage, to: terminal, isFirstPrompt: true, beforeSending: { screenBefore = $0 })) {
                throw BotsT3Error.failed("\(label) is showing a question on its screen, so that couldn't go in. Open it from the run's card to answer, then send it again.")
            }
            PaneWatch.reset(run.id, screenBefore: screenBefore)
            PaneWatch.delivered(run.id)
            return
        }
        guard run.id.hasPrefix("tmux:"), let tmux else {
            throw BotsT3Error.failed("That coding run has ended; start a new one.")
        }
        let session = String(run.id.dropFirst(5))
        guard (try? await BotsT3.shell(tmux, ["has-session", "-t", session])) != nil else {
            throw BotsT3Error.failed("The \(HarnessCatalog.label(run.harness ?? "")) terminal session has closed; start a new run.")
        }
        let before = await capture(session, tmux: tmux) ?? ""
        try await deliver(answersQuestion ? text : text + BotsT3.followupNote(for: run), to: session, tmux: tmux)
        PaneWatch.reset(session, screenBefore: before)
        PaneWatch.delivered(session)
    }

    /// Opens a terminal window attached to the run's tmux session: iTerm or Ghostty when installed, else Terminal.
    static func openInTerminal(_ run: T3Run) {
        if run.id.hasPrefix("term:") {
            Task { @MainActor in TerminalWindowController.pop(sessionID: run.id) }
            return
        }
        if run.id.hasPrefix("tmux:") { openInTerminal(session: String(run.id.dropFirst(5))); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: run.worktree ?? run.folder, isDirectory: true))
    }

    static func openInTerminal(session: String) {
        guard let tmux else { return }
        let attach = "\(quoted(tmux.path)) attach -t \(quoted(session))"
        let fm = FileManager.default
        let script: String
        if fm.fileExists(atPath: "/Applications/iTerm.app") {
            let escaped = attach.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            script = "tell application \"iTerm\"\nactivate\ncreate window with default profile command \"\(escaped)\"\nend tell"
        } else if fm.fileExists(atPath: "/Applications/Ghostty.app") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", "Ghostty", "--args", "-e", tmux.path, "attach", "-t", session]
            try? process.run()
            return
        } else {
            let escaped = attach.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        }
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            try? process.run()
        }
    }

    // MARK: Tracking

    /// What the pane looked like at the last check, to tell "working" (it changes) from "finished" (it doesn't).
    private final class PaneWatch: @unchecked Sendable {
        private static let lock = NSLock()
        private static var watches: [String: (hash: Int, since: Date)] = [:]
        /// A new prompt went in. `screenBefore`: what was on screen, so its old "Baked for 19s" doesn't end the new turn.
        static func reset(_ session: String, screenBefore: String = "") {
            lock.withLock {
                watches[session] = nil
                seen[session] = []
                busy.remove(session)
                oldFinishLines[session] = Set(HarnessCoding.finishLines(in: screenBefore))
                if !screenBefore.isEmpty { followedUp.insert(session) }
            }
        }
        private static var oldFinishLines: [String: Set<String>] = [:]
        private static var followedUp: Set<String> = []
        private static var trustAnswers: [String: Int] = [:]

        static func saysFinished(_ session: String, tail: String) -> Bool {
            lock.withLock {
                let old = oldFinishLines[session] ?? []
                return HarnessCoding.finishLines(in: tail).contains { !old.contains($0) }
            }
        }

        /// A late trust screen is only answered before the agent has started on its first prompt, and twice at most:
        /// later on those words could be in anything it's reading, and Return might answer a different question.
        /// A harness's one-time notice over the agent's screen (ClickyCore `CodingRunTrouble.isDismissibleNotice`) is closed with Esc,
        /// three times at most per run, so a notice that keeps coming back can't be pressed forever.
        private static var noticeDismissals: [String: Int] = [:]
        static func mayDismissNotice(_ session: String) -> Bool {
            lock.withLock {
                guard (noticeDismissals[session] ?? 0) < 3 else { return false }
                noticeDismissals[session, default: 0] += 1
                return true
            }
        }

        static func mayAnswerTrustScreen(_ session: String) -> Bool {
            lock.withLock {
                guard !busy.contains(session), !followedUp.contains(session), (trustAnswers[session] ?? 0) < 2 else { return false }
                trustAnswers[session, default: 0] += 1
                return true
            }
        }

        /// Screens seen since the prompt went in, and whether it ever looked busy: a run that shows neither
        /// never started, however quiet its screen is.
        private static var seen: [String: Set<Int>] = [:]
        private static var busy: Set<String> = []
        private static var tracked: Set<String> = []
        static func delivered(_ session: String) { lock.withLock { _ = tracked.insert(session) } }
        static func note(_ session: String, hash: Int, busy isBusy: Bool) {
            lock.withLock {
                seen[session, default: []].insert(hash)
                if isBusy { busy.insert(session) }
            }
        }
        /// Only for runs started this launch; anything older gets the benefit of the doubt.
        static func neverStarted(_ session: String) -> Bool {
            lock.withLock { tracked.contains(session) && !busy.contains(session) && (seen[session]?.count ?? 0) < 4 }
        }
        /// Seconds the pane has been unchanged.
        static func unchangedSeconds(_ session: String, hash: Int) -> TimeInterval {
            lock.withLock {
                let now = Date()
                if let entry = watches[session], entry.hash == hash { return now.timeIntervalSince(entry.since) }
                watches[session] = (hash, now)
                return 0
            }
        }

        private static var askingSince: [String: Date] = [:]
        /// Seconds a question has been on screen (0 and forgotten once it's gone).
        static func askingSeconds(_ run: String, asking: Bool) -> TimeInterval {
            lock.withLock {
                guard asking else { askingSince[run] = nil; return 0 }
                let since = askingSince[run] ?? Date()
                askingSince[run] = since
                return Date().timeIntervalSince(since)
            }
        }
    }

    /// Seconds the pane must sit still before the run counts as finished.
    static let idleSeconds: TimeInterval = 40

    static func state(of run: T3Run) async -> BotsT3.ThreadState? {
        if run.id.hasPrefix("headless:") { return headlessState(of: run) }
        if run.id.hasPrefix("term:") { return await terminalState(of: run) }
        guard run.id.hasPrefix("tmux:"), let tmux else { return nil }
        let session = String(run.id.dropFirst(5))
        guard (try? await BotsT3.shell(tmux, ["has-session", "-t", session])) != nil else {
            // The CLI exited and took its session with it.
            // Nothing says it finished, so it's not reported as done and nothing half-made gets pushed.
            return BotsT3.ThreadState(status: "interrupted", busy: false, waitingForAnswer: false,
                                      lastMessage: "The \(HarnessCatalog.label(run.harness ?? "")) session ended before saying it was done. The work so far is in its folder; write @code to carry on.",
                                      worktree: run.worktree, pullRequest: nil)
        }
        guard let pane = await capture(session, tmux: tmux) else { return nil }
        // A one-time notice ("Autocompact now defaults to 400k tokens") sat over a run until the owner stopped it: Esc closes it.
        if CodingRunTrouble.isDismissibleNotice(pane), PaneWatch.mayDismissNotice(run.id) {
            _ = try? await BotsT3.shell(tmux, ["send-keys", "-t", session, "Escape"])
        }
        return evaluate(run, pane: pane, unchanged: PaneWatch.unchangedSeconds(session, hash: pane.hashValue))
    }

    /// The screen is read on the main actor; reading the agent's transcript and asking git happen off it.
    private static func terminalState(of run: T3Run) async -> BotsT3.ThreadState? {
        let terminal: (pane: String, isRunning: Bool, exitCode: Int32?)? = await MainActor.run {
            guard let terminal = TerminalSessions.shared.session(for: run.id) else { return nil }
            let pane = terminal.screenText()
            // A trust screen that showed up after the prompt was typed: answer it and keep going.
            if terminal.isRunning, pane.range(of: #"(?i)trust this folder|do you trust|you created or one you trust"#, options: .regularExpression) != nil,
               PaneWatch.mayAnswerTrustScreen(run.id) {
                answerTrustScreen(pane, terminal: terminal)
            }
            // A one-time notice ("Autocompact now defaults to 400k tokens") sat over a run until the owner stopped it: Esc closes it.
            if terminal.isRunning, CodingRunTrouble.isDismissibleNotice(pane), PaneWatch.mayDismissNotice(run.id) {
                terminal.sendRaw("\u{1B}")
            }
            return (pane, terminal.isRunning, terminal.exitCode)
        }
        guard let terminal else {
            // Theo restarted and the terminal went with it. Nothing says the agent finished, so it isn't reported as done
            // and nothing half-made gets pushed.
            return BotsT3.ThreadState(status: "interrupted", busy: false, waitingForAnswer: false,
                                      lastMessage: "Vello restarted while the run was going. The work so far is in its folder; write @code to carry on.",
                                      worktree: run.worktree, pullRequest: nil)
        }
        guard terminal.isRunning else {
            let summary = transcriptSummary(for: run) ?? paneSummary(terminal.pane, prompt: run.prompt, followups: run.followups ?? [])
            let failed = terminal.exitCode != 0
            // A failure always carries the line that says why, when the screen has one (ClickyCore `CodingRunTrouble`).
            let why = failed ? CodingRunTrouble.read(screen: terminal.pane, exitCode: terminal.exitCode).errorLine : nil
            let words = summary.isEmpty ? "The \(HarnessCatalog.label(run.harness ?? "")) session ended without a report." : summary
            return BotsT3.ThreadState(status: failed ? "failed" : "completed", busy: false, waitingForAnswer: false,
                                      lastMessage: why.map { words.contains($0) ? words : words + "\n\nIt stopped with: " + $0 } ?? words,
                                      worktree: run.worktree, pullRequest: nil)
        }
        return evaluate(run, pane: terminal.pane, unchanged: PaneWatch.unchangedSeconds(run.id, hash: terminal.pane.hashValue))
    }

    /// Working / waiting / finished from what the screen shows, shared by the terminal and tmux paths.
    private static func evaluate(_ run: T3Run, pane: String, unchanged: TimeInterval) -> BotsT3.ThreadState {
        let tail = pane.split(separator: "\n", omittingEmptySubsequences: false).suffix(14).joined(separator: "\n")
        let working = looksBusy(pane)
        PaneWatch.note(run.id, hash: pane.hashValue, busy: working)
        let asking = isQuestionScreen(pane)
        if !asking { _ = PaneWatch.askingSeconds(run.id, asking: false) }
        // A harness's own "Baked for 19s" line says the turn is over, so there's no need to wait for a long quiet spell.
        let saysFinished = PaneWatch.saysFinished(run.id, tail: tail)
        let settled = !working && (saysFinished ? unchanged >= 6 : Date().timeIntervalSince(run.startedAt) > 60 && unchanged >= idleSeconds)
        // A question on screen for a while is waiting for Addy, even if a spinner or clock keeps it moving.
        if asking && Date().timeIntervalSince(run.startedAt) > 30 && (settled || PaneWatch.askingSeconds(run.id, asking: true) >= 15) {
            let question = tail.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(6).joined(separator: "\n")
            return BotsT3.ThreadState(status: "waiting", busy: false, waitingForAnswer: true,
                                      lastMessage: "It is asking:\n\n\(question)\n\n(Open \"Watch\" to answer in the terminal.)",
                                      worktree: run.worktree, pullRequest: nil)
        }
        // A plan's limit or a model it can't use: the agent would sit there (OpenCode retries for hours), so say so now.
        // The agent's own output can carry those words too, so a working agent only counts when it says it's retrying.
        if let blocked = tail.range(of: #"(?i)free limit reached|free usage exceeded|usage limit reached|usage beyond what's included|is not supported when using|out of credits|quota exceeded"#, options: .regularExpression),
           tail[tail.lineRange(for: blocked)].range(of: "(?i)retrying", options: .regularExpression) != nil || (!working && !saysFinished && unchanged >= 8) {
            let raw = tail[tail.lineRange(for: blocked)].trimmingCharacters(in: CharacterSet(charactersIn: "│┃■⬝ \n"))
            // OpenCode's "[retrying in 6h 10m attempt #1" says nothing useful here.
            let line = raw.replacingOccurrences(of: #"\s*\[retrying.*$"#, with: "", options: .regularExpression)
            return BotsT3.ThreadState(status: "failed", busy: false, waitingForAnswer: false,
                                      lastMessage: "\(HarnessCatalog.label(run.harness ?? "The agent")) can't run this on your plan: \(line)",
                                      worktree: run.worktree, pullRequest: nil)
        }
        if settled, transcriptSummary(for: run) == nil, PaneWatch.neverStarted(run.id), !workHappened(run, pane: pane) {
            return BotsT3.ThreadState(status: "waiting", busy: false, waitingForAnswer: true,
                                      lastMessage: "\(HarnessCatalog.label(run.harness ?? "The agent")) hasn't started on this. Open \"Watch\" to see its screen.",
                                      worktree: run.worktree, pullRequest: nil)
        }
        if settled {
            let summary = transcriptSummary(for: run) ?? paneSummary(pane, prompt: run.prompt, followups: run.followups ?? [])
            return BotsT3.ThreadState(status: "completed", busy: false, waitingForAnswer: false, lastMessage: summary,
                                      worktree: run.worktree, pullRequest: nil)
        }
        return BotsT3.ThreadState(status: "running", busy: true, waitingForAnswer: false,
                                  lastMessage: transcriptSummary(for: run), worktree: run.worktree, pullRequest: nil)
    }

    /// Signs a run did its work even if every poll missed it being busy: a finished line, or a new commit or changed file.
    private static func workHappened(_ run: T3Run, pane: String) -> Bool {
        if pane.range(of: #"(?i)worked for \d|(crunched|baked|brewed|cooked|churned|sauteed|cogitated) for \d"#, options: .regularExpression) != nil { return true }
        // A plain folder has no git to ask: a file changed since the run began says it.
        if run.baseCommit == nil, run.repo == nil {
            let folder = URL(fileURLWithPath: run.worktree ?? run.folder, isDirectory: true)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            if files.contains(where: { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > run.startedAt }) { return true }
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = BotsT3.git
        process.arguments = ["-C", run.worktree ?? run.folder, "status", "--porcelain", "--branch"]
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        let status = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if status.split(separator: "\n").count > 1 { return true }
        guard let base = run.baseCommit else { return false }
        let head = Process()
        let headPipe = Pipe()
        head.executableURL = BotsT3.git
        head.arguments = ["-C", run.worktree ?? run.folder, "rev-parse", "HEAD"]
        head.standardOutput = headPipe
        head.standardError = Pipe()
        guard (try? head.run()) != nil else { return false }
        head.waitUntilExit()
        let now = String(data: headPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return now != base
    }

    private static func paneSummary(_ pane: String, prompt: String? = nil, followups: [String] = []) -> String {
        // The agent's words, without the TUI's frames, status bars and hints, and without the prompt it was given showing back.
        let chrome = #"(?i)shift\+tab|ctrl\+|tab agents|\bmcp\b|\[dashboard\]|auto mode|worktree |openai codex|^\W*(❯|›|>)\W*$|^(❯|›)\s|^cursor agent$|^v\d{4}\.\d|^tip: |run everything$"#
        let promptStart = prompt.map { String($0.prefix(40)) }
        // What Theo typed shows back wrapped across lines (the prompt, a follow-up, the delivery note): a line that's a piece of it isn't the agent's.
        let squeeze: (String) -> String = { $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        let typed = squeeze(([prompt ?? ""] + followups + [BotsT3.deliveryNote, BotsT3.localDeliveryNote, BotsT3.plainFolderNote, BotsT3.newFolderReminder]).joined(separator: " "))
        let lines = pane.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃╹▀╭╮╰╯─ ")).trimmingCharacters(in: .whitespaces)
        }
        .filter { line in
            guard line.range(of: chrome, options: .regularExpression) == nil else { return false }
            guard !line.isEmpty else { return true }
            let squeezed = squeeze(line)
            if squeezed.count >= 16, typed.contains(squeezed) { return false }
            guard let promptStart else { return true }
            return !line.hasPrefix(promptStart)
        }
        return lines.suffix(40).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Transcripts

    private static func mangled(_ path: String) -> String { HarnessChatFiles.claudeFolderName(for: path) }

    private static func newestFiles(in folder: URL, suffix: String, after date: Date, recursive: Bool = false) -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var found: [(URL, Date)] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            if recursive, values?.isDirectory == true {
                found += newestFiles(in: url, suffix: suffix, after: date, recursive: false).compactMap { inner in
                    (try? inner.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { (inner, $0) }
                }
            } else if url.lastPathComponent.hasSuffix(suffix), let modified = values?.contentModificationDate, modified >= date.addingTimeInterval(-5) {
                found.append((url, modified))
            }
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// A transcript's lines. Only the end of a long one: the last words are what's wanted, and this runs every few seconds.
    private static func jsonLines(_ url: URL, keeping maximumBytes: UInt64 = 2_000_000) -> [[String: Any]] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let first = size > maximumBytes ? size - maximumBytes : 0
        try? handle.seek(toOffset: first)
        guard let data = try? handle.readToEnd() else { return [] }
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        if first > 0 { lines.removeFirst(min(1, lines.count)) }
        return lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    private static func textBlocks(_ content: Any?) -> String? {
        guard let blocks = content as? [[String: Any]] else { return (content as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let text = blocks.compactMap { ($0["type"] as? String) == "text" || ($0["type"] as? String) == "output_text" ? $0["text"] as? String : nil }
            .joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// The agent's last words from its own transcript: Claude's project log, Codex's rollout file, Cursor's
    /// agent transcript. Nil for the others (the caller falls back to the pane).
    static func transcriptSummary(for run: T3Run) -> String? {
        // With its chat unknown, another chat in the folder could get quoted as this run's.
        guard let harness = run.harness, run.chatUnknown != true else { return nil }
        let folder = run.worktree ?? run.folder
        let home = FileManager.default.homeDirectoryForCurrentUser
        let spellings = HarnessChats.spellings(of: folder)
        switch harness {
        case "claude":
            // Its own session when it's known: another chat in the same folder has other words.
            if let session = run.sessionID {
                for path in spellings {
                    let file = home.appendingPathComponent(".claude/projects/\(mangled(path))/\(session).jsonl")
                    guard FileManager.default.fileExists(atPath: file.path) else { continue }
                    return lastClaudeAnswer(in: jsonLines(file), since: run.startedAt)
                }
                return nil
            }
            for path in spellings {
                let dir = home.appendingPathComponent(".claude/projects/\(mangled(path))", isDirectory: true)
                for file in newestFiles(in: dir, suffix: ".jsonl", after: run.startedAt) {
                    for event in jsonLines(file).reversed() where event["type"] as? String == "assistant" {
                        if let text = textBlocks((event["message"] as? [String: Any])?["content"]) { return text }
                    }
                }
            }
        case "codex":
            let sessions = home.appendingPathComponent(".codex/sessions", isDirectory: true)
            let calendar = Calendar(identifier: .gregorian)
            var days = [run.startedAt]
            if !calendar.isDate(Date(), inSameDayAs: run.startedAt) { days.append(Date()) }
            for day in days {
                let parts = calendar.dateComponents([.year, .month, .day], from: day)
                let dir = sessions.appendingPathComponent(String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!), isDirectory: true)
                for file in newestFiles(in: dir, suffix: ".jsonl", after: run.startedAt) where file.lastPathComponent.hasPrefix("rollout-") && (run.sessionID.map { file.lastPathComponent.contains($0) } ?? true) {
                    guard let meta = jsonLines(file, keeping: 200_000_000).first?["payload"] as? [String: Any], let cwd = meta["cwd"] as? String,
                          spellings.contains(cwd) else { continue }
                    for event in jsonLines(file).reversed() {
                        // A chat carried on holds its older answers: this run's start is as far back as its words go.
                        if let at = eventDate(event), at < run.startedAt { break }
                        let payload = event["payload"] as? [String: Any]
                        if event["type"] as? String == "event_msg", payload?["type"] as? String == "task_complete",
                           let last = payload?["last_agent_message"] as? String, !last.isEmpty { return last }
                        if event["type"] as? String == "response_item", payload?["role"] as? String == "assistant",
                           let text = textBlocks(payload?["content"]) { return text }
                    }
                }
            }
        case "cursor":
            for path in spellings {
                let dir = home.appendingPathComponent(".cursor/projects/\(mangled(path).trimmingCharacters(in: CharacterSet(charactersIn: "-")))/agent-transcripts", isDirectory: true)
                for file in newestFiles(in: dir, suffix: ".jsonl", after: run.startedAt, recursive: true) where run.sessionID.map({ file.path.contains($0) }) ?? true {
                    // Its events have no times, but what's after the last thing it was told is its answer to that.
                    for event in jsonLines(file).reversed() {
                        if event["role"] as? String == "user" { break }
                        if event["role"] as? String == "assistant", let text = textBlocks((event["message"] as? [String: Any])?["content"]) { return text }
                    }
                }
            }
        default: break
        }
        return nil
    }

    /// When a transcript's event happened.
    static func eventDate(_ event: [String: Any]) -> Date? {
        guard let text = event["timestamp"] as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// Claude Code's last words since this run started. A chat carried on holds its older answers, and those aren't this run's: with its message
    /// never gone in, there's nothing to report.
    static func lastClaudeAnswer(in events: [[String: Any]], since: Date) -> String? {
        for event in events.reversed() where event["type"] as? String == "assistant" {
            if let at = eventDate(event), at < since { return nil }
            if let text = textBlocks((event["message"] as? [String: Any])?["content"]) { return text }
        }
        return nil
    }

    // MARK: Headless fallback

    private static let activeLock = NSLock()
    private nonisolated(unsafe) static var active: Set<String> = []
    /// Headless runs' processes, so Stop can reach them.
    private nonisolated(unsafe) static var activeProcesses: [String: Process] = [:]

    private static var runsFolder: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Theo/runs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func resultFile(_ id: String) -> URL {
        runsFolder.appendingPathComponent(id.replacingOccurrences(of: "headless:", with: "") + ".json")
    }

    private static func startHeadless(id: String, harness: String, executable: URL, model: String?, effort: String?, folder: URL, prompt: String, resume: String? = nil, newSessionID: String? = nil) {
        activeLock.withLock { _ = active.insert(id) }
        let out = runsFolder.appendingPathComponent(id.replacingOccurrences(of: "headless:", with: "") + ".out")
        let reply = out.appendingPathExtension("reply")
        // It blocks for the whole run, so it stays off the small pool Swift's tasks run on.
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = executable
            process.arguments = headlessArguments(harness: harness, model: model, effort: effort, folder: folder.path, prompt: prompt, outFile: reply.path, resume: resume, newSessionID: newSessionID)
            process.currentDirectoryURL = folder
            var environment = HarnessCatalog.childEnvironment()
            environment["PWD"] = folder.path
            environment.merge(HarnessCatalog.apiKeyEnvironment(for: harness)) { _, new in new }
            process.environment = environment
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let handle = try? FileHandle(forWritingTo: out)
            process.standardOutput = handle ?? FileHandle.nullDevice
            process.standardError = handle ?? FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var status = "failed"
            var text = ""
            if (try? process.run()) != nil {
                activeLock.withLock { activeProcesses[id] = process }
                let watchdog = Task.detached {
                    try? await Task.sleep(nanoseconds: 45 * 60 * 1_000_000_000)
                    if process.isRunning { process.terminate() }
                }
                process.waitUntilExit()
                activeLock.withLock { activeProcesses[id] = nil }
                watchdog.cancel()
                try? handle?.close()
                let stdout = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
                if process.terminationStatus == 0, let answer = headlessReply(harness: harness, stdout: stdout, outFile: reply.path) {
                    status = "completed"
                    text = answer
                } else {
                    text = "\(HarnessCatalog.label(harness)) stopped (exit \(process.terminationStatus)): \(stdout.suffix(300))"
                }
            } else {
                text = "\(HarnessCatalog.label(harness)) couldn't be started."
            }
            let payload: [String: String] = ["status": status, "text": text]
            if let data = try? JSONSerialization.data(withJSONObject: payload) { try? data.write(to: resultFile(id), options: .atomic) }
            try? FileManager.default.removeItem(at: out)
            try? FileManager.default.removeItem(at: reply)
            activeLock.withLock { _ = active.remove(id) }
        }
    }

    private static func headlessState(of run: T3Run) -> BotsT3.ThreadState? {
        if let data = try? Data(contentsOf: resultFile(run.id)),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            return BotsT3.ThreadState(status: object["status"] ?? "completed", busy: false, waitingForAnswer: false,
                                      lastMessage: object["text"], worktree: run.worktree, pullRequest: nil)
        }
        if activeLock.withLock({ active.contains(run.id) }) {
            return BotsT3.ThreadState(status: "running", busy: true, waitingForAnswer: false, lastMessage: nil,
                                      worktree: run.worktree, pullRequest: nil)
        }
        // Theo restarted mid-run: the process went with it.
        return BotsT3.ThreadState(status: "interrupted", busy: false, waitingForAnswer: false,
                                  lastMessage: "Vello restarted while the run was going; the work so far is in the project folder.",
                                  worktree: run.worktree, pullRequest: nil)
    }
}

/// Whose turn it is to start a new run, for a harness that can't say which chat it made.
actor NewChatTurns {
    static let shared = NewChatTurns()
    private var gate = HarnessChatGate()

    func wait(_ key: HarnessChatGate.Key, ticket: UUID, onWaiting: (@MainActor @Sendable () -> Void)?) async {
        var told = false
        while gate.ask(key, ticket: ticket) == .wait {
            if !told {
                told = true
                if let onWaiting { await onWaiting() }
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    func started(_ key: HarnessChatGate.Key, ticket: UUID) { gate.started(key, ticket: ticket) }
    func leave(_ key: HarnessChatGate.Key, ticket: UUID) { gate.leave(key, ticket: ticket) }
}
