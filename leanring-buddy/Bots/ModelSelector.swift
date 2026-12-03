//
//  ModelSelector.swift
//  leanring-buddy
//
//  The one model picker. `ModelPickerPopover` is a command-palette list: a search field (focused on open), then every
//  subscription, API key and local server as a group (logo, name, a small state word) with its models (label, quiet
//  capability tags, "New" for a week after a model first appears on this Mac, a check on the current one), and an inline
//  Install / Connect / Update row for a source that needs one, which opens the harness's own terminal only on the
//  owner's click. Arrows move, Return picks, Esc closes. The rules (grouping, search, New, states) are ClickyCore
//  `ModelPickerCatalog`; the lists stay where they were (`BotModels` / `HarnessCenter` for bots, `BrainCatalog` for
//  Pointer Assistant) and are adapted here by `ModelPickerSources`.
//
//  Used by the composer's chip (`ModelSelectorChip`), bot settings, `BrainModelPicker` (Pointer Assistant's models, call
//  settings, Vello's inspector, the setup guide) and the new bot sheet. Test inbox: `modelPicker` (ModelPickerProbe).
//

import AppKit
import ClickyCore
import Combine
import SwiftUI

extension BotModels {
    /// The effort levels a bot on `engine` with `model` can pick; empty when it has no effort setting.
    static func efforts(for engine: String, model: String) -> [String] {
        ModelEffort.levels(engine: engine, model: model, engineListed: HarnessCenter.shared.efforts(for: engine, model: model))
    }
}

// MARK: - Sources

@MainActor
enum ModelSelectorSources {
    /// The logo asset for an engine: a key's provider logo, else the harness's own.
    static func logoID(for engine: String) -> String {
        engine.hasPrefix("api:") ? String(engine.dropFirst(4)) : engine
    }
}

/// Adapts the app's model lists into the picker's sources.
@MainActor
enum ModelPickerSources {
    /// A harness's state, with its version advice folded in.
    static func harnessState(_ harness: String) -> ModelPickerSourceState {
        let center = HarnessCenter.shared
        let status = center.status(for: harness)
        let brain = BrainSourceState.of(checked: center.hasStatus(for: harness), installed: status.installed,
                                        loggedIn: status.loggedIn, account: status.account, usesAPIKey: center.usesAPIKey(harness))
        return ModelPickerSourceState.fold(brain: brain, advice: CLIWatcher.shared.advice(for: harness))
    }

    /// Every bot engine and, unless `includeKeys` is off, every key a bot may use. `currentEngine` / `currentModel` keep a
    /// removed key or an unlisted model in sight.
    static func forBots(forPrimaryBot: Bool, currentEngine: String, currentModel: String,
                        engines: [HarnessInfo] = HarnessCatalog.botEngines, includeKeys: Bool = true) -> [ModelPickerSourceInput] {
        var sources = engines.map { info -> ModelPickerSourceInput in
            let ids = BotModels.list(for: info.id, current: info.id == currentEngine ? currentModel : "")
            let models = ids.map { (id: $0, label: BotModels.label($0, on: info.id)) }
            let efforts = Dictionary(ids.map { ($0, HarnessCenter.shared.efforts(for: info.id, model: $0)) }, uniquingKeysWith: { first, _ in first })
            return ModelPickerSourceInput(id: info.id, label: info.label, logoID: info.id, kind: .subscription,
                                          state: harnessState(info.id), models: models, effortsByModel: efforts)
        }
        guard includeKeys else { return sources }
        let keys = ProviderKeys.shared
        for provider in keys.usableChatProviders(for: forPrimaryBot ? .theo : .bots) {
            let engine = "api:\(provider.id)"
            let ids = BotModels.list(for: engine, current: engine == currentEngine ? currentModel : "")
            sources.append(ModelPickerSourceInput(id: engine, label: provider.label, logoID: provider.id,
                                                  kind: provider.group == .local ? .localServer : .apiKey,
                                                  state: .ready(caption: keys.maskedPreview(for: provider.id).map { "Key \($0)" } ?? "On your API key"),
                                                  models: ids.map { (id: $0, label: $0) }))
        }
        // A bot left on a key that's since been removed still shows where it is.
        if currentEngine.hasPrefix("api:"), !sources.contains(where: { $0.id == currentEngine }) {
            sources.append(ModelPickerSourceInput(id: currentEngine, label: HarnessCatalog.label(currentEngine), logoID: logoIDFor(currentEngine),
                                                  kind: .apiKey, state: .signedOut, models: currentModel.isEmpty ? [] : [(id: currentModel, label: currentModel)]))
        }
        return sources
    }

