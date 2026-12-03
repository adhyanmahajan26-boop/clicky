//
//  SmarterBotsTestCommands.swift
//  leanring-buddy
//
//  Test-profile commands (through `uiPixel`) for bots getting smarter over time, so both pieces can be driven with no model:
//  uiPixel {action: "memoryNote", bot, before, after, syncedIn?}  memory.md goes from `before` to `after` around a turn, through the
//                                                                  same step BotsStore.reply takes; `syncedIn` lines arrive from the
//                                                                  other Mac (BotMemory.merge) in the middle and must raise no note.
//  uiPixel {action: "memoryNoteOpen", bot, open?}                  shows (or hides) the newest note's saved lines.
//  uiPixel {action: "memoryForget", bot, undo?}                    Forget this (or its Undo) on the newest note.
//  uiPixel {action: "suggest", bot, text, fromOwner?}              a finished reply's text through the real [SUGGEST:] parse and card.
//  uiPixel {action: "suggestAnswer", bot, answer}                  update | notNow | undo on the newest suggestion card.
//  uiPixel {action: "smarterState", bot}                           notes, cards, folds, memory and instructions files, snooze list.
//

import ClickyCore
import Foundation

@MainActor
enum SmarterBotsTestCommands {
    static let actions: Set<String> = ["memoryNote", "memoryNoteOpen", "memoryForget", "suggest", "suggestAnswer", "smarterState"]

