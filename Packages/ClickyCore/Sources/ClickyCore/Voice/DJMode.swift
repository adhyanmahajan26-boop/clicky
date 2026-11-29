//
//  DJMode.swift
//  ClickyCore
//
//  Chotta Tirri as the Space's DJ (29 Nov): the rules with no app or network in them. What people ask for in Hinglish or
//  English, the brain's own fallback tag, the request queue, who may ask, the music's level while the bot talks, and
//  whether words heard while music plays are someone talking to him or just the song.
//

import Foundation

public struct DJTrack: Equatable, Sendable, Codable {
    public var uri: String
    public var title: String
    public var artist: String
    public var requestedBy: String
    public var artworkURL: String

    public init(uri: String, title: String, artist: String, requestedBy: String = "", artworkURL: String = "") {
        self.uri = uri
        self.title = title
        self.artist = artist
        self.requestedBy = requestedBy
        self.artworkURL = artworkURL
    }
}

public enum DJCommand: Equatable, Sendable {
    case play(String)
    case queue(String)
    case pause
    case resume
    case next
    case previous
    case volumeUp
    case volumeDown
    case nowPlaying
    case stop

    /// For the dashboard and the debug inbox: "play", "queue", "pause", …
    public var action: String {
        switch self {
        case .play: return "play"
        case .queue: return "queue"
        case .pause: return "pause"
        case .resume: return "resume"
        case .next: return "next"
        case .previous: return "previous"
        case .volumeUp: return "volumeUp"
        case .volumeDown: return "volumeDown"
        case .nowPlaying: return "nowPlaying"
        case .stop: return "stop"
        }
    }

    public var query: String? {
        switch self {
        case .play(let query), .queue(let query): return query
        default: return nil
        }
    }

    public init?(action: String, query: String? = nil) {
        let query = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case "play": if query.isEmpty { self = .resume } else { self = .play(query) }
        case "queue": guard !query.isEmpty else { return nil }; self = .queue(query)
        case "pause": self = .pause
        case "resume": self = .resume
        case "next": self = .next
        case "previous": self = .previous
        case "volumeUp": self = .volumeUp
        case "volumeDown": self = .volumeDown
        case "nowPlaying": self = .nowPlaying
        case "stop": self = .stop
        default: return nil
        }
    }
}

/// What someone asked the DJ for, from what was said to him, in Hinglish or English. A small fixed parser first, so the
/// common asks don't wait for the brain; the brain's own `[DJ:…]` tag covers the rest (`DJBrainTag`).
public enum DJIntentParser {
    /// The command in the words, or nil. `botNames`: his name's words, taken out before the song is read.
    public static func parse(_ words: String, botNames: [String] = []) -> DJCommand? {
        var text = " " + words.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}' ]"#, with: " ", options: .regularExpression) + " "
        for name in botNames.flatMap({ $0.lowercased().split(separator: " ").map(String.init) }) where name.count > 1 {
            text = text.replacingOccurrences(of: " " + name + " ", with: " ")
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        func has(_ phrases: [String]) -> Bool { phrases.contains { text.contains(" " + $0 + " ") } }

        // The song asked for: after "play"/"bajao"/"lagao"/"queue mein daal" and the like.
        if let query = song(in: text, after: ["queue mein daal", "queue mein dalo", "queue me daal", "queue me dalo", "queue mein add kar", "queue kar",
                                              "add to queue", "add to the queue", "queue up", "queue"], before: ["queue mein daal", "queue mein dalo", "queue me daal", "queue me dalo", "queue mein add kar", "queue kar", "ko queue mein"]) {
            return .queue(query)
        }
        if let query = song(in: text, after: ["play karo", "play kar", "play the song", "play the", "play some", "play", "bajao", "baja do", "baja", "laga do", "lagao", "chala do", "chalao", "sunao"],
                            before: ["bajao", "baja do", "baja de", "laga do", "lagao", "chala do", "chalao", "sunao", "play karo", "play kar do", "play kar"]) {
            // "agla gaana bajao", "next chalao": a skip, not a song called "agla".
            switch query {
            case "next", "agla", "doosra", "dusra", "naya", "koi aur", "aur koi", "dusra wala", "agla wala": return .next
            case "pichla", "pichhla", "previous", "pichla wala": return .previous
            case "wapas", "phir se", "again": return .resume
            default: return .play(query)
            }
        }
        if has(["pause", "ruko", "ruk ja", "ruk jao", "rok do", "roko", "band karo gaana", "gaana band", "music band", "mute", "chup kara"]) { return .pause }
        if has(["resume", "wapas chalao", "phir se chalao", "continue", "unpause", "chalu karo", "chalu kar", "play again"]) { return .resume }
        if has(["next", "agla", "agla gaana", "skip", "badlo", "change karo", "doosra gaana", "dusra gaana"]) { return .next }
        if has(["previous", "pichla", "pichhla", "peeche wala", "last song", "back"]) { return .previous }
        if has(["volume kam", "dheere", "dheema", "slow karo awaaz", "awaaz kam", "louder nahi", "volume down", "lower the volume", "quieter"]) { return .volumeDown }
        if has(["volume zyada", "volume badha", "volume badhao", "awaaz badhao", "tez karo", "zor se", "louder", "volume up", "turn it up"]) { return .volumeUp }
        if has(["kya chal raha hai", "kaunsa gaana", "kaun sa gaana", "konsa gaana", "what's playing", "whats playing", "what is playing", "which song", "song ka naam", "gaane ka naam", "now playing"]) { return .nowPlaying }
        if has(["music stop", "stop the music", "gaana stop", "dj band", "dj off", "stop music"]) { return .stop }
        // "play" or "bajao" alone: carry on playing.
        if has(["play", "bajao", "chalao", "gaana chalao", "music chalao"]) { return .resume }
        return nil
    }

