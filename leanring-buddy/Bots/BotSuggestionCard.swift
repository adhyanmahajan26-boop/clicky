//
//  BotSuggestionCard.swift
//  leanring-buddy
//
//  A bot proposing a change to how it works: a reply ending with [SUGGEST: question | the exact new instruction line] posts
//  a small card, "Suggestion from <bot>", with Update and Not now. Only the owner's click on Update changes anything: it adds
//  the line to the bot's instructions.md (`BotOwnFileStore`, capped like the file), and Undo puts the file back byte for byte.
//  Not now keeps the same suggestion away for 30 days. A line about permissions, apps or approvals can't be applied.
//  The rules are ClickyCore `BotSuggestion`, `BotSuggestionSafety`, `BotSuggestionSnooze` and `BotInstructionEdit`.
//

import AppKit
import ClickyCore
import Combine
import SwiftUI

// MARK: - After a bot's turn

extension BotsStore {
    /// The card, unless the owner said Not now to the same suggestion in the last 30 days or the instructions already say it.
    /// A turn not from the owner's own words (a routine, another bot's [TELL:], the Local API) only ever shows the card.
    func postSuggestion(_ suggestion: BotSuggestion, from bot: NativeBot, conversationID: String, ownerTurn: Bool, exchangeID: String?) {
        let suggestions = BotSuggestions.shared
        guard !suggestions.snooze(for: bot.id).isSnoozed(suggestion) else {
            suggestions.noteSkipped(bot: bot.id, reason: "snoozed")
            return
        }
        let current = BotOwnFileStore.text(.instructions, botID: bot.id) ?? BotOwnFiles.newInstructionsFile(field: bot.instructions)
        if BotInstructionEdit.appending(suggestion.instruction, to: current) == .alreadyThere {
            suggestions.noteSkipped(bot: bot.id, reason: "alreadyThere")
            return
        }
        let card = BotSuggestion.Card(id: UUID().uuidString, bot: bot.id, suggestion: suggestion, fromOwner: ownerTurn)
        var message = BotChatMessage(author: Self.noteAuthor, text: "Suggestion from \(bot.name): \(suggestion.question)", exchangeID: exchangeID)
        message.card = BotSuggestion.card(card)
        post(message, to: conversationID)
    }
}

// MARK: - What the owner answered

@MainActor
final class BotSuggestions: ObservableObject {
    static let shared = BotSuggestions()

    /// What Update wrote, by card, so Undo can put the file back while Vello runs.
    struct Applied {
        var botID: String
        var line: String
        var original: String
        var written: String
        var fileExisted: Bool
    }

    @Published private(set) var applied: [String: Applied] = [:]
    /// Cards whose line wouldn't fit under the instructions file's cap: what to say.
    @Published private(set) var tooLong: [String: String] = [:]
    /// Why the newest suggestions weren't shown (for the test profile's state reader).
    private(set) var skipped: [(bot: String, reason: String)] = []

    private static let snoozeKey = "v5.bots.suggestionSnooze"
    private static let appliedLogKey = "v5.bots.suggestionsApplied"

    static func foldID(cardID: String) -> String { "suggestion:\(cardID)" }

    func snooze(for botID: String) -> BotSuggestionSnooze {
        guard let data = UserDefaults.standard.data(forKey: Self.snoozeKey),
              let all = try? JSONDecoder().decode([String: BotSuggestionSnooze].self, from: data) else { return BotSuggestionSnooze() }
        return all[botID] ?? BotSuggestionSnooze()
    }

