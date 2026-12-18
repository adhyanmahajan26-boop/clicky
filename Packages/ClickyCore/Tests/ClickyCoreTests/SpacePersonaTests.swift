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

    @Test func misheardAndHindiScriptPhrasesStillSwitch() throws {
        var fuzzy = alt
        fuzzy.triggers = []
        fuzzy.triggerWords = [["altern", "alter net", "अल्टर", "ऑल्टर", "आल्टर"], ["dimen", "demen", "डाइमें", "डायमें", "डाईमें"]]
        let all = [SpacePersona.everyday, fuzzy]
        for said in ["go to alternate dimensions", "go to alternative dimention", "गो टू अल्टरनेट डाइमेंशन", "चलो ऑल्टरनेट डायमेंशन में",
                     "bhai alternate wali dimension", "Alternate. Dimension!"] {
            #expect(SpacePersonaSwitch.decide(heard: said, personas: all, activeID: "default") == "alt-dimension", "\(said)")
        }
        for said in ["alternate plan", "a new dimension of cricket", "डाइमेंशन", ""] {
            #expect(SpacePersonaSwitch.decide(heard: said, personas: all, activeID: "default") == nil, "\(said)")
        }
        #expect(SpacePersonaSwitch.decide(heard: "कम बैक", personas: all, activeID: "alt-dimension") == "default")
        #expect(SpacePersonaSwitch.normalized("डाइमेंशन") == "डाइमेंशन")
    }

    @Test func anyoneSwitchesUnlessThePersonaSaysBoss() throws {
        let file = Data(#"{"id":"alt-dimension","name":"Alt","triggers":["alternate dimension"],"switch_by":"boss"}"#.utf8)
        let bossOnly = try JSONDecoder().decode(SpacePersona.self, from: file)
        let all = [SpacePersona.everyday, bossOnly]
        #expect(SpacePersonaSwitch.decide(heard: "alternate dimension", personas: all, activeID: "default", fromTheBoss: false) == nil)
        #expect(SpacePersonaSwitch.decide(heard: "alternate dimension", personas: all, activeID: "default", fromTheBoss: true) == "alt-dimension")
        #expect(SpacePersonaSwitch.decide(heard: "come back", personas: all, activeID: "alt-dimension", fromTheBoss: false) == nil)
        #expect(SpacePersonaSwitch.decide(heard: "alternate dimension", personas: [SpacePersona.everyday, alt], activeID: "default",
                                          fromTheBoss: false) == "alt-dimension")
    }

    @Test func aBossOnlyPersonaTakesOnlyTheBossesReadName() throws {
        let file = Data(#"{"id":"alt-dimension","name":"Alt","triggers":["alternate dimension"],"switch_by":"boss"}"#.utf8)
        let all = [SpacePersona.everyday, try JSONDecoder().decode(SpacePersona.self, from: file)]
        let said = "go to alternate dimension"
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .boss) == .init(to: "alt-dimension", refused: nil))
        // An unread name can't switch a boss-only persona: strangers did it three times in one Space (11 Dec).
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .unknown)?.refused != nil)
        #expect(SpacePersonaSwitch.attempt(heard: "come back", personas: all, activeID: "alt-dimension", speaker: .unknown)?.refused != nil)
        #expect(SpacePersonaSwitch.attempt(heard: "come back", personas: all, activeID: "alt-dimension", speaker: .boss)?.refused == nil)
        // A persona with no "boss" rule still takes anyone.
        let open = [SpacePersona.everyday, try JSONDecoder().decode(SpacePersona.self, from: Data(#"{"id":"alt-dimension","name":"Alt","triggers":["alternate dimension"]}"#.utf8))]
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: open, activeID: "default", speaker: .unknown) == .init(to: "alt-dimension", refused: nil))
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .other("SouLDia"))?.refused == "SouLDia isn't the boss")
        #expect(SpacePersonaSwitch.attempt(heard: "come back", personas: all, activeID: "alt-dimension", speaker: .other("Sam Gar"))?.refused != nil)
        #expect(SpacePersonaSwitch.attempt(heard: "nice weather", personas: all, activeID: "default", speaker: .boss) == nil)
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

struct SpacePersonaVoiceTextTests {
    private func persona(_ json: String) throws -> SpacePersona { try JSONDecoder().decode(SpacePersona.self, from: Data(json.utf8)) }

