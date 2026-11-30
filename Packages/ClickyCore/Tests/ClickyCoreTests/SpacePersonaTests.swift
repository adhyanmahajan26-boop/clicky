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

    @Test func theBrainHearsTheStyleOnlyOutsideTheDefault() {
        #expect(SpacePersona.everyday.brainLine() == nil)
        #expect(alt.brainLine()?.contains("Calm, slow, mystic.") == true)
        #expect(SpacePersona.Voice(engine: "sarvam", speaker: "sunny").cloneID == nil)
        #expect(SpacePersona.Voice(engine: "sarvam-clone", voiceId: "").cloneID == nil)
    }
}
