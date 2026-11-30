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

    @Test func aBossOnlyPersonaTakesTheBossOrAnUnreadNameButNotSomeoneElse() throws {
        let file = Data(#"{"id":"alt-dimension","name":"Alt","triggers":["alternate dimension"],"switch_by":"boss"}"#.utf8)
        let all = [SpacePersona.everyday, try JSONDecoder().decode(SpacePersona.self, from: file)]
        let said = "go to alternate dimension"
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .boss) == .init(to: "alt-dimension", refused: nil))
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .unknown) == .init(to: "alt-dimension", refused: nil))
        #expect(SpacePersonaSwitch.attempt(heard: said, personas: all, activeID: "default", speaker: .other("SouLDia"))?.refused == "SouLDia isn't the boss")
        #expect(SpacePersonaSwitch.attempt(heard: "come back", personas: all, activeID: "alt-dimension", speaker: .other("Sam Gar"))?.refused != nil)
        #expect(SpacePersonaSwitch.attempt(heard: "nice weather", personas: all, activeID: "default", speaker: .boss) == nil)
        // The boss's Space name is matched loosely, as the bot's settings save it.
        let bosses = SpaceBoss.names(saved: "token-tirri, human tirri")
        for read in ["Human Tirri", "human-tirri", "humantirri", "HUMAN TIRRI"] { #expect(SpaceBoss.isBoss(read, bossNames: bosses), "\(read)") }
        #expect(!SpaceBoss.isBoss("Sam Gar", bossNames: bosses))
    }

    @Test func aPetPhrasePersonaKeepsItsTagsButNotWholeRepeats() throws {
        var strict = SpaceRecentSentences()
        var lenient = SpaceRecentSentences()
        let first = "Your phone is a portal, it eats your attention, you understand, right?"
        let second = "Cricket is a show for the sleeping mind, you understand, right?"
        // The usual filter on this base doesn't flag a shared closer either; the lenient one must not.
        _ = strict.isARepeat(first)
        let lenientFirst = lenient.isARepeat(first, lenient: true), lenientSecond = lenient.isARepeat(second, lenient: true)
        #expect(!lenientFirst && !lenientSecond)
        let lenientAgain = lenient.isARepeat("Your phone is a portal, it eats your attention, you understand right?", lenient: true)
        #expect(lenientAgain)
        let file = Data(#"{"name":"Alt","repeat_check":"lenient"}"#.utf8)
        #expect(try JSONDecoder().decode(SpacePersona.self, from: file).repeatsAreLenient)
        #expect(!SpacePersona.everyday.repeatsAreLenient && !SpacePersona.everyday.repeatCheckIsOff)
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
