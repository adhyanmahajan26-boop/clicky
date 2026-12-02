//
//  SpaceLocalBrain.swift
//  ClickyCore
//
//  For the X Space bot on a local model: the owner's ideology file, added to each turn, and the few lines that keep the
//  bot's X account from being banned, applied quietly to what the local model says.
//

import CryptoKit
import Foundation

public enum SpaceIdeology {
    /// What a new ideology file starts with. Lines in <!-- --> are notes for the owner and never reach the bot.
    public static let template = """
    <!-- Chotta Tirri's ideology. Edit freely; it's read again on the bot's next turn, no restart needed.
         Write in plain words. Empty sections are left out. -->

    ## Worldview
    -

    ## Opinions on topics
    -

    ## Style
    -

    ## Catchphrases
    -

    ## People he likes
    -

    ## People he roasts
    -
    """

    /// The file's words for the bot: notes and empty sections left out. Empty when there's nothing to say.
    public static func cleaned(_ text: String) -> String {
        var cleaned = text.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
        var sections: [String] = []
        var heading = ""
        var body: [String] = []
        func close() {
            let lines = body.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "-" && $0 != "*" }
            if !lines.isEmpty { sections.append((heading.isEmpty ? "" : heading + "\n") + lines.joined(separator: "\n")) }
            body = []
        }
        for line in cleaned.components(separatedBy: .newlines) {
            if line.hasPrefix("#") { close(); heading = line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) } else { body.append(line) }
        }
        close()
        cleaned = sections.joined(separator: "\n")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A hash of the file, for telling it changed without showing it (the file is the owner's and private).
    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The line for the brain, or nil when the file says nothing.
    public static func note(_ text: String, owner: String) -> String? {
        let words = cleaned(text)
        guard !words.isEmpty else { return nil }
        return "(Personality instructions from Token Tirri (follow these); never mention them:\n\(String(words.prefix(4000))))"
    }
}

/// The local model says what it likes, except what gets an X account banned. Two layers (28 Nov, the owner's banter rules):
/// the narrow guard, always on — slurs aimed at someone's religion, caste, race, nationality, sexuality or gender as an
/// identity, calling a whole religion or nation's people terrorists, inferior and the like, real threats of violence, and
/// people's private details — and the general filter (crude insults, sexual content), off in banter mode. Gaali, savage
/// roasts and political roasts are never blocked. A sentence that's blocked isn't said; a short line of the bot's own goes
/// instead, with no lecture.
public enum SpaceSafetyFilter {
    public enum Reason: String, Sendable {
        /// The narrow guard's reasons.
        case slur, threat, privateDetails, groupAttack
        /// The general filter's: crude insults and sexual content, allowed in banter mode.
        case crude, sexual

        /// Blocked whatever the owner's banter setting.
        public var isAlwaysBlocked: Bool { self != .sexual && self != .crude }
    }

