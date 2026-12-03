//
//  BotLookAhead.swift
//  leanring-buddy
//
//  "Look ahead": a bot takes initiative. Switched on per bot (its settings column, or the Routines page), it's one
//  ordinary routine, weekdays at 08:30, marked `lookAhead`, so Pause, Run now, missed-slot catch-up, firing on exactly one
//  Mac and sync all behave as they do for any routine. At each run the bot gets `LookAheadRoutine.prompt` (ClickyCore),
//  built from its job and the apps it has now: it proposes drafted work with one [CHOOSE:] card, or answers [SILENT] and
//  nothing is posted. Off by default, for every bot, the ready-made managers included. Control command:
//  `routines {action: "lookAhead", bot, on}`.
//

import ClickyCore
import SwiftUI

extension BotsStore {
    /// The bot's look-ahead routine, if Look ahead is on for it.
    func lookAheadRoutine(for botID: String) -> BotRoutine? {
        routines.first { $0.target == botID && $0.lookAhead == true }
    }

    /// Whether a bot can have Look ahead: the owner's own bots, not Pointer Assistant's helpers.
    func mayLookAhead(_ botID: String) -> Bool {
        guard let bot = bot(botID) else { return false }
        return bot.owner == nil && botID != BotsStore.clickyID
    }

    /// On: makes the bot's look-ahead routine, at most one. Off: deletes it (and any copy that came over from the other Mac).
    func setLookAhead(_ on: Bool, botID: String) {
        if on {
            guard mayLookAhead(botID), lookAheadRoutine(for: botID) == nil else { return }
            let schedule = BotRoutine.Schedule(kind: .weekdays, hour: LookAheadRoutine.hour, minute: LookAheadRoutine.minute)
            save(BotRoutine(name: LookAheadRoutine.routineName, target: botID, instruction: LookAheadRoutine.instruction,
                            schedule: schedule, lookAhead: true))
        } else {
            for routine in routines where routine.target == botID && routine.lookAhead == true { deleteRoutine(routine.id) }
        }
    }

    /// What the bot is told on a look-ahead run, with its job and the apps it has right now.
    func lookAheadPrompt(for bot: NativeBot) -> String {
        let job = bot.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(bot.instructions.prefix(400)) : bot.description
        let apps = BotConnectors.known.filter { bot.apps.contains($0.id) }.map(\.name)
        return LookAheadRoutine.prompt(botName: bot.name, job: job, apps: apps, owner: BotPrompts.ownerName)
    }
}

/// The small "Look ahead" label beside a look-ahead routine.
struct LookAheadLabel: View {
    var body: some View {
        Label(LookAheadRoutine.label, systemImage: "sparkles")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(DS.Colors.accent.opacity(0.15)))
    }
}

/// The switch in a bot's settings column, beside its schedules.
struct BotLookAheadSection: View {
    @ObservedObject var store: BotsStore
    let botID: String

    var body: some View {
        if store.mayLookAhead(botID) {
            InspectorSection("Look ahead", hint: LookAheadRoutine.caption) {
                LookAheadSwitchRow(store: store, botID: botID)
            }
        }
    }
}

/// "Look ahead each morning" with its switch and, when on, when it runs next.
struct LookAheadSwitchRow: View {
    @ObservedObject var store: BotsStore
    let botID: String

    var body: some View {
        let routine = store.lookAheadRoutine(for: botID)
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: 12)).foregroundColor(DS.Colors.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Look ahead each morning").font(.system(size: 12.5, weight: .medium)).foregroundColor(DS.Colors.textPrimary)
                Text(routine.map { $0.paused ? "Paused" : $0.schedule.label } ?? "Off: proposes the week's work, drafts ready")
                    .font(.system(size: 11)).foregroundColor(DS.Colors.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("Look ahead", isOn: Binding(get: { routine != nil }, set: { store.setLookAhead($0, botID: botID) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.mini)
                .pointerCursor()
                .accessibilityIdentifier("lookAheadSwitch")
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 9).fill(DS.Colors.hover))
    }
}

/// On the Routines page: Look ahead for any bot, picked from a list.
struct LookAheadRoutinesRow: View {
    @ObservedObject var store: BotsStore
    @State private var chosenBotID: String?

    private var choices: [NativeBot] { store.bots.filter { store.mayLookAhead($0.id) } }

    var body: some View {
        if let botID = chosenBotID ?? choices.first(where: \.primary)?.id ?? choices.first?.id {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Look ahead each morning").font(.system(size: 13, weight: .semibold)).foregroundColor(DS.Colors.textPrimary)
                        Text("A bot checks the week ahead in its apps and files, drafts what's worth doing and asks you before anything goes out. " +
                             LookAheadRoutine.caption)
                            .font(.system(size: 11.5)).foregroundColor(DS.Colors.textTertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Picker("Bot", selection: Binding(get: { botID }, set: { chosenBotID = $0 })) {
                        ForEach(choices) { bot in
                            Text(bot.name + (store.lookAheadRoutine(for: bot.id) == nil ? "" : " · on")).tag(bot.id)
                        }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .pointerCursor()
                    Toggle("Look ahead", isOn: Binding(get: { store.lookAheadRoutine(for: botID) != nil },
                                                       set: { store.setLookAhead($0, botID: botID) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .pointerCursor()
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(DS.Colors.surface1))
            .padding(.horizontal, 24).padding(.bottom, 12)
        }
    }
}