    /// The song after one of `after` ("play kesariya") or before one of `before` ("kesariya bajao").
    static func song(in text: String, after: [String], before: [String]) -> String? {
        // Hinglish puts the song first ("believer queue mein daal"), so that order is tried first.
        for word in before {
            if let range = text.range(of: " " + word + " ") {
                let lead = clean(String(text[..<range.lowerBound]))
                if !lead.isEmpty, !isFiller(lead) { return lead }
            }
        }
        for word in after {
            if let range = text.range(of: " " + word + " ") {
                let rest = clean(String(text[range.upperBound...]))
                if !rest.isEmpty, !isFiller(rest) { return rest }
            }
        }
        return nil
    }

    static let fillers: Set<String> = ["bhai", "yaar", "zara", "please", "plz", "na", "ek", "koi", "gaana", "song", "music", "the", "a", "some",
                                       "mere liye", "hum sab ke liye", "abhi", "jaldi", "toh", "to", "de", "do", "karo", "kar", "wala", "waala",
                                       "ka", "ki", "ke", "ko", "mein", "me", "daal", "dalo", "daalo", "please bhai", "ab", "arre", "are", "oye", "sun", "suno", "dj"]

    static func clean(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        while let first = words.first, fillers.contains(first) { words.removeFirst() }
        while let last = words.last, fillers.contains(last) { words.removeLast() }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func isFiller(_ text: String) -> Bool {
        text.split(separator: " ").allSatisfy { fillers.contains(String($0)) }
    }
}

/// The brain's fallback: a line `[DJ:play "query"]`, `[DJ:queue "query"]`, `[DJ:pause]`, `[DJ:next]` … that it writes
/// when someone asked for music in a way the parser missed. The line itself is never spoken.
public enum DJBrainTag {
    public static let rule = """
    DJ mode is on: you can play music in this Space. When someone asks you to play, queue, pause, skip or change the volume, \
    write one short witty line, then on its own line one tag: [DJ:play "song or artist"], [DJ:queue "song or artist"], \
    [DJ:pause], [DJ:resume], [DJ:next], [DJ:previous], [DJ:volumeUp], [DJ:volumeDown] or [DJ:nowPlaying]. Never write a tag nobody asked for.
    """

    public static func parse(_ line: String) -> DJCommand? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: #"^\[DJ:\s*([A-Za-z]+)\s*(?:"([^"]*)")?\s*\]$"#, options: .regularExpression) else { return nil }
        let inner = String(trimmed[match]).dropFirst(4).dropLast()
        let parts = inner.split(separator: "\"", omittingEmptySubsequences: false)
        let action = parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let query = parts.count > 1 ? String(parts[1]) : nil
        return DJCommand(action: action, query: query)
    }

    /// Whether a line is a DJ tag at all (so it's never said, even when it can't be read).
    public static func isTag(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[DJ:")
    }
}

/// Who may ask the DJ for music.
public enum DJPermission: String, Sendable, CaseIterable {
    case anyone, hosts, owner

    /// `speaker`: the name read off the Space's screen. `hosts`: the host and co-hosts' names; `ownerNames`: the owner's.
    public func allows(speaker: String?, hosts: [String], ownerNames: [String]) -> Bool {
        switch self {
        case .anyone: return true
        case .hosts: return Self.matches(speaker, hosts + ownerNames)
        case .owner: return Self.matches(speaker, ownerNames)
        }
    }

    static func matches(_ speaker: String?, _ names: [String]) -> Bool {
        guard let speaker = speaker?.lowercased().trimmingCharacters(in: .whitespaces), !speaker.isEmpty else { return false }
        return names.contains { name in
            let name = name.lowercased().trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            return !name.isEmpty && (speaker == name || speaker.contains(name) || name.contains(speaker))
        }
    }
}

/// The DJ's own queue: a request per person at most every `cooldownSeconds`, at most `maxLength` waiting.
public struct DJQueue: Sendable {
    public enum AddResult: Equatable, Sendable { case added(position: Int), full, coolingDown(secondsLeft: Int) }

    public private(set) var items: [DJTrack] = []
    public var maxLength: Int
    public var cooldownSeconds: Double
    private var lastRequestAt: [String: Double] = [:]

    public init(maxLength: Int = 20, cooldownSeconds: Double = 60) {
        self.maxLength = maxLength
        self.cooldownSeconds = cooldownSeconds
    }