    static func run(_ command: [String: Any]) -> Any {
        let store = BotsStore.shared
        guard let value = command["bot"] as? String,
              let bot = store.bot(value) ?? store.bots.first(where: { $0.name.lowercased() == value.lowercased() }) else { return ["error": "No such bot."] }
        switch command["action"] as? String ?? "" {
        case "memoryNote":
            let before = command["before"] as? String ?? ""
            let after = command["after"] as? String ?? ""
            let file = BotMemory.file(botID: bot.id)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? before.write(to: file, atomically: true, encoding: .utf8)
            var written = after
            if let synced = command["syncedIn"] as? [String], !synced.isEmpty {
                // The other Mac's copy comes in while the turn runs, then the bot writes its own line on top.
                BotMemory.merge(before + (before.hasSuffix("\n") || before.isEmpty ? "" : "\n") + synced.joined(separator: "\n") + "\n", botID: bot.id)
                let merged = BotMemory.read(botID: bot.id)
                let own = BotMemoryChange.diff(before: before, after: after).added
                written = merged + (merged.hasSuffix("\n") ? "" : "\n") + own.joined(separator: "\n") + "\n"
            }
            try? written.write(to: file, atomically: true, encoding: .utf8)
            let count = store.conversation(bot.id).messages.count
            store.noteWhatTheTurnLearned(bot: bot, conversationID: bot.id, memoryBefore: before, suggestion: nil, ownerTurn: true, exchangeID: nil)
            let posted = Array(store.conversation(bot.id).messages.dropFirst(count))
            return ["posted": posted.map(describe), "memory": BotMemory.read(botID: bot.id)]
        case "memoryNoteOpen":
            guard let message = newest(bot.id, prefix: BotMemoryChange.cardPrefix) else { return ["error": "No note."] }
            if command["open"] as? Bool ?? true { BotMemoryForgetting.shared.expanded.insert(message.id) } else { BotMemoryForgetting.shared.expanded.remove(message.id) }
            return ["message": message.id]
        case "memoryForget":
            guard let message = newest(bot.id, prefix: BotMemoryChange.cardPrefix), let note = BotMemoryChange.note(fromCard: message.card) else { return ["error": "No note."] }
            if command["undo"] as? Bool == true {
                BotMemoryForgetting.shared.undo(messageID: message.id)
            } else {
                BotMemoryForgetting.shared.forget(messageID: message.id, note: note)
            }
            return ["memory": BotMemory.read(botID: bot.id), "forgotten": BotMemoryForgetting.shared.isForgotten(message.id),
                    "canUndo": BotMemoryForgetting.shared.canUndo(message.id)]
        case "suggest":
            guard let text = command["text"] as? String else { return ["error": "Needs text."] }
            let taken = BotSuggestion.extract(from: text)
            let count = store.conversation(bot.id).messages.count
            if !taken.text.isEmpty {
                store.seedForTest(bot.id, messages: store.conversation(bot.id).messages + [BotChatMessage(author: bot.id, text: taken.text)])
            }
            if let suggestion = taken.suggestion {
                store.noteWhatTheTurnLearned(bot: bot, conversationID: bot.id, memoryBefore: nil, suggestion: suggestion,
                                             ownerTurn: command["fromOwner"] as? Bool ?? true, exchangeID: nil)
            }
            let posted = Array(store.conversation(bot.id).messages.dropFirst(count))
            return ["said": taken.text, "parsed": taken.suggestion.map { ["question": $0.question, "instruction": $0.instruction] } ?? NSNull(),
                    "posted": posted.map(describe)] as [String: Any]
        case "suggestAnswer":
            guard let message = newest(bot.id, prefix: BotSuggestion.cardPrefix), let card = BotSuggestion.card(from: message.card) else { return ["error": "No card."] }
            var answer = "done"
            switch command["answer"] as? String ?? "" {
            case "update":
                switch BotSuggestions.shared.update(card) {
                case .updated: answer = "updated"
                case .refused(let why): answer = "refused: " + why
                case .tooLong(let why): answer = "tooLong: " + why
                case .alreadyThere: answer = "alreadyThere"
                case .noBot: answer = "noBot"
                }
            case "notNow": BotSuggestions.shared.notNow(card)
            case "undo": BotSuggestions.shared.undo(card)
            default: return ["error": "answer is update, notNow or undo."]
            }
            return ["answer": answer, "instructions": instructionsText(bot.id) ?? NSNull(),
                    "fold": PixelCardFolds.shared.folds[BotSuggestions.foldID(cardID: card.id)]?.did ?? NSNull()] as [String: Any]
        case "smarterState":
            let messages = store.conversation(bot.id).messages
            let notes = messages.filter { $0.card?.hasPrefix(BotMemoryChange.cardPrefix) == true }.map { message -> [String: Any] in
                var entry = describe(message)
                entry["forgotten"] = BotMemoryForgetting.shared.isForgotten(message.id)
                entry["open"] = BotMemoryForgetting.shared.expanded.contains(message.id)
                return entry
            }
            let cards = messages.filter { $0.card?.hasPrefix(BotSuggestion.cardPrefix) == true }.map { message -> [String: Any] in
                var entry = describe(message)
                if let card = BotSuggestion.card(from: message.card) {
                    entry["question"] = card.question
                    entry["instruction"] = card.instruction
                    entry["fromOwner"] = card.fromOwner
                    entry["refusal"] = card.refusal ?? NSNull()
                    entry["fold"] = PixelCardFolds.shared.folds[BotSuggestions.foldID(cardID: card.id)]?.did ?? NSNull()
                    entry["tooLong"] = BotSuggestions.shared.tooLong[card.id] ?? NSNull()
                }
                return entry
            }
            return ["notes": notes, "cards": cards, "memory": BotMemory.read(botID: bot.id), "memoryFile": BotMemory.file(botID: bot.id).path,
                    "instructions": instructionsText(bot.id) ?? NSNull(), "instructionsFile": BotOwnFileStore.file(.instructions, botID: bot.id).path,
                    "applied": BotSuggestions.shared.appliedLog(for: bot.id),
                    "snoozed": BotSuggestions.shared.snooze(for: bot.id).entries.map(\.key),
                    "skipped": BotSuggestions.shared.skipped.filter { $0.bot == bot.id }.map(\.reason),
                    "lastMessages": messages.suffix(6).map(describe)] as [String: Any]
        default:
            return ["error": "Unknown action."]
        }
    }

    private static func newest(_ conversationID: String, prefix: String) -> BotChatMessage? {
        BotsStore.shared.conversation(conversationID).messages.last { $0.card?.hasPrefix(prefix) == true }
    }

    private static func instructionsText(_ botID: String) -> String? {
        try? String(contentsOf: BotOwnFileStore.file(.instructions, botID: botID), encoding: .utf8)
    }

    private static func describe(_ message: BotChatMessage) -> [String: Any] {
        ["id": message.id, "author": message.author, "text": message.text, "card": message.card ?? NSNull()]
    }
}