    private static func logoIDFor(_ engine: String) -> String { ModelSelectorSources.logoID(for: engine) }

    /// Pointer Assistant's brains (`BrainCatalog`): the four command-line agents and, unless `claudeOnly`, each key.
    /// Row ids are plain model ids; `brainSetting(group:model:)` turns a pick back into the saved setting.
    static func forBrain(claudeOnly: Bool, current setting: String) -> [ModelPickerSourceInput] {
        let catalog = BrainCatalog.shared
        var sources = (claudeOnly ? [BrainProvider.claude] : BrainProvider.allCases).map { provider -> ModelPickerSourceInput in
            let ids = catalog.models[provider] ?? []
            let models = ids.map { (id: $0, label: catalog.label(for: BrainModel(provider: provider, modelIdentifier: $0).setting)) }
            return ModelPickerSourceInput(id: provider.rawValue, label: HarnessCatalog.label(provider.rawValue), logoID: provider.rawValue,
                                          kind: .subscription, state: harnessState(provider.rawValue), models: models, engine: provider.rawValue)
        }
        if !claudeOnly {
            let keys = ProviderKeys.shared
            for provider in keys.usableChatProviders(for: .clicky) {
                sources.append(ModelPickerSourceInput(id: "api:\(provider.id)", label: provider.label, logoID: provider.id,
                                                      kind: provider.group == .local ? .localServer : .apiKey,
                                                      state: .ready(caption: "On your API key"),
                                                      models: keys.models(for: provider).map { (id: $0, label: $0) }))
            }
        }
        // A saved choice no list has any more stays in sight under its own source.
        let (group, model) = brainCurrent(setting)
        if let index = sources.firstIndex(where: { $0.id == group }), !sources[index].models.contains(where: { $0.id == model }), !model.isEmpty {
            let source = sources[index]
            sources[index] = ModelPickerSourceInput(id: source.id, label: source.label, logoID: source.logoID, kind: source.kind, state: source.state,
                                                    models: [(id: model, label: catalog.label(for: setting))] + source.models, engine: source.engine)
        }
        return sources
    }

    /// (group, model) for a saved brain setting.
    static func brainCurrent(_ setting: String) -> (String, String) {
        let model = BrainModel(setting: setting)
        if model.provider == .api {
            let parts = model.modelIdentifier.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 ? ("api:\(parts[0])", parts[1]) : ("api:", model.modelIdentifier)
        }
        return (model.provider.rawValue, model.modelIdentifier)
    }

    static func brainSetting(group: String, model: String) -> String {
        if group.hasPrefix("api:") { return BrainModel(provider: .api, modelIdentifier: "\(group.dropFirst(4))/\(model)").setting }
        return BrainModel(provider: BrainProvider(rawValue: group) ?? .claude, modelIdentifier: model).setting
    }
}

// MARK: - Test probe

/// The open picker, for the test inbox: which one, what it lists, and a way to type and pick without a click.
@MainActor
final class ModelPickerProbe: ObservableObject {
    static let shared = ModelPickerProbe()
    /// Which picker should be open ("composer", "botSettings", "brain:<title>", "newBot", …). Pickers open when it names them.
    @Published var requestedOpen: String?
    @Published var query = ""
    /// What the open picker shows now, and its pick.
    var openWhere: String?
    var shownGroups: [ModelPickerGroup] { groupsNow?() ?? [] }
    /// The open picker's groups as they are now (its lists can change while it's open).
    var groupsNow: (() -> [ModelPickerGroup])?
    var pick: ((String, String) -> Void)?
}

// MARK: - The terminal, in a window of its own

