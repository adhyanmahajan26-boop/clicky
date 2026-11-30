//
//  SpaceSpeech.swift
//  ClickyCore
//
//  What the X Space bot says, made sayable, and how it behaves while talking. In a public Space on 25 Nov it wrote Punjabi
//  in Gurmukhi, which Sarvam's voice can't read, so people heard nothing while the bot thought it had spoken; it said names
//  as the screen shows them ("token-t…"); and the crowd talking over it cut its answers off halfway.
//

import Foundation

public enum SpeakableText {
    /// Whether the voice can read every letter: Latin and Devanagari only (Sarvam's Bulbul and Apple's Hindi voices).
    public static func isSpeakable(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            guard CharacterSet.letters.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) else { return true }
            return isLatin(scalar) || isDevanagari(scalar)
        }
    }

    /// The text the voice can read: anything in another script (Gurmukhi, Tamil, Arabic…) written in Roman letters, with
    /// the accents taken off. Text it can already read comes back as it was.
    public static func speakable(_ text: String) -> String {
        guard !isSpeakable(text) else { return text }
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        return latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
    }

    static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)
    }

    static func isDevanagari(_ scalar: Unicode.Scalar) -> Bool {
        (0x0900...0x097F).contains(scalar.value) || (0xA8E0...0xA8FF).contains(scalar.value)
    }

    /// A name as it's said: no emoji or "…", underscores and hyphens as spaces, and a name the Space shortened
    /// ("token-t…") written out from a full one that's known ("token-tirri" → "Token Tirri").
    public static func spokenName(_ name: String, knownFullNames: [String] = []) -> String {
        var shown = name.trimmingCharacters(in: .whitespaces)
        let wasShortened = shown.hasSuffix("…") || shown.hasSuffix("...")
        shown = shown.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        let shownKey = SpaceSpeakerName.skeleton(shown)
        if shownKey.count >= 3, let full = knownFullNames.first(where: { full in
            let fullKey = SpaceSpeakerName.skeleton(full)
            return fullKey.count > shownKey.count && fullKey.hasPrefix(shownKey) && (wasShortened || shownKey.count >= 5)
        }) {
            shown = full
        }
        var words: [String] = []
        var current = ""
        for character in shown {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        let said = words.map { word -> String in
            // "tirri" and "TIRRI" are said "Tirri"; "McKay" and "iPhone" stay as they are.
            guard word.first?.isLetter == true, word == word.lowercased() || word == word.uppercased(), word.count > 1 else { return word }
            return word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
        return said.isEmpty ? name : said
    }
}

/// How the X Space bot takes part, picked in its settings or call window, or switched by its boss in the Space.
public enum SpaceStance: String, CaseIterable, Sendable {
    case normal, debate, arguing, agreeing

    public var title: String {
        switch self {
        case .normal: return "Normal"
        case .debate: return "Debate"
        case .arguing: return "Arguing"
        case .agreeing: return "Agreeing"
        }
    }

    /// What the brain is told each turn. `target`: the one speaker it's for, as the Space names them; empty, everyone.
    public func instruction(target: String) -> String? {
        let who = target.trimmingCharacters(in: .whitespaces).isEmpty ? "anyone" : target.trimmingCharacters(in: .whitespaces)
        let whose = who == "anyone" ? "someone's" : "\(who)'s"
        let onlyThem = who == "anyone" ? "" : " Only lines labelled \(who) count; with everyone else, take part as usual."
        let decency = " Argue against ideas, never the person: no insults, slurs, profanity at anyone, or mocking their looks, identity or voice, and no piling on. If they or a host ask you to stop, stop."
        switch self {
        case .normal:
            return nil
        case .debate:
            return "(Stance for this Space: when \(who) makes a point, take the other side and debate it. Be sharp, witty and confident, with real arguments, facts and examples, and concede good points. Two to four short sentences, then let them answer." + decency + onlyThem + ")"
        case .arguing:
            return "(Stance for this Space: push back on \(whose) points hard and keep at it: challenge their claims, ask for evidence, and don't let a weak point go. Stay sharp and witty, two to four short sentences at a time." + decency + onlyThem + ")"
        case .agreeing:
            return "(Stance for this Space: back \(who) up. Agree with their points, add a reason, example or fact that builds on them, and keep the energy up, two or three short sentences at a time." + onlyThem + ")"
        }
    }

    /// A stance switch the bot wrote for its boss: "[STANCE: debate PEW]", "[STANCE: normal]". The stance, and the target
    /// after it (empty for everyone).
    public static func command(in reply: String) -> (stance: SpaceStance, target: String)? {
        guard let match = reply.range(of: #"\[\s*STANCE\s*:\s*([A-Za-z]+)\s*([^\]]*)\]"#, options: .regularExpression) else { return nil }
        let inside = String(reply[match]).dropFirst().dropLast().split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let parts = inside.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first, let stance = SpaceStance(rawValue: first.lowercased()) else { return nil }
        let target = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " @")) : ""
        return (stance, target)
    }
}

