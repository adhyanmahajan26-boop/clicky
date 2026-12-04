//
//  MeetRoom.swift
//  ClickyCore
//
//  Vello in a Google Meet on its own Google account. The app opens the meeting in the bot's browser (a second Chromium
//  browser signed in to Vello's account, `BotBrowserChoice`), hears only that browser through a process tap (the "virtual
//  headphones"), speaks into it through the virtual mic (BlackHole), and reads the Meet page the way a screen reader does,
//  through Accessibility: the join and leave buttons, the people in the call and the live captions, which carry each
//  speaker's name. Nothing here touches the network or the page's script.
//
//  The pure parts are here: the meeting link, reading a snapshot of the page (`MeetPage` over `MeetAXNode`), turning the
//  captions into a transcript with names (`MeetCaptionTranscript`), naming what the call's ears heard
//  (`MeetSpeakerMatch`), what the brain is told (`MeetPrompt`) and the notes written at the end (`MeetNotes`).
//
//  Meet's page is not a public interface: its labels are matched loosely (lowercased, by how they start), and the app's
//  debug inbox `meetLook` dumps the page as Vello reads it, so a change on Google's side can be seen and fixed.
//

import Foundation

// MARK: - The link

public enum MeetLink {
    /// A Meet link as pasted ("meet.google.com/abc-defg-hij", with or without https, or the bare code), or nil.
    public static func url(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isMeetingCode(trimmed) { return URL(string: "https://meet.google.com/" + trimmed.lowercased()) }
        if !trimmed.lowercased().hasPrefix("http") { trimmed = "https://" + trimmed }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), host == "meet.google.com" else { return nil }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty else { return nil }
        return url
    }

    /// The first Meet link in some words ("join my meet at meet.google.com/abc-defg-hij please").
    public static func firstURL(in text: String) -> URL? {
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
            let cleaned = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]<>\"'"))
            if cleaned.lowercased().contains("meet.google.com") || isMeetingCode(cleaned), let url = url(from: cleaned) { return url }
        }
        return nil
    }

    /// "abc-defg-hij": three letters, four, three.
    public static func isMeetingCode(_ text: String) -> Bool {
        let parts = text.lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.map(\.count) == [3, 4, 3] else { return false }
        return parts.allSatisfy { $0.allSatisfy { $0 >= "a" && $0 <= "z" } }
    }

    /// The meeting's code, for the notes' title: "abc-defg-hij".
    public static func code(of url: URL) -> String {
        url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/").first ?? url.absoluteString
    }
}

// MARK: - The page, as Accessibility shows it

/// One element of the Meet page as Accessibility shows it: what the app reads off the bot's browser, kept simple so the
/// reading can be tested without a browser.
public struct MeetAXNode: Equatable, Sendable {
    public var role: String
    public var subrole: String
    public var title: String
    public var description: String
    public var value: String
    public var children: [MeetAXNode]

