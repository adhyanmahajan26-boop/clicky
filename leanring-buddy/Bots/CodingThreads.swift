//
//  CodingThreads.swift
//  leanring-buddy
//
//  Vello knows the owner's coding projects and the threads each agent already has in them, on both Macs. When Vello writes a
//  [THREAD: project | agent | id or new | prompt] line, the chat shows a confirm card (CodingThreadCard); only the owner's click starts
//  or continues anything, through the same run machinery as every coding run (BotsStore.submitToT3, BotsT3.continueChat), so the run
//  card, progress, follow-ups and the result show in Vello's chat as always.
//

import AppKit
import Combine
import ClickyCore
import Foundation

@MainActor
final class CodingThreads: ObservableObject {
    static let shared = CodingThreads()

    /// This Mac's threads, read at most once a minute (`CodingThreadIndex.refreshSeconds`) unless asked.
    @Published private(set) var localRecords: [CodingThreadRecord] = []
    private(set) var builtAt: Date?
    private var refreshing = false

    /// One confirm card's state.
    struct Pending: Codable, Equatable {
        enum Mode: String, Codable { case confirm, pickThread, pickProject }
        var id: String
        var room: String
        var projectFolder: String?
        var projectMacID: String?
        var threadID: String?
        var harness: String?
        var prompt: String
        var mode: Mode = .confirm
        /// Why Vello's line didn't stand as written, for a quiet line on the card.
        var note: String?
        /// "started", "cancelled", or nil while open.
        var answer: String?
    }

