//
//  BotStatusSources.swift
//  leanring-buddy
//
//  Where the Pixel states come from beyond a bot's own chat: failures in plain words, the health of each connector (with
//  when it last worked), which bot is stuck on which connector, and the alerts raised for an ask or a failure.
//

import AppKit
import ClickyCore
import Combine
import Foundation

// MARK: - Failures in plain words

enum BotFailureWords {
    /// An engine error as one plain sentence. The raw text stays in the chat's "Couldn't reply" line.
    static func plain(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("isn't signed in") || lower.contains("not signed in") || lower.contains("signed out") || lower.contains("log in") || lower.contains("login") {
            return text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        }
        if lower.contains("usage limit") || lower.contains("rate limit") { return "It hit its usage limit. " + text }
        if text.isEmpty { return "It stopped before it could answer." }
        return text
    }

    /// Why a coding run failed, from where it got to.
    static func run(_ run: T3Run) -> String {
        let engine = run.harness.map(HarnessCatalog.label) ?? "T3 Code"
        switch step(of: run) {
        case "Push": return "Couldn't push \(run.title) to GitHub. The changes are saved on this Mac and nothing was lost."
        case "PR": return "Couldn't open the pull request for \(run.title). The branch is pushed and nothing was lost."
        case "Tests": return "The tests didn't pass on \(run.title). The changes are saved on this Mac."
        default: return "\(engine) stopped before \(run.title) was finished. What it did so far is saved."
        }
    }

    /// The run step that failed, by the run card's step names.
    static func step(of run: T3Run) -> String? {
        switch run.stage {
        case "push": return "Push"
        case "pr": return "PR"
        case "tests": return "Tests"
        default: return run.harness == nil && run.stage == nil ? nil : "Code"
        }
    }

    /// The sign-in message a coding agent's failure carries, if that's what it was ("Grok isn't signed in").
    static func signedOutHarness(in reason: String) -> HarnessInfo? {
        let id = FailureTriage.signInHarness(in: reason, harnesses: HarnessCatalog.all.map { ($0.id, $0.label) })
        return id.flatMap { id in HarnessCatalog.all.first { $0.id == id } }
    }
}

// MARK: - Opening things outside Theo

/// Every link and outside sign-in Theo opens goes through here. The test profile records them instead, so a test can press
/// a card's button and check what it would have opened, without a browser tab ever appearing on the owner's screen.
@MainActor
enum TheoOpen {
    private(set) static var recorded: [String] = []

    static func url(_ url: URL) {
        if TheoProfile.isTest {
            recorded.append(url.absoluteString)
            return
        }
        NSWorkspace.shared.open(url)
    }

    static func record(_ action: String) { recorded.append(action) }
}

// MARK: - Connector health

/// The status of every connector, one shared copy for the Connectors screen, the bot pages and the cards, plus when each
/// last worked and which bot is waiting on which app.
@MainActor
final class ConnectorHealth: ObservableObject {
    static let shared = ConnectorHealth()

    @Published private(set) var claude: [String: ConnectorState] = [:]
    @Published private(set) var openCode: [String: ConnectorState] = [:]
    /// Theo's own apps, from the connector hub's last check (ConnectorHub.swift). Empty without the helper.
    @Published private(set) var hubApps: [HubAppRecord] = []
    /// Why the hub's list couldn't be read, when it couldn't.
    @Published private(set) var hubProblem: String?
    @Published private(set) var isChecking = false
    @Published private(set) var lastChecked: Date?
    /// When each connector was last seen connected, by connector id.
    @Published private(set) var lastConnected: [String: Date] = [:]
    /// Bots stuck on an app, by bot id.
    @Published private(set) var blocks: [String: Block] = [:]
    /// The card of each bot's last block once it was answered (signed in, or "Not now"), so the chat keeps its folded line.
    @Published private(set) var resolved: [String: String] = [:]

    struct Block: Codable, Equatable {
        var connectorID: String
        var at: Date
        /// The chat it happened in.
        var room: String?
        /// True when the app wasn't answering (the bot failed because of it) rather than wanting a sign-in.
        var failed: Bool?
        /// True when the app dropped out of the bot's turn (Claude Code's own start line said it wasn't connected) while the
        /// listing may still call it connected: only a later turn or Vello's own recheck that sees it connected clears it.
        var dropped: Bool?
    }

    /// What a connector's row says, from both engines' listings.
    enum RowState: Equatable {
        case connected, claudeOnly, othersOnly, needsSignIn, failed(String), missing, checking, skills