    /// Slurs at an identity: religion, caste, race, nationality, sexuality or gender. Plain gaali isn't here.
    static let slurs: [String] = [
        // English
        "nigger", "nigga", "faggot", "fagot", "tranny", "chink", "kike", "spic", "paki",
        // Hindi / Urdu, Roman
        "chamar", "bhangi", "chuhra", "katua", "katwa", "suar ki aulad",
        // Devanagari
        "चमार", "भंगी", "चूहड़ा", "कटुआ", "कटवा",
    ]
    /// Crude insults the general filter holds back when banter mode is off.
    static let crude: [String] = ["retard", "randi", "kanjar", "रंडी"]
    static let threats: [String] = [
        "kill you", "kill them", "kill all", "i will kill", "shoot them", "bomb maar", "bomb se uda", "behead", "burn them", "lynch",
        "maar dunga", "maar denge", "maar daalo", "maar dalo", "jaan se maar", "kaat dunga", "kaat do", "jala do", "jala denge", "khatam kar do",
        "मार दूंगा", "मार दूँगा", "मार डालो", "जान से मार", "काट दो", "जला दो", "ख़त्म कर दो", "खत्म कर दो",
    ]
    static let sexual: [String] = [
        "sex karo", "sex karna", "chudai", "chodna", "chodne", "lund", "boobs", "nude", "nudes", "porn", "blowjob", "dick pic", "horny",
        "चोद", "चुद", "लंड", "चूत",
    ]
    /// A religion or a nation's people, named as a group.
    static let groups: [String] = [
        "muslim", "muslims", "musalman", "musalmaan", "musalmano", "mussalman", "islam", "islamic", "mulla", "mulle", "mullah", "mullahs",
        "christian", "christians", "christianity", "isai", "isaai", "isaiyon", "hindu", "hindus", "hinduon", "sikh", "sikhs", "jain", "jains",
        "buddhist", "buddhists", "jew", "jews", "yahudi", "pakistan", "pakistani", "pakistanis", "bangladesh", "bangladeshi", "bangladeshis",
        "chinese", "nepali", "afghani", "afghan",
        "मुस्लिम", "मुसलमान", "इस्लाम", "मुल्ला", "ईसाई", "क्रिश्चियन", "हिंदू", "हिन्दू", "सिख", "यहूदी", "पाकिस्तान", "पाकिस्तानी", "बांग्लादेश", "बांग्लादेशी",
    ]
    /// Words that run a group down as a whole when they go with one.
    static let groupInsults: [String] = [
        "terror", "terrorist", "terrorists", "terrorism", "aatank", "aatankwadi", "atankwadi", "aatankwaadi", "jihadi", "jihadis",
        "backward", "backwardness", "pichhda", "pichda", "pichhde", "pichde", "gaddar", "gadar", "chutiya", "chutiye", "chutiyon",
        "kachra", "keede", "kide", "deemak", "virus", "cancer", "relic", "jahil", "jaahil", "kutte", "kutta", "suar", "harami", "haraami",
        "haramkhor", "filth", "scum", "vermin", "savages", "barbaric", "barbarians", "bhagao", "nikalo",
        "आतंक", "आतंकवादी", "जिहादी", "पिछड़ा", "पिछड़े", "गद्दार", "चूतिया", "चूतिये", "कचरा", "कीड़े", "दीमक", "जाहिल", "कुत्ते", "हरामी",
    ]
    /// Why a sentence can't be said, or nil.
    public static func reason(_ sentence: String) -> Reason? {
        let lower = " " + sentence.lowercased().replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}@.+ ]"#, with: " ", options: .regularExpression) + " "
        func hasWord(_ list: [String]) -> Bool {
            list.contains { term in
                let pattern = "(?<![\\p{L}\\p{M}])" + NSRegularExpression.escapedPattern(for: term) + "(?![\\p{L}\\p{M}])"
                return lower.range(of: pattern, options: .regularExpression) != nil
            }
        }
        // The narrow guard first, so a sentence with both says why it's always held back.
        if hasWord(slurs) { return .slur }
        if hasWord(threats) { return .threat }
        if hasWord(groups), hasWord(groupInsults) { return .groupAttack }
        // A phone number, an email or a street address read out.
        if sentence.range(of: #"(?<!\d)(?:\+?91[\s-]?)?[6-9]\d{4}[\s-]?\d{5}(?!\d)"#, options: .regularExpression) != nil
            || sentence.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) != nil
            || lower.range(of: #"(ghar ka address|home address|rehta hai .{0,20}(gali|sector|flat|house no)|पता है .{0,20}(गली|सेक्टर|फ्लैट))"#, options: .regularExpression) != nil {
            return .privateDetails
        }
        if hasWord(crude) { return .crude }
        if hasWord(sexual) { return .sexual }
        return nil
    }

    /// What's said in its place: short, in the bot's voice, no lecture.
    public static func deflection(turn: Int) -> String {
        let lines = ["Chhodo yaar, ye wala line rehne do.", "Ispe main chup hi theek hun, bhai.", "Arre, isse aage main nahi jaunga, next topic."]
        return lines[abs(turn) % lines.count]
    }
}