/// Opens a harness's install / sign-in / update terminal in a small window, so a picker inside a popover can start it.
@MainActor
enum HarnessTerminalWindow {
    private static var window: NSWindow?

    static func show(_ task: HarnessTerminalTask) {
        // The test profile's CLIs are the real ones: only a fake one may be signed in, out or updated.
        if TheoProfile.isTest, task.kind != .install, HarnessCatalog.executable(for: task.info.id)?.path.contains("/fake-bin/") != true {
            print("🔭 Model picker: would open \(task.title) (\(task.commandLine))")
            return
        }
        window?.close()
        let hosting = NSHostingController(rootView: HarnessTerminalSheet(task: task) { HarnessTerminalWindow.close() }.frame(minWidth: 620, minHeight: 440))
        let made = NSWindow(contentViewController: hosting)
        made.title = task.title
        made.styleMask = [.titled, .closable, .resizable]
        made.isReleasedWhenClosed = false
        made.center()
        made.makeKeyAndOrderFront(nil)
        window = made
    }

    static func close() {
        window?.close()
        window = nil
    }
}

// MARK: - The popover

/// The effort row under the list, for the chosen model.
struct ModelPickerEffort {
    let levels: [String]
    let selection: String?
    let choose: (String?) -> Void
}

struct ModelPickerPopover: View {
    /// Which picker this is, for the test inbox.
    let place: String
    let makeSources: () -> [ModelPickerSourceInput]
    let currentSource: String?
    let currentModel: String?
    /// The saved model may be typed for a source that lists none (Gemini CLI, T3 Code).
    var allowsTyping = true
    var effort: ModelPickerEffort?
    /// Extra switches under the effort row (the composer's Thinking and Fast mode).
    var accessory: AnyView?
    var footerTitle: String?
    var footerAction: (() -> Void)?
    let onPick: (String, String) -> Void
    let close: () -> Void

    @ObservedObject private var center = HarnessCenter.shared
    @ObservedObject private var keys = ProviderKeys.shared
    @ObservedObject private var catalog = BrainCatalog.shared
    @ObservedObject private var watcher = CLIWatcher.shared
    @ObservedObject private var probe = ModelPickerProbe.shared
    @State private var query = ""
    @State private var highlighted: String?
    @State private var hovered: String?
    @FocusState private var searchFocused: Bool

    /// One selectable line: a model, a typed model, or a source's Install / Connect / Update.
    private enum Item: Identifiable {
        case model(ModelPickerRow)
        case typed(group: String, text: String)
        case action(ModelPickerGroup)
        var id: String {
            switch self {
            case .model(let row): return "m:\(row.id)"
            case .typed(let group, let text): return "t:\(group)|\(text)"
            case .action(let group): return "a:\(group.id)"
            }
        }
    }

    private var allGroups: [ModelPickerGroup] {
        ModelPickerCatalog.build(sources: makeSources(), seen: watcher.seen, now: Date(), currentSource: currentSource, currentModel: currentModel)
    }

    private func items(for group: ModelPickerGroup, typing: String) -> [Item] {
        var items: [Item] = []
        if needsAction(group) { items.append(.action(group)) }
        if group.state.isUsable || group.id == currentSource {
            items += group.rows.map { .model($0) }
            if allowsTyping, group.kind == .subscription, group.rows.isEmpty || !typing.isEmpty && group.id == currentSource && group.rows.isEmpty {
                items.append(.typed(group: group.id, text: typing))
            }
        }
        return items
    }

    private func needsAction(_ group: ModelPickerGroup) -> Bool {
        switch group.state {
        case .notInstalled, .signedOut, .needsUpdate: return true
        default: return false
        }
    }

