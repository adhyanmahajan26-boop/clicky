//
//  CLIPrompts.swift
//  leanring-buddy
//
//  The one-time nudge when the CLI watcher finds a coding agent outdated, or installed but signed out: a small card in
//  Home's Needs you lane with Update / Connect and Not now. Each shows once per harness and version (remembered in
//  `v4.models.promptsShown`, ClickyCore `CLIPromptMemory`), stays for the rest of that run unless answered, and is never
//  back on the next launch. The same two findings go into the health check (`BotsStore.doctorFindings`).
//

import ClickyCore
import Combine
import SwiftUI

struct CLIPrompt: Identifiable, Equatable {
    let id: String
    let harness: String
    let state: ModelPickerSourceState

    var json: [String: Any] {
        ["id": id, "harness": harness, "state": state.key, "word": state.word, "button": buttonTitle]
    }

    var buttonTitle: String {
        if case .needsUpdate(_, let latest) = state { return "Update to \(latest)" }
        return "Connect"
    }
}

@MainActor
enum CLIPrompts {
    /// Shown on an earlier launch (or answered): never again.
    private static var shownBefore: Set<String> { Set(UserDefaults.standard.stringArray(forKey: CLIPromptMemory.defaultsKey) ?? []) }
    /// First shown in this run and not answered yet: they stay up until Vello quits.
    private static var showingThisRun: Set<String> = []
    private static var answeredThisRun: Set<String> = []

    static func pending() -> [CLIPrompt] {
        let center = HarnessCenter.shared
        let before = shownBefore
        return HarnessCatalog.all.compactMap { info -> CLIPrompt? in
            guard info.id != "t3", center.hasStatus(for: info.id), center.status(for: info.id).installed else { return nil }
            let state = ModelPickerSources.harnessState(info.id)
            guard let key = CLIPromptMemory.key(harness: info.id, state: state), !answeredThisRun.contains(key) else { return nil }
            guard !before.contains(key) || showingThisRun.contains(key) else { return nil }
            return CLIPrompt(id: key, harness: info.id, state: state)
        }
    }

    /// Called when a card appears: from now on it won't come back on a later launch.
    static func markShown(_ prompt: CLIPrompt) {
        guard !showingThisRun.contains(prompt.id) else { return }
        showingThisRun.insert(prompt.id)
        var shown = shownBefore
        shown.insert(prompt.id)
        UserDefaults.standard.set(Array(shown).sorted(), forKey: CLIPromptMemory.defaultsKey)
    }

    static func answer(_ prompt: CLIPrompt) {
        answeredThisRun.insert(prompt.id)
        markShown(prompt)
        CLIWatcher.shared.objectWillChange.send()
    }
}

/// The cards in Home's Needs you lane.
struct CLIPromptCards: View {
    @ObservedObject private var center = HarnessCenter.shared
    @ObservedObject private var watcher = CLIWatcher.shared

    var body: some View {
        ForEach(CLIPrompts.pending()) { prompt in
            card(prompt).onAppear { CLIPrompts.markShown(prompt) }
        }
    }

    private func card(_ prompt: CLIPrompt) -> some View {
        let label = HarnessCatalog.label(prompt.harness)
        let question: String
        let detail: String
        switch prompt.state {
        case .needsUpdate(let installed, let latest):
            question = "\(label) \(latest) is out"
            detail = "You have \(installed). Updating brings its newest models into every model picker as soon as it finishes."
        default:
            question = "Connect your \(label) subscription?"
            detail = "\(label) is on this Mac but signed out, so its models can't be picked. Sign in once in a terminal here."
        }
        return PixelCard(tone: .needs, lead: .app(symbol: "terminal", state: .needs), name: label, context: "Models",
                         question: question, detail: detail,
                         buttons: [
                            PixelCardButton(title: prompt.buttonTitle, primary: true) {
                                CLIPrompts.answer(prompt)
                                ModelPickerActions.perform(for: prompt.harness, kind: .subscription, state: prompt.state)
                            },
                            PixelCardButton(title: "Not now", plain: true) { CLIPrompts.answer(prompt) },
                         ])
    }
}

extension BotsStore {
    /// The watcher's two findings for the health check: an outdated CLI and an installed one that's signed out.
    func modelSourceFindings(skipping engines: Set<String>) -> [TheoDoctorFinding] {
        let center = HarnessCenter.shared
        var findings: [TheoDoctorFinding] = []
        for info in HarnessCatalog.all where info.id != "t3" && center.hasStatus(for: info.id) && center.status(for: info.id).installed {
            let label = HarnessCatalog.label(info.id)
            switch ModelPickerSources.harnessState(info.id) {
            case .needsUpdate(let installed, let latest):
                let fix = CLIWatcher.shared.updateCommand(for: info.id).map { "Run `\($0)`, or use Update in any model picker." } ?? "Update it the way you installed it."
                findings.append(.init(.warn, "\(label) version", "\(installed) is installed and \(latest) is out. \(fix)"))
            case .signedOut where !engines.contains(info.id):
                findings.append(.init(.warn, label, "Installed but signed out, so its models can't be picked. Connect it from any model picker or Settings › Harnesses."))
            default: break
            }
        }
        return findings
    }
}