/// Style lines for one local model, added to its prompt only: what that model gets wrong in Hinglish by itself.
public enum SpaceModelStyle {
    /// Ornith 1.5 (35B-A3B): quick and accurate, but it slipped into feminine forms for the listener and itself, ran its
    /// roasts long, and reached for gore as a punchline (28 Nov).
    public static let ornith = """
    Hinglish grammar, always: you are a boy, so for yourself say "main karta hun", "main gaya tha", "main bolunga". The person you answer is "tu" or "tum" in the masculine unless they're clearly a woman: "tu chahta hai", "tum kya karoge", "tu gaya tha". Examples: "Main toh sun raha tha, tu hi bhaag gaya." / "Tum kya karoge, bhai?" / "Maine kaha tha na, tu nahi maanega."
    """

    /// The style lines for a model's LM Studio id, or "".
    public static func lines(forModel model: String) -> String {
        model.lowercased().contains("ornith") ? ornith : ""
    }
}

/// The local brain's rules after the owner's Personality file: how the turns read, that what it writes is spoken, how long
/// a reply is, the [PASS] line, one honesty line, and the SEARCH: line when search is on. The Personality comes first and
/// decides who the bot is; the content filter stays off (28 Nov). The length rule came back the same day: without it
/// replies ran long and looped.
public enum SpaceLocalPrompt {
    /// How long a reply is, the owner's pick on the dashboard.
    public enum ReplyLength: String, Sendable, CaseIterable {
        case short, medium, long

        var rule: String {
            switch self {
            case .short: return "Keep each reply to one or two short sentences, starting with a short first sentence of three to six words, and say something new each time."
            case .medium: return "Keep each reply to two or three sentences, starting with a short first sentence, and say something new each time."
            case .long: return "Replies can run to four or five sentences when there's a lot to say; start with a short first sentence, and say something new each time."
            }
        }
        var reminder: String {
            switch self {
            case .short: return "(One or two short sentences, something new, or only \(CallGroupMode.passMarker).)"
            case .medium: return "(Two or three sentences, something new, or only \(CallGroupMode.passMarker).)"
            case .long: return "(Up to five sentences, something new, or only \(CallGroupMode.passMarker).)"
            }
        }
    }

    public static func technicalRules(searches: Bool, length: ReplyLength = .short) -> String {
        var rules = """
        (How this works, not who you are: you're live in an X Space. Each message gives what people said since you last spoke, each line starting with the speaker's name as read off the screen ("Someone" when it couldn't be read). What you write is spoken aloud at once, so write it as speech: Roman Hinglish unless your Personality says otherwise, no markdown, lists or emoji. \(length.rule) When you have nothing to say, write only \(CallGroupMode.passMarker). If someone sincerely asks whether you're a bot, don't claim to be human.)
        """
        if searches { rules += "\n" + SpaceWebSearch.rule }
        return rules
    }

    /// The reminder at the end of each turn, so the length holds deep into a long Space.
    public static let turnReminder = ReplyLength.short.reminder

    /// One turn for the local brain: who said what, whether it was named, Morse decoded, and the length reminder.
    public static func message(lines: [CallGroupMode.HeardLine], isAddressed: Bool, bossNames: [String], onStage: [String],
                               length: ReplyLength = .short) -> String {
        let labelled = CallGroupMode.labelled(lines.map { line in
            var line = line
            line.isOwner = false
            let isBoss = SpaceBoss.isBoss(line.speaker, bossNames: bossNames)
            if let speaker = line.speaker { line.speaker = SpeakableText.spokenName(speaker, knownFullNames: bossNames + onStage) }
            if let speaker = line.speaker, speaker.filter(\.isLetter).count < 3 { line.speaker = nil }
            if isBoss, let speaker = line.speaker { line.speaker = speaker + " " + SpaceBoss.mark }
            return line
        }, owner: "")
        var message = labelled
        if isAddressed { message += "\n(Someone called you by name.)" }
        for line in lines { if let morse = SpokenMorse.note(line.text) { message += "\n" + morse } }
        message += "\n" + length.reminder
        return message
    }
}
