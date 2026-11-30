//
//  SpacePersona.swift
//  ClickyCore
//
//  A Space bot's personas: the everyday one ("default", the bot as it is) and any number of others, each one file the
//  owner drops into the bot's folder on his Mac (never in the repo). A persona has a style for the brain, the phrases
//  that switch to it, and a voice. The owner says a phrase in the Space ("go to alternate dimension") and the bot
//  switches; "come back" brings back the default. Only this matching and the file format live here; the app applies it.
//

import Foundation

public struct SpacePersona: Codable, Equatable, Sendable {
    public struct Voice: Codable, Equatable, Sendable {
        /// "sarvam" (a stock speaker) or "sarvam-clone" (a voice made from a clip, `voiceId`).
        public var engine: String
        public var speaker: String?
        public var voiceId: String?
        /// BCP-47, e.g. "en-IN" or "hi-IN". Nil keeps the call's own language.
        public var language: String?
        public var pace: Double?

        public init(engine: String, speaker: String? = nil, voiceId: String? = nil, language: String? = nil, pace: Double? = nil) {
            self.engine = engine
            self.speaker = speaker
            self.voiceId = voiceId
            self.language = language
            self.pace = pace
        }

        /// The cloned voice to use, if this voice is one and has its id.
        public var cloneID: String? {
            guard engine == "sarvam-clone", let voiceId, !voiceId.isEmpty else { return nil }
            return voiceId
        }
    }

    public var id: String
    public var name: String
    /// How the bot talks while in this persona: given to the brain with each turn. Empty for the default.
    public var style: String
    /// Phrases that switch to this persona when the owner says them in the Space.
    public var triggers: [String]
    public var voice: Voice?
    /// Said once, in the persona's voice, right after switching (optional).
    public var greeting: String?
    /// The owner's ideology file goes to the brain with each turn ("use_ideology", default true).
    public var useIdeology: Bool?
    /// The dashboard's standing note, stance and tone go to the brain ("use_note", default true). Without them the
    /// persona's own style leads, and `alwaysRules` keeps the safety lines every persona has.
    public var useNote: Bool?
    /// "english": every reply in plain English in Latin letters, whatever language it's spoken to in, and the text goes
    /// to the voice as written (no Hindi-script step). Nil keeps the Space's own language rule.
    public var replyLanguage: String?
    /// Sarvam's listening language while this persona is on ("en-IN" keeps English words in Latin letters). Nil keeps
    /// the Space's own.
    public var hearingLanguage: String?

    enum CodingKeys: String, CodingKey {
        case id, name, style, triggers, voice, greeting
        case useIdeology = "use_ideology"
        case useNote = "use_note"
        case replyLanguage = "reply_language"
        case hearingLanguage = "hearing_language"
    }

    public init(id: String, name: String, style: String = "", triggers: [String] = [], voice: Voice? = nil, greeting: String? = nil,
                useIdeology: Bool? = nil, useNote: Bool? = nil) {
        self.id = id
        self.name = name
        self.style = style
        self.triggers = triggers
        self.voice = voice
        self.greeting = greeting
        self.useIdeology = useIdeology
        self.useNote = useNote
    }