/// Whether someone talking over the bot in a Space stops it mid-sentence. In a busy Space people talk over each other all
/// the time, and stopping for every few words left half its answers unsaid. Only its boss, or someone who calls it by
/// name and keeps talking, stops it at once; anyone else lets it finish the sentence it's on, then it stops.
public enum SpaceInterruption {
    /// New words, from someone who called it by name, that stop it at once.
    public static let wordsToStopForSomeoneAddressingIt = 4

    public enum Decision: Equatable, Sendable {
        case stopNow
        case finishTheSentence
        case carryOn
    }

    public static func decision(newWords: Int, isAddressed: Bool, byBoss: Bool) -> Decision {
        if byBoss && newWords >= 2 { return .stopNow }
        if isAddressed && newWords >= wordsToStopForSomeoneAddressingIt { return .stopNow }
        return newWords >= CallGroupMode.partialWordsToCutIn ? .finishTheSentence : .carryOn
    }
}

/// How the X Space bot sounds, next to its stance: picked in its settings or call window, or switched by its boss.
public enum SpaceTone: String, CaseIterable, Sendable {
    case normal, witty, serious, chill, custom

    public var title: String {
        switch self {
        case .normal: return "Normal"
        case .witty: return "Witty/funny"
        case .serious: return "Serious"
        case .chill: return "Chill"
        case .custom: return "Custom"
        }
    }

    /// What the brain is told each turn. `custom`: the owner's own line, for `.custom`.
    public func instruction(custom: String) -> String? {
        switch self {
        case .normal:
            return nil
        case .witty:
            return "(Tone: witty and funny. Quick jokes, playful lines and light teasing of ideas, never of people, with every claim still true.)"
        case .serious:
            return "(Tone: serious. Calm, precise and thoughtful, no jokes, facts first.)"
        case .chill:
            return "(Tone: chill. Relaxed and easy-going, friendly, never heated, short and warm.)"
        case .custom:
            let line = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : "(Tone, as the person who runs you put it: \(line) Your other rules still hold.)"
        }
    }