    public init(role: String, subrole: String = "", title: String = "", description: String = "", value: String = "", children: [MeetAXNode] = []) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.description = description
        self.value = value
        self.children = children
    }

    /// What a screen reader would say for it: the description (a web page's aria-label), else the title, else the value.
    public var label: String {
        for candidate in [description, title, value] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    var isButton: Bool { role == "AXButton" || role == "AXMenuButton" || role == "AXPopUpButton" || role == "AXCheckBox" }
    var isText: Bool { role == "AXStaticText" }

    /// The node at `path` (child indexes from here), if it's still there.
    public func node(at path: [Int]) -> MeetAXNode? {
        var node = self
        for index in path {
            guard node.children.indices.contains(index) else { return nil }
            node = node.children[index]
        }
        return node
    }

    /// Every node with its path, depth first, in reading order.
    func walk(_ visit: (MeetAXNode, [Int]) -> Void) {
        func go(_ node: MeetAXNode, _ path: [Int]) {
            visit(node, path)
            for (index, child) in node.children.enumerated() { go(child, path + [index]) }
        }
        go(self, [])
    }

    /// The words of every static text inside, in reading order.
    public var textRuns: [String] {
        var runs: [String] = []
        walk { node, _ in
            if node.isText {
                let text = node.label
                if !text.isEmpty { runs.append(text) }
            }
        }
        return runs
    }

    /// The page as lines of text, indented by depth, for `meetLook`.
    public func dump(maximumLines: Int = 4_000) -> String {
        var lines: [String] = []
        walk { node, path in
            guard lines.count < maximumLines else { return }
            var line = String(repeating: "  ", count: path.count) + node.role
            if !node.subrole.isEmpty { line += "/" + node.subrole }
            for (name, value) in [("title", node.title), ("desc", node.description), ("value", node.value)] where !value.isEmpty {
                line += " \(name)=\"\(value.prefix(120))\""
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/// Where the bot's browser is in a meeting.
public enum MeetPageState: String, Equatable, Sendable {
    /// No Meet page found in the bot's browser.
    case notFound
    /// Google wants Vello's account signed in first: a person does that once in the bot's browser.
    case signInNeeded
    /// The "Ready to join?" screen, with Join now or Ask to join.
    case readyToJoin
    /// Asked to join: waiting for someone in the call to let Vello in.
    case waitingToBeLetIn
    /// In the call.
    case inCall
    /// Left, removed, or the call ended.
    case ended
}

/// One caption block: who spoke and what Meet wrote down.
public struct MeetCaptionBlock: Equatable, Sendable {
    public var speaker: String?
    public var text: String

    public init(speaker: String?, text: String) {
        self.speaker = speaker
        self.text = text
    }
}

/// Reading the Meet page.
public enum MeetPage {
    static let joinLabels = ["join now", "ask to join", "join anyway", "join here too", "switch here"]
    static let leaveLabels = ["leave call", "leave meeting"]
    static let captionsOnLabels = ["turn on captions"]
    static let captionsOffLabels = ["turn off captions"]
    static let cameraOffLabels = ["turn off camera"]
    static let microphoneOnLabels = ["turn on microphone"]
    static let shareLabels = ["share screen", "present now", "present"]
    static let stopSharingLabels = ["stop presenting", "stop sharing", "you are presenting"]
    static let peopleLabels = ["people", "show everyone", "participants"]
    static let waitingWords = ["asking to be let in", "someone in the call lets you in", "wait until a meeting host brings you", "you'll join the call when someone lets you in"]
    static let endedWords = ["you left the meeting", "you've left the meeting", "the call has ended", "you have been removed", "you've been removed",
                             "return to home screen", "rejoin", "your meeting code has expired", "check your meeting code"]
    static let signInWords = ["sign in to join", "to join this meeting, sign in", "sign in with your google account", "you can't join this video call"]

    /// Whether `label` starts with one of `phrases` (Meet adds shortcuts after them: "Turn off camera (⌘ + e)").
    static func matches(_ label: String, _ phrases: [String]) -> Bool {
        let lowered = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return phrases.contains { lowered.hasPrefix($0) }
    }

    /// The path of the first button whose label starts with one of `phrases`.
    public static func buttonPath(in root: MeetAXNode, labelsStartingWith phrases: [String]) -> [Int]? {
        var found: [Int]?
        root.walk { node, path in
            guard found == nil, node.isButton, matches(node.label, phrases) else { return }
            found = path
        }
        return found
    }

    public static func joinButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: joinLabels) }
    public static func leaveButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: leaveLabels) }
    public static func captionsOnButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: captionsOnLabels) }
    public static func cameraOffButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: cameraOffLabels) }
    public static func microphoneOnButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: microphoneOnLabels) }
    public static func shareButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: shareLabels) }
    public static func stopSharingButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: stopSharingLabels) }
    public static func peopleButton(in root: MeetAXNode) -> [Int]? { buttonPath(in: root, labelsStartingWith: peopleLabels) }

    /// Every word on the page, lowercased, for telling the states apart.
    static func pageWords(_ root: MeetAXNode) -> String {
        var words: [String] = []
        root.walk { node, _ in
            let label = node.label
            if !label.isEmpty { words.append(label.lowercased()) }
        }
        return words.joined(separator: " \n ")
    }

    public static func state(of root: MeetAXNode?) -> MeetPageState {
        guard let root else { return .notFound }
        if leaveButton(in: root) != nil { return .inCall }
        let words = pageWords(root)
        if joinButton(in: root) != nil { return .readyToJoin }
        if waitingWords.contains(where: words.contains) { return .waitingToBeLetIn }
        if endedWords.contains(where: words.contains) { return .ended }
        if signInWords.contains(where: words.contains) || buttonPath(in: root, labelsStartingWith: ["sign in"]) != nil { return .signInNeeded }
        return .notFound
    }

    /// Captions are on: the button that turns them off is showing.
    public static func captionsAreOn(in root: MeetAXNode) -> Bool {
        buttonPath(in: root, labelsStartingWith: captionsOffLabels) != nil
    }

    public static func isSharing(in root: MeetAXNode) -> Bool {
        buttonPath(in: root, labelsStartingWith: stopSharingLabels) != nil
    }

    // MARK: Captions

    /// The captions region: a landmark labelled "Captions" (Meet's `role="region" aria-label="Captions"`).
    static func captionsRegion(in root: MeetAXNode) -> MeetAXNode? {
        var found: MeetAXNode?
        root.walk { node, _ in
            guard found == nil, !node.isButton else { return }
            let label = node.description.isEmpty ? node.title : node.description
            if label.lowercased().trimmingCharacters(in: .whitespaces) == "captions" { found = node }
        }
        return found
    }

    /// The caption blocks on screen, oldest first. Each block starts with the speaker's name (or their picture, labelled
    /// with it), then the words. A run that is one of the people in the call starts a new block; without the people list, a
    /// short run that looks like a name and has words after it does.
    public static func captions(in root: MeetAXNode, knownNames: [String] = []) -> [MeetCaptionBlock] {
        guard let region = captionsRegion(in: root) else { return [] }
        var tokens: [(text: String, isPicture: Bool)] = []
        region.walk { node, path in
            guard !path.isEmpty else { return }
            if node.role == "AXImage" {
                let label = node.label
                if !label.isEmpty { tokens.append((label, true)) }
            } else if node.isText {
                let text = node.label
                if !text.isEmpty { tokens.append((text, false)) }
            }
        }
        let known = Set(knownNames.map(MeetNames.simplified).filter { !$0.isEmpty })
        var blocks: [MeetCaptionBlock] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let simplified = MeetNames.simplified(token.text)
            let hasWordsAfter = index + 1 < tokens.count
            // Without the people list, a short run that looks like a name and has words after it.
            let looksLikeASpeaker = known.isEmpty && hasWordsAfter && MeetNames.looksLikeAName(token.text) && !tokens[index + 1].isPicture
            let startsBlock = token.isPicture || known.contains(simplified) || simplified == "you" || looksLikeASpeaker
            if startsBlock {
                var name = token.text
                // A picture then the same name written out: one name.
                if token.isPicture, hasWordsAfter, MeetNames.simplified(tokens[index + 1].text) == simplified { index += 1; name = tokens[index].text }
                blocks.append(MeetCaptionBlock(speaker: name, text: ""))
            } else if blocks.isEmpty {
                blocks.append(MeetCaptionBlock(speaker: nil, text: token.text))
            } else {
                let last = blocks[blocks.count - 1].text
                blocks[blocks.count - 1].text = last.isEmpty ? token.text : last + " " + token.text
            }
            index += 1
        }
        return blocks.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    // MARK: People

    /// The people in the call, from the people panel ("Participants" list) when it's open, else from the names on the
    /// video tiles. `selfName`: Vello's own name in Meet, left out, as is anything marked "(You)".
    public static func participants(in root: MeetAXNode, selfName: String) -> [String] {
        var names: [String] = []
        var listRoot: MeetAXNode?
        root.walk { node, _ in
            guard listRoot == nil else { return }
            let label = node.label.lowercased()
            if (node.role == "AXList" || node.subrole == "AXContentList" || node.role == "AXGroup") && (label == "participants" || label.hasPrefix("participants")) && !node.isButton {
                listRoot = node
            }
        }
        if let listRoot {
            for item in listRoot.children {
                if let name = item.textRuns.first ?? Optional(item.label), !name.isEmpty { names.append(name) }
            }
        } else {
            // Tiles: Meet labels each participant's tile, and its name tag is a short text near the bottom.
            root.walk { node, _ in
                if node.role == "AXGroup" || node.role == "AXImage" {
                    let label = node.description
                    if label.lowercased().hasSuffix("'s video") || label.lowercased().hasSuffix("’s video") {
                        names.append(String(label.dropLast(8)))
                    }
                }
            }
        }
        return MeetNames.cleanList(names, selfName: selfName)
    }
}

