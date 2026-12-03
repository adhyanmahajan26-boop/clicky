//
//  ModelPickerTestCommands.swift
//  leanring-buddy
//
//  Test-profile inbox commands for the model picker and the CLI watcher (Tools/tests/model_picker.py):
//  modelPicker {action: open|close|state|search|pick, where, query, id, bot}
//    open: opens the picker named by `where` ("composer", "botSettings", "brain:<title>", "newBot") without a click.
//    state: the open picker's groups (or, closed, what a bot's picker would list) with rows, tags, New marks and states.
//    search: types `query` into the open picker. pick: picks `id` ("<group>|<model>") as a click would.
//  cliWatcher {action: state|tick|prompts}: tick runs one watcher pass now (and reads the registry when the test profile
//  set `test.cliWatcher.registryBase`); prompts lists the one-time Update / Connect cards waiting.
//

import ClickyCore
import Foundation

@MainActor
enum ModelPickerTestCommands {
    static func run(_ name: String, _ command: [String: Any]) async -> Any {
        name == "cliWatcher" ? await cliWatcher(command) : await modelPicker(command)
    }

    private static func cliWatcher(_ command: [String: Any]) async -> Any {
        let watcher = CLIWatcher.shared
        switch command["action"] as? String ?? "state" {
        case "tick":
            let changed = await watcher.tick(forceRegistry: command["forceRegistry"] as? Bool ?? true)
            // Let a re-check started by the pass finish, so the state below is the one after it.
            for _ in 0..<60 where !HarnessCenter.shared.checking.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            var state = watcher.testState
            state["changed"] = changed
            state["prompts"] = CLIPrompts.pending().map(\.json)
            return state
        case "prompts":
            return ["prompts": CLIPrompts.pending().map(\.json)]
        default:
            var state = watcher.testState
            state["prompts"] = CLIPrompts.pending().map(\.json)
            return state
        }
    }

    private static func modelPicker(_ command: [String: Any]) async -> Any {
        let probe = ModelPickerProbe.shared
        let place = command["where"] as? String ?? "composer"
        switch command["action"] as? String ?? "state" {
        case "open":
            probe.query = command["query"] as? String ?? ""
            probe.requestedOpen = place
            for _ in 0..<40 where probe.openWhere != place { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 300_000_000)
        case "showBotSettings":
            // The bot's settings column, where bot settings' pickers are (the chat's Settings button does the same).
            NotificationCenter.default.post(name: .theoShowBotSettings, object: nil)
            try? await Task.sleep(nanoseconds: 600_000_000)
        case "close":
            probe.requestedOpen = "close:\(probe.openWhere ?? place)"
            for _ in 0..<20 where probe.openWhere != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        case "search":
            probe.query = command["query"] as? String ?? ""
            try? await Task.sleep(nanoseconds: 400_000_000)
        case "pick":
            guard let id = command["id"] as? String, let bar = id.firstIndex(of: "|") else { return ["error": "id needed: <group>|<model>"] }
            guard let pick = probe.pick else { return ["error": "no picker open"] }
            pick(String(id[..<bar]), String(id[id.index(after: bar)...]))
            try? await Task.sleep(nanoseconds: 300_000_000)
        default: break
        }
        return state(command)
    }

    private static func state(_ command: [String: Any]) -> [String: Any] {
        let probe = ModelPickerProbe.shared
        var groups = probe.shownGroups
        if probe.openWhere == nil {
            // Closed: what a bot's picker would list.
            let bot = (command["bot"] as? String).flatMap { BotsStore.shared.bot($0) } ?? BotsStore.shared.bots.first
            CLIWatcher.shared.recordSeen()
            groups = ModelPickerCatalog.build(sources: ModelPickerSources.forBots(forPrimaryBot: bot?.primary ?? false, currentEngine: bot?.provider ?? "",
                                                                                currentModel: bot?.model ?? ""),
                                              seen: CLIWatcher.shared.seen, now: Date(), currentSource: bot?.provider, currentModel: bot?.model)
            groups = ModelPickerCatalog.filter(groups, query: command["query"] as? String ?? "")
        }
        return ["open": probe.openWhere ?? NSNull(), "query": probe.query, "groups": groups.map(json)]
    }

    static func json(_ group: ModelPickerGroup) -> [String: Any] {
        ["id": group.id, "label": group.label, "kind": group.kind.rawValue, "state": group.state.key, "stateWord": group.state.word,
         "rows": group.rows.map { row in
             ["id": row.id, "model": row.modelID, "label": row.label, "tags": row.tags, "isNew": row.isNew, "isCurrent": row.isCurrent] as [String: Any]
         }]
    }
}