    private func saveSnooze(_ snooze: BotSuggestionSnooze, for botID: String) {
        var all = (UserDefaults.standard.data(forKey: Self.snoozeKey)).flatMap { try? JSONDecoder().decode([String: BotSuggestionSnooze].self, from: $0) } ?? [:]
        all[botID] = snooze
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.snoozeKey)
    }

    func noteSkipped(bot: String, reason: String) {
        skipped.append((bot, reason))
        if skipped.count > 20 { skipped.removeFirst() }
    }

    /// The lines Update added, per bot, newest last.
    func appliedLog(for botID: String) -> [String] {
        (UserDefaults.standard.dictionary(forKey: Self.appliedLogKey) as? [String: [String]])?[botID] ?? []
    }

    private func setAppliedLog(_ lines: [String], for botID: String) {
        var all = UserDefaults.standard.dictionary(forKey: Self.appliedLogKey) as? [String: [String]] ?? [:]
        all[botID] = Array(lines.suffix(50))
        UserDefaults.standard.set(all, forKey: Self.appliedLogKey)
    }

    enum Answer: Equatable { case updated, refused(String), tooLong(String), alreadyThere, noBot }

    /// The owner pressed Update: the line goes at the end of the bot's instructions file, and the card folds.
    @discardableResult
    func update(_ card: BotSuggestion.Card) -> Answer {
        if let refusal = BotSuggestionSafety.refusal(for: card.instruction) { return .refused(refusal) }
        guard let bot = BotsStore.shared.bot(card.bot) else { return .noBot }
        let file = BotOwnFileStore.file(.instructions, botID: bot.id)
        let fileExisted = FileManager.default.fileExists(atPath: file.path)
        let original = fileExisted ? ((try? String(contentsOf: file, encoding: .utf8)) ?? "") : BotOwnFiles.newInstructionsFile(field: bot.instructions)
        switch BotInstructionEdit.appending(card.instruction, to: original) {
        case .alreadyThere:
            PixelCardFolds.shared.fold(Self.foldID(cardID: card.id), did: "Already in \(bot.name)'s instructions", about: card.instruction, tone: .quiet)
            return .alreadyThere
        case .tooLong(let wouldBe, let limit):
            let words = "It won't fit: \(bot.name)'s instructions would be \(wouldBe.formatted()) characters, over the \(limit.formatted()) Vello reads. Make room in the file, then try again."
            tooLong[card.id] = words
            return .tooLong(words)
        case .appended(let written):
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? written.write(to: file, atomically: true, encoding: .utf8)) != nil else { return .noBot }
            applied[card.id] = Applied(botID: bot.id, line: card.instruction, original: original, written: written, fileExisted: fileExisted)
            tooLong[card.id] = nil
            setAppliedLog(appliedLog(for: bot.id) + [card.instruction], for: bot.id)
            PixelCardFolds.shared.fold(Self.foldID(cardID: card.id), did: "Updated \(bot.name)'s instructions", about: card.instruction, tone: .ok)
            return .updated
        }
    }

    /// Undo of Update: the file exactly as it was (gone again if Update made it), unless it was edited since; then only that line goes.
    func undo(_ card: BotSuggestion.Card) {
        guard let record = applied[card.id] else { return }
        let file = BotOwnFileStore.file(.instructions, botID: record.botID)
        let current = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if current == record.written && !record.fileExisted {
            try? FileManager.default.removeItem(at: file)
        } else {
            let restored = BotInstructionEdit.undoing(record.line, original: record.original, written: record.written, current: current)
            try? restored.write(to: file, atomically: true, encoding: .utf8)
        }
        var log = appliedLog(for: record.botID)
        if let index = log.lastIndex(of: record.line) { log.remove(at: index) }
        setAppliedLog(log, for: record.botID)
        applied[card.id] = nil
        PixelCardFolds.shared.unfold(Self.foldID(cardID: card.id))
    }

    /// Not now: folds, and the same suggestion isn't offered again for 30 days.
    func notNow(_ card: BotSuggestion.Card) {
        saveSnooze(snooze(for: card.bot).snoozing(card.suggestion), for: card.bot)
        PixelCardFolds.shared.fold(Self.foldID(cardID: card.id), did: "Not now", about: card.question, tone: .quiet)
    }
}

// MARK: - The card

/// "Suggestion from <bot>": the question, the proposed line in quiet text, Update (the one filled button) and Not now.
struct BotSuggestionCardView: View {
    let card: BotSuggestion.Card
    let at: Date
    @ObservedObject private var store = BotsStore.shared
    @ObservedObject private var suggestions = BotSuggestions.shared
    @ObservedObject private var folds = PixelCardFolds.shared

    private var foldID: String { BotSuggestions.foldID(cardID: card.id) }

    var body: some View {
        Group {
            if let folded = folds.line(foldID, undo: suggestions.applied[card.id] != nil ? (title: "Undo", action: { suggestions.undo(card) }) : nil) {
                folded
            } else {
                open
            }
        }
        .padding(.leading, 36)
    }

    private var botName: String { store.bot(card.bot)?.name ?? "a bot" }

    private var lead: PixelCardLead {
        if let bot = store.bot(card.bot) { return .bot(bot, .awake) }
        return .app(symbol: "lightbulb", state: nil)
    }

    private var open: some View {
        PixelCard(tone: .quiet, lead: lead, name: "Suggestion from \(botName)", question: card.question,
                  foot: card.fromOwner ? nil : "Suggested on a turn you didn't start. Nothing changes unless you press Update.") {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.instruction)
                    .font(.system(size: 12.5)).foregroundColor(DS.Colors.textSecondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let refusal = card.refusal {
                    Label(refusal, systemImage: "lock").font(.system(size: 11.5)).foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let tooLong = suggestions.tooLong[card.id] {
                    Text(tooLong).font(.system(size: 11.5)).foregroundColor(DS.Colors.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if suggestions.tooLong[card.id] != nil, let bot = store.bot(card.bot) {
                        Button("Open instructions file") { openInstructions(bot) }
                            .buttonStyle(.theo(.primary, .small)).pointerCursor()
                    } else {
                        Button("Update") { suggestions.update(card) }
                            .buttonStyle(.theo(.primary, .small))
                            .disabled(card.refusal != nil)
                            .pointerCursor(isEnabled: card.refusal == nil)
                            .help(card.refusal ?? "Adds this line to \(botName)'s instructions.")
                    }
                    Button("Not now") { suggestions.notNow(card) }
                        .buttonStyle(.theo(.secondary, .small)).pointerCursor()
                }
                .padding(.top, 2)
            }
        }
    }

    private func openInstructions(_ bot: NativeBot) {
        let file = BotOwnFileStore.makeIfMissing(.instructions, bot: bot)
        if TheoProfile.isTest {
            TheoOpen.record("open:" + file.path)
            return
        }
        NSWorkspace.shared.open(file)
    }
}