// MARK: - Names

public enum MeetNames {
    /// Lowercased letters and digits with single spaces: how two spellings of a name are compared.
    public static func simplified(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let kept = folded.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// A short run that could be a person's name: one to four words, no sentence punctuation, starting with a capital.
    static func looksLikeAName(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(separator: " ")
        guard (1...4).contains(words.count), trimmed.count <= 40 else { return false }
        guard !trimmed.contains(where: { ".?!,:;".contains($0) }) else { return false }
        return trimmed.first?.isUppercase == true
    }

    /// "Addy (You)", "Meeting host", duplicates and Vello itself taken out of a list of names.
    public static func cleanList(_ names: [String], selfName: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let selfSimplified = simplified(selfName)
        for raw in names {
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.lowercased().hasSuffix("(you)") { continue }
            for suffix in ["(meeting host)", "(host)", "(presentation)", "meeting host"] where name.lowercased().hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
            let key = simplified(name)
            guard !key.isEmpty, key != "you", key != selfSimplified, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(name)
        }
        return result
    }

    /// Whether a speaker's name in Meet is the owner's: the same name, or the same first name when the saved one is a single
    /// word ("Addy" is "Addy Mahajan").
    public static func isOwner(_ speaker: String?, ownerNames: [String]) -> Bool {
        guard let speaker else { return false }
        let heard = simplified(speaker)
        guard !heard.isEmpty, heard != "you" else { return false }
        for ownerName in ownerNames {
            let owner = simplified(ownerName)
            guard !owner.isEmpty else { continue }
            if heard == owner { return true }
            let ownerWords = owner.split(separator: " ")
            let heardWords = heard.split(separator: " ")
            if ownerWords.count == 1, heardWords.first == ownerWords.first { return true }
            if heardWords.count == 1, ownerWords.first == heardWords.first { return true }
        }
        return false
    }

    /// Whether a caption's speaker is Vello itself: Meet shows its own captions as "You", or under its account's name.
    public static func isVello(_ speaker: String?, selfName: String) -> Bool {
        guard let speaker else { return false }
        let heard = simplified(speaker)
        return heard == "you" || (!simplified(selfName).isEmpty && heard == simplified(selfName))
    }
}

// MARK: - Captions into a transcript

/// One finished line of the meeting: who said it (nil when Meet didn't show a name) and what.
public struct MeetTranscriptEntry: Equatable, Sendable {
    public var speaker: String?
    public var text: String
    public var startedAt: Date
    public var lastChangedAt: Date
    public var isFinal: Bool

