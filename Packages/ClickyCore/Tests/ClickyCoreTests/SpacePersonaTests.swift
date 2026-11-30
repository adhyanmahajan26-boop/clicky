import Foundation
import Testing
@testable import ClickyCore

struct SpacePersonaTests {
    let alt = SpacePersona(id: "alt-dimension", name: "Alt dimension", style: "Calm, slow, mystic.",
                           triggers: ["go to alternate dimension", "alternate dimension"],
                           voice: .init(engine: "sarvam-clone", speaker: "sunny", voiceId: "svc-1", language: "en-IN"))

    var all: [SpacePersona] { [SpacePersona.everyday, alt] }

    @Test func theOwnersPhraseSwitchesWhateverTheWording() {
        #expect(SpacePersonaSwitch.decide(heard: "Chotta, go to alternate dimensions!", personas: all, activeID: "default") == "alt-dimension")
        #expect(SpacePersonaSwitch.decide(heard: "GO TO ALTERNATE DIMENSION", personas: all, activeID: "default") == "alt-dimension")
        #expect(SpacePersonaSwitch.decide(heard: "bhai alternate dimension mein chal", personas: all, activeID: "default") == "alt-dimension")
        #expect(SpacePersonaSwitch.decide(heard: "what dimension are we in", personas: all, activeID: "default") == nil)
    }

    @Test func comingBackOnlyCountsFromAnotherPersona() {
        #expect(SpacePersonaSwitch.decide(heard: "okay come back now", personas: all, activeID: "alt-dimension") == "default")
        #expect(SpacePersonaSwitch.decide(heard: "back to normal dimension please", personas: all, activeID: "alt-dimension") == "default")
        #expect(SpacePersonaSwitch.decide(heard: "come back later", personas: all, activeID: "default") == nil)
        // Already there: saying it again changes nothing.
        #expect(SpacePersonaSwitch.decide(heard: "go to alternate dimension", personas: all, activeID: "alt-dimension") == nil)
        // A word that only contains the phrase doesn't count.
        #expect(SpacePersonaSwitch.decide(heard: "comebacks are great", personas: all, activeID: "alt-dimension") == nil)
    }

    @Test func filesLoadWithTheDefaultFirstAndBrokenOnesLeftOut() throws {
        let good = try JSONEncoder().encode(alt)
        let noID = Data(#"{"id":"","name":"Zen","style":"quiet","triggers":["zen mode"]}"#.utf8)
        let loaded = SpacePersonaSwitch.load(files: [("alt-dimension.json", good), ("Zen Mode.json", noID), ("broken.json", Data("{".utf8)),
                                                     ("dupe.json", good), ("notes.txt", good)])
        #expect(loaded.map(\.id) == ["default", "alt-dimension", "zen-mode"])
        #expect(loaded[1].voice?.cloneID == "svc-1")
    }

    @Test func theDefaultKeepsTheNoteAndIdeologyAndAPersonaCanLeaveThemOut() throws {
        let everyday = SpacePersona.everyday.turnLines(standingNote: "NOTE", stance: "STANCE", tone: "TONE")
        #expect(everyday == ["NOTE", "STANCE", "TONE"])
        #expect(SpacePersona.everyday.usesIdeology)

        let file = Data(#"{"id":"alt-dimension","name":"Alt dimension","style":"Calm.","triggers":["alt dimension"],"use_ideology":false,"use_note":false}"#.utf8)
        let loaded = SpacePersonaSwitch.load(files: [("alt-dimension.json", file)])[1]
        #expect(!loaded.usesIdeology)
        let lines = loaded.turnLines(standingNote: "NOTE", stance: "STANCE", tone: "TONE")
        #expect(!lines.contains("NOTE") && !lines.contains("STANCE") && !lines.contains("TONE"))
        #expect(lines.first == SpacePersona.alwaysRules)
        #expect(lines.last?.contains("Calm.") == true)
        #expect(!loaded.speaksEnglishOnly && !lines.contains(SpacePersona.englishOnlyRule))
        let english = Data(#"{"id":"e","name":"E","style":"Calm.","reply_language":"english","hearing_language":"en-IN"}"#.utf8)
        let englishPersona = try JSONDecoder().decode(SpacePersona.self, from: english)
        #expect(englishPersona.speaksEnglishOnly && englishPersona.hearingLanguage == "en-IN")
        #expect(englishPersona.turnLines(standingNote: nil, stance: nil, tone: nil).last == SpacePersona.englishOnlyRule)
        #expect(!SpacePersona.everyday.speaksEnglishOnly && SpacePersona.everyday.hearingLanguage == nil)
        // A persona that says nothing keeps both, like the default.
        #expect(alt.usesIdeology && alt.usesNote)
        #expect(alt.turnLines(standingNote: "NOTE", stance: nil, tone: "").prefix(1) == ["NOTE"])
    }

    @Test func theBrainHearsTheStyleOnlyOutsideTheDefault() {
        #expect(SpacePersona.everyday.brainLine() == nil)
        #expect(alt.brainLine()?.contains("Calm, slow, mystic.") == true)
        #expect(SpacePersona.Voice(engine: "sarvam", speaker: "sunny").cloneID == nil)
        #expect(SpacePersona.Voice(engine: "sarvam-clone", voiceId: "").cloneID == nil)
    }
}
