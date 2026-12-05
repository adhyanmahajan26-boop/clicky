//
//  TeamLedgerStore.swift
//  leanring-buddy
//
//  The team ledger on disk (ClickyCore `TeamLedger`): one shared record of facts every bot reads at the start of each turn and adds
//  to with [LEDGER: key = value | source] lines. Bots kept their own copies of the same number before (75 held invoices in one chat,
//  9 in another), and nothing said which was true. Kept beside the bots' records in `ledger.json`.
//

import ClickyCore
import Foundation

@MainActor
final class TeamLedgerStore {
    static let shared = TeamLedgerStore()

    private(set) var ledger = TeamLedger()

    var file: URL { BotMemory.root.deletingLastPathComponent().appendingPathComponent("ledger.json") }

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? Self.decoder.decode(TeamLedger.self, from: data) { ledger = saved }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// A bot's ledger lines: applied and saved. Returns the chat's note when it overruled another bot's value.
    func apply(_ changes: [TeamLedgerChange], by botName: String) -> String? {
        guard !changes.isEmpty else { return nil }
        let changed = ledger.apply(changes, by: botName, at: Date())
        guard !changed.isEmpty else { return nil }
        if let data = try? Self.encoder.encode(ledger) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return TeamLedger.contradictionNote(changed)
    }

    /// What goes at the top of a bot's turn: how to use it, and the facts.
    func turnNote() -> String {
        "(\(TeamLedger.howTo)\n\(ledger.promptBlock()))\n\n"
    }
}