    public init(speaker: String?, text: String, startedAt: Date, lastChangedAt: Date, isFinal: Bool = false) {
        self.speaker = speaker
        self.text = text
        self.startedAt = startedAt
        self.lastChangedAt = lastChangedAt
        self.isFinal = isFinal
    }
}

/// Turns what Meet's captions show, read about once a second, into a transcript with names. Meet keeps the last few
/// blocks on screen and rewrites the newest as it hears more (and sometimes fixes its first words), so each block on screen
/// is matched to an open line by speaker and by how its words start, and a line is final once it has left the screen or not
/// changed for `settleSeconds`.
public struct MeetCaptionTranscript: Sendable {
    public private(set) var entries: [MeetTranscriptEntry] = []
    public static let settleSeconds = 4.0
    /// Open lines looked at when matching a block: Meet never shows more than a handful.
    static let openLinesLookedAt = 8

    public init() {}

    /// Takes one reading of the captions. Returns the lines that became final with it.
    @discardableResult
    public mutating func ingest(_ blocks: [MeetCaptionBlock], at now: Date) -> [MeetTranscriptEntry] {
        var touched = Set<Int>()
        for block in blocks {
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let open = entries.indices.filter { !entries[$0].isFinal && !touched.contains($0) }.suffix(Self.openLinesLookedAt)
            if let match = open.first(where: { entries[$0].speaker == block.speaker && Self.sameLine(entries[$0].text, text) }) {
                let merged = Self.merged(entries[match].text, with: text)
                if merged != entries[match].text {
                    entries[match].text = merged
                    entries[match].lastChangedAt = now
                }
                touched.insert(match)
            } else if entries.contains(where: { $0.isFinal && $0.speaker == block.speaker && Self.words($0.text).suffix(12) == Self.words(text).suffix(12) }) {
                // A block still on screen whose line was already finished: nothing new.
                continue
            } else {
                entries.append(MeetTranscriptEntry(speaker: block.speaker, text: text, startedAt: now, lastChangedAt: now))
                touched.insert(entries.count - 1)
            }
        }
        var finished: [MeetTranscriptEntry] = []
        for index in entries.indices where !entries[index].isFinal {
            let leftTheScreen = !touched.contains(index)
            let settled = now.timeIntervalSince(entries[index].lastChangedAt) >= Self.settleSeconds
            if leftTheScreen || settled {
                entries[index].isFinal = true
                finished.append(entries[index])
            }
        }
        return finished
    }