        var pill: (tone: PixelTone, text: String) {
            switch self {
            case .connected: return (.ok, "Connected")
            case .claudeOnly: return (.ok, "Claude bots only")
            case .othersOnly: return (.ok, "OpenCode and Grok only")
            case .needsSignIn: return (.needs, "Needs sign-in")
            case .failed: return (.failed, "Can't connect")
            case .missing: return (.quiet, "Not connected")
            case .checking: return (.checking, "Checking")
            case .skills: return (.quiet, "Skills")
            }
        }

        /// Needs sign-in first, then failed, then connected, then the rest.
        var sortOrder: Int {
            switch self {
            case .needsSignIn: return 0
            case .failed: return 1
            case .connected, .claudeOnly, .othersOnly: return 2
            case .checking: return 3
            case .missing: return 4
            case .skills: return 5
            }
        }
    }

    private static let lastConnectedKey = "theo.connectors.lastConnected"
    private static let blocksKey = "theo.connectors.blocks"
    /// Test profile only: `{connectorID: "connected" | "needsSignIn" | "failed:<reason>" | "missing"}`, standing in for
    /// what `claude mcp list` says, so a test can put an app in any state without touching a real account.
    static let testStatusKey = "test.connectors.status"

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.lastConnectedKey), let saved = try? JSONDecoder().decode([String: Date].self, from: data) { lastConnected = saved }
        if let data = defaults.data(forKey: Self.blocksKey), let saved = try? JSONDecoder().decode([String: Block].self, from: data) { blocks = saved }
    }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        if ConnectorHub.isAvailable {
            // The hub's apps first, so the screen shows them at once; then each is reached (`list --check`) beside the engines' listings.
            if let listed = try? await ConnectorHub.list() { hubApps = listed }
            async let checkedHub: [HubAppRecord]? = try? ConnectorHub.list(check: true)
            async let claudeListing = BotConnectors.listing(.claude)
            async let openCodeListing = BotConnectors.listing(.opencode)
            let (checked, claudeText, openCodeText) = await (checkedHub, claudeListing, openCodeListing)
            if let checked {
                hubApps = checked
                hubProblem = nil
            } else {
                hubProblem = "Vello's connector helper didn't answer. Details are in ~/Library/Logs/Clicky/connectors.log."
            }
            // The engines' own listings still tell Clicky's tools' and Chrome's states, and the servers that aren't in Theo yet.
            claude = ConnectorListing.parseClaude(claudeText)
            openCode = ConnectorListing.parseOpenCode(openCodeText)
        } else {
            async let claudeListing = BotConnectors.listing(.claude)
            async let openCodeListing = BotConnectors.listing(.opencode)
            let (claudeText, openCodeText) = await (claudeListing, openCodeListing)
            claude = ConnectorListing.parseClaude(claudeText)
            openCode = ConnectorListing.parseOpenCode(openCodeText)
        }
        isChecking = false
        lastChecked = Date()
        for connector in BotConnectors.known where state(of: connector) == .connected || state(of: connector) == .claudeOnly || state(of: connector) == .othersOnly {
            lastConnected[connector.id] = hubRecord(of: connector)?.lastWorked ?? Date()
        }
        save()
        // An app that works again lets go of the bots that were waiting on it: the card folds and the bot picks the job back up.
        for (botID, block) in blocks where block.dropped != true {
            guard let connector = BotConnectors.known.first(where: { $0.id == block.connectorID }) else { continue }
            guard [.connected, .claudeOnly, .othersOnly].contains(state(of: connector)) else { continue }
            let card = Self.cardID(botID: botID, block: block)
            if block.failed == true {
                PixelCardFolds.shared.fold(card, did: "\(connector.name) answers again", about: BotsStore.shared.bot(botID).map { "\($0.name) can carry on" })
            } else {
                PixelCardFolds.shared.fold(card, did: "Signed in to \(connector.name)", about: BotsStore.shared.bot(botID).map { "\($0.name) picked the job back up" })
            }
            resolve(botID, card: card)
            if block.failed != true, BotsStore.shared.bot(botID) != nil {
                // The bot's own chat may not hold the request (a fresh engine session), so it goes along.
                let request = BotsStore.shared.conversation(botID).messages.last(where: { $0.author == "user" }).map { BotsStore.firstLine($0.text) }
                BotsStore.shared.send("\(connector.name) is connected now. Carry on with what you were doing" + (request.map { ": \($0)" } ?? "."), to: botID)
            }
        }
    }

    func refreshIfStale() {
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 120 { return }
        Task { await refresh() }
    }

    /// A test override for this connector, in the test profile only.
    private func testStatus(_ connector: BotConnector) -> ConnectorState? {
        guard TheoProfile.isTest, let map = UserDefaults.standard.dictionary(forKey: Self.testStatusKey) as? [String: String], let value = map[connector.id] else { return nil }
        if value.hasPrefix("failed") { return .failed(String(value.dropFirst("failed:".count))) }
        return ["connected": .connected, "needsSignIn": .needsSignIn, "missing": .missing][value] ?? .unknown
    }

    /// The hub's latest record of this app (the screen's copy of the list is newer than the one the connector was made from).
    func hubRecord(of connector: BotConnector) -> HubAppRecord? {
        guard connector.hub != nil else { return nil }
        return hubApps.first(where: { $0.id == connector.id }) ?? connector.hub
    }

    /// One status for a hub app, the same for every brain.
    func onHub(_ connector: BotConnector) -> ConnectorState? {
        guard let record = hubRecord(of: connector) else { return nil }
        if let test = testStatus(connector) { return test }
        if record.enabled, record.status == "unknown", isChecking { return .unknown }
        return record.connectorState
    }

    func onClaude(_ connector: BotConnector) -> ConnectorState {
        if let test = testStatus(connector) { return test }
        guard let name = connector.claudeServer else { return .missing }
        if claude.isEmpty, isChecking || lastChecked == nil { return .unknown }
        return claude[name] ?? .missing
    }

    func onOpenCode(_ connector: BotConnector) -> ConnectorState {
        if testStatus(connector) != nil { return .missing }
        guard let name = connector.openCodeServer else { return .missing }
        if openCode.isEmpty, isChecking || lastChecked == nil { return .unknown }
        return openCode[name] ?? .missing
    }

    func state(of connector: BotConnector) -> RowState {
        if connector.isSkill { return .skills }
        if let hubState = onHub(connector) {
            switch hubState {
            case .connected: return .connected
            case .needsSignIn: return .needsSignIn
            case .failed(let reason): return .failed(reason)
            case .missing: return .missing
            case .unknown: return isChecking ? .checking : .missing
            }
        }
        let claudeSide = onClaude(connector)
        let openCodeSide = onOpenCode(connector)
        if claudeSide == .unknown { return .checking }
        let othersReach = openCodeSide == .connected || (BotConnectors.bridged(connector) && claudeSide == .connected)
        if claudeSide == .connected { return othersReach ? .connected : .claudeOnly }
        if othersReach { return .othersOnly }
        if claudeSide == .needsSignIn || openCodeSide == .needsSignIn { return .needsSignIn }
        if let reason = claudeSide.failureReason ?? openCodeSide.failureReason { return .failed(reason) }
        return .missing
    }

    /// Whether the app works for a bot on this engine: Claude bots use claude.ai; OpenCode and Grok bots reach the bridged
    /// apps through Claude, and the rest through OpenCode's own servers.
    func state(for connector: BotConnector, provider: String) -> ConnectorState {
        if connector.isSkill { return .connected }
        if let hubState = onHub(connector) { return hubState }
        let claudeSide = onClaude(connector)
        if provider == "claude" || BotConnectors.bridged(connector) { return claudeSide }
        return onOpenCode(connector)
    }

    func label(for connector: BotConnector, provider: String) -> String {
        let state = state(for: connector, provider: provider)
        if state == .connected, provider != "claude", BotConnectors.bridged(connector) { return "Via Claude" }
        return state.label
    }

    /// Servers in either listing that aren't one of Theo's known connectors (a claude.ai connector added on the web, a
    /// local MCP server), so every server the engines see shows on the Connectors screen.
    func otherServers() -> [(name: String, engine: String, state: ConnectorState)] {
        let knownClaude = Set(BotConnectors.known.compactMap(\.claudeServer))
        let knownOpenCode = Set(BotConnectors.known.compactMap(\.openCodeServer))
        let fromClaude = claude.filter { !knownClaude.contains($0.key) }.map { (name: $0.key, engine: "Claude", state: $0.value) }
        let fromOpenCode = openCode.filter { !knownOpenCode.contains($0.key) && !(claude[$0.key] != nil) }.map { (name: $0.key, engine: "OpenCode", state: $0.value) }
        return (fromClaude + fromOpenCode).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "claude.ai Runway (runway.team)" as "Runway (runway.team)".
    static func displayName(_ server: String) -> String {
        server.hasPrefix("claude.ai ") ? String(server.dropFirst("claude.ai ".count)) : server
    }

    // MARK: Bots stuck on an app

    func block(of botID: String) -> Block? { blocks[botID] }

    /// The app this bot is waiting on, while that app still needs a sign-in.
    func blockingConnector(of botID: String) -> BotConnector? {
        guard let block = blocks[botID], block.failed != true, let connector = BotConnectors.known.first(where: { $0.id == block.connectorID }) else { return nil }
        // An app that dropped out of a turn waits until a turn or a recheck sees it again: the listing called it connected all along.
        if block.dropped == true { return connector }
        switch state(of: connector) {
        case .connected, .claudeOnly, .othersOnly: return nil
        default: return connector
        }
    }

    /// The app this bot reached for that wasn't answering, while it still isn't.
    func failedConnector(of botID: String) -> (connector: BotConnector, reason: String)? {
        guard let block = blocks[botID], block.failed == true, let connector = BotConnectors.known.first(where: { $0.id == block.connectorID }),
              case .failed(let reason) = state(of: connector) else { return nil }
        return (connector, reason)
    }

    /// Bots waiting on this connector, for its row ("Researcher is waiting on this").
    func botsWaiting(on connectorID: String) -> [String] {
        blocks.filter { $0.value.connectorID == connectorID }.map(\.key).sorted()
    }

    func setBlock(_ botID: String, connectorID: String, room: String?) {
        blocks[botID] = Block(connectorID: connectorID, at: Date(), room: room)
        save()
        BotsStore.shared.objectWillChange.send()
        if let bot = BotsStore.shared.bot(botID), let connector = BotConnectors.known.first(where: { $0.id == connectorID }) {
            BotAlerts.shared.needs(bot: bot, line: "Sign in to \(connector.name)")
        }
    }

    func clearBlock(of botID: String) {
        guard blocks[botID] != nil else { return }
        blocks[botID] = nil
        save()
        BotsStore.shared.objectWillChange.send()
    }

    /// The block was answered: its card stays in the chat as a folded line.
    func resolve(_ botID: String, card: String) {
        resolved[botID] = card
        clearBlock(of: botID)
    }

    /// One card per block, so a new block gets a new card.
    static func cardID(botID: String, block: Block) -> String {
        "signin:\(botID):\(block.connectorID):\(Int(block.at.timeIntervalSince1970))"
    }

    /// Words a reply uses when an app it reached for wasn't there for it.
    private static let stuckWords = ["sign in", "sign-in", "signed in", "log in", "logged in", "authenticat", "authoriz", "not connected", "isn't connected",
                                     "reconnect", "can't access", "cannot access", "couldn't access", "unable to access", "don't have access", "no access",
                                     "couldn't reach", "can't reach", "isn't answering", "not responding"]

    /// After a bot's turn: if it reached for one of its apps and that app needs a sign-in, the bot waits on it (yellow);
    /// if the app isn't answering, the run failed because of it (red). A bot that merely has the app stays as it was.
    func noteTurn(bot: NativeBot, answer: String, room: String) {
        let lower = answer.lowercased()
        guard Self.stuckWords.contains(where: lower.contains) else { return }
        // Nothing is known about the apps yet: find out first, then decide. Never block a bot on a guess.
        if lastChecked == nil {
            Task { [weak self] in
                await self?.refresh()
                if self?.lastChecked != nil { self?.noteTurn(bot: bot, answer: answer, room: room) }
            }
            return
        }
        let apps = Set(bot.apps + (bot.apps.contains("calendar") ? ["notion"] : []))
        for connector in BotConnectors.known where apps.contains(connector.id) && !connector.isSkill {
            let names = [connector.name.lowercased(), connector.id] + (connector.id == "drive" ? ["drive"] : [])
            guard names.contains(where: lower.contains) else { continue }
            switch state(of: connector) {
            case .needsSignIn, .missing:
                setBlock(bot.id, connectorID: connector.id, room: room)
            case .failed(let reason):
                blocks[bot.id] = Block(connectorID: connector.id, at: Date(), room: room, failed: true)
                save()
                BotsStore.shared.recordFailure(of: bot.id, reason: "Can't reach \(connector.name). " + ConnectorListing.plainReason(reason, app: connector.name))
            default:
                continue
            }
            return
        }
    }


    // MARK: Apps that drop out of a turn (ClickyCore `ConnectorTurnHealth`)

    /// Whether this bot's block is an app that dropped out of its turn (the card says "Reconnect", not "Sign in").
    func isDropped(_ botID: String) -> Bool { blocks[botID]?.dropped == true }

    /// "Reconnect Gmail" for an app that dropped out, "Sign in to Gmail" for one that wants a sign-in.
    func ask(of botID: String, _ connector: BotConnector) -> String {
        isDropped(botID) ? "Reconnect \(connector.name)" : "Sign in to \(connector.name)"
    }

    /// The bots each recheck is running for, so one bot never has two.
    private var rechecks: [String: Task<Void, Never>] = [:]

    /// The known app behind a Claude Code server name ("claude.ai Gmail"), or nil for the hub and Vello's own server.
    static func connector(forServer server: String) -> BotConnector? {
        BotConnectors.known.first { $0.claudeServer == server || $0.hub?.server == server }
    }

    /// A turn went ahead without some of its apps (they were still not connected after the relaunches, or their sign-in expired):
    /// the bot waits on the first of them, the owner gets "Reconnect Gmail", and Vello looks again on its own until it's back.
    func noteDrop(bot: NativeBot, servers: [String], needsSignIn: [String], room: String?) {
        let apps = servers.map(ConnectorTurnHealth.appName)
        guard let first = servers.compactMap(Self.connector(forServer:)).first else {
            BotAlerts.shared.needs(bot: bot, title: ConnectorTurnHealth.alertTitle(apps: apps),
                                   line: ConnectorTurnHealth.alertLine(botName: bot.name, apps: apps, signIn: needsSignIn.count == servers.count))
            return
        }
        if let existing = blocks[bot.id], existing.connectorID == first.id, existing.dropped == true {
            // Already waiting on it: the alert stands, and the recheck is already running.
        } else {
            blocks[bot.id] = Block(connectorID: first.id, at: Date(), room: room, dropped: true)
            save()
            BotsStore.shared.objectWillChange.send()
            BotAlerts.shared.needs(bot: bot, title: ConnectorTurnHealth.alertTitle(apps: apps),
                                   line: ConnectorTurnHealth.alertLine(botName: bot.name, apps: apps, signIn: needsSignIn.count == servers.count))
        }
        startRecheck(botID: bot.id, server: servers.first { Self.connector(forServer: $0)?.id == first.id } ?? servers[0])
    }

    /// A turn's start line showed the servers' states: a dropped app that is connected again lets its bot go.
    func noteServers(botID: String, servers: [String: ConnectorTurnHealth.ServerState]) {
        guard let block = blocks[botID], block.dropped == true, let connector = BotConnectors.known.first(where: { $0.id == block.connectorID }) else { return }
        let names = [connector.claudeServer, connector.hub?.server].compactMap { $0 }
        guard names.contains(where: { servers[$0] == .connected }) else { return }
        back(botID: botID, connector: connector, carryOn: false)
    }

    /// The app is back: the card folds, the owner hears it, and the bot (when a recheck found it, not its own turn) carries on.
    private func back(botID: String, connector: BotConnector, carryOn: Bool) {
        guard let block = blocks[botID], block.dropped == true else { return }
        rechecks[botID]?.cancel()
        rechecks[botID] = nil
        let card = Self.cardID(botID: botID, block: block)
        let bot = BotsStore.shared.bot(botID)
        PixelCardFolds.shared.fold(card, did: "\(connector.name) is back", about: bot.map { "\($0.name) can use it again" })
        resolve(botID, card: card)
        if let bot { BotAlerts.shared.done(bot: bot, title: "\(connector.name) is back", line: "\(bot.name) can use it again.") }
        guard carryOn, bot != nil else { return }
        let request = BotsStore.shared.conversation(botID).messages.last(where: { $0.author == "user" }).map { BotsStore.firstLine($0.text) }
        BotsStore.shared.send("\(connector.name) is connected again. Carry on with what waited on it" + (request.map { ": \($0)" } ?? "."), to: botID)
    }

    /// Looks again on its own (ClickyCore `ConnectorTurnHealth.recheckWaits`: soon, then less often, for about an hour) by starting
    /// Claude Code and reading only its start line, which costs nothing: the start is stopped before any model is asked.
    private func startRecheck(botID: String, server: String) {
        guard rechecks[botID] == nil else { return }
        rechecks[botID] = Task { [weak self] in
            for wait in ConnectorTurnHealth.recheckWaits {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self, self.blocks[botID]?.dropped == true else { return }
                guard let states = await BotRunner.probeClaudeServers() else { continue }
                if states[server] == .connected, let block = self.blocks[botID],
                   let connector = BotConnectors.known.first(where: { $0.id == block.connectorID }) {
                    self.back(botID: botID, connector: connector, carryOn: true)
                    return
                }
            }
            self?.rechecks[botID] = nil
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(try? JSONEncoder().encode(lastConnected), forKey: Self.lastConnectedKey)
        defaults.set(try? JSONEncoder().encode(blocks), forKey: Self.blocksKey)
    }

    /// Sign in to an app for the bots that use it: claude.ai connectors are signed in on the web; an OpenCode server signs
    /// in through OpenCode itself. In the test profile the action is recorded instead (no browser tab on the owner's screen).
    func signIn(_ connector: BotConnector, forBot bot: NativeBot?) async -> String {
        // A hub app signs in inside Theo: the hub opens the provider's page in the browser and waits for it to come back.
        if let record = hubRecord(of: connector) {
            if record.signsInWithBrowser {
                do {
                    let status = try await ConnectorHub.signIn(record.id) { url in TheoOpen.url(url) }
                    return status == "connected" ? "Signed in to \(record.name)." : "\(record.name) still isn't connected (\(status)). Try again from Connectors."
                } catch {
                    return error.localizedDescription
                }
            }
            if record.isComposio { return "Composio needs your API key: paste it on Composio's row in Vello's Connectors page." }
            if record.takesPastedToken { return "\(record.name) takes a token: paste it in Vello's Connectors page." }
            if !record.isClaudeAccount { return "\(record.name) needs no sign-in. Try again from Connectors." }
        }
        let onOpenCode = bot.map { $0.provider == "opencode" } ?? false
        if onOpenCode, connector.openCodeURL != nil {
            if TheoProfile.isTest {
                TheoOpen.record("opencode mcp auth \(connector.openCodeServer ?? connector.id)")
                return "Signing in to \(connector.name) in OpenCode. Finish in your browser."
            }
            return await BotConnectors.addToOpenCode(connector)
        }
        BotConnectors.openClaudeConnectors()
        return "claude.ai's connector page is open. Sign in to \(connector.name) there; Vello checks again when you come back."
    }
}

// MARK: - Alerts

/// One alert per ask or failure: the face, "<Bot> needs you" or "<Bot> failed", one sentence and the card's buttons. They
/// collect here for the menu bar panel and Home; outside the test profile a small panel also shows at the top right.
@MainActor
final class BotAlerts: ObservableObject {
    static let shared = BotAlerts()

    struct Alert: Identifiable, Equatable {
        let id = UUID()
        let botID: String
        let state: PixelState
        let title: String
        let line: String
        let at = Date()
    }

    @Published private(set) var recent: [Alert] = []
    /// Settings: alerts on or off (on by default).
    static let enabledKey = "theo.alerts.enabled"

    func failed(bot: NativeBot, reason: String) {
        raise(Alert(botID: bot.id, state: .failed, title: "\(bot.name) failed", line: BotFailureRecord(reason: reason).firstSentence + "."))
    }

    func needs(bot: NativeBot, line: String) {
        raise(Alert(botID: bot.id, state: .needs, title: "\(bot.name) needs you", line: line))
    }

    /// Shopping: "Pay ₹211 for your Instamart order" while the QR waits, then "Order placed" (Shopping/ShoppingCheckoutCard.swift).
    func needs(bot: NativeBot, title: String, line: String) {
        raise(Alert(botID: bot.id, state: .needs, title: title, line: line))
    }

    func done(bot: NativeBot, title: String, line: String) {
        // The payment it asked for is settled, so its "needs you" goes.
        recent.removeAll { $0.botID == bot.id && $0.state == .needs }
        raise(Alert(botID: bot.id, state: .done, title: title, line: line))
    }

    func dismiss(_ alert: Alert) {
        recent.removeAll { $0.id == alert.id }
        BotAlertPanel.shared.update()
    }

    private func raise(_ alert: Alert) {
        // One per bot and kind: a newer one replaces the older.
        recent.removeAll { $0.botID == alert.botID && $0.state == alert.state }
        recent.insert(alert, at: 0)
        recent = Array(recent.prefix(6))
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        BotAlertPanel.shared.update()
    }
}