    private var shown: [(group: ModelPickerGroup, items: [Item])] {
        let filtered = ModelPickerCatalog.filter(allGroups, query: query)
        var result = filtered.map { (group: $0, items: items(for: $0, typing: query)) }
        // A source with no list of its own takes whatever is typed.
        if allowsTyping, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            for group in allGroups where group.rows.isEmpty && group.kind == .subscription && group.state.isUsable && !result.contains(where: { $0.group.id == group.id }) {
                result.append((group: group, items: [.typed(group: group.id, text: query)]))
            }
        }
        return result.filter { !$0.items.isEmpty }
    }

    var body: some View {
        let sections = shown
        let flat = sections.flatMap(\.items)
        VStack(spacing: 0) {
            searchField(flat: flat)
            RowDivider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if sections.isEmpty {
                            Text("No models match \u{201C}\(query)\u{201D}.").font(TheoType.caption).foregroundColor(DS.Colors.textTertiary)
                                .padding(.horizontal, 14).padding(.vertical, 18)
                        }
                        ForEach(sections, id: \.group.id) { section in
                            groupHeader(section.group)
                            ForEach(section.items) { item in
                                itemRow(item).id(item.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
                .onChange(of: highlighted) { _, id in
                    guard let id else { return }
                    withAnimation(DS.Motion.hover) { reader.scrollTo(id, anchor: .center) }
                }
            }
            .frame(maxHeight: 360)
            if let effort, !effort.levels.isEmpty {
                RowDivider()
                HStack(spacing: 10) {
                    Text("Effort").font(TheoType.label).foregroundColor(DS.Colors.textTertiary).fixedSize()
                    EffortSegments(levels: effort.levels, selection: effort.selection, choose: effort.choose)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            if let accessory {
                RowDivider()
                accessory.padding(.horizontal, 12).padding(.vertical, 8)
            }
            if let footerTitle, let footerAction {
                RowDivider()
                Button {
                    close()
                    footerAction()
                } label: {
                    HStack {
                        Text(footerTitle).font(TheoType.caption)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.system(size: 10))
                    }
                    .foregroundColor(DS.Colors.textSecondary).padding(.horizontal, 14).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerCursor()
            }
        }
        .frame(width: 400)
        .background(DS.Colors.surface1)
        .onAppear {
            catalog.load()
            center.refresh()
            watcher.recordSeen()
            query = probe.openWhere == nil ? "" : probe.query
            highlighted = flat.first { if case .model(let row) = $0 { return row.isCurrent } else { return false } }?.id ?? flat.first?.id
            searchFocused = true
            registerProbe()
        }
        .onChange(of: query) { _, _ in
            highlighted = shown.flatMap(\.items).first?.id
            registerProbe()
        }
        .onChange(of: probe.query) { _, typed in if probe.openWhere == place, typed != query { query = typed } }
        .onDisappear {
            if probe.openWhere == place { probe.openWhere = nil; probe.pick = nil; probe.groupsNow = nil }
        }
        .onExitCommand { close() }
    }

    private func registerProbe() {
        probe.openWhere = place
        let typed = query
        probe.groupsNow = { [makeSources, currentSource, currentModel] in
            ModelPickerCatalog.filter(ModelPickerCatalog.build(sources: makeSources(), seen: CLIWatcher.shared.seen, now: Date(),
                                                               currentSource: currentSource, currentModel: currentModel), query: typed)
        }
        probe.pick = { group, model in
            onPick(group, model)
        }
    }

    // MARK: Search

    private func searchField(flat: [Item]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundColor(DS.Colors.textTertiary)
            TextField("Search models", text: $query)
                .textFieldStyle(.plain).font(TheoType.body).foregroundColor(DS.Colors.textPrimary)
                .focused($searchFocused)
                .onSubmit { if let item = flat.first(where: { $0.id == highlighted }) ?? flat.first { activate(item) } }
                .onKeyPress(.downArrow) { move(1, in: flat); return .handled }
                .onKeyPress(.upArrow) { move(-1, in: flat); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain).pointerCursor().help("Clear")
            }
        }
        .padding(.horizontal, 14).frame(height: 42)
    }

    private func move(_ step: Int, in flat: [Item]) {
        guard !flat.isEmpty else { return }
        let index = flat.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : flat.count)
        highlighted = flat[max(0, min(flat.count - 1, index + step))].id
    }

    // MARK: Rows

    private func groupHeader(_ group: ModelPickerGroup) -> some View {
        HStack(spacing: 7) {
            BrandLogo(id: group.logoID, name: group.label, size: 14, plain: true)
            Text(group.label).font(.system(size: 12, weight: .semibold)).foregroundColor(DS.Colors.textSecondary).lineLimit(1)
            Text(group.state.word).font(.system(size: 11)).lineLimit(1)
                .foregroundColor(group.state.isUsable && !isOutdated(group) ? DS.Colors.textTertiary : DS.Colors.warningText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 4)
    }

    private func isOutdated(_ group: ModelPickerGroup) -> Bool {
        if case .needsUpdate = group.state { return true }
        return false
    }

    @ViewBuilder private func itemRow(_ item: Item) -> some View {
        let isHighlighted = highlighted == item.id || hovered == item.id
        Button { activate(item) } label: {
            HStack(spacing: 8) {
                switch item {
                case .model(let row):
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(DS.Colors.textPrimary)
                        .frame(width: 12).opacity(row.isCurrent ? 1 : 0)
                    Text(row.label).font(.system(size: 13, weight: row.isCurrent ? .semibold : .regular)).foregroundColor(DS.Colors.textPrimary).lineLimit(1)
                    if row.isNew { newTag }
                    Spacer(minLength: 6)
                    ForEach(row.tags, id: \.self) { tag in quietTag(tag) }
                case .typed(_, let text):
                    Image(systemName: text.isEmpty ? "circle.dashed" : "keyboard").font(.system(size: 10)).foregroundColor(DS.Colors.textTertiary).frame(width: 12)
                    Text(text.isEmpty ? "Its own default model" : "Use \u{201C}\(text)\u{201D}").font(.system(size: 13)).foregroundColor(DS.Colors.textPrimary).lineLimit(1)
                    Spacer(minLength: 0)
                case .action(let group):
                    Image(systemName: actionSymbol(group)).font(.system(size: 11, weight: .semibold)).foregroundColor(DS.Colors.warningText).frame(width: 12)
                    Text(actionTitle(group)).font(.system(size: 13, weight: .medium)).foregroundColor(DS.Colors.textPrimary).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(actionHint(group)).font(.system(size: 11)).foregroundColor(DS.Colors.textTertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous).fill(isHighlighted ? DS.Colors.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { inside in
            withAnimation(DS.Motion.hover) { hovered = inside ? item.id : (hovered == item.id ? nil : hovered) }
        }
        .help(help(for: item))
    }

    private var newTag: some View {
        Text("New").font(.system(size: 10, weight: .semibold)).foregroundColor(DS.Colors.accentText)
            .padding(.horizontal, 6).frame(height: 16)
            .background(Capsule().fill(DS.Colors.accentSoft))
    }

    private func quietTag(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundColor(DS.Colors.textTertiary)
            .padding(.horizontal, 5).frame(height: 16)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(DS.Colors.borderSubtle))
    }

    private func help(for item: Item) -> String {
        switch item {
        case .model(let row): return row.hint ?? row.modelID
        case .typed: return "Saved as typed"
        case .action(let group): return actionHint(group)
        }
    }

    private func actionTitle(_ group: ModelPickerGroup) -> String {
        switch group.state {
        case .notInstalled: return "Install \(group.label)"
        case .signedOut: return group.kind == .subscription ? "Connect your \(group.label) subscription" : "Add a key for \(group.label)"
        case .needsUpdate(_, let latest): return "Update to \(latest)"
        default: return ""
        }
    }

    private func actionHint(_ group: ModelPickerGroup) -> String {
        switch group.state {
        case .notInstalled: return "Opens its installer"
        case .signedOut: return group.kind == .subscription ? "Sign in in a terminal" : "Settings › API keys"
        case .needsUpdate(let installed, _): return "You have \(installed)"
        default: return ""
        }
    }

    private func actionSymbol(_ group: ModelPickerGroup) -> String {
        switch group.state {
        case .notInstalled: return "arrow.down.circle"
        case .signedOut: return "person.crop.circle.badge.plus"
        default: return "arrow.up.circle"
        }
    }

    private func activate(_ item: Item) {
        switch item {
        case .model(let row):
            onPick(row.groupID, row.modelID)
        case .typed(let group, let text):
            onPick(group, text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .action(let group):
            close()
            ModelPickerActions.perform(for: group.id, kind: group.kind, state: group.state)
        }
    }
}

/// What an Install / Connect / Update row does: the harness's own terminal, or Settings for a key.
@MainActor
enum ModelPickerActions {
    static func perform(for source: String, kind: ModelPickerSourceInput.Kind, state: ModelPickerSourceState) {
        guard kind == .subscription, let info = HarnessCatalog.info(source) else {
            TheoSettingsWindowController.show(section: .keys)
            return
        }
        switch state {
        case .notInstalled: HarnessTerminalWindow.show(.install(info))
        case .signedOut: HarnessTerminalWindow.show(.signIn(info))
        case .needsUpdate:
            if let command = CLIWatcher.shared.updateCommand(for: source) {
                HarnessTerminalWindow.show(.update(info, command: command))
            } else {
                TheoSettingsWindowController.show(section: .coding)
            }
        default: break
        }
    }
}

// MARK: - Buttons that open it

/// A settings-row button showing the current choice; opens the picker below it.
struct ModelPickerButton: View {
    let place: String
    let logoID: String?
    let title: String
    var maxWidth: CGFloat? = 260
    let makeSources: () -> [ModelPickerSourceInput]
    let currentSource: String?
    let currentModel: String?
    var allowsTyping = true
    var effort: ModelPickerEffort?
    var footerTitle: String?
    var footerAction: (() -> Void)?
    let onPick: (String, String) -> Void

    @ObservedObject private var probe = ModelPickerProbe.shared
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                if let logoID { BrandLogo(id: logoID, name: title, size: 14, plain: true) }
                Text(title).font(TheoType.body).foregroundColor(DS.Colors.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(DS.Colors.textTertiary)
            }
            .padding(.horizontal, 10).frame(height: 28).frame(maxWidth: maxWidth ?? .infinity)
            .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).fill(hovering || open ? DS.Colors.hover : DS.Colors.selected))
            .overlay(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).strokeBorder(DS.Colors.borderSubtle))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(DS.Motion.hover) { hovering = inside } }
        .pointerCursor()
        .onChange(of: probe.requestedOpen) { _, requested in
            if requested == place { open = true; probe.requestedOpen = nil } else if requested == "close:\(place)" { open = false; probe.requestedOpen = nil }
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModelPickerPopover(place: place, makeSources: makeSources, currentSource: currentSource, currentModel: currentModel,
                               allowsTyping: allowsTyping, effort: effort, footerTitle: footerTitle, footerAction: footerAction,
                               onPick: { group, model in onPick(group, model); open = false }, close: { open = false })
        }
    }
}