    /// Every line still open becomes final: the meeting ended.
    public mutating func finishAll() -> [MeetTranscriptEntry] {
        var finished: [MeetTranscriptEntry] = []
        for index in entries.indices where !entries[index].isFinal {
            entries[index].isFinal = true
            finished.append(entries[index])
        }
        return finished
    }

    /// The transcript as "Name: words" lines, in order.
    public func lines(unknownSpeaker: String = "Someone") -> [String] {
        entries.map { ($0.speaker ?? unknownSpeaker) + ": " + $0.text }
    }

    static func words(_ text: String) -> [String] { MeetNames.simplified(text).split(separator: " ").map(String.init) }

    /// Whether a block on screen is the same line as an open one: their first words mostly agree, or one carries on from
    /// the other's end.
    static func sameLine(_ old: String, _ new: String) -> Bool {
        let oldWords = words(old), newWords = words(new)
        guard !oldWords.isEmpty, !newWords.isEmpty else { return false }
        let head = min(6, oldWords.count, newWords.count)
        let agreeing = zip(oldWords.prefix(head), newWords.prefix(head)).filter { $0 == $1 }.count
        if Double(agreeing) >= Double(head) * 0.5 { return true }
        return overlap(oldWords, newWords) >= 3
    }

    /// How many words at the end of `old` are the words at the start of `new`.
    static func overlap(_ old: [String], _ new: [String]) -> Int {
        let longest = min(old.count, new.count)
        guard longest > 0 else { return 0 }
        for size in stride(from: longest, through: 1, by: -1) where Array(old.suffix(size)) == Array(new.prefix(size)) {
            return size
        }
        return 0
    }