    /// `now`: seconds. The owner's dashboard adds with `requestedBy` "" and no cooldown.
    public mutating func add(_ track: DJTrack, now: Double) -> AddResult {
        let who = track.requestedBy.lowercased()
        if !who.isEmpty, let last = lastRequestAt[who], now - last < cooldownSeconds {
            return .coolingDown(secondsLeft: Int((cooldownSeconds - (now - last)).rounded(.up)))
        }
        guard items.count < maxLength else { return .full }
        items.append(track)
        if !who.isEmpty { lastRequestAt[who] = now }
        return .added(position: items.count)
    }

    /// Whether this person may ask now (a play counts as a request too).
    public func canRequest(_ who: String, now: Double) -> Bool {
        guard !who.isEmpty, let last = lastRequestAt[who.lowercased()] else { return true }
        return now - last >= cooldownSeconds
    }

    public mutating func noteRequest(_ who: String, now: Double) {
        if !who.isEmpty { lastRequestAt[who.lowercased()] = now }
    }

    public mutating func popNext() -> DJTrack? { items.isEmpty ? nil : items.removeFirst() }

    public mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    public mutating func move(from: Int, to: Int) {
        guard items.indices.contains(from), to >= 0, to < items.count else { return }
        let track = items.remove(at: from)
        items.insert(track, at: to)
    }

    public mutating func clear() { items.removeAll() }
}

/// The music's level: down to `duckLevel` while the bot speaks, back up after, each change a fade of `fadeSeconds`.
public struct DJDucking: Sendable {
    public var duckLevel: Float
    public var fadeSeconds: Double
    public private(set) var gain: Float = 1

    public init(duckLevel: Float = 0.2, fadeSeconds: Double = 0.3) {
        self.duckLevel = duckLevel
        self.fadeSeconds = fadeSeconds
    }

    /// The gain after `seconds` more, heading for the ducked or the full level.
    public mutating func step(botSpeaking: Bool, seconds: Double) -> Float {
        let target: Float = botSpeaking ? duckLevel : 1
        let change = Float(seconds / max(fadeSeconds, 0.001)) * (1 - duckLevel)
        if gain < target { gain = min(target, gain + change) } else { gain = max(target, gain - change) }
        return gain
    }
}

/// Words heard while music plays: a song's lyrics come back from the Space, so they aren't a turn for the bot unless
/// someone named him (or the owner's "talk over music" lets every turn through).
public enum DJLyricGuard {
    public static func ignores(musicPlaying: Bool, isAddressed: Bool, talkOverMusic: Bool) -> Bool {
        musicPlaying && !isAddressed && !talkOverMusic
    }
}

/// The DJ's own short lines, said before he acts; they rotate so they don't repeat.
public enum DJLines {
    public static func line(for command: DJCommand, title: String = "", turn: Int) -> String {
        let pick: [String]
        switch command {
        case .play(let query): pick = ["Chal, \(query) laga raha hun, naach shuru karo!", "Le bhai, \(query) aa raha hai, volume full feel karo.", "\(query)? Wah, taste toh mast hai tera!"]
        case .queue(let query): pick = ["\(query) queue mein daal diya, line mein lag ja bhai.", "Done, \(query) next mein aayega, sabar rakh.", "Queue mein add, \(query) bhi bajega thodi der mein."]
        case .pause: pick = ["Ruk gaya, saans le lo sab.", "Pause! Ab bolo, kya scene hai.", "Gaana ruka, gossip shuru."]
        case .resume: pick = ["Wapas chalu, party on!", "Chal phir se, beat drop!", "Music wapas, mood wapas."]
        case .next: pick = ["Agla gaana, chalo aage badho!", "Skip! Ye wala nahi jacha kya?", "Next, DJ Tirri on duty."]
        case .previous: pick = ["Pichla wala phir se, nostalgia hit!", "Back to the last one, encore!", "Rewind, phir se suno."]
        case .volumeUp: pick = ["Awaaz badha di, padosi bhi naachenge!", "Volume up, ab feel aayega.", "Thoda aur tez, chalo!"]
        case .volumeDown: pick = ["Dheere kar diya, kaan bach gaye.", "Volume kam, ab baat ho sakti hai.", "Thoda soft, done."]
        case .nowPlaying: pick = [title.isEmpty ? "Abhi kuch nahi chal raha, request bhejo!" : "Abhi chal raha hai \(title).", title.isEmpty ? "Silence hai, gaana bolo!" : "Ye hai \(title), mast hai na?"]
        case .stop: pick = ["Music band, ab sirf baatein.", "DJ off, mic on.", "Gaana khatam, gossip shuru."]
        }
        return pick[abs(turn) % pick.count]
    }

    public static func fullQueue() -> String { "Queue full hai bhai, pehle ye wale toh sun lo." }
    public static func coolingDown(_ seconds: Int) -> String { "Thoda ruk, \(seconds) second mein agla request." }
    public static func notAllowed() -> String { "Gaana sirf host bajwa sakta hai, sorry bhai." }
    public static func notFound(_ query: String) -> String { "\(query) mila nahi, kuch aur bolo." }
}