/// The chip in the composer. Same call as before (`ModelSelectorChip(store:bot:)`); it opens the picker.
struct ModelSelectorChip: View {
    @ObservedObject var store: BotsStore
    let bot: NativeBot
    @ObservedObject private var probe = ModelPickerProbe.shared
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let levels = BotModels.efforts(for: bot.provider, model: bot.model)
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                BrandLogo(id: ModelSelectorSources.logoID(for: bot.provider), name: HarnessCatalog.label(bot.provider), size: 14, plain: true)
                Text(ModelEffort.chipLabel(modelLabel: BotModels.label(bot.model, on: bot.provider), effort: bot.effort, levels: levels))
                    .font(.system(size: 12)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.7)
            }
            .foregroundColor(DS.Colors.textSecondary).padding(.horizontal, 9).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous).fill(hovering || open ? DS.Colors.hover : DS.Colors.selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(DS.Motion.hover) { hovering = inside } }
        .pointerCursor()
        .help("\(HarnessCatalog.label(bot.provider)): model and effort")
        .onChange(of: probe.requestedOpen) { _, requested in
            if requested == "composer" { open = true; probe.requestedOpen = nil } else if requested == "close:composer" { open = false; probe.requestedOpen = nil }
        }
        .popover(isPresented: $open, arrowEdge: .top) {
            BotModelPickerPopover(store: store, botID: bot.id, place: "composer", showsSettingsLink: true) { open = false }
        }
    }
}