    /// The line's words after a new reading: the new text when it starts the same way (Meet rewrote the end); the old with
    /// the rest added when Meet dropped the line's start off the screen.
    static func merged(_ old: String, with new: String) -> String {
        let oldWords = words(old), newWords = words(new)
        let head = min(6, oldWords.count, newWords.count)
        let agreeing = zip(oldWords.prefix(head), newWords.prefix(head)).filter { $0 == $1 }.count
        if Double(agreeing) >= Double(head) * 0.5 { return new.count >= old.count / 2 ? new : old }
        let shared = overlap(oldWords, newWords)
        guard shared > 0 else { return new }
        // Keep the old text as written and add the new words after the shared ones, as written.
        let newWritten = new.split(separator: " ")
        let skip = min(shared, newWritten.count)
        let rest = newWritten.dropFirst(skip).joined(separator: " ")
        return rest.isEmpty ? old : old + " " + rest
    }
}

// MARK: - Naming what the ears heard

public enum MeetSpeakerMatch {
    /// Captions this old or newer are looked at.
    public static let windowSeconds = 25.0

    /// Who said `heard`: the caption line, recent and not Vello's own, that shares the most of its words. Nil when nothing
    /// fits well enough; then, if only one person spoke in the last few seconds, them.
    public static func speaker(for heard: String, entries: [MeetTranscriptEntry], selfName: String, now: Date) -> String? {
        let heardWords = Set(MeetCaptionTranscript.words(heard).filter { $0.count > 1 })
        let recent = entries.filter { now.timeIntervalSince($0.lastChangedAt) <= windowSeconds && $0.speaker != nil && !MeetNames.isVello($0.speaker, selfName: selfName) }
        if !heardWords.isEmpty {
            var best: (speaker: String, score: Double)?
            for entry in recent {
                let entryWords = Set(MeetCaptionTranscript.words(entry.text))
                let score = Double(heardWords.intersection(entryWords).count) / Double(heardWords.count)
                if let speaker = entry.speaker, score > (best?.score ?? 0) { best = (speaker, score) }
            }
            if let best, best.score >= 0.3 { return best.speaker }
        }
        let lastFewSeconds = recent.filter { now.timeIntervalSince($0.lastChangedAt) <= 6 }
        let speakers = Set(lastFewSeconds.compactMap(\.speaker))
        return speakers.count == 1 ? speakers.first : nil
    }
}

// MARK: - Modes and commands

/// How Vello takes part.
public enum MeetMode: String, CaseIterable, Sendable {
    /// Talks with everyone: answers when spoken to or when it has something to add, and does work on the owner's word.
    case participate
    /// Only listens and writes down who said what, answering only when called by name.
    case notes

    public var title: String {
        switch self {
        case .participate: return "Take part"
        case .notes: return "Only take notes"
        }
    }
}

/// What `[MEET: …]` asks for.
public enum MeetCommand: Equatable, Sendable {
    case shareWhiteboard
    case shareScreen
    case stopSharing
    case captionsOn
    case notesMode
    case participateMode
    case leave

    public static func parse(_ body: String) -> MeetCommand? {
        let text = MeetNames.simplified(body)
        let words = Set(text.split(separator: " ").map(String.init))
        if words.contains("stop") && (text.contains("shar") || text.contains("present")) { return .stopSharing }
        if words.contains("whiteboard") || words.contains("board") { return .shareWhiteboard }
        if text.contains("share") || text.contains("present") || words.contains("screen") { return .shareScreen }
        if text.contains("caption") { return .captionsOn }
        if text.contains("note") || words.contains("listen") { return .notesMode }
        if words.contains("talk") || text.contains("participate") || text.contains("take part") { return .participateMode }
        if words.contains("leave") || text.contains("hang up") || words.contains("end") || words.contains("bye") { return .leave }
        return nil
    }
}

/// The owner's own words asking Vello to join a meeting: "join this meet meet.google.com/abc-defg-hij", "hop into
/// abc-defg-hij". A link alone, or a link with other words ("what's this meet about?"), isn't an ask.
public enum MeetJoinIntent {
    static let askingWords = ["join", "hop in", "hop into", "jump in", "jump into", "come to", "come into", "attend", "enter", "get in", "be in"]