    /// A tone switch the bot wrote for its boss: "[TONE: witty]", "[TONE: custom like a sports commentator]".
    public static func command(in reply: String) -> (tone: SpaceTone, custom: String)? {
        guard let match = reply.range(of: #"\[\s*TONE\s*:\s*([A-Za-z/]+)\s*([^\]]*)\]"#, options: .regularExpression) else { return nil }
        let inside = String(reply[match]).dropFirst().dropLast().split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let parts = inside.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first?.lowercased() else { return nil }
        let name = first.hasPrefix("witty") || first == "funny" ? "witty" : first
        guard let tone = SpaceTone(rawValue: name) else { return nil }
        return (tone, parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
    }
}

/// The owner's rules for talking over and being talked over in a Space (25 Nov, after a public Space):
/// while the bot speaks it yields only to another voice that keeps going for more than 2 s, and then at once; it never
/// starts over someone, and drops a reply whose moment has passed; and a stop word from anyone stops it at once, and it
/// stays quiet until it's named again or its boss tells it to talk.
public enum SpaceFloor {
    /// Another voice on the Space's audio this long while the bot talks makes it stop. Laughs and "haan" are shorter.
    public static let yieldAfterOtherVoiceSeconds = 2.0
    /// Quiet needed before a reply that waited starts.
    /// 0.7 s since 28 Nov (was 0.4): at 0.4 s it started in breaths mid-sentence and was talked over and had to stop.
    public static let quietBeforeStartingSeconds = 0.7
    /// A reply that couldn't start within this long of being ready is dropped: the moment has passed. 10 s since 28 Nov:
    /// in a busy Space 26 of 38 replies were dropped at 4 s and the bot hardly spoke.
    public static let dropAfterWaitingSeconds = 10.0

    /// Whether the bot stops talking now: another voice has gone on for `otherVoiceSeconds` while it speaks.
    /// `after`: the owner's own yield time from the dashboard, when set.
    public static func yields(otherVoiceSeconds: Double, after: Double = yieldAfterOtherVoiceSeconds) -> Bool {
        otherVoiceSeconds > after
    }

    public enum StartDecision: Equatable, Sendable {
        case start
        case wait
        case drop
    }

    /// Whether a reply that's ready starts now. `someoneIsSpeaking`: a voice on the Space's audio now. `quietSeconds`:
    /// since it stopped. `secondsWaiting`: since the reply was ready. `talkMovedOn`: new words were heard since the turn
    /// this answers.
    /// `requiredQuiet`: the quiet the turn needs before the bot's voice may start (`CallOwnAccount.pauseBeforeAnswering`):
    /// a reply that was started early, on the words so far, still waits for it.
    public static func startDecision(someoneIsSpeaking: Bool, quietSeconds: Double, secondsWaiting: Double, talkMovedOn: Bool,
                                     requiredQuiet: Double = quietBeforeStartingSeconds, neverDrops: Bool = false,
                                     minimumQuiet: Double = quietBeforeStartingSeconds,
                                     dropAfterSeconds: Double = dropAfterWaitingSeconds) -> StartDecision {
        // `neverDrops`: a reply waits for its gap however long it takes (the owner's rule from 28 Nov to 1 Dec).
        if !neverDrops, talkMovedOn || secondsWaiting > dropAfterSeconds { return .drop }
        // `minimumQuiet`: the shortest gap the bot starts in (the owner's gap wait from the dashboard, when set).
        if someoneIsSpeaking || quietSeconds < max(minimumQuiet, requiredQuiet) { return .wait }
        return .start
    }
}

public enum SpaceStopWords {
    /// Said alone (a short utterance), any of these stops the bot.
    static let phrases = [
        "stop", "stop it", "stop talking", "please stop", "ruko", "ruk", "ruk jao", "ruko yaar", "bas", "bas karo", "bas kar", "bas bas",
        "chup", "chup karo", "chup kar", "chup ho jao", "shut up", "be quiet", "quiet", "enough", "khamosh",
        "रुको", "रुक जाओ", "बस", "बस करो", "चुप", "चुप करो", "चुप हो जाओ", "ख़ामोश", "खामोश",
        "ਰੁਕੋ", "ਰੁਕ ਜਾ", "ਬੱਸ", "ਬਸ ਕਰ", "ਚੁੱਪ", "ਚੁੱਪ ਕਰ", "ਚੁੱਪ ਕਰੋ",
    ]
    /// "bas" and "enough" are also "that's it" about anything ("बस हो गई", a public Space, 26 Nov: the bot went quiet for
    /// the rest of it). Alone or with other stop words they stop the bot; in other talk only when it's named.
    static let weakPhrases: Set<String> = ["bas", "बस", "ਬੱਸ", "enough", "quiet"]
    /// Words that can come with a stop without making it talk: "arre ruko yaar", "bas bas bhai".
    static let fillers: Set<String> = ["yaar", "yar", "bhai", "please", "na", "naa", "abhi", "ab", "now", "ok", "okay", "haan", "arre", "are", "re",
                                       "ji", "अरे", "यार", "भाई", "ना", "अब", "अभी", "जी"]
    /// Words longer than this are talk that happens to hold a stop word ("bas yahi baat hai"), unless the bot is named.
    static let longestStopUtteranceWords = 4
    /// Told to stop, the bot stays quiet until it's named or its boss talks to it, and for this long at most.
    public static let silenceLastsSeconds: Double = 60

    /// Whether words heard (a partial is enough) tell the bot to stop: stop words said on their own ("ruko", "arre bas
    /// yaar"), or a stop said to the bot by name ("Chotta Tirri, stop"). "Bas ho gayi" and other talk that holds one isn't.
    public static func isStop(_ words: String, isAddressed: Bool) -> Bool {
        let heard = CallTurnEnd.simplifiedWords(words)
        guard !heard.isEmpty else { return false }
        let simplified = " " + heard.joined(separator: " ") + " "
        let said = phrases.filter { simplified.contains(" " + CallTurnEnd.simplifiedWords($0).joined(separator: " ") + " ") }
        guard !said.isEmpty else { return false }
        if isAddressed {
            return said.contains { !weakPhrases.contains($0) } || heard.count <= longestStopUtteranceWords
        }
        let vocabulary = Set(phrases.flatMap(CallTurnEnd.simplifiedWords)).union(fillers)
        return heard.count <= longestStopUtteranceWords && heard.allSatisfy { vocabulary.contains($0) }
    }
}

/// Text for the Space bot's voice. Sent clause by clause with a flush after each, every fragment came out with its own
/// tone, sometimes mid-word, and stretched letters ("haaaa", "mmm") came out as long odd sounds (a public Space, 25 Nov).
/// So the voice gets whole sentences, cleaned of what makes it vocalise oddly.
public enum SpaceVoiceText {
    /// What the voice shouldn't try to say: emoji, *stage directions*, (laughs), [anything], letters held for effect
    /// ("haaaa" → "haa", "nooo" → "noo"), and humming ("mmm", "hmm").
    public static func sanitized(_ text: String) -> String {
        var cleaned = text
        for pattern in [#"\*[^*]{1,40}\*"#, #"\((?:laughs?|laughing|sighs?|chuckles?|smiles?|pause|haha)[^)]{0,20}\)"#, #"\[[^\]]{0,40}\]"#] {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        cleaned = String(cleaned.unicodeScalars.filter { scalar in
            !(scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && scalar.value > 0x238C) || scalar.value == 0xFE0F || scalar.value == 0x200D)
        }.map(Character.init))
        // A letter three or more times in a row is held: two is enough ("haaaa" → "haa", "sooo" → "soo").
        cleaned = cleaned.replacingOccurrences(of: #"(\p{L})\1{2,}"#, with: "$1$1", options: .regularExpression)
        // Humming on its own.
        cleaned = cleaned.replacingOccurrences(of: #"(?i)(?<![\p{L}])(?:m{2,}|h+m+|u+h+m*)(?![\p{L}])[,.!…]*"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return cleaned.trimmingCharacters(in: .whitespaces)
    }
}

/// Gathers streamed reply text into whole sentences for the voice, still one sentence at a time.
public struct SpaceSentenceGatherer: Sendable {
    private var held = ""
    /// A sentence this long with no end in sight goes anyway, at its last comma or space, so a run-on doesn't keep
    /// the Space waiting.
    /// 160 characters since 28 Nov: long run-ons were hard to follow in one breath; they're split at a comma.
    public static let longestSentence = 160

    public init() {}

    /// The sentences finished by this piece of text.
    public mutating func add(_ piece: String) -> [String] {
        // The reply comes in pieces cut at spaces with the space trimmed off, so words ran together for the voice
        // ("kamaalhai", "भाई,क्योंकि", a live Space, 27 Nov): a space goes back between two pieces that need one.
        if let last = held.last, let first = piece.first, !last.isWhitespace, !first.isWhitespace,
           first.isLetter || first.isNumber, last.isLetter || last.isNumber || ",;:".contains(last) {
            held += " "
        }
        held += piece
        var sentences: [String] = []
        while let end = held.firstIndex(where: { ".?!।\n".contains($0) }) {
            var cut = held.index(after: end)
            // "3.5" or "Mr." mid-sentence: a stop with a letter or digit right after isn't an end.
            if held[end] == ".", cut < held.endIndex, held[cut].isLetter || held[cut].isNumber {
                guard let next = held[cut...].firstIndex(where: { ".?!।\n".contains($0) }) else { break }
                cut = held.index(after: next)
            }
            let sentence = String(held[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            held = String(held[cut...])
            if !sentence.isEmpty { sentences.append(sentence) }
        }
        if held.count > Self.longestSentence {
            let window = held.prefix(Self.longestSentence)
            let cut = window.lastIndex(of: ",") ?? window.lastIndex(of: " ") ?? window.endIndex
            sentences.append(String(held[..<cut]).trimmingCharacters(in: .whitespaces))
            held = String(held[cut...]).trimmingCharacters(in: CharacterSet(charactersIn: ", "))
        }
        return sentences
    }

    /// What's left at the end of the reply.
    public mutating func finish() -> String? {
        let rest = held.trimmingCharacters(in: .whitespacesAndNewlines)
        held = ""
        return rest.isEmpty ? nil : rest
    }
}

/// The X Space bot's own recent sentences, so it doesn't say the same thing again: the local model came back to the same
/// stock lines (28 Nov). A sentence that's more than 60% the same (by word trigrams) as one of its last sentences, or ends
/// in the same four words, isn't said.
public struct SpaceRecentSentences: Sendable {
    private var recent: [Set<String>] = []
    public static let limit = 40
    public static let mostSimilar = 0.6

    public init() {}

    public static func trigrams(_ sentence: String) -> Set<String> {
        let words = CallTurnEnd.simplifiedWords(sentence).map(CallOwnAccount.spokenForm).filter { !$0.isEmpty }
        guard words.count >= 3 else { return Set(words.isEmpty ? [] : [words.joined(separator: " ")]) }
        return Set((0...(words.count - 3)).map { words[$0..<($0 + 3)].joined(separator: " ") })
    }

    /// Shared trigrams over all the trigrams of both: a short tag inside a longer sentence scores low here.
    public static func sameness(_ first: Set<String>, _ second: Set<String>) -> Double {
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        return Double(first.intersection(second).count) / Double(first.union(second).count)
    }

    public static func similarity(_ first: Set<String>, _ second: Set<String>) -> Double {
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        return Double(first.intersection(second).count) / Double(min(first.count, second.count))
    }

    /// Whether the sentence was as good as said already; if not, it's remembered as said.
    /// Each recent sentence's last four words: a stock closer said again in other words is a repeat too.
    private var endings: [String] = []

    /// How alike a sentence must be to count in the lenient mode: the same sentence again, not a pet phrase in a new one.
    public static let mostSimilarLenient = 0.9

    /// `lenient`: a persona whose style repeats its pet phrases ("you understand, right?") on purpose: only a whole
    /// sentence said again (90% the same) counts, and a shared closer doesn't.
    public mutating func isARepeat(_ sentence: String, lenient: Bool = false) -> Bool {
        let grams = Self.trigrams(sentence)
        guard grams.count >= 2 else { return false }
        let words = CallTurnEnd.simplifiedWords(sentence).map(CallOwnAccount.spokenForm).filter { !$0.isEmpty }
        let ending = words.count >= 6 ? words.suffix(4).joined(separator: " ") : ""
        let bar = lenient ? Self.mostSimilarLenient : Self.mostSimilar
        if recent.contains(where: { lenient ? Self.sameness(grams, $0) >= bar : Self.similarity(grams, $0) > bar }) { return true }
        if !lenient, !ending.isEmpty, endings.contains(ending) { return true }
        recent.append(grams)
        if !ending.isEmpty { endings.append(ending) }
        if recent.count > Self.limit { recent.removeFirst(recent.count - Self.limit) }
        if endings.count > Self.limit { endings.removeFirst(endings.count - Self.limit) }
        return false
    }
}

/// The paid speech-to-text socket in a Space is closed while the Space's audio stays silent, and opened again the moment
/// sound comes back, with the last moments of audio sent first so the opening words aren't lost (29 Nov: the socket had
/// stayed open about 19 hours with no Space playing). Sound is anything above `soundDecibels`: an empty or muted Space's
/// tap gives digital silence (-100 dB).
public struct SpaceListeningIdle: Sendable {
    public enum Action: Equatable, Sendable {
        /// Send the audio on as usual.
        case send
        /// Nothing to send: the socket is closed and it's still quiet.
        case skip
        /// Close the socket now: quiet for `closeAfterSeconds`.
        case close
        /// Open the socket again and send this lead-in first.
        case reopen(leadIn: Data)
    }

    public var closeAfterSeconds: Double
    public var leadInBytes: Int
    public var soundDecibels: Double
    public private(set) var isClosed = false
    private var lastSoundAt: Double?
    private var leadIn = Data()

    /// `leadInBytes`: 1.5 s of 16 kHz 16-bit mono by default.
    public init(closeAfterSeconds: Double = 60, leadInBytes: Int = 48_000, soundDecibels: Double = -90) {
        self.closeAfterSeconds = closeAfterSeconds
        self.leadInBytes = leadInBytes
        self.soundDecibels = soundDecibels
    }

    /// What to do with one block of audio heard at `now` (seconds).
    public mutating func feed(pcm: Data, levelDecibels: Double, now: Double) -> Action {
        leadIn.append(pcm)
        if leadIn.count > leadInBytes { leadIn.removeFirst(leadIn.count - leadInBytes) }
        let hasSound = levelDecibels > soundDecibels
        if lastSoundAt == nil { lastSoundAt = now }
        if hasSound { lastSoundAt = now }
        if isClosed {
            guard hasSound else { return .skip }
            isClosed = false
            let lead = leadIn
            leadIn.removeAll(keepingCapacity: true)
            return .reopen(leadIn: lead)
        }
        if let lastSoundAt, now - lastSoundAt >= closeAfterSeconds {
            isClosed = true
            return .close
        }
        return .send
    }
}

/// A reply held for a gap when the next turn is let go (1 Dec). Before, the next turn always wiped it, silently: the reply
/// needed about 1.5 s of real quiet and the next turn went after about 1 s, so in a busy Space many replies never played.
/// Now it's kept and said first, unless it's stale or the same person simply carried on talking (then the new turn, with
/// all their words, is the one to answer).
public enum SpaceHeldReply {
    /// A held reply older than this is dropped: the talk has moved on (it used to wait up to 31 s, or start at any breath).
    public static let expireAfterSeconds = 7.0
    /// Talk that starts again this soon after a turn was let go, by someone not known to be another person, is the same
    /// person carrying on.
    public static let carriesOnWithinSeconds = 4.0

    public enum OnNewTurn: Equatable, Sendable {
        case keep
        case sameSpeakerCarriedOn
        case expired
    }

    public static func onNewTurn(heldForSeconds: Double, previousSpeaker: String?, newSpeaker: String?,
                                 secondsFromReleaseToNewTalk: Double) -> OnNewTurn {
        if heldForSeconds >= expireAfterSeconds { return .expired }
        if let previousSpeaker, let newSpeaker {
            return SpaceSpeakerName.plain(previousSpeaker) == SpaceSpeakerName.plain(newSpeaker) ? .sameSpeakerCarriedOn : .keep
        }
        return secondsFromReleaseToNewTalk < carriesOnWithinSeconds ? .sameSpeakerCarriedOn : .keep
    }
}