/// The picker for one bot: picking under another source moves the bot there, keeping its effort when the new model
/// takes the same level and dropping Claude-only switches elsewhere. Thinking and fast mode stay in bot settings.
struct BotModelPickerPopover: View {
    @ObservedObject var store: BotsStore
    let botID: String
    let place: String
    var showsSettingsLink = false
    let close: () -> Void

    var body: some View {
        if let bot = store.bot(botID) {
            let levels = BotModels.efforts(for: bot.provider, model: bot.model)
            ModelPickerPopover(
                place: place,
                makeSources: { ModelPickerSources.forBots(forPrimaryBot: bot.primary, currentEngine: bot.provider, currentModel: bot.model) },
                currentSource: bot.provider, currentModel: bot.model,
                effort: ModelPickerEffort(levels: levels, selection: ModelEffort.carriedOver(effort: bot.effort, toLevels: levels)) { level in
                    guard var edited = store.bot(botID) else { return }
                    edited.effort = level
                    store.save(edited)
                },
                accessory: BotModels.offersFastMode(on: bot.provider) ? AnyView(switches(bot)) : nil,
                footerTitle: showsSettingsLink ? "All of \(bot.name)'s settings" : nil,
                footerAction: showsSettingsLink ? { NotificationCenter.default.post(name: .theoShowBotSettings, object: nil) } : nil,
                onPick: { engine, model in
                    guard let current = store.bot(botID) else { return }
                    store.save(Self.choosing(model: model, on: engine, for: current))
                    if engine == current.provider || BotModels.efforts(for: engine, model: model).isEmpty { close() }
                },
                close: close)
        }
    }

