//
//  ClickyTeamStore.swift
//  leanring-buddy
//
//  Clicky as a manager. Clicky isn't one of the bots (it has its own chat, voice and screen), but it can lead a category,
//  so `BotsStore.bot("clicky")` answers with a stand-in that the team pages, the org chart and the roll-up to the CEO can
//  use. Under it are three bots on Haiku, which it spawns and owns: Memory, Researcher and Runner. Clicky answers straight
//  away and hands them jobs in the background. A job lights its bot up, shows in the bot's own chat, and comes back to
//  Clicky's chat as a card. With a bot removed or off, a hidden helper does the job and the card still comes back.
//
//  Above Clicky is the CEO. An order from the CEO runs as a Clicky turn: it isn't treated as the owner's own words, nobody
//  hears it, and what Clicky says lands in the CEO's chat.
//

import AppKit
import ClickyCore
import Foundation

/// Words the owner said that Theo passed on, when any. A coding run only starts by itself from the owner's own words.
struct ClickyTheoOrder {
    let ownerWords: String?
}

/// One job on a card: Clicky to its team, or the CEO to Clicky.
struct ClickyDelegation: Codable, Identifiable, Equatable {
    enum Phase: String, Codable { case queued, working, done, failed }

    var id = UUID().uuidString
    /// A ClickyDuty's raw value, or "order" for the CEO's order to Clicky.
    var duty: String
    /// Who does it: a bot id, "clicky", or nil for a hidden helper.
    var workerID: String?
    var workerName: String
    var task: String
    /// The chat the card sits in; nil for Memory's own summaries, which have no card.
    var room: String?
    var phase: Phase = .queued
    var startedAt = Date()
    var finishedAt: Date?
    var result: String?
    /// The CEO asked for it, through Clicky: the result goes to the CEO's chat too.
    var reportsToCEO: Bool?
    /// Done once its coding run is.
    var waitsForRun: Bool?
    /// Where its notes were saved, for a research job.
    var savedPath: String?

    var isLive: Bool { phase == .queued || phase == .working }
    var isOrder: Bool { duty == "order" }
}

extension BotsStore {
    nonisolated static let clickyID = "clicky"

    /// Clicky as a member of a team: its name, its brain, its place in the chart.
    var clickyBot: NativeBot {
        // Clicky's engine is its own brain, whatever it is (Claude, an agent, an API key), so its face and status follow it.
        let engine = BotEngineChoice(brainSetting: ClickyModels.main)
        var clicky = NativeBot(id: Self.clickyID, name: "Pointer Assistant",
                         description: "Your screen companion. Sees your screens, points, acts on screen and runs its own team.",
                         instructions: "You are Pointer Assistant, \(BotPrompts.ownerName)'s screen companion. You manage a small team and report to the CEO.",
                         hue: 20, accentHue: 40, primary: false, provider: engine.provider,
                         model: engine.model, effort: nil, apps: [], category: "personal")
        clicky.look = Self.savedClickyLook
        return clicky
    }

    /// The bots Clicky spawned, in the order of their duties.
    var clickyTeam: [NativeBot] {
        ClickyDuty.allCases.compactMap { duty in bots.first { $0.owner == Self.clickyID && $0.duty == duty.rawValue } }
    }

    /// The bot doing this duty now. Nil when it's been removed or switched off: a hidden helper does it.
    func teamBot(_ duty: ClickyDuty) -> NativeBot? {
        bots.first { $0.owner == Self.clickyID && $0.duty == duty.rawValue && $0.isOn }
    }

    var isClickyBusy: Bool {
        replying[Self.clickyID] != nil || delegations.contains { $0.isOrder && $0.isLive }
    }

    var memoryStore: ClickyMemoryStore { ClickyMemoryStore(directory: folder.appendingPathComponent("clicky-memory", isDirectory: true)) }

    /// The model hidden helpers and Researcher's page readers use: Researcher's own brain when it runs here (Claude,
    /// an agent or an API key), else the helper model. The name is older than the other brains.
    var researcherClaudeModel: String {
        if let researcher = teamBot(.researcher),
           let setting = BotEngineChoice(provider: researcher.provider, model: researcher.model).brainSetting,
           BrainAvailability.inventory.isUsable(setting) {
            return setting
        }
        return ClickyModels.helper
    }

    var clickyTeamPromptSection: String {
        var names: [ClickyDuty: String] = [:]
        for duty in ClickyDuty.allCases { names[duty] = teamBot(duty)?.name }
        return ClickyTeamPrompts.teamSection(names: names, ceoName: primary?.name ?? "Vello")
    }

    // MARK: Setting up

    /// Once: the team joins this setup, new or old. Bots the owner later removes stay removed.
    func provisionClickyTeam() {
        let file = folder.appendingPathComponent("offered.json")
        var offered = Set((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
        renameTeamCategoryOnce(offered: &offered, file: file)
        recolourTeamCategoryOnce(offered: &offered, file: file)
        guard !offered.contains(ClickyDuty.provisionKey) else { return }
        var newBots = bots
        var newLayout = layout
        BotImport.addClickyTeam(to: &newBots, layout: &newLayout)
        setTeamSetup(bots: newBots, layout: newLayout)
        offered.insert(ClickyDuty.provisionKey)
        try? JSONEncoder().encode(Array(offered).sorted()).write(to: file, options: .atomic)
    }

    /// Once: the team's category, still called "Clicky" from before the rename, becomes "Pointer Assistant".
    /// Only the team's own category (the one Pointer Assistant manages), and only while it still has the old name.
    private func renameTeamCategoryOnce(offered: inout Set<String>, file: URL) {
        let renameKey = "pointer-assistant-category-name"
        guard !offered.contains(renameKey) else { return }
        var renamedLayout = layout
        for index in renamedLayout.sections.indices
        where renamedLayout.sections[index].name == ClickyDuty.categoryNameBeforeRename && renamedLayout.sections[index].leaderID == Self.clickyID {
            renamedLayout.sections[index].name = ClickyDuty.categoryName
        }
        if renamedLayout != layout { setTeamSetup(bots: bots, layout: renamedLayout) }
        offered.insert(renameKey)
        try? JSONEncoder().encode(Array(offered).sorted()).write(to: file, options: .atomic)
    }

    /// Once: the team's category tile, still the orange it was given before the Vellionix brand, becomes graphite.
    /// Only the team's own category, and only while it still has that orange.
    private func recolourTeamCategoryOnce(offered: inout Set<String>, file: URL) {
        let recolourKey = "vellionix-pointer-assistant-tile"
        guard !offered.contains(recolourKey) else { return }
        var recolouredLayout = layout
        for index in recolouredLayout.sections.indices
        where recolouredLayout.sections[index].leaderID == Self.clickyID
            && recolouredLayout.sections[index].swatch == ClickyDuty.categorySwatchBeforeVellionix {
            recolouredLayout.sections[index].swatch = ClickyDuty.categorySwatch
        }
        if recolouredLayout != layout { setTeamSetup(bots: bots, layout: recolouredLayout) }
        offered.insert(recolourKey)
        try? JSONEncoder().encode(Array(offered).sorted()).write(to: file, options: .atomic)
    }

    // MARK: Jobs

    private var delegationsFile: URL { folder.appendingPathComponent("delegations.json") }

    func loadDelegations() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: delegationsFile), var saved = try? decoder.decode([ClickyDelegation].self, from: data) else { return }
        // Theo quit while these ran: their processes went with it.
        for index in saved.indices where saved[index].isLive && saved[index].waitsForRun != true {
            saved[index].phase = .failed
            saved[index].result = "Vello closed before this finished."
            saved[index].finishedAt = Date()
        }
        delegations = saved
    }

