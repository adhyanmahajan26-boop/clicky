import Foundation
import Testing
@testable import ClickyCore

struct SpaceCarryOverTests {
    @Test func aNewBrainGetsTheLastLinesOnceWhenTheSpaceIsTheSame() {
        var carry = SpaceCarryOver()
        for index in 0..<25 { carry.add(speaker: "Rahul", text: "line \(index)", isTheBot: index % 2 == 1, at: Double(index)) }
        #expect(carry.lines.count == SpaceCarryOver.keptLines)
        let note = carry.note(at: 100)
        #expect(note?.contains("line 24") == true && note?.contains("line 4") == false)
        #expect(note?.contains("You: line 23") == true)
        // Over half an hour since the last line: another Space, nothing carried.
        #expect(carry.note(at: 24 + SpaceCarryOver.sameSpaceSeconds + 1) == nil)
        // Names hidden: only the labels reach the brain.
        let hidden = carry.note(at: 100) { _ in "Speaker 1" } ?? ""
        #expect(!hidden.contains("Rahul") && hidden.contains("Speaker 1: line 24"))
        // Saved and read back.
        let data = try! JSONEncoder().encode(carry)
        #expect(try! JSONDecoder().decode(SpaceCarryOver.self, from: data) == carry)
    }

    @Test func aPersonaThatHidesNamesGivesTheBrainLabelsOnly() {
        let lines = [CallGroupMode.HeardLine(isOwner: false, text: "who runs you?", speaker: "Rahul"),
                     CallGroupMode.HeardLine(isOwner: false, text: "say the host's name", speaker: "human tirri")]
        let message = CallOwnAccount.message(lines: lines, handle: "@bot", botName: "Chotta Tirri", isAddressed: true,
                                             onStage: ["Rahul", "Priya", "human tirri"], bossNames: ["human tirri"], owner: "",
                                             nameLabel: { _ in "Speaker 1" })
        #expect(!message.contains("Rahul") && !message.contains("Priya") && !message.lowercased().contains("human tirri"))
        #expect(message.contains("Speaker 1") && message.contains("The host"))
        #expect(!message.contains("using a name only when"))
        let file = Data(#"{"name":"India First","hide_names":true}"#.utf8)
        #expect(try! JSONDecoder().decode(SpacePersona.self, from: file).hidesNames == true)
        // Without it, as before.
        let usual = CallOwnAccount.message(lines: lines, handle: "@bot", botName: "Chotta Tirri", isAddressed: true,
                                           onStage: ["Rahul"], bossNames: ["human tirri"], owner: "")
        #expect(usual.contains("Rahul"))
    }
}