    @Test func anEnglishOnlyClonedVoiceGetsItsHindiWordsInDevanagari() throws {
        // Alt dimension: English replies, a cloned voice. Its Hindi words said hard and wrong in Roman (12 Dec).
        let alt = try persona(#"{"id":"alt-dimension","name":"Alt","reply_language":"english","voice":{"engine":"sarvam-clone","voiceId":"svc-1","language":"hi-IN"}}"#)
        #expect(alt.speaksEnglishOnly)
        #expect(alt.voiceText("Haan bhai, main yahin hun.", script: .whole) == "हाँ भाई, मैं यहीं हूँ.")
        #expect(alt.voiceText("Main sach mein bol raha hun.", script: .whole) == "मैं सच में बोल रहा हूँ.")
        // A word the table doesn't know doesn't keep the rest in Roman, for a cloned voice.
        #expect(alt.voiceText("Main bas popcorn pakad ke baitha hun.", script: .whole) == "मैं बस popcorn pakad के baitha हूँ.")
        // English as written, "main" in English too.
        #expect(alt.voiceText("The main point is, who told you that?", script: .whole) == "The main point is, who told you that?")
        #expect(alt.voiceText("Oh really, bring me the source, my friend.", script: .whole) == "Oh really, bring me the source, my friend.")
        #expect(alt.voiceText("Bhai, check your scorecard.", script: .whole) == "Bhai, check your scorecard.")
    }

    @Test func aStockSpeakerKeepsTheSpacesScriptSetting() throws {
        let english = try persona(#"{"id":"plain","name":"Plain","reply_language":"english"}"#)
        #expect(english.voiceText("Haan bhai, ye debate interesting hai.", script: .whole) == HinglishVoiceText.spoken("Haan bhai, ye debate interesting hai.", script: .whole))
        #expect(english.voiceText("Haan bhai, main yahin hun.", script: .roman) == "Haan bhai, main yahin hun.")
        #expect(SpacePersona.everyday.voiceText("Main yahin hun!", script: .mixed) == "Main यहीं हूँ!")
    }

    @Test func theAltDimensionFileSpeaksHindiMode() throws {
        // The persona file as installed: Hindi mode for its cloned voice, still English replies.
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VelloXSpace/personas/alt-dimension.json")
        guard let data = try? Data(contentsOf: url) else { return }
        let alt = try JSONDecoder().decode(SpacePersona.self, from: data)
        #expect(alt.voice?.cloneID != nil && alt.voice?.language == "hi-IN" && alt.speaksEnglishOnly)
    }
}

struct CallPersonaSwitchTests {
    let english = SpacePersona(id: "alt-dimension", name: "Alt Dimension (English)", style: "Calm and sharp.",
                               triggers: ["alt dimension", "english mein bolo", "english mode"],
                               voice: .init(engine: "sarvam-clone", speaker: "sunny", voiceId: "svc-1", language: "hi-IN"))
    var hindi: SpacePersona {
        var persona = SpacePersona(id: "alt-dimension-hindi", name: "Alt Dimension (Hindi)", style: "Hinglish.",
                                   triggers: ["hindi mein bolo", "hindi mode", "हिंदी में बोलो"],
                                   voice: .init(engine: "sarvam-clone", speaker: "sunny", voiceId: "svc-1", language: "hi-IN"))
        persona.switchBy = "boss"
        return persona
    }
    var all: [SpacePersona] { [SpacePersona.everyday, english, hindi] }

    @Test func hindiAndEnglishSwitchBothWaysForTheOwner() {
        let calls = SpacePersona.callReturnPhrases
        #expect(SpacePersonaSwitch.attempt(heard: "Vello, hindi mein bolo", personas: all, activeID: "alt-dimension", speaker: .boss, returnPhrases: calls)
                == .init(to: "alt-dimension-hindi", refused: nil))
        #expect(SpacePersonaSwitch.attempt(heard: "हिंदी में बोलो", personas: all, activeID: "alt-dimension", speaker: .boss, returnPhrases: calls)?.to
                == "alt-dimension-hindi")
        #expect(SpacePersonaSwitch.attempt(heard: "okay English mein bolo now", personas: all, activeID: "alt-dimension-hindi", speaker: .boss,
                                           returnPhrases: calls)?.to == "alt-dimension")
    }

    @Test func someoneElseInTheSpaceCantSwitchToHindi() {
        let attempt = SpacePersonaSwitch.attempt(heard: "hindi mein bolo", personas: all, activeID: "alt-dimension", speaker: .other("someone in the room"),
                                                 returnPhrases: SpacePersona.callReturnPhrases)
        #expect(attempt?.to == "alt-dimension-hindi")
        #expect(attempt?.refused != nil)
    }

    @Test func everydayWordsDontDropThePersonaOnACall() {
        let calls = SpacePersona.callReturnPhrases
        #expect(SpacePersonaSwitch.decide(heard: "come back to this later", personas: all, activeID: "alt-dimension", returnPhrases: calls) == nil)
        #expect(SpacePersonaSwitch.decide(heard: "things are back to normal now", personas: all, activeID: "alt-dimension", returnPhrases: calls) == nil)
        #expect(SpacePersonaSwitch.decide(heard: "use your normal voice", personas: all, activeID: "alt-dimension", returnPhrases: calls) == "default")
        // The Space bot keeps its wider way back.
        #expect(SpacePersonaSwitch.decide(heard: "come back", personas: all, activeID: "alt-dimension") == "default")
    }

    @Test func aClonedVoiceGetsItsHindiWordsInDevanagari() {
        #expect(hindi.voiceText("Haan bhai, main yahin hun.", script: .mixed).contains("मैं"))
        #expect(english.voiceText("So who's defending this, you or your cousin?", script: .mixed) == "So who's defending this, you or your cousin?")
    }
}
