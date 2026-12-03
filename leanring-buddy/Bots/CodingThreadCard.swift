//
//  CodingThreadCard.swift
//  leanring-buddy
//
//  The confirm card under Vello's [THREAD:] line: "Continue “Fix login redirect” in shopfront · Claude Code · Mac Studio?". Yes starts
//  it; Another thread lists that project's threads, then other projects; New thread starts fresh there. The prompt shows in quiet text
//  and can be edited before it goes. Once answered it folds to one line (PixelCardFolds).
//

import ClickyCore
import SwiftUI

struct CodingThreadCard: View {
    let id: String
    @ObservedObject private var threads = CodingThreads.shared
    @ObservedObject private var folds = PixelCardFolds.shared
    @State private var editingPrompt = false

    private var cardID: String { CodingThreads.cardString(id) }

    var body: some View {
        if let line = folds.line(cardID) {
            line
        } else if let pending = threads.cards[id], pending.answer == nil {
            open(pending)
        } else {
            PixelFoldedLine(tone: .quiet, did: "Coding thread", about: "this card is no longer open")
        }
    }

    @ViewBuilder private func open(_ pending: CodingThreads.Pending) -> some View {
        let project = threads.project(of: pending)
        let thread = threads.thread(of: pending)
        let agent = CodingThreads.agentLabel(pending.harness)
        let mac = project.map { CodingThreads.macWords($0.macName) } ?? ""
        switch pending.mode {
        case .confirm where project != nil:
            if let thread, let project {
                PixelCard(tone: .needs, lead: .app(symbol: Self.symbol(thread.harness), state: .needs), name: "Vello", context: "your coding threads",
                          question: "Continue \u{201C}\(thread.title)\u{201D} in \(project.name) · \(agent) · \(mac)?", detail: pending.note,
                          buttons: [PixelCardButton(title: "Yes, this thread", primary: true) { threads.start(id) }]) {
                    promptBox(pending)
                    quietRow([("Another thread", { threads.showThreads(id) }), ("New thread", { threads.startNew(id) }), ("Cancel", { threads.cancel(id) })])
                }
            } else if let project {
                PixelCard(tone: .needs, lead: .app(symbol: Self.symbol(pending.harness), state: .needs), name: "Vello", context: "your coding threads",
                          question: "Start a new \(agent) thread in \(project.name) on your \(mac)?", detail: pending.note,
                          buttons: [PixelCardButton(title: "Start", primary: true) { threads.start(id) }]) {
                    promptBox(pending)
                    quietRow([("Pick an existing thread", { threads.showThreads(id) }), ("Cancel", { threads.cancel(id) })])
                }
            }
        case .pickThread where project != nil:
            if let project {
                PixelCard(tone: .needs, lead: .app(symbol: "list.bullet", state: .needs), name: "Vello", context: "\(project.name) on your \(mac)",
                          question: "Which thread should get this?", detail: pending.note) {
                    VStack(spacing: 6) {
                        ForEach(project.threads.prefix(8), id: \.threadID) { choice in
                            threadRow(choice) { threads.pickThread(id, threadID: choice.threadID) }
                        }
                    }
                    promptBox(pending)
                    quietRow([("New thread", { threads.startNew(id) }), ("Other projects…", { threads.showProjects(id) }), ("Cancel", { threads.cancel(id) })])
                }
            }
        default:
            PixelCard(tone: .needs, lead: .app(symbol: "folder", state: .needs), name: "Vello", context: "your coding projects",
                      question: "Which project is this for?", detail: pending.note) {
                VStack(spacing: 6) {
                    ForEach(threads.index.projects.prefix(8)) { choice in
                        Button { threads.pickProject(id, folder: choice.folder, macID: choice.macID) } label: {
                            row(symbol: "folder", title: choice.name,
                                detail: "\(choice.agents.map(CodingThreads.agentLabel).joined(separator: ", ")) · \(HarnessChatText.age(of: choice.lastUsed)) · \(CodingThreads.macWords(choice.macName))")
                        }
                        .buttonStyle(.plain).pointerCursor()
                    }
                }
                promptBox(pending)
                quietRow([("Cancel", { threads.cancel(id) })])
            }
        }
    }

    private func threadRow(_ thread: CodingThreadRecord, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            row(symbol: Self.symbol(thread.harness), title: thread.title,
                detail: "\(CodingThreads.agentLabel(thread.harness)) · \(HarnessChatText.age(of: thread.lastUsed)) · \(CodingThreads.macWords(thread.macName))")
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func row(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            AppTile(symbol: symbol, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(DS.Colors.textPrimary).lineLimit(1)
                Text(detail).font(.system(size: 11.5)).foregroundColor(DS.Colors.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(DS.Colors.textTertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.Colors.surface))
        .contentShape(Rectangle())
    }

    /// The prompt that will be sent, quiet; Edit turns it into a field.
    @ViewBuilder private func promptBox(_ pending: CodingThreads.Pending) -> some View {
        if editingPrompt {
            TextField("Prompt", text: Binding(get: { threads.cards[id]?.prompt ?? "" }, set: { threads.setPrompt(id, $0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(2...6)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.Colors.surface))
        } else {
            HStack(alignment: .top, spacing: 6) {
                Text("Sends: \u{201C}\(pending.prompt)\u{201D}").font(.system(size: 12)).foregroundColor(DS.Colors.textTertiary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Edit") { editingPrompt = true }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundColor(DS.Colors.accentText).pointerCursor()
            }
        }
    }

    private func quietRow(_ items: [(String, () -> Void)]) -> some View {
        HStack(spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button(item.0, action: item.1).buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundColor(DS.Colors.textSecondary).pointerCursor()
            }
        }
    }

    /// The agent's tile.
    static func symbol(_ harness: String?) -> String {
        switch harness {
        case "claude": return "sparkle"
        case "codex": return "chevron.left.forwardslash.chevron.right"
        case "antigravity": return "arrow.up.circle"
        default: return "terminal"
        }
    }
}