    @Published private(set) var cards: [String: Pending] = [:]
    private static let cardsKey = "v2.codingThreads.cards"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cardsKey), let saved = try? JSONDecoder().decode([String: Pending].self, from: data) { cards = saved }
    }

    private func save() {
        // Only the newest hundred cards are kept.
        if cards.count > 100 { for key in cards.keys.sorted().prefix(cards.count - 100) { cards[key] = nil } }
        UserDefaults.standard.set(try? JSONEncoder().encode(cards), forKey: Self.cardsKey)
    }

    // MARK: The index

    static var thisMacID: String { DeviceRoles.thisMacID }

    /// This Mac's threads and the other Mac's (from its snapshot), one index.
    var index: CodingThreadIndex {
        let peer = BotsStore.shared.peerDevice?.codingThreads?.filter { $0.macID != Self.thisMacID } ?? []
        return CodingThreadIndex(records: localRecords + peer)
    }

    /// Reads the stores again when it's due. The first time, it waits for it, so Vello's first coding turn already knows the projects.
    func refreshIfDue(asked: Bool = false) async {
        guard CodingThreadIndex.needsRefresh(builtAt: builtAt, asked: asked), !refreshing else { return }
        refreshing = true
        let home = CodingThreadSources.home
        let macID = Self.thisMacID
        let macName = TheoLink.localName
        let records = await Task.detached(priority: .utility) { CodingThreadSources.read(home: home, macID: macID, macName: macName) }.value
        localRecords = records
        builtAt = Date()
        refreshing = false
    }

    /// The block for Vello's prompt, as of the last read; a read that's due starts for next time.
    func promptBlock() -> String {
        if CodingThreadIndex.needsRefresh(builtAt: builtAt) { Task { await refreshIfDue() } }
        return index.promptBlock(thisMacID: Self.thisMacID)
    }

    /// What goes on top of Vello's turn: the block and how to use it.
    func turnNote() -> String {
        index.projects.isEmpty ? "" : "(\(promptBlock())\n\(BotProtocol.codingThreadsHowTo(owner: BotPrompts.ownerName))\n" +
            "To see what a Claude Code or Codex thread on this Mac is about and how far it got, call the claudia_thread_summary tool with its agent and id; " +
            "never guess from the title.)\n\n"
    }

    /// For the snapshot the other Mac reads: the same caps as the prompt block.
    var snapshotRecords: [CodingThreadRecord] { CodingThreadIndex(records: localRecords).compactRecords() }

    // MARK: A [THREAD:] line from Vello

    static func cardString(_ id: String) -> String { "codingthread:\(id)" }
    static func id(of card: String?) -> String? {
        guard let card, card.hasPrefix("codingthread:") else { return nil }
        return String(card.dropFirst("codingthread:".count))
    }

    /// Vello wrote a [THREAD:] line. From the owner's own words it becomes a card; from any other turn, only a note.
    func received(_ order: CodingThreadOrder, ownerWords: String?, room: String, author: String, fromOwner: Bool) {
        let store = BotsStore.shared
        guard fromOwner else {
            store.post(BotChatMessage(author: BotsStore.noteAuthor, text: "Vello picked a coding thread on a turn you didn't start, so nothing was sent."), to: room)
            return
        }
        let index = self.index
        var pending = Pending(id: UUID().uuidString.lowercased(), room: room, prompt: order.prompt)
        switch CodingThreadTag.resolve(order, in: index) {
        case .existing(let project, let thread):
            pending.projectFolder = project.folder
            pending.projectMacID = project.macID
            pending.threadID = thread.threadID
            pending.harness = thread.harness
        case .new(let project, let harness):
            pending.projectFolder = project.folder
            pending.projectMacID = project.macID
            pending.harness = harness
        case .unknownProject, .unknownThread, .unknownAgent:
            // Never a made-up project or id: the matcher's best guess from the owner's words, or the best few to pick from.
            let guess = index.match(ownerWords ?? order.prompt)
            pending.note = "Vello named a project or thread that isn't on your Macs, so this is the closest match."
            pending.projectFolder = guess.project?.folder ?? guess.candidates.first.flatMap { thread in index.projects.first { $0.threads.contains(thread) }?.folder }
            pending.projectMacID = guess.project?.macID ?? guess.candidates.first?.macID
            pending.threadID = guess.thread?.threadID
            pending.harness = guess.harness ?? order.harness ?? guess.candidates.first?.harness
            if guess.kind == .unsure { pending.mode = pending.projectFolder == nil ? .pickProject : .pickThread }
        }
        cards[pending.id] = pending
        save()
        store.post(BotChatMessage(author: author, text: "", card: Self.cardString(pending.id)), to: room)
    }

    // MARK: Reading a card

    func project(of pending: Pending) -> CodingProject? {
        index.projects.first { $0.folder == pending.projectFolder && (pending.projectMacID == nil || $0.macID == pending.projectMacID) }
    }

    func thread(of pending: Pending) -> CodingThreadRecord? {
        guard let id = pending.threadID else { return nil }
        return project(of: pending)?.threads.first { $0.threadID == id } ?? index.allThreads.first { $0.threadID == id }
    }

    static func agentLabel(_ harness: String?) -> String {
        guard let harness else { return "a coding agent" }
        return harness == "antigravity" ? "Antigravity" : HarnessCatalog.label(harness)
    }

    static func macWords(_ macName: String) -> String { TheoLink.shortName(macName) }

    // MARK: Answers

    func setPrompt(_ id: String, _ prompt: String) {
        guard cards[id] != nil else { return }
        cards[id]?.prompt = prompt
        save()
    }

    func showThreads(_ id: String) { cards[id]?.mode = .pickThread; save() }
    func showProjects(_ id: String) { cards[id]?.mode = .pickProject; save() }

    func pickProject(_ id: String, folder: String, macID: String) {
        guard var pending = cards[id] else { return }
        pending.projectFolder = folder
        pending.projectMacID = macID
        pending.threadID = nil
        pending.mode = .pickThread
        if let first = index.projects.first(where: { $0.folder == folder && $0.macID == macID })?.threads.first { pending.harness = pending.harness ?? first.harness }
        cards[id] = pending
        save()
    }

    /// Picking a thread in the list starts it.
    func pickThread(_ id: String, threadID: String) {
        guard var pending = cards[id], let thread = project(of: pending)?.threads.first(where: { $0.threadID == threadID }) else { return }
        pending.threadID = thread.threadID
        pending.harness = thread.harness
        cards[id] = pending
        start(id)
    }

    /// "New thread": the same project and agent, with no thread.
    func startNew(_ id: String) {
        guard cards[id] != nil else { return }
        cards[id]?.threadID = nil
        start(id)
    }

    func cancel(_ id: String) {
        guard cards[id]?.answer == nil else { return }
        cards[id]?.answer = "cancelled"
        save()
        PixelCardFolds.shared.fold(Self.cardString(id), did: "Not sent", about: "nothing went to a coding agent", tone: .quiet)
    }

    /// The owner's yes: continue that thread, or start a new one, on the Mac it lives on.
    func start(_ id: String) {
        guard var pending = cards[id], pending.answer == nil, let project = project(of: pending) else { return }
        let harness = pending.harness ?? project.threads.first?.harness ?? HarnessPrefs.codingTarget
        let thread = pending.threadID.flatMap { threadID in project.threads.first { $0.threadID == threadID } }
        let prompt = pending.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        pending.answer = "started"
        pending.harness = harness
        cards[id] = pending
        save()
        let place = "\(project.name) · \(Self.agentLabel(harness)) · \(Self.macWords(project.macName))"
        if harness == "antigravity" {
            openInAntigravity(project: project, prompt: prompt, room: pending.room)
            PixelCardFolds.shared.fold(Self.cardString(id), did: "Opened in Antigravity", about: place)
            return
        }
        let title = thread?.title ?? Self.title(from: prompt)
        PixelCardFolds.shared.fold(Self.cardString(id), did: thread.map { "Continued \u{201C}\($0.title)\u{201D}" } ?? "Started a new thread", about: place)
        BotsStore.shared.submitToT3(prompt: prompt, title: title, repo: URL(fileURLWithPath: project.folder, isDirectory: true), room: pending.room, harness: harness,
                                    macName: project.macName, continuing: thread.map { HarnessChatChoice(idOrTitle: $0.threadID, title: $0.title) })
    }

    static func title(from prompt: String) -> String {
        let words = prompt.split(separator: " ").prefix(7).joined(separator: " ")
        return CodingThreadRecord.cut(words, to: 48)
    }

    /// Antigravity takes no prompt from outside: the project opens in the app and the prompt waits on the pasteboard, and the chat says so.
    /// Nothing pretends to be a session. A test profile records the opening instead of doing it.
    private func openInAntigravity(project: CodingProject, prompt: String, room: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        let store = BotsStore.shared
        let speaker = store.bot(room)?.id ?? BotsRootView.theoID
        guard project.macID == Self.thisMacID else {
            store.post(BotChatMessage(author: speaker, text: "That Antigravity project is on your \(Self.macWords(project.macName)). Open it there and paste the prompt: it's on this Mac's pasteboard."), to: room)
            return
        }
        if TheoProfile.isTest {
            TheoOpen.record("antigravity:\(project.folder)")
        } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") ?? Self.antigravityAppURL {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([URL(fileURLWithPath: project.folder, isDirectory: true)], withApplicationAt: app, configuration: configuration)
        }
        store.post(BotChatMessage(author: speaker, text: "Antigravity can't take a prompt from Vello, so I opened **\(project.name)** in Antigravity and put the prompt on your pasteboard. Paste it into its agent panel."), to: room)
    }

    private static var antigravityAppURL: URL? {
        ["/Applications/Antigravity IDE.app", "/Applications/Antigravity.app"].map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Test inbox

    /// codingThreads {action: home|index|match|prompt|card|answer, words, answer, pick, id}: the test profile's way to read the index and
    /// drive the card without a click. Titles only, never more of a thread.
    static func handleInbox(_ name: String, _ command: [String: Any], respond: @escaping @MainActor (Bool, Any?, String?) -> Void) -> Bool {
        guard name == "codingThreads" else { return false }
        guard TheoProfile.isTest else { respond(false, nil, "Only in a test profile."); return true }
        let threads = CodingThreads.shared
        let action = command["action"] as? String ?? "index"
        Task { @MainActor in
            switch action {
            case "home":
                respond(true, ["home": CodingThreadSources.home.path], nil)
            case "index":
                await threads.refreshIfDue(asked: command["refresh"] as? Bool ?? true)
                let projects = threads.index.projects.map { project -> [String: Any] in
                    ["name": project.name, "folder": project.folder, "mac": project.macName,
                     "threads": project.threads.map { ["agent": $0.harness, "id": $0.threadID, "title": $0.title, "lastUsed": $0.lastUsed.timeIntervalSince1970] }]
                }
                respond(true, ["projects": projects], nil)
            case "prompt":
                await threads.refreshIfDue()
                let block = threads.promptBlock()
                respond(true, ["block": block, "characters": block.count], nil)
            case "match":
                await threads.refreshIfDue()
                let guess = threads.index.match(command["words"] as? String ?? "")
                respond(true, ["kind": guess.kind.rawValue, "project": guess.project?.name ?? "", "thread": guess.thread?.threadID ?? "", "title": guess.thread?.title ?? "",
                               "agent": guess.harness ?? "", "confidence": guess.confidence, "reason": guess.reason,
                               "candidates": guess.candidates.map { ["id": $0.threadID, "title": $0.title, "agent": $0.harness] }], nil)
            case "card":
                // {id}: one card's state, or the newest when no id.
                let pending = (command["id"] as? String).flatMap { threads.cards[$0] } ?? threads.newestCard
                guard let pending else { respond(true, ["cards": threads.cards.count], nil); return }
                respond(true, threads.describe(pending), nil)
            case "answer":
                // {id, answer: yes|another|projects|new|cancel|pickThread|pickProject|prompt, pick}
                guard let id = (command["id"] as? String) ?? threads.newestCard?.id, threads.cards[id] != nil else { respond(false, nil, "No card."); return }
                let pick = command["pick"] as? String ?? ""
                switch command["answer"] as? String ?? "" {
                case "yes": threads.start(id)
                case "another": threads.showThreads(id)
                case "projects": threads.showProjects(id)
                case "new": threads.startNew(id)
                case "cancel": threads.cancel(id)
                case "pickThread": threads.pickThread(id, threadID: pick)
                case "pickProject":
                    if let project = threads.index.projects.first(where: { $0.folder == pick || $0.name == pick }) { threads.pickProject(id, folder: project.folder, macID: project.macID) }
                case "prompt": threads.setPrompt(id, pick)
                default: respond(false, nil, "Unknown answer."); return
                }
                respond(true, threads.cards[id].map(threads.describe) ?? [:], nil)
            case "inject":
                // {line, fromOwner, words}: a [THREAD:] line as if Vello wrote it on a turn of that kind (a routine's run, another bot's ask).
                guard let order = CodingThreadTag.extract(from: command["line"] as? String ?? "").order else { respond(false, nil, "Not a [THREAD:] line."); return }
                let before = threads.cards.count
                threads.received(order, ownerWords: command["words"] as? String, room: BotsRootView.theoID, author: BotsRootView.theoID, fromOwner: command["fromOwner"] as? Bool ?? false)
                respond(true, ["cardsBefore": before, "cardsAfter": threads.cards.count], nil)
            case "opened":
                respond(true, ["opened": TheoOpen.recorded, "pasteboard": NSPasteboard.general.string(forType: .string) ?? ""], nil)
            default:
                respond(false, nil, "Unknown action.")
            }
        }
        return true
    }

    private var newestCard: Pending? {
        let room = BotsRootView.theoID
        let ids = BotsStore.shared.conversation(room).messages.compactMap { Self.id(of: $0.card) }
        return ids.last.flatMap { cards[$0] } ?? cards.values.first
    }

    private func describe(_ pending: Pending) -> [String: Any] {
        let project = project(of: pending)
        let thread = thread(of: pending)
        return ["id": pending.id, "mode": pending.mode.rawValue, "answer": pending.answer ?? "", "project": project?.name ?? "", "folder": project?.folder ?? "",
                "thread": thread?.threadID ?? "", "title": thread?.title ?? "", "agent": pending.harness ?? "", "prompt": pending.prompt, "note": pending.note ?? "",
                "choices": (project?.threads ?? []).map { ["id": $0.threadID, "title": $0.title, "agent": $0.harness] },
                "fold": PixelCardFolds.shared.folds[Self.cardString(pending.id)]?.did ?? ""]
    }
}