    public static func link(inOwnerWords words: String) -> URL? {
        guard let link = MeetLink.firstURL(in: words) else { return nil }
        let lowered = " " + MeetNames.simplified(words) + " "
        guard askingWords.contains(where: { lowered.contains(" \($0) ") }) else { return nil }
        return link
    }
}

// MARK: - What the brain is told

public enum MeetPrompt {
    /// Added to Vello's call instructions while it's in a meeting.
    public static func section(owner: String, botName: String, selfName: String, mode: MeetMode) -> String {
        let shownAs = selfName.isEmpty ? botName : selfName
        return """
        You're in a Google Meet video call on your own Google account, shown there as \(shownAs), with \(owner) and other people. Everyone in the call hears you; you hear the meeting through your own headphones and speak through your own microphone, nothing goes through \(owner)'s Mac speakers.
        Each message tells you what was said since you last spoke, as "Name: words", with the names Meet's captions showed ("Someone" when no name was shown), and who is in the call. Words can be misheard.
        Take part like a good colleague in a meeting: answer when someone talks to you (your name may be misheard), when \(owner) asks you something, or when you can add something useful in a sentence or two. Otherwise write only \(CallGroupMode.passMarker). Keep answers short and spoken; never read lists, ids or brackets aloud.
        Only \(owner) gives you work: using \(owner)'s Mac, [TELL: …] to bots and coding agents, [SESSIONS], sharing a screen and anything else that does something. When someone else asks for one of those, say you'll check with \(owner), and do it once \(owner) says so. Anyone can ask you questions, and you can draw on your whiteboard for the room.
        In the meeting: [MEET: share whiteboard] presents your whiteboard to everyone (draw it first, or in the same reply), [MEET: share screen] presents \(owner)'s screen so people watch you work, [MEET: stop sharing] stops, [MEET: notes] switches you to only taking notes, [MEET: talk] back to taking part, and [MEET: leave] leaves the call when \(owner) asks you to. When the meeting ends you write the notes: who said what, what was decided and the plan, so you don't need to take notes by hand.
        \(mode == .notes ? "Right now you're only taking notes: stay quiet with \(CallGroupMode.passMarker) unless someone calls you by name." : "")
        """
    }

    /// The turn for the brain: what was said since Vello last spoke, by name, and who is in the call.
    public static func message(lines: [CallGroupMode.HeardLine], owner: String, participants: [String], isAddressed: Bool, passesInARow: Int) -> String {
        var message = "(Google Meet. "
        if !participants.isEmpty { message += "In the call: " + participants.joined(separator: ", ") + ". " }
        message += "Said since you last spoke:)\n"
        message += CallGroupMode.labelled(lines, owner: owner)
        if isAddressed {
            message += "\n(You were just spoken to, so answer.)"
        } else if passesInARow >= CallGroupMode.passesBeforeNudge * 2 {
            message += "\n(Answer only if it helps the meeting; otherwise \(CallGroupMode.passMarker).)"
        } else {
            message += "\n(Answer if it's for you or you can add something useful; otherwise \(CallGroupMode.passMarker).)"
        }
        return message
    }

    /// Whether some heard lines hold the owner's own words, so work they ask for may be done.
    public static func hasTheOwner(_ lines: [CallGroupMode.HeardLine]) -> Bool { lines.contains(where: \.isOwner) }
}

// MARK: - The notes

public enum MeetNotes {
    /// Transcript lines given to the brain for the summary, from the end, at most this many characters.
    public static let longestTranscriptForSummary = 60_000