    /// A hand-written file may leave out what it doesn't need (no style, no phrases).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decode(String.self, forKey: .name)
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? ""
        triggers = try c.decodeIfPresent([String].self, forKey: .triggers) ?? []
        voice = try c.decodeIfPresent(Voice.self, forKey: .voice)
        greeting = try c.decodeIfPresent(String.self, forKey: .greeting)
        useIdeology = try c.decodeIfPresent(Bool.self, forKey: .useIdeology)
        useNote = try c.decodeIfPresent(Bool.self, forKey: .useNote)
        replyLanguage = try c.decodeIfPresent(String.self, forKey: .replyLanguage)
        hearingLanguage = try c.decodeIfPresent(String.self, forKey: .hearingLanguage)
    }

    public var usesIdeology: Bool { useIdeology ?? true }
    public var speaksEnglishOnly: Bool { replyLanguage?.lowercased().hasPrefix("en") == true }
    public static let englishOnlyRule = "(Reply only in plain English, in Latin letters: no Hindi words and no Devanagari, even when "
        + "someone speaks Hindi or Hinglish to you.)"
    public var usesNote: Bool { useNote ?? true }

    /// What every persona keeps when it leaves the standing note out: no hate, no threats, no private details, facts real,
    /// short and spoken.
    public static let alwaysRules = "(Always: never a slur at anyone's religion, caste, race or nationality, never call a whole religion or "
        + "nation terrorists or inferior, no real threats, no private details. Keep facts real and never invent numbers or quotes. "
        + "Keep it short and spoken: two to four short sentences.)"

    /// The lines that go with each turn for this persona, in order, apart from the ideology (`usesIdeology`): the standing
    /// note, stance and tone for a persona that keeps them, else the rules every persona keeps; then the persona's style.
    public func turnLines(standingNote: String?, stance: String?, tone: String?) -> [String] {
        var lines: [String] = []
        if usesNote {
            lines += [standingNote, stance, tone].compactMap { $0 }.filter { !$0.isEmpty }
        } else {
            lines.append(Self.alwaysRules)
        }
        if let line = brainLine() { lines.append(line) }
        if speaksEnglishOnly { lines.append(Self.englishOnlyRule) }
        return lines
    }

    public static let defaultID = "default"
    /// The bot as it is: its usual note, voice and everything. Built in, so it can't go missing.
    public static let everyday = SpacePersona(id: defaultID, name: "Default")

    /// What brings back the default from any other persona.
    public static let returnPhrases = ["come back", "back to normal dimension", "back to the normal dimension", "back to normal",
                                       "normal dimension", "return to normal dimension"]

    /// The line given to the brain with each turn while this persona is on (nil for the default).
    public func brainLine() -> String? {
        let text = style.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != Self.defaultID, !text.isEmpty else { return nil }
        return "(You are in your \(name) persona right now: it replaces your usual personality, opinions and humour until told to come "
            + "back. Talk exactly like this: \(text) Stay in it.)"
    }

    /// A persona file's id: its name without the extension, lowercased, only letters, digits and dashes.
    public static func id(fromFileName fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension.lowercased()
        let kept = base.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(kept).split(separator: "-").joined(separator: "-")
    }
}

public enum SpacePersonaSwitch {
    /// Lowercase, punctuation and repeated spaces gone, "dimensions" counted as "dimension".
    public static func normalized(_ text: String) -> String {
        let lowered = text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(lowered).split(separator: " ").map { word in word == "dimensions" ? "dimension" : String(word) }.joined(separator: " ")
    }

    /// The persona the owner's words switch to, or nil to stay. A persona's own phrase wins over the way back; the way
    /// back only counts while another persona is on, so "come back later" in the default changes nothing.
    public static func decide(heard: String, personas: [SpacePersona], activeID: String) -> String? {
        let words = " " + normalized(heard) + " "
        guard words.count > 2 else { return nil }
        for persona in personas where persona.id != SpacePersona.defaultID && persona.id != activeID {
            for trigger in persona.triggers {
                let phrase = normalized(trigger)
                if !phrase.isEmpty, words.contains(" " + phrase + " ") { return persona.id }
            }
        }
        if activeID != SpacePersona.defaultID {
            for phrase in SpacePersona.returnPhrases.map(normalized) where words.contains(" " + phrase + " ") {
                return SpacePersona.defaultID
            }
        }
        return nil
    }

    /// The default first, then the others by name; a broken or duplicate file is left out.
    public static func load(files: [(name: String, data: Data)]) -> [SpacePersona] {
        var seen: Set<String> = [SpacePersona.defaultID]
        var loaded: [SpacePersona] = []
        for file in files where file.name.hasSuffix(".json") {
            guard var persona = try? JSONDecoder().decode(SpacePersona.self, from: file.data) else { continue }
            if persona.id.isEmpty { persona.id = SpacePersona.id(fromFileName: file.name) }
            guard !seen.contains(persona.id), !persona.name.isEmpty else { continue }
            seen.insert(persona.id)
            loaded.append(persona)
        }
        return [SpacePersona.everyday] + loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