    /// Claude's Thinking and Fast mode, as before in the composer.
    private func switches(_ bot: NativeBot) -> some View {
        HStack(spacing: 16) {
            if bot.provider == "claude" {
                toggle("Thinking", isOn: bot.thinking ?? false) { on in
                    guard var edited = store.bot(botID) else { return }
                    edited.thinking = on
                    store.save(edited)
                }
            }
            toggle("Fast mode", isOn: bot.fast ?? false) { on in
                guard var edited = store.bot(botID) else { return }
                edited.fast = on
                store.save(edited)
            }
            .disabled(!ClaudeFastMode.supports(model: bot.model) && bot.fast != true)
            .help(ClaudeFastMode.supports(model: bot.model) ? "Up to 2.5 times faster answers, at a higher price per word" : "Fast mode runs only on Claude Opus and Fable")
            Spacer(minLength: 0)
        }
    }

    private func toggle(_ title: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 6) {
            Toggle(title, isOn: Binding(get: { isOn }, set: set)).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            Text(title).font(TheoType.caption).foregroundColor(DS.Colors.textSecondary)
        }
    }

    /// The bot after picking `model` on `engine`.
    static func choosing(model: String, on engine: String, for bot: NativeBot) -> NativeBot {
        var edited = bot
        let switching = engine != bot.provider
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.provider = engine
        edited.model = trimmed.isEmpty && switching ? BotModels.startingModel(for: engine) : trimmed
        let levels = BotModels.efforts(for: engine, model: edited.model)
        edited.effort = ModelEffort.carriedOver(effort: switching ? (bot.effort ?? HarnessPrefs.defaultEffort(engine)) : bot.effort, toLevels: levels)
        if engine != "claude" { edited.thinking = nil }
        if !BotModels.offersFastMode(on: engine) { edited.fast = nil }
        return edited
    }
}

/// Auto plus each level, as one row of segments.
struct EffortSegments: View {
    let levels: [String]
    let selection: String?
    let choose: (String?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment(nil)
            ForEach(levels, id: \.self) { segment($0) }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).fill(DS.Colors.selected))
    }

    private func segment(_ level: String?) -> some View {
        let isOn = selection == level
        return Button { choose(level) } label: {
            Text(level.map(ModelEffort.shortTitle(for:)) ?? "Auto")
                .font(.system(size: 11, weight: isOn ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundColor(isOn ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous).fill(isOn ? DS.Colors.surface : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerCursor()
        .help(ModelEffort.hint(for: level))
    }
}