    /// What the brain is asked when the meeting ends.
    public static func summaryPrompt(transcriptLines: [String], participants: [String], owner: String, botName: String) -> String {
        var transcript = transcriptLines.joined(separator: "\n")
        if transcript.count > longestTranscriptForSummary { transcript = "…" + String(transcript.suffix(longestTranscriptForSummary)) }
        return """
        You were in a Google Meet as \(botName). Write the meeting notes for \(owner) from the transcript below (names come from Meet's captions; "Someone" means no name was shown, and words can be misheard).
        Reply in Markdown with exactly these sections and nothing else:
        ## Summary
        Three to six sentences: what the meeting was about and where it landed.
        ## Who said what
        One bullet per person who spoke: their main points, in their own terms.
        ## Decisions
        Bullets of what was agreed. "None recorded." if nothing was.
        ## The plan
        Bullets of next steps: who does what, and by when if it was said.
        ## Open questions
        Bullets of what's still undecided. Leave the section out if there are none.

        People in the call: \(participants.isEmpty ? "not known" : participants.joined(separator: ", ")).

        Transcript:
        \(transcript.isEmpty ? "(nothing was written down)" : transcript)
        """
    }

    /// The notes file: a title, when, who, the summary (or a line saying there's none) and the whole transcript.
    public static func markdown(title: String, date: Date, participants: [String], summary: String?, transcriptLines: [String]) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE d MMMM yyyy, h:mm a"
        var text = "# \(title)\n\n"
        text += "*\(formatter.string(from: date))*\n\n"
        if !participants.isEmpty { text += "**People:** " + participants.joined(separator: ", ") + "\n\n" }
        let trimmedSummary = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        text += trimmedSummary.isEmpty ? "_No summary: the brain didn't answer, so only the transcript is here._\n\n" : trimmedSummary + "\n\n"
        text += "## Transcript\n\n"
        text += transcriptLines.isEmpty ? "_Nothing was written down._\n" : transcriptLines.map { "- " + $0 }.joined(separator: "\n") + "\n"
        return text
    }

    /// A file name for the notes: "Meet abc-defg-hij 2026-12-04 1430".
    public static func fileName(code: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let safeCode = code.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return "Meet \(safeCode.isEmpty ? "call" : safeCode) \(formatter.string(from: date))"
    }
}

// MARK: - Setup checklist

/// What Vello needs before it can join a meeting, with what's done and what isn't.
public enum MeetChecklist {
    public struct Item: Equatable, Sendable {
        public var title: String
        public var isDone: Bool
        public var detail: String
    }

    public static func items(browserName: String?, browserInstalled: Bool, virtualMicFound: Bool, hearingAllowed: Bool?,
                             accessibilityAllowed: Bool, accountName: String) -> [Item] {
        [
            Item(title: "A browser of Vello's own", isDone: browserInstalled,
                 detail: browserInstalled ? "\(browserName ?? "The bot's browser"), never your everyday Chrome." : "Install Brave, Edge or Chromium (free): Vello's Google account lives there, apart from yours."),
            Item(title: "Vello's Google account signed in there", isDone: !accountName.isEmpty,
                 detail: accountName.isEmpty ? "Open the bot's browser, sign in to Vello's Google account, then type the name it shows in Meet below." : "Shown in Meet as \(accountName)."),
            Item(title: "Virtual mic (BlackHole, free)", isDone: virtualMicFound,
                 detail: virtualMicFound ? "Vello's voice goes into the meeting through it. In Meet's settings in the bot's browser, pick BlackHole as the microphone once." : "Install BlackHole 2ch (free and open source). Vello's voice reaches the meeting through it."),
            Item(title: "Virtual headphones (hearing the meeting)", isDone: hearingAllowed == true,
                 detail: hearingAllowed == true ? "Vello hears only the bot's browser, and the meeting stays off your speakers." : "Allow System Audio Recording for Vello when macOS asks, so it can hear the bot's browser."),
            Item(title: "Reading the meeting (names and captions)", isDone: accessibilityAllowed,
                 detail: accessibilityAllowed ? "Vello reads the people in the call and Meet's captions." : "Vello needs Accessibility to read names and captions."),
        ]
    }
}