    private func writeDelegations() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(delegations) { try? data.write(to: delegationsFile, options: .atomic) }
    }

    func delegation(_ id: String) -> ClickyDelegation? { delegations.last { $0.id == id } }

    static func delegationID(of message: BotChatMessage) -> String? {
        guard let card = message.card, card.hasPrefix("delegation:") else { return nil }
        return String(card.dropFirst("delegation:".count))
    }

    private func add(_ job: ClickyDelegation) {
        delegations.append(job)
        if delegations.count > 200 { delegations.removeFirst(delegations.count - 200) }
        writeDelegations()
        if let room = job.room {
            post(BotChatMessage(author: job.workerID ?? Self.clickyID, text: "", card: "delegation:\(job.id)"), to: room)
        }
    }

    private func setPhase(_ phase: ClickyDelegation.Phase, _ id: String) {
        guard let index = delegations.firstIndex(where: { $0.id == id }) else { return }
        delegations[index].phase = phase
        delegations[index].startedAt = Date()
        writeDelegations()
    }

    /// The job's result: its finished card lands in its chat, and in the CEO's when the CEO asked.
    private func finish(_ id: String, result: String, succeeded: Bool) {
        guard let index = delegations.firstIndex(where: { $0.id == id }), delegations[index].isLive else { return }
        delegations[index].phase = succeeded ? .done : .failed
        delegations[index].finishedAt = Date()
        delegations[index].result = result
        let job = delegations[index]
        writeDelegations()
        if succeeded { keepInMemory(job) }
        if let room = job.room {
            post(BotChatMessage(author: job.workerID ?? Self.clickyID, text: result, card: "delegation:\(id)"), to: room)
        }
        if job.reportsToCEO == true, let ceo = primary {
            let report = "\(job.workerName) finished \"\(job.task.prefix(80))\":\n\n\(result)"
            post(BotChatMessage(author: Self.clickyID, text: report), to: ceo.id)
            onCEOReport?(report)
        }
    }

    /// A background job for one of Clicky's team. Returns at once.
    func delegate(_ duty: ClickyDuty, task: String, ownerWords: String?, reportsToCEO: Bool) {
        if duty == .researcher, ResearchTrigger.isHandover(task) {
            _ = handResearchToCEO()
            return
        }
        // One at a time: this one waits for the research going on rather than ending it.
        if duty == .researcher, CompanionManager.current?.researchController.isRunning == true {
            queuedResearch.append { [weak self] in self?.delegate(duty, task: task, ownerWords: ownerWords, reportsToCEO: reportsToCEO) }
            return
        }
        if duty == .researcher {
            let urls = ResearchTrigger.namedURLs(in: task)
            let request = ResearchTrigger.parse(task) ?? (urls.isEmpty
                ? ResearchRequest(source: .topic(String(task.prefix(120))), question: task)
                : ResearchRequest(source: .links(count: urls.count), question: task, namedURLs: urls))
            guard let research = CompanionManager.current?.researchController else { return }
            research.start(request, speaks: false, reportsToCEO: reportsToCEO)
            return
        }
        runJob(duty, task: task, ownerWords: ownerWords, reportsToCEO: reportsToCEO, hasCard: true)
    }

    private func runJob(_ duty: ClickyDuty, task: String, ownerWords: String?, reportsToCEO: Bool, hasCard: Bool) {
        let worker = teamBot(duty)
        let job = ClickyDelegation(duty: duty.rawValue, workerID: worker?.id, workerName: worker?.name ?? "A hidden helper", task: task,
                                   room: hasCard ? Self.clickyID : nil, reportsToCEO: reportsToCEO ? true : nil)
        add(job)
        let plan = jobPrompt(duty, task: task)
        if let worker {
            // Its chat shows the job, in Clicky's words.
            post(BotChatMessage(author: Self.clickyID, text: task), to: worker.id)
        }
        Task { [weak self] in
            if let worker {
                while self?.replying[worker.id] != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
            guard let self else { return }
            self.setPhase(.working, job.id)
            if let worker {
                let session = self.conversation(worker.id).sessions[worker.id]
                let prompt = session == nil ? BotPrompts.firstMessage(bot: worker, team: self.bots, text: plan.prompt) : plan.prompt
                self.reply(bot: worker, in: worker.id, prompt: prompt, session: session, handsOnWhenStopped: true, fromOwner: false, mayUseScreen: ownerWords != nil) { [weak self] answer in
                    self?.jobAnswered(job.id, duty: duty, answer: answer, ownerWords: ownerWords, memoryKind: plan.memoryKind, room: worker.id)
                }
            } else {
                do {
                    let turn = try await ClaudeCodeBridge(model: ClickyModels.helper).runTurn(
                        systemPromptFileName: "clicky-\(duty.rawValue)-helper-prompt.md", systemPrompt: duty.instructions(owner: BotPrompts.ownerName), contentBlocks: [.text(plan.prompt)])
                    self.jobAnswered(job.id, duty: duty, answer: turn.text.trimmingCharacters(in: .whitespacesAndNewlines), ownerWords: ownerWords,
                                     memoryKind: plan.memoryKind, room: Self.clickyID)
                } catch {
                    self.finish(job.id, result: error.localizedDescription, succeeded: false)
                }
            }
        }
    }

    /// What the bot gets. Memory's log is searched here, so its answer is quick and it never needs a tool.
    private func jobPrompt(_ duty: ClickyDuty, task: String) -> (prompt: String, memoryKind: ClickyMemoryTask?) {
        switch duty {
        case .memory:
            let kind = ClickyMemoryTask.classify(task)
            switch kind {
            case .remember(let text):
                memoryStore.append(text, kind: .remembered)
                return (ClickyTeamPrompts.rememberPrompt(text, owner: BotPrompts.ownerName), kind)
            case .find(let query):
                return (ClickyTeamPrompts.findPrompt(query: query, hits: memoryStore.search(query)), kind)
            case .summarise:
                return (ClickyTeamPrompts.summarisePrompt(entries: memoryStore.unsummarised(), owner: BotPrompts.ownerName), kind)
            }
        case .runner:
            let targets = bots.filter { $0.owner == nil && $0.isOn }.map { (name: $0.name, description: $0.description) }
            return (ClickyTeamPrompts.runnerPrompt(task: task, bots: targets), nil)
        case .researcher:
            return (ClickyTeamPrompts.task(task), nil)
        }
    }

    private func jobAnswered(_ id: String, duty: ClickyDuty, answer: String?, ownerWords: String?, memoryKind: ClickyMemoryTask?, room: String) {
        guard let answer, !answer.isEmpty else {
            finish(id, result: "It stopped before answering.", succeeded: false)
            return
        }
        switch duty {
        case .memory:
            if memoryKind == .summarise {
                memoryStore.append(answer.hasPrefix("Nothing to keep") ? ClickyMemoryStore.nothingToKeep : answer, kind: .summary)
            }
            finish(id, result: answer, succeeded: true)
        case .runner:
            carryOut(id, plan: ClickyRunnerPlan.parse(answer), answer: answer, ownerWords: ownerWords, room: room)
        case .researcher:
            finish(id, result: answer, succeeded: true)
        }
    }

    // MARK: Runner

    private func carryOut(_ id: String, plan: ClickyRunnerPlan, answer: String, ownerWords: String?, room: String) {
        switch plan {
        case .handOff(let name, let message):
            guard let target = bots.first(where: { $0.owner == nil && $0.isOn && $0.name.lowercased() == name.lowercased() }) else {
                finish(id, result: "There's no bot called \(name) that's on.", succeeded: false)
                return
            }
            handOff(id, to: target, message: message)
        case .coding:
            startRun(id, answer: answer, ownerWords: ownerWords, room: room)
        case .nothing:
            finish(id, result: answer, succeeded: true)
        }
    }

    /// Runner passes a task to a bot: in the private thread of those two, so the bot's own chat with the owner stays as it was.
    private func handOff(_ id: String, to target: NativeBot, message: String) {
        let runnerID = delegation(id)?.workerID ?? Self.clickyID
        let runner = delegation(id)?.workerName ?? "Runner"
        let thread = BotDMThread.id(runnerID, target.id)
        post(BotChatMessage(author: runnerID, text: message), to: thread)
        Task { [weak self] in
            while self?.replying[target.id] != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard let self else { return }
            let session = self.conversation(thread).sessions[target.id]
            let words = ClickyTeamPrompts.handOffPrompt(message: message, from: runner)
            let prompt = session == nil ? BotPrompts.firstMessage(bot: target, team: self.bots, text: words) : words
            self.reply(bot: target, in: thread, prompt: prompt, session: session, handsOnWhenStopped: true, fromOwner: false) { [weak self] answer in
                guard let answer, !answer.isEmpty else {
                    self?.finish(id, result: "\(target.name) stopped before answering.", succeeded: false)
                    return
                }
                self?.finish(id, result: "**\(target.name):** \(answer)", succeeded: true)
            }
        }
    }

    /// Agents run with full access, so a run starts by itself only from the owner's own words, in a folder they named.
    /// Anything else waits on the Start button in the chat, where the prompt shows.
    private func startRun(_ id: String, answer: String, ownerWords: String?, room: String) {
        guard let prompt = BotsT3.promptBlock(in: answer) else {
            finish(id, result: answer, succeeded: true)
            return
        }
        let title = BotsT3.projectTitle(in: answer, prompt: prompt)
        let namedByOwner = ownerWords.flatMap { BotsT3.targetRepo(answer: "", pitch: $0) }
        let repo = BotsT3.targetRepo(answer: answer, pitch: ownerWords ?? "")
        let ownersOwn = ownerWords.map(Self.ownerAskedToBuild) ?? false
        let sameFolder = repo?.standardizedFileURL == namedByOwner?.standardizedFileURL
        guard ownersOwn, sameFolder, repo != nil || !Self.isAboutExistingCode(ownerWords ?? "") else {
            finish(id, result: "**\(title)** is ready to run. It needs your go-ahead: press Start in \(delegation(id)?.workerName ?? "Runner")'s chat.\n\n" + answer, succeeded: true)
            return
        }
        if let index = delegations.firstIndex(where: { $0.id == id }) { delegations[index].waitsForRun = true }
        writeDelegations()
        submitToT3(prompt: prompt, title: title, repo: repo, room: room) { [weak self] started, problem in
            if !started { self?.finish(id, result: problem ?? "The run didn't start.", succeeded: false) }
        }
    }

    /// A coding run that came from one of the team's chats has ended: its job's card closes with the report.
    func teamRunFinished(_ run: T3Run, report: String) {
        let room = run.room ?? Self.teamID
        guard let job = delegations.last(where: { $0.waitsForRun == true && $0.isLive && ($0.workerID ?? Self.clickyID) == room }) else { return }
        finish(job.id, result: report, succeeded: run.phase != "failed")
    }

    // MARK: Memory

    /// The team's finished work goes in the log, so Memory can find it and Clicky and Theo know it came back.
    private func keepInMemory(_ job: ClickyDelegation) {
        guard !job.isOrder, job.duty != ClickyDuty.memory.rawValue, let result = job.result, !result.isEmpty else { return }
        memoryStore.append(ClickyMemoryStore.teamWorkText(worker: job.workerName, task: job.task, result: result, savedPath: job.savedPath),
                           kind: .teamWork, at: job.finishedAt ?? Date())
    }

    /// Once: work finished before the log kept it goes in now.
    func backfillTeamWork() {
        let file = folder.appendingPathComponent("offered.json")
        var offered = Set((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
        guard !offered.contains(Self.teamWorkBackfillKey) else { return }
        for job in delegations where job.phase == .done { keepInMemory(job) }
        offered.insert(Self.teamWorkBackfillKey)
        try? JSONEncoder().encode(Array(offered).sorted()).write(to: file, options: .atomic)
    }

    nonisolated private static let teamWorkBackfillKey = "clicky-team-work-v1"

    /// What the owner just said to Clicky goes in the log. Every so often Memory summarises what's new, with no card.
    func noteOwnerSaid(_ text: String) {
        let memory = memoryStore
        Task.detached { [weak self] in
            guard memory.append(text, kind: .said) != nil else { return }
            let waiting = memory.unsummarised().count
            guard waiting >= ClickyMemoryStore.summaryEvery else { return }
            await self?.summariseIfIdle()
        }
    }

    private func summariseIfIdle() {
        guard !delegations.contains(where: { $0.duty == ClickyDuty.memory.rawValue && $0.room == nil && $0.isLive }) else { return }
        runJob(.memory, task: "Summarise what's new.", ownerWords: nil, reportsToCEO: false, hasCard: false)
    }

    // MARK: Researcher (ResearchController does the reading)

    /// A research run began. Returns its job id, which lights Researcher up and puts the job in its chat.
    func researchStarted(question: String, reportsToCEO: Bool) -> String? {
        let worker = teamBot(.researcher)
        let job = ClickyDelegation(duty: ClickyDuty.researcher.rawValue, workerID: worker?.id, workerName: worker?.name ?? "A hidden helper", task: question,
                                   room: Self.clickyID, phase: .working, reportsToCEO: reportsToCEO ? true : nil)
        add(job)
        if let worker {
            post(BotChatMessage(author: Self.clickyID, text: question), to: worker.id)
            setReplying("", worker.id)
        }
        return job.id
    }

    func researchProgress(_ id: String?, line: String) {
        guard let id, let worker = delegation(id)?.workerID else { return }
        post(BotChatMessage(author: worker, text: line), to: worker)
    }

    func researchEnded(_ id: String?, text: String, succeeded: Bool, savedPath: String? = nil) {
        guard let id, let job = delegation(id), job.isLive else { return }
        if let index = delegations.firstIndex(where: { $0.id == id }) { delegations[index].savedPath = savedPath }
        if let worker = job.workerID {
            setReplying(nil, worker)
            post(BotChatMessage(author: worker, text: text), to: worker)
        }
        finish(id, result: text, succeeded: succeeded)
        if !queuedResearch.isEmpty {
            let next = queuedResearch.removeFirst()
            Task { @MainActor in next() }
        }
    }

    // MARK: Helpers from the brain's [WORKER] lines

    /// A plain helper runs as Researcher: it lights up, and its chat and a card show the job. Nil with no Researcher.
    func helperStarted(title: String, task: String) -> String? {
        guard let worker = teamBot(.researcher) else { return nil }
        let job = ClickyDelegation(duty: ClickyDuty.researcher.rawValue, workerID: worker.id, workerName: worker.name, task: title,
                                   room: Self.clickyID, phase: .working)
        add(job)
        post(BotChatMessage(author: Self.clickyID, text: task), to: worker.id)
        teamHelpersRunning += 1
        if replying[worker.id] == nil { setReplying("", worker.id) }
        return job.id
    }

    func helperFinished(_ id: String?, text: String, succeeded: Bool) {
        guard let id, let job = delegation(id) else { return }
        if let worker = job.workerID {
            teamHelpersRunning = max(0, teamHelpersRunning - 1)
            if teamHelpersRunning == 0 { setReplying(nil, worker) }
            post(BotChatMessage(author: worker, text: text), to: worker)
        }
        finish(id, result: text, succeeded: succeeded)
    }

    // MARK: The CEO over Clicky

    /// The CEO tells Clicky to do something, from its chat or a call. It runs as a Clicky turn: Clicky looks at the screen
    /// and points, acts or hands it to its team. What it says lands in the CEO's chat, and comes to `onReport`.
    /// `ownerWords`: the owner's own words behind the order, when they said it.
    /// `room` and `note`: a bot's screen job, whose card goes in that bot's chat.
    func orderClicky(_ order: String, ownerWords: String?, room: String? = nil, note: String? = nil, cameFromOtherMac: Bool = false, onReport: ((String) -> Void)? = nil) {
        guard let ceo = primary else { return }
        // Clicky turned off (Settings › Products): the order goes nowhere, and the chat says why.
        guard TheoProducts.isOn(.clicky) else {
            post(BotChatMessage(author: Self.noteAuthor, text: CompanionManager.clickyOffLine), to: room ?? ceo.id)
            onReport?(CompanionManager.clickyOffLine)
            return
        }
        if !cameFromOtherMac, let word = ClickyMachineWords.choice(in: order, macNames: TheoLink.shared.macNames), TheoLink.shared.setClickyMac(word: word) {
            let line = "Pointer Assistant's working on \(TheoLink.shortName(TheoLink.shared.clickyMacNow)) now."
            post(BotChatMessage(author: Self.clickyID, text: line), to: ceo.id)
            onReport?(line)
            return
        }
        // Clicky works on the Mac the switch says, wherever it's asked.
        if !cameFromOtherMac, !TheoLink.shared.clickyRunsHere {
            TheoLink.shared.sendOrderToOtherMac(order, ownerWords: ownerWords, onReport: onReport)
            return
        }
        // "...and send it to Theo": the card lands in that bot's chat, and the bot answers it.
        let handedTo = room == nil ? ClickyHandoff.target(in: order, among: bots.filter(\.isOn).map(\.name)).flatMap { name in bots.first { $0.name == name } } : nil
        let job = ClickyDelegation(duty: "order", workerID: Self.clickyID, workerName: "Pointer Assistant", task: order, room: room ?? handedTo?.id ?? ceo.id)
        add(job)
        guard let manager = CompanionManager.current else {
            finish(job.id, result: "Pointer Assistant isn't running.", succeeded: false)
            onReport?("Pointer Assistant isn't running.")
            return
        }
        let actions = manager.actionTaskController
        // A step waiting for the owner's yes, and this order is that yes (or no), said on the call: it answers the step
        // rather than starting a new turn, which used to leave the step waiting until it gave up.
        if actions.isAwaitingConfirmation, let waitingTaskID = actions.activeTaskID,
           actions.answerConfirmation(withWords: order) || (ownerWords.map { actions.answerConfirmation(withWords: Self.latestLine(of: $0)) } ?? false) {
            setPhase(.working, job.id)
            Task { [weak self] in
                let ending = await actions.waitForEnding(ofTask: waitingTaskID, upToSeconds: Self.longestOrderTaskSeconds)
                let report = ending?.report ?? Self.stillGoingLine
                self?.finish(job.id, result: report, succeeded: ending?.finished ?? false)
                onReport?(report)
            }
            return
        }
        // The same order twice in a row (a call that said it again while the first was still going) is done once.
        let normalizedOrder = Self.normalizedOrderWords(order)
        if Self.clickyOrderLine.contains(where: { !$0.isDone && $0.normalizedOrder == normalizedOrder }) {
            let line = "Already on it."
            finish(job.id, result: line, succeeded: true)
            onReport?(line)
            return
        }
        // Orders take turns: each one waits for the one before it to have finished its steps and reported. Two orders
        // used to wait on the same "is Pointer Assistant free" check, both started the moment it was, and the second
        // cancelled the first or was mixed into its steps ("open Safari", then "search this in Safari").
        let newestOwnerLine = ownerWords.map(Self.latestLine(of:)) ?? ""
        let thisOrdersTicket = ClickyOrderTicket(normalizedOrder: normalizedOrder, newestOwnerLine: newestOwnerLine)
        let ordersAhead = Self.clickyOrderLine.filter { !$0.isDone }
        // The owner said something new since those orders were given: theirs is the newest instruction, so the older
        // orders are dropped instead of being finished first (it used to carry on with the old steps for minutes).
        // Orders from the same words ("open Safari", then "search this") still take turns.
        let replacedOrders = ordersAhead.filter { ClickyOrderReplacement.replaces(newOwnerLine: newestOwnerLine, earlierOwnerLine: $0.newestOwnerLine) }
        if !replacedOrders.isEmpty {
            replacedOrders.forEach { $0.isReplaced = true }
            print("🧭 Pointer Assistant: \(replacedOrders.count) older order(s) dropped for a newer instruction")
            if replacedOrders.contains(where: \.hasStarted) {
                // A turn still answering an older order is stopped, then the steps it started on screen.
                if manager.currentAnswerSession?.theoOrder != nil, manager.voiceState != .idle { manager.stopBuddySpeechAndCancelResponse() }
                if actions.isActive {
                    actions.cancel(reason: ActionTaskController.replacedByNewerRequestReason, stopsSpeech: false, speaksLine: false)
                }
            }
        }
        Self.clickyOrderLine = ordersAhead.filter { !$0.isReplaced } + [thisOrdersTicket]
        Task { [weak self] in
            let giveUpDate = Date().addingTimeInterval(Self.longestOrderWaitSeconds)
            while Date() < giveUpDate, ordersAhead.contains(where: { !$0.isDone && !$0.isReplaced }) {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            // A newer instruction came while this one was waiting its turn: it never starts.
            let dropIfReplaced: () -> Bool = { [weak self] in
                guard thisOrdersTicket.isReplaced else { return false }
                thisOrdersTicket.isDone = true
                let line = "Dropped: a newer instruction replaced it."
                print("🧭 Pointer Assistant order dropped before it started: \(order.prefix(80))")
                self?.finish(job.id, result: line, succeeded: true)
                onReport?(line)
                return true
            }
            if dropIfReplaced() { return }
            // A turn the owner has going isn't cut off, and neither are the steps of an earlier task still running on
            // screen. A turn that looks stuck (no answer for a while) isn't waited on for the full three minutes.
            let ownerTurnGiveUpDate = Date().addingTimeInterval(Self.longestWaitForOwnersTurnSeconds)
            while Date() < giveUpDate,
                  (manager.voiceState != .idle && Date() < ownerTurnGiveUpDate) || (actions.isActive && !actions.isAwaitingConfirmation) {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if dropIfReplaced() { return }
            // The owner moved on from a step that was waiting for their yes.
            if actions.isAwaitingConfirmation { actions.cancel(reason: "a new order came in", stopsSpeech: false, speaksLine: false) }
            // An earlier task still going on screen after the whole wait: this newer order replaces it now. Left running,
            // its next look at the screen started a turn that cancelled this order's own turn (4 Dec: the retry of a
            // Swiggy order failed at once with "CancellationError"), and this order's steps were mixed into its own.
            if actions.isActive {
                print("🧭 Pointer Assistant: an older task was still on screen; the newer order replaces it")
                actions.cancel(reason: ActionTaskController.replacedByNewerRequestReason, stopsSpeech: false, speaksLine: false)
            }
            guard let self else { thisOrdersTicket.isDone = true; return }
            thisOrdersTicket.hasStarted = true
            self.setPhase(.working, job.id)
            print("🧭 Pointer Assistant order starts (\(ordersAhead.count) were ahead): \(order.prefix(80))")
            let orderTurnStartedAt = Date()
            // The order's turn, and once more if another turn that wasn't the owner's own cut it off (an older task's
            // look, a request from the other Mac): that used to end the job at once with "Swift.CancellationError".
            @MainActor func launchOrderTurn(isRetry: Bool) {
                let thisTurn = OrderTurnNumber()
                var options = CompanionManager.TurnOptions(speaksResponse: false, keyUpDate: Date(), onTurnFinished: { [weak self] directory, error in
                    // The answer is written, but its steps on screen only start now: the report waits for them, so Vello
                    // hears what was really done instead of "Done." before anything was clicked.
                    let taskStartedByThisTurn = error == nil ? actions.activeTaskID : nil
                    Task { @MainActor in
                        if error is CancellationError, !isRetry, !thisOrdersTicket.isReplaced,
                           let number = thisTurn.value, manager.wasCutOffByAnotherJob(number) {
                            print("🧭 Pointer Assistant order was cut off by another job's turn; trying it once more")
                            let giveUpDate = Date().addingTimeInterval(Self.longestOrderWaitSeconds)
                            while Date() < giveUpDate, manager.isAnswerTurnInFlight || (actions.isActive && !actions.isAwaitingConfirmation) {
                                try? await Task.sleep(nanoseconds: 200_000_000)
                            }
                            if !thisOrdersTicket.isReplaced {
                                if actions.isActive { actions.cancel(reason: ActionTaskController.replacedByNewerRequestReason, stopsSpeech: false, speaksLine: false) }
                                launchOrderTurn(isRetry: true)
                                return
                            }
                        }
                        let said = directory.flatMap { ClaudiaControlInbox.spokenAnswer(inTurn: $0) } ?? ""
                        var report = error == nil ? (said.isEmpty ? "Done." : said) : Self.failureLine(for: error)
                        // The job is done only when its steps got there: out of steps, stopped or still going isn't done.
                        var reachedGoal = error == nil
                        if let taskStartedByThisTurn {
                            let ending = await actions.waitForEnding(ofTask: taskStartedByThisTurn, upToSeconds: Self.longestOrderTaskSeconds)
                            report = (said.isEmpty ? "" : said + " ") + (ending?.report ?? Self.stillGoingLine)
                            reachedGoal = ending?.finished ?? false
                        } else if error == nil, let startedNothing = actions.lastBlockThatStartedNothing, startedNothing.date >= orderTurnStartedAt {
                            report = "Nothing was done on screen: \(startedNothing.why)."
                        }
                        if thisOrdersTicket.isReplaced, error != nil { report = "Stopped: a newer instruction replaced it." }
                        thisOrdersTicket.isDone = true
                        print("🧭 Pointer Assistant order reported: \(report.prefix(120))")
                        self?.finish(job.id, result: report, succeeded: reachedGoal)
                        onReport?(report)
                        if error == nil, let handedTo { self?.acknowledgeHandoff(to: handedTo, task: order, result: report) }
                    }
                })
                options.isOwnersWords = false
                // Extra text keeps it away from everything that only the owner's own words may do (a yes on a confirm card, sends).
                options.extraUserText = note ?? ClickyTeamPrompts.orderNote(ceoName: ceo.name)
                options.theoOrder = ClickyTheoOrder(ownerWords: ownerWords)
                options.cameFromOtherMac = cameFromOtherMac
                let turnsBefore = manager.answerTurnsStarted
                manager.sendTranscriptToClaudeWithScreenshot(transcript: ClickyTeamPrompts.orderPrefix + order, turnOptions: options)
                if manager.answerTurnsStarted > turnsBefore { thisTurn.value = manager.answerTurnInFlight }
            }
            launchOrderTurn(isRetry: false)
        }
    }

    /// How long an order waits for Pointer Assistant to be free (and, cut off by another job's turn, for that turn to end).
    static let longestOrderWaitSeconds = 180.0

    /// How long an order's report waits for its own steps on screen to end. A job like ordering food on Swiggy takes
    /// many looks at the screen (40 steps); three minutes cut it off and the card said "Done" while it was still going.
    static let longestOrderTaskSeconds = 1_200.0

    /// The report when the steps are still going after all that time: not done.
    static let stillGoingLine = "Not finished yet: it's still working on it on screen."

    /// An order whose turn was stopped or failed. A CancellationError means another turn cut it off, which is said plainly
    /// instead of Swift's "The operation couldn't be completed. (Swift.CancellationError error 1.)".
    static func failureLine(for error: Error?) -> String {
        guard let error else { return "Pointer Assistant couldn't do that: it stopped." }
        if error is CancellationError { return "Pointer Assistant was interrupted before it could do that. Ask again to retry." }
        return "Pointer Assistant couldn't do that: \(error.localizedDescription)."
    }

    /// How long an order waits for a turn the owner started themselves (push-to-talk, wake word) to end.
    static let longestWaitForOwnersTurnSeconds = 30.0

    /// Orders given to Pointer Assistant, oldest first, so each waits for the ones before it.
    static var clickyOrderLine: [ClickyOrderTicket] = []

    /// An order's words without case, punctuation or extra spaces, to tell the same order said twice.
    static func normalizedOrderWords(_ order: String) -> String {
        order.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The newest of the owner's call lines (they come newest first, one per line).
    static func latestLine(of ownerWordsNewestFirst: String) -> String {
        ownerWordsNewestFirst.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    }

    /// The bot Clicky's card went to says it has it, in its own chat.
    private func acknowledgeHandoff(to bot: NativeBot, task: String, result: String) {
        Task { [weak self] in
            while self?.replying[bot.id] != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard let self else { return }
            let session = self.conversation(bot.id).sessions[bot.id]
            let asked = ClickyHandoff.acknowledgement(task: task, result: result)
            let prompt = session == nil ? BotPrompts.firstMessage(bot: bot, team: self.bots, text: asked) : asked
            self.reply(bot: bot, in: bot.id, prompt: prompt, session: session, handsOnWhenStopped: false, fromOwner: false) { _ in }
        }
    }

    /// An order from Theo's reply: for Clicky, or for another bot or group chat by name.
    func carryOutOrder(_ order: String, ownerWords: String?, onReport: ((String) -> Void)? = nil) {
        guard let (name, message) = ClickyOrder.tellTarget(in: order) else {
            orderClicky(order, ownerWords: ownerWords, onReport: onReport)
            return
        }
        tell(name, message: message, ownerWords: ownerWords, onReport: onReport)
    }

    /// Theo gives work to someone by name. Their answer lands in Theo's chat and comes to `onReport`.
    func tell(_ name: String, message: String, ownerWords: String?, onReport: ((String) -> Void)? = nil) {
        guard let ceo = primary else { return }
        if let harness = CodingHarnessWords.id(forName: name) {
            startRunOrdered(message, harness: harness, ownerWords: ownerWords, ceo: ceo, onReport: onReport)
            return
        }
        let wanted = BotsStore.searchName(name)
        // Vello on a call, handing a job to itself: its own text chat has its apps, files, routines and team building.
        if onReport != nil, CallOwnChat.meansOwnChat(name, ceoName: ceo.name) {
            askOwnChatFromCall(message, ownerWords: ownerWords, ceo: ceo, onReport: onReport)
            return
        }
        if wanted == BotsStore.searchName("clicky") {
            orderClicky(message, ownerWords: ownerWords, onReport: onReport)
            return
        }
        let everyone = bots.filter { $0.id != ceo.id }
        let chats = groups.filter { $0.headID != nil }
        let group = chats.first { BotsStore.searchName($0.name) == wanted }
        let bot = everyone.first { BotsStore.searchName($0.name) == wanted }
        let report: (String, String) -> Void = { [weak self] who, answer in
            self?.post(BotChatMessage(author: ceo.id, text: "**\(who):** \(answer)"), to: ceo.id)
            // On a call the prompt itself isn't for reading out.
            let spoken = answer.components(separatedBy: "```prompt").first ?? answer
            onReport?("\(who) answered: \(spoken)")
        }
        if let chat = group ?? (bot == nil ? chats.first(where: { BotsStore.searchName($0.name).contains(wanted) }) : nil), onReport == nil {
            // With any other messages from the same turn it goes through the same place, so he carries on once.
            let context = BotDMContext(rootRoom: ceo.id, ownerWords: ownerWords, fromOwner: ownerWords != nil)
            runPrivateMessages([(chat.name, message)], from: ceo, room: ceo.id, context: context) { _ in }
        } else if let chat = group ?? (bot == nil ? chats.first(where: { BotsStore.searchName($0.name).contains(wanted) }) : nil) {
            // On a call the answer goes to the call. A round in a group counts as a message too, or Theo could keep asking the group forever.
            let verdict = (directMessageBudgets[budgetKey(ceo.id)] ?? BotDMBudget()).verdict(roundTripsSoFar: 0)
            if let line = BotDMBudget.capLine(verdict, sender: ceo.name, target: chat.name) {
                post(BotChatMessage(author: Self.noteAuthor, text: line), to: ceo.id)
                onReport?(line)
                return
            }
            directMessageBudgets[budgetKey(ceo.id), default: BotDMBudget()].noteSent()
            let words = withTeamWork(message, ownerWords: ownerWords)
            post(BotChatMessage(author: Self.noteAuthor, text: "\(ceo.name) asked \(chat.name) in their group chat."), to: ceo.id)
            sendToGroup(fromCEO: words, ceo: ceo, groupID: chat.id, ownerWords: ownerWords) { answer in
                report(chat.name, answer)
            }
        } else if let target = bot ?? everyone.first(where: { BotsStore.searchName($0.name).contains(wanted) }), target.isOn {
            // Privately, like any bot's message. On a call the answer goes back to the call.
            if onReport != nil { ownerSpoke(in: ceo.id) }
            let context = BotDMContext(rootRoom: ceo.id, ownerWords: ownerWords, fromOwner: ownerWords != nil, onReport: onReport)
            runPrivateMessages([(target.name, message)], from: ceo, room: ceo.id, context: context) { _ in }
        } else {
            let names = (chats.map(\.name) + everyone.filter(\.isOn).map(\.name)).joined(separator: ", ")
            report(name, "There's nobody by that name that's on. Who's here: \(names).")
        }
    }

    /// On a call, Vello does a job in its own text chat, where it has everything a typed message gets: its apps (Notion and the rest)
    /// at their levels, files, routines, team building and coding runs. What the owner said on the call goes in as their message, so
    /// whatever only the owner's own words may start is judged on those words, never on Vello's. Its answer comes back to the call.
    private func askOwnChatFromCall(_ task: String, ownerWords: String?, ceo: NativeBot, onReport: ((String) -> Void)?) {
        let ownerMessage = CallOwnChat.ownerMessage(ownerWordsNewestFirst: ownerWords ?? "")
        guard ceo.isOn, !ownerMessage.isEmpty else {
            onReport?("Nothing went to your text chat: there were no words of \(BotPrompts.ownerName)'s to send with it.")
            return
        }
        callTaskNotes[ceo.id] = (CallOwnChat.taskNote(task: task, owner: BotPrompts.ownerName), Date())
        send(ownerMessage, to: ceo.id)
        Task { [weak self] in
            // Its turn may wait for one already going. The answer is its newest message after the owner's, once it's stopped writing.
            let deadline = Date().addingTimeInterval(BotRunner.turnLimitSeconds + 60)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                let messages = self.conversation(ceo.id).messages
                guard self.replying[ceo.id] == nil,
                      let asked = messages.lastIndex(where: { $0.author == "user" && $0.text == ownerMessage }),
                      let answer = messages[messages.index(after: asked)...].last(where: { $0.author == ceo.id }) else { continue }
                onReport?(CallOwnChat.report(answer: answer.text))
                return
            }
            onReport?("Your text chat is still working on it. The answer will be there.")
        }
    }

    /// Theo sends something to code on the harness named. Agents run with full access, so only the owner's own words do this.
    private func startRunOrdered(_ prompt: String, harness: String, ownerWords: String?, ceo: NativeBot, onReport: ((String) -> Void)?) {
        // The run's order and a group's can land together: give the group's a moment to arrive first.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            self?.carryOutRunOrder(prompt, harness: harness, ownerWords: ownerWords, ceo: ceo, onReport: onReport)
        }
    }

    private func carryOutRunOrder(_ prompt: String, harness: String, ownerWords: String?, ceo: NativeBot, onReport: ((String) -> Void)?) {
        let live = t3Runs.last { ($0.phase == "running" || $0.phase == "waiting") && ($0.harness ?? "t3") == harness }
        if CodingIntent.asksToCancelRun(prompt) || prompt.lowercased().hasPrefix("cancel") || prompt.lowercased().hasPrefix("stop") {
            if let live {
                stopRun(live.id)
                onReport?("\(live.title) is stopped.")
            } else {
                onReport?("Nothing's running on \(HarnessCatalog.label(harness)) to stop.")
            }
            return
        }
        // A run's already going there: it's a change for that run.
        if let live, ownerWords != nil, let room = live.room {
            sendToCoder(prompt, room: room)
            onReport?("That's passed to \(live.title), which is still running.")
            return
        }
        if isTeamDiscussing {
            onReport?("The team's still discussing it. The run starts by itself once they've written the final prompt.")
            return
        }
        guard let ownerWords, BotsStore.ownerAskedToBuild(ownerWords) else {
            onReport?("That needs \(BotPrompts.ownerName)'s own go-ahead: they have to say to send it to code.")
            return
        }
        let choices = codingChoices(from: ownerWords + "\n" + prompt)
        let mac = runMac(named: CodingDeviceWords.named(in: ownerWords, macNames: TheoLink.shared.macNames), room: ceo.id)
        let folder = projectChoice(ownerWords: ownerWords, answer: prompt, macName: mac)
        submitToT3(prompt: prompt, title: BotsT3.shortTitle(from: prompt), repo: folder.repo, room: ceo.id, harness: harness,
                   modelChoice: choices.model, effortChoice: choices.effort, newFolder: folder.newFolder, macName: mac) { started, problem in
            onReport?(started ? "It's started on \(HarnessCatalog.label(harness)), and it shows on its card in your chat." : problem ?? "The run didn't start.")
        }
    }

    /// A bot's job for a hidden screen: Clicky does it on a tile the owner can watch, and the bot hears how it went and can carry
    /// on. If it couldn't be done, the chat says so straight away. `onReport`: for a job from the other Mac.
    func workOnScreen(_ task: String, bot: NativeBot, room: String, onReport: ((String) -> Void)? = nil) {
        // A web job runs in Vello's own sandboxed browser, on no screen at all: it never fights the owner's mouse, needs no hidden
        // screens, and has none of the owner's sign-ins (ClickyCore `SandboxBrowsing`).
        if SandboxBrowsing.isWebJob(task) {
            let turns = (screenTurns[bot.id] ?? 0) + 1
            guard turns <= Self.maximumScreenTurns else {
                post(BotChatMessage(author: bot.id, text: "I've done \(Self.maximumScreenTurns) jobs on the hidden screens, so I'll stop here. Tell me to keep going if you want more."), to: room)
                return
            }
            screenTurns[bot.id] = turns
            Task { [weak self] in
                let result = await SandboxBrowser.runJob(task)
                guard let self else { return }
                if let onReport {
                    onReport(result.report)
                } else if result.finished {
                    self.continueAfterScreen(bot: bot, room: room, report: result.report)
                } else {
                    self.post(BotChatMessage(author: bot.id, text: result.report), to: room)
                }
            }
            return
        }
        guard StudioController.isAvailable else {
            if !TheoLink.shared.request("screen", ["task": task, "bot": bot.id, "room": room]) {
                let link = TheoLink.shared
                let line = link.isPaired
                    ? "I can't reach the hidden screens on your \(TheoLink.shortName(link.knownPeerName ?? "other Mac")) right now: it isn't connected."
                    : "There are no hidden screens on this Mac."
                post(BotChatMessage(author: bot.id, text: line), to: room)
            }
            return
        }
        let turns = (screenTurns[bot.id] ?? 0) + 1
        guard turns <= Self.maximumScreenTurns else {
            post(BotChatMessage(author: bot.id, text: "I've done \(Self.maximumScreenTurns) jobs on the hidden screens, so I'll stop here. Tell me to keep going if you want more."), to: room)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let studio = StudioController.shared
            guard await studio.wakeForWork() else {
                let said = studio.isEnabled
                    ? "The hidden screens are asleep while something's playing, because waking them can interrupt it. Nothing was done, so ask again when it's stopped."
                    : "I can't do that: the hidden screens are off, so nothing was done. \(OwnerName.startingSentence(BotPrompts.ownerName)) can set them up in Settings › VM screens."
                if let onReport { onReport(said) } else { self.post(BotChatMessage(author: bot.id, text: said), to: room) }
                return
            }
            self.screenTurns[bot.id] = turns
            StudioScreenTask.shared.run(task, bot: bot) { [weak self] result in
                if let onReport {
                    onReport(result.report)
                } else if result.finished {
                    self?.continueAfterScreen(bot: bot, room: room, report: result.report)
                } else {
                    self?.post(BotChatMessage(author: bot.id, text: result.report), to: room)
                }
            }
        }
    }

    /// A bot's research job: Clicky's agents do it in the owner's browser on hidden tiles, and the bot hears the brief.
    func researchForBot(_ question: String, bot: NativeBot, room: String) {
        guard let research = CompanionManager.current?.researchController else {
            post(BotChatMessage(author: bot.id, text: "I couldn't start the research: Pointer Assistant isn't ready on this Mac. Nothing was done."), to: room)
            return
        }
        let route = DeviceRoles.route(.researchBrowser)
        let otherMac = TheoLink.shortName(TheoLink.shared.peerName ?? TheoLink.shared.knownPeerName ?? "other Mac")
        // Set to the other Mac and it's there: the work happens there, and its brief comes back here.
        if route == .sendAcross {
            post(BotChatMessage(author: Self.noteAuthor, text: "Researching on your \(otherMac)."), to: room)
            Task { [weak self] in
                let reply = await TheoLink.shared.ask("research", ["question": question], timeoutSeconds: Self.researchWaitSeconds + 15)
                guard let self else { return }
                if let brief = reply?["answer"], !brief.isEmpty {
                    self.continueAfterScreen(bot: bot, room: room, report: "the research on \"\(question)\" is done. The brief: \(brief)")
                } else if let problem = reply?["message"], !problem.isEmpty {
                    self.post(BotChatMessage(author: bot.id, text: problem), to: room)
                } else {
                    self.post(BotChatMessage(author: bot.id, text: "The research on \"\(question)\" on your \(otherMac) didn't come back, so I don't have an answer."), to: room)
                }
            }
            return
        }
        guard !research.isRunning else {
            post(BotChatMessage(author: bot.id, text: "Pointer Assistant's agents are already researching something, so I didn't start this: \(question)"), to: room)
            return
        }
        if route == .waitForOtherMac { post(BotChatMessage(author: Self.noteAuthor, text: ResearchController.researchingHereLine(otherMac: otherMac)), to: room) }
        research.start(ResearchTrigger.parse(question) ?? ResearchRequest(source: .topic(question), question: question), speaks: false)
        let run = research.runNumber
        Task { [weak self] in
            let brief = await Self.brief(of: research, run: run)
            guard let self else { return }
            if let brief {
                self.continueAfterScreen(bot: bot, room: room, report: "the research on \"\(question)\" is done. The brief: \(brief)")
            } else {
                self.post(BotChatMessage(author: bot.id, text: "The research on \"\(question)\" didn't come back with anything."), to: room)
            }
        }
    }

    static let researchWaitSeconds: TimeInterval = 300

    /// Waits for that research run to end. Its brief, or nil when it ended without one or ran out of time.
    static func brief(of research: ResearchController, run: Int) async -> String? {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let deadline = Date().addingTimeInterval(researchWaitSeconds)
        while Date() < deadline, research.isRunning, research.runNumber == run { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        guard research.runNumber == run, !research.isRunning, let brief = research.lastStatus["brief"] as? String, !brief.isEmpty else { return nil }
        return brief
    }

    /// A screen for a bot, on a card: nothing changes until the owner confirms it.
    func proposeScreen(_ gift: (bot: String, screen: String), from bot: NativeBot, room: String) {
        guard let target = bots.first(where: { $0.name.compare(gift.bot, options: .caseInsensitive) == .orderedSame }) else {
            post(BotChatMessage(author: bot.id, text: "I couldn't find a bot called \(gift.bot), so nothing changed."), to: room)
            return
        }
        guard let choice = BotScreenGift.choice(for: gift.screen, in: StudioController.shared.config) else {
            post(BotChatMessage(author: bot.id, text: "There's no free screen matching \"\(gift.screen)\". You can make one in Settings › VM screens. Nothing changed."), to: room)
            return
        }
        post(BotChatMessage(author: bot.id, text: "Confirm this and it's done:", card: "screen|\(target.id)|\(choice.tag)"), to: room)
    }

    func continueAfterScreen(bot: NativeBot, room: String, report: String) {
        guard replying[bot.id] == nil else { return }
        let session = conversation(room).sessions[bot.id]
        // A bot doing this for another bot's private message tells that bot; the owner isn't in that thread.
        let reader = BotDMThread.partner(of: bot.id, in: room).flatMap { self.bot($0)?.name } ?? BotPrompts.ownerName
        let words = "Pointer Assistant did that on a hidden screen and reports: \(report)\n\nCarry on. If there's more to do on it, use another line in the same form. If you're done, tell \(reader) how it went."
        reply(bot: bot, in: room, prompt: session == nil ? BotPrompts.firstMessage(bot: bot, team: bots, text: words) : words, session: session, fromOwner: !BotDMThread.isThread(room), mayUseScreen: true) { [weak self] answer in
            // The bot that asked hears how it went, and tells the owner.
            guard let self, BotDMThread.isThread(room), let answer, !answer.isEmpty, let asked = self.exchangeRooms[room], let asker = self.bot(asked.senderID) else { return }
            self.carryOn(asker, room: asked.room, replies: [(bot.name, answer)], notes: [], lastRound: [], context: asked.context, askerID: nil, exchangeID: nil) { _ in }
        }
    }

    nonisolated private static let maximumScreenTurns = 8

    /// Letters and digits only, so "IT guys" is found however it's written or heard.
    nonisolated static func searchName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// When work is passed on, what Clicky's team found on that subject goes with it, once.
    func withTeamWork(_ message: String, ownerWords: String?) -> String {
        let asked = message + "\n" + (ownerWords ?? "")
        guard asked.range(of: #"(?i)\b(clicky|research|researcher|data|collected|brief|bundle|notes?|findings?|photos?)\b|रिसर्च"#, options: .regularExpression) != nil else { return message }
        let fresh = CodingIntent.relevantWork(for: asked, in: memoryStore.teamWork().map(\.text)).filter { !passedOnWork.contains($0) }
        passedOnWork.formUnion(fresh)
        return fresh.isEmpty ? message : "\(message)\n\nWhat Pointer Assistant's team found on this:\n\n\(fresh.joined(separator: "\n\n"))"
    }

    /// Hands Researcher's latest finished brief to Theo. False when there isn't one.
    func handResearchToCEO() -> Bool {
        guard let ceo = primary, let brief = memoryStore.teamWork().last(where: { $0.text.hasPrefix(teamBot(.researcher)?.name ?? "Researcher") }) else { return false }
        post(BotChatMessage(author: Self.clickyID, text: brief.text), to: ceo.id)
        onCEOReport?(brief.text)
        return true
    }

    /// The coding runs going on and the latest finished, so nobody has to look at T3 Code's window or guess.
    var runsStatus: String {
        let live = t3Runs.filter { ["running", "waiting", "reporting"].contains($0.phase) }
        let recent = t3Runs.filter { $0.phase == "done" || $0.phase == "failed" }.suffix(2)
        guard !live.isEmpty || !recent.isEmpty else { return "No coding runs have started yet." }
        let lines = (live + recent).map { run -> String in
            let engine = run.harness.map(HarnessCatalog.label) ?? "T3 Code"
            let model = run.model.map { " on \(NativeBot.label(for: $0))" } ?? ""
            let doing = run.activity.map { "; latest: \($0.prefix(120))" } ?? ""
            let place = run.origin.map { " on the \(TheoLink.shortName($0))" } ?? ""
            // A finished run's own report in full, so nobody has to guess from its first line.
            let report = run.finishedAt != nil ? run.fullReport.map { "\n  Its report: \($0.prefix(1500))" } ?? "" : ""
            return "- \"\(run.title)\" in \(engine)\(model)\(place): \(run.phase), folder \(run.folder)\(doing)\(report)"
        }
        return "Coding runs right now, and this is the real state:\n" + lines.joined(separator: "\n")
    }

    /// Who Theo can reach, and what they've said lately. Theo sees this every turn.
    var rosterForCEO: String {
        guard let ceo = primary else { return "" }
        func latest(_ room: String) -> String {
            let said = conversation(room).messages.suffix(2).filter { !$0.text.isEmpty }.map { String($0.text.replacingOccurrences(of: "\n", with: " ").prefix(140)) }
            return said.isEmpty ? "" : " Latest: " + said.joined(separator: " / ")
        }
        let chats = groups.filter { $0.headID != nil }.map { group -> String in
            let others = members(of: group).filter { $0.id != group.headID }.map(\.name).joined(separator: ", ")
            return "- \(group.name) (group chat, led by \(head(of: group)?.name ?? "nobody"), with \(others)).\(latest(group.roomID))"
        }
        let people = bots.filter { $0.id != ceo.id && $0.owner == nil }.map { bot in
            "- \(bot.name)\(bot.description.isEmpty ? "" : " (\(bot.description))")\(bot.isOn ? "" : " [off]").\(latest(bot.id))"
        }
        guard !chats.isEmpty || !people.isEmpty else { return "" }
        return "Everyone you can reach with [TELL: name: what to do], as of now:\n" + (chats + people).joined(separator: "\n")
    }

    /// Goes with every message to Theo: a resumed engine session keeps following the lists from when it began, so a bot or
    /// group chat made since then wouldn't exist for it otherwise.
    func ceoTurnNote(for bot: NativeBot) -> String {
        guard bot.primary, !rosterForCEO.isEmpty else { return "" }
        let work = memoryStore.teamWorkContext()
        return "(As of now, and this replaces any older list in this chat. \(rosterForCEO)\n\(runsStatus)\n\(projectsNote)\n" +
            "To give one of them work, put a line [TELL: its exact name: what to do] in your reply. Between bots it's private: \(BotPrompts.ownerName) sees a small card, their answer comes back to you here, and you tell \(BotPrompts.ownerName) what came of it. Just do it: don't explain to \(BotPrompts.ownerName) how you reach them, and don't ask how." +
            (work.isEmpty ? "" : "\n\n" + work) + ")\n\n"
    }

    /// A message for Clicky from outside its own chat.
    func askClicky(_ text: String) {
        ClaudiaControlInbox.shared?.execute(["cmd": "ask", "text": text, "speak": false, "owner": true]) { _, _, _ in }
    }

    /// For the control inbox.
    var clickyTeamReport: [String: Any] {
        let section = layout.sections.first { $0.leaderID == Self.clickyID }
        return [
            "team": clickyTeam.map { ["id": $0.id, "name": $0.name, "model": $0.model, "duty": $0.duty ?? "", "avatar": $0.avatar ?? "", "working": replying[$0.id] != nil, "on": $0.isOn] as [String: Any] },
            "category": section.map { ["id": $0.id, "name": $0.name, "leader": $0.leaderID ?? "", "items": $0.items] as [String: Any] } ?? NSNull(),
            "pinned": layout.pinned,
            "jobs": delegations.suffix(12).map { ["id": $0.id, "duty": $0.duty, "worker": $0.workerName, "phase": $0.phase.rawValue, "task": String($0.task.prefix(120)),
                                                  "result": String(($0.result ?? "").prefix(600)), "seconds": ($0.finishedAt ?? Date()).timeIntervalSince($0.startedAt)] as [String: Any] },
        ]
    }
}

// MARK: - Setting up

extension BotImport {
    /// The team and its category: Clicky manages Memory, Researcher and Runner, and Theo stays on top, pinned, above it.
    /// Safe to run on any setup: other bots and categories stay as they are.
    static func addClickyTeam(to bots: inout [NativeBot], layout: inout BotsLayout) {
        // The team starts on the helper brain: Haiku on Claude, a cheap model of whatever else this Mac thinks with.
        let teamEngine = BotsStore.clickyTeamEngine
        for duty in ClickyDuty.allCases where !bots.contains(where: { $0.id == duty.botID }) {
            var bot = NativeBot(id: duty.botID, name: duty.defaultName, description: duty.blurb, instructions: duty.instructions(owner: BotPrompts.ownerName),
                                hue: 30, accentHue: 60, primary: false, provider: teamEngine.provider, model: teamEngine.model, effort: nil,
                                apps: [], category: "personal")
            bot.owner = BotsStore.clickyID
            bot.duty = duty.rawValue
            bot.thinking = false
            bot.avatar = BotCharacter.firstFree(preferring: BotCharacter(rawValue: duty.avatar), among: bots).rawValue
            bots.append(bot)
        }
        let items = ["clicky"] + ClickyDuty.allCases.map { "bot:\($0.botID)" }
        layout.pinned.removeAll { items.contains($0) }
        layout.hidden.removeAll { items.contains($0) }
        for index in layout.sections.indices { layout.sections[index].items.removeAll { items.contains($0) } }
        // A category still called "Clicky" from before the rename becomes "Pointer Assistant"; any other name the owner gave it stays.
        let teamCategoryNames = [ClickyDuty.categoryName.lowercased(), ClickyDuty.categoryNameBeforeRename.lowercased()]
        var section = layout.sections.first { teamCategoryNames.contains($0.name.lowercased()) }
            ?? BotsLayout.Section(name: ClickyDuty.categoryName)
        if section.name.lowercased() == ClickyDuty.categoryNameBeforeRename.lowercased() { section.name = ClickyDuty.categoryName }
        layout.sections.removeAll { $0.id == section.id }
        section.items = items + section.items
        section.leaderID = BotsStore.clickyID
        section.wantsManager = true
        section.purpose = section.purpose ?? ClickyDuty.categoryPurpose
        section.swatch = section.swatch ?? ClickyDuty.categorySwatch
        section.symbol = section.symbol ?? ClickyDuty.categorySymbol
        layout.sections.insert(section, at: 0)
    }
}

/// One order in Pointer Assistant's line: done once it has reported (or given up).
@MainActor
final class ClickyOrderTicket {
    let normalizedOrder: String
    /// The newest line the owner had said when the order was given ("" when it didn't come from their words).
    let newestOwnerLine: String
    var isDone = false
    /// Its turn has started (a brain turn, then maybe steps on screen).
    var hasStarted = false
    /// A newer instruction from the owner replaced it: it doesn't start, or what it started was stopped.
    var isReplaced = false

    init(normalizedOrder: String, newestOwnerLine: String = "") {
        self.normalizedOrder = normalizedOrder
        self.newestOwnerLine = newestOwnerLine
    }
}

/// The number of the answer turn an order started (`CompanionManager.answerTurnInFlight`), known once it has started.
final class OrderTurnNumber {
    var value: Int?
}
