//
//  BotMemoryNotes.swift
//  leanring-buddy
//
//  "Saved to memory: Acme only signs annual": after any bot's turn (a CLI engine writes memory.md itself, an API-key bot
//  through memory_write), the lines it added to its memory file show as one quiet line in that chat. Clicking it shows the
//  lines with "Open memory" and "Forget this" (which takes exactly those lines out, with Undo for the session). Lines that
//  came in from the other Mac never raise a note. The rules are ClickyCore `BotMemoryChange`.
//

import AppKit
import ClickyCore
import Combine
import SwiftUI

// MARK: - After a bot's turn

extension BotsStore {
    /// What the turn left behind besides its words: a note for what it saved to memory, then a card for a change it proposed.
    /// At most one of each per turn; a routine's [SILENT] run never gets here.
    func noteWhatTheTurnLearned(bot: NativeBot, conversationID: String, memoryBefore: String?, suggestion: BotSuggestion?,
                                ownerTurn: Bool, exchangeID: String?) {
        if let memoryBefore {
            let diff = BotMemoryChange.diff(before: memoryBefore, after: BotMemory.read(botID: bot.id))
            let saved = BotMemoryChange.ownAdditions(diff, syncedIn: BotMemory.linesSyncedIn(botID: bot.id))
            if !saved.isEmpty { postMemoryNote(bot: bot, lines: saved, conversationID: conversationID, exchangeID: exchangeID) }
        }
        if let suggestion { postSuggestion(suggestion, from: bot, conversationID: conversationID, ownerTurn: ownerTurn, exchangeID: exchangeID) }
    }

    func postMemoryNote(bot: NativeBot, lines: [String], conversationID: String, exchangeID: String?) {
        var message = BotChatMessage(author: Self.noteAuthor, text: BotMemoryChange.summary(added: lines), exchangeID: exchangeID)
        message.card = BotMemoryChange.card(.init(bot: bot.id, lines: lines))
        post(message, to: conversationID)
    }
}

// MARK: - Forget, with Undo for the session

@MainActor
final class BotMemoryForgetting: ObservableObject {
    static let shared = BotMemoryForgetting()

    /// What "Forget this" changed, by message, so Undo can put it back while Vello runs.
    struct Forgotten {
        var botID: String
        var lines: [String]
        var before: String
        var after: String
    }

    @Published private(set) var forgotten: [String: Forgotten] = [:]
    /// Notes shown open, by message (kept here so the test inbox can open one without a click).
    @Published var expanded: Set<String> = []

    static func foldID(messageID: String) -> String { "memory:\(messageID)" }

    func isForgotten(_ messageID: String) -> Bool { PixelCardFolds.shared.folds[Self.foldID(messageID: messageID)] != nil }

    func canUndo(_ messageID: String) -> Bool { forgotten[messageID] != nil }

    /// Takes exactly the note's lines out of the bot's memory file. False when none of them was there any more.
    @discardableResult
    func forget(messageID: String, note: BotMemoryChange.Note) -> Bool {
        let file = BotMemory.file(botID: note.bot)
        let before = BotMemory.read(botID: note.bot)
        let after = BotMemoryChange.removing(note.lines, from: before)
        if after != before {
            guard (try? after.write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        }
        forgotten[messageID] = Forgotten(botID: note.bot, lines: note.lines, before: before, after: after)
        PixelCardFolds.shared.fold(Self.foldID(messageID: messageID), did: "Forgotten", about: note.lines.first.map(BotMemoryChange.shown), tone: .quiet)
        return after != before
    }

    /// The file as it was, when nothing else changed it since; otherwise the lines go back at the end.
    func undo(messageID: String) {
        guard let record = forgotten[messageID] else { return }
        let file = BotMemory.file(botID: record.botID)
        let current = BotMemory.read(botID: record.botID)
        var restored = record.before
        if current != record.after {
            restored = current + (current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + record.lines.joined(separator: "\n") + "\n"
        }
        try? restored.write(to: file, atomically: true, encoding: .utf8)
        forgotten[messageID] = nil
        PixelCardFolds.shared.unfold(Self.foldID(messageID: messageID))
    }
}

/// Opens a bot's memory file the way its settings open its files; the test profile only records it.
@MainActor
enum BotMemoryFileOpener {
    static func open(botID: String) {
        let file = BotMemory.file(botID: botID)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "".write(to: file, atomically: true, encoding: .utf8)
        }
        if TheoProfile.isTest {
            TheoOpen.record("open:" + file.path)
            return
        }
        NSWorkspace.shared.open(file)
    }
}

// MARK: - The note

/// One quiet line with the memory glyph; clicking it shows what was saved, with Open memory and Forget this.
struct BotMemoryNoteRow: View {
    let messageID: String
    let text: String
    let note: BotMemoryChange.Note
    @ObservedObject private var forgetting = BotMemoryForgetting.shared
    @ObservedObject private var folds = PixelCardFolds.shared

    private var isExpanded: Bool { forgetting.expanded.contains(messageID) }

    private var isForgotten: Bool { folds.folds[BotMemoryForgetting.foldID(messageID: messageID)] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if isExpanded { forgetting.expanded.remove(messageID) } else { forgetting.expanded.insert(messageID) }
                    }
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        HairlineIcon(name: "memory", size: 14, color: DS.Colors.textTertiary)
                        Text(isForgotten ? "Forgotten" : text)
                            .font(TheoType.caption).foregroundColor(isForgotten ? DS.Colors.textTertiary : DS.Colors.textSecondary)
                            .lineLimit(1)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(DS.Colors.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(isExpanded ? "Hide what was saved" : "Show what was saved")
                if isForgotten && forgetting.canUndo(messageID) {
                    Button("Undo") { forgetting.undo(messageID: messageID) }
                        .buttonStyle(.plain).font(TheoType.caption.weight(.semibold)).foregroundColor(DS.Colors.accentText).pointerCursor()
                }
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(note.lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("·").font(TheoType.caption).foregroundColor(DS.Colors.textTertiary)
                            Text(BotMemoryChange.shown(line)).font(TheoType.caption)
                                .foregroundColor(isForgotten ? DS.Colors.textTertiary : DS.Colors.textSecondary)
                                .strikethrough(isForgotten, color: DS.Colors.textTertiary)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    HStack(spacing: 6) {
                        Button("Open memory") { BotMemoryFileOpener.open(botID: note.bot) }
                            .buttonStyle(.theo(.ghost, .small)).pointerCursor()
                        if !isForgotten {
                            Button("Forget this") { forgetting.forget(messageID: messageID, note: note) }
                                .buttonStyle(.theo(.ghost, .small)).pointerCursor()
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.leading, 20)
                .transition(.opacity)
            }
        }
        .padding(.leading, 36)
    }
}
