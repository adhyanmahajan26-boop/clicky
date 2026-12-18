//
//  BotProtocol.swift
//  ClickyCore
//
//  How Theo's bots talk: one way to message a bot, one way to hand work over in a group, and one house style, in the same
//  words in every prompt. The pure parts live here so the assembled prompts can be tested for contradictions: private threads
//  and their caps, who speaks next in a group chat, @Name parsing, and the "where you are" and "who you are" blocks.
//

import Foundation

// MARK: - Private threads between two bots

/// A private thread per pair of bots, and the card that stands for one exchange in the chat it started from.
public enum BotDMThread {
    public static let prefix = "dm:"
    public static let cardPrefix = "dm:"

    /// The same id whichever of the two asks.
    public static func id(_ first: String, _ second: String) -> String {
        prefix + [first, second].sorted().joined(separator: "+")
    }

    public static func isThread(_ conversationID: String) -> Bool { conversationID.hasPrefix(prefix) }

    /// The two bots of a thread. Nil for anything else.
    public static func members(of conversationID: String) -> (first: String, second: String)? {
        guard isThread(conversationID) else { return nil }
        let parts = conversationID.dropFirst(prefix.count).components(separatedBy: "+")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    /// The other bot of a thread.
    public static func partner(of botID: String, in conversationID: String) -> String? {
        guard let pair = members(of: conversationID) else { return nil }
        if pair.first == botID { return pair.second }
        if pair.second == botID { return pair.first }
        return nil
    }

    /// `BotChatMessage.card` for an exchange: "dm:<exchange id>:<who was messaged>". The sender is the message's author.
    public static func card(exchangeID: String, targetID: String) -> String { "\(cardPrefix)\(exchangeID):\(targetID)" }

    public static func parseCard(_ card: String?) -> (exchangeID: String, targetID: String)? {
        guard let card, card.hasPrefix(cardPrefix) else { return nil }
        let parts = card.dropFirst(cardPrefix.count).components(separatedBy: ":")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    /// The chat file's name: a colon is awkward in a file name, and a bot id can't hold a "+".
    public static func fileName(forThread conversationID: String) -> String {
        conversationID.replacingOccurrences(of: ":", with: "-")
    }

    public static func thread(fromFileName name: String) -> String? {
        guard name.hasPrefix("dm-") else { return nil }
        let id = prefix + name.dropFirst("dm-".count)
        return members(of: id) == nil ? nil : id
    }
}

/// What may still be sent. An exchange (one bot asking another about one thing) is at most three round trips, and one message
/// from the owner sets off at most twelve private messages in all.
public struct BotDMBudget: Equatable, Sendable {
    public static let maximumRoundTrips = 3
    public static let maximumPerOwnerMessage = 12

    public enum Verdict: Equatable, Sendable { case send, roundTripCap, totalCap }

    public private(set) var sentSinceOwnerSpoke = 0
    public init() {}

    public mutating func ownerSpoke() { sentSinceOwnerSpoke = 0 }

    /// `roundTripsSoFar`: how many times this exchange has already gone there and back.
    public func verdict(roundTripsSoFar: Int) -> Verdict {
        if sentSinceOwnerSpoke >= Self.maximumPerOwnerMessage { return .totalCap }
        if roundTripsSoFar >= Self.maximumRoundTrips { return .roundTripCap }
        return .send
    }

    public mutating func noteSent() { sentSinceOwnerSpoke += 1 }

    /// Said plainly in the chat when a cap stops a message.
    public static func capLine(_ verdict: Verdict, sender: String, target: String) -> String? {
        switch verdict {
        case .send: return nil
        case .roundTripCap:
            return "\(sender) and \(target) have gone back and forth \(maximumRoundTrips) times on this, which is the limit for one exchange, so \(sender) didn't send another message."
        case .totalCap:
            return "The bots have sent \(maximumPerOwnerMessage) private messages since your last message, which is the limit, so \(sender)'s message to \(target) didn't go. Tell me if you want them to keep going."
        }
    }
}

/// What a card shows, from what's in the thread.
public enum BotDMCardText {
    public static func headline(sender: String, target: String) -> String { "\(sender) messaged \(target) privately" }

    public static func count(_ messages: Int) -> String { messages == 1 ? "1 message" : "\(messages) messages" }

    /// The first line of the newest message, without Markdown marks.
    public static func preview(_ text: String, limit: Int = 90) -> String {
        let cleaned = text.replacingOccurrences(of: "```", with: " ").replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "#", with: "")
        let line = cleaned.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "\u{2026}" : line
    }

    /// Is the other bot still answering, as far as the thread can tell? `lastAuthorIsSender`: the newest message is the sender's, with
    /// nothing after it, not even a note that it was stopped. A message over eight minutes old got no answer: a turn is stopped at seven.
    public static func looksLive(lastAuthorIsSender: Bool, lastAt: Date, now: Date = Date()) -> Bool {
        lastAuthorIsSender && now.timeIntervalSince(lastAt) < 8 * 60
    }
}

// MARK: - @Name in group chats

public enum BotMentions {
    /// The ids of the bots @-named in `text`, in the order they're named, each once. Longest names win ("@Coder 2" isn't "@Coder").
    /// Code fences don't count, and "@Name" has to end at a word boundary.
    public static func ordered(in text: String, bots: [(id: String, name: String)]) -> [String] {
        let withoutCode = text.replacingOccurrences(of: "(?s)```.*?(```|$)", with: " ", options: .regularExpression)
        let lower = withoutCode.lowercased()
        var taken: [Range<String.Index>] = []
        var found: [(position: String.Index, id: String)] = []
        for bot in bots.sorted(by: { $0.name.count > $1.name.count }) {
            let needle = "@" + bot.name.lowercased()
            var searchFrom = lower.startIndex
            while let range = lower.range(of: needle, range: searchFrom..<lower.endIndex) {
                searchFrom = range.upperBound
                let endsWord = range.upperBound == lower.endIndex || !(lower[range.upperBound].isLetter || lower[range.upperBound].isNumber || lower[range.upperBound] == "-" || lower[range.upperBound] == "_")
                guard endsWord, !taken.contains(where: { $0.overlaps(range) }) else { continue }
                taken.append(range)
                if !found.contains(where: { $0.id == bot.id }) { found.append((range.lowerBound, bot.id)) }
            }
        }
        return found.sorted { $0.position < $1.position }.map(\.id)
    }

    /// Bots the owner addresses by name without an @: "Ledger: the break-even", "Scout, two risks". The name has to be written
    /// as the bot is named (case and all), at the start of a line or a sentence, and followed by ":" or ",", so "the runner
    /// crashed again" or "my Ledger looks off" in a group with Runner or Ledger brings nobody in. In the order addressed.
    public static func addressed(in text: String, bots: [(id: String, name: String)]) -> [String] {
        let withoutCode = text.replacingOccurrences(of: "(?s)```.*?(```|$)", with: " ", options: .regularExpression)
        var found: [(position: Int, id: String)] = []
        for bot in bots where !bot.name.isEmpty {
            let name = NSRegularExpression.escapedPattern(for: bot.name)
            let pattern = #"(?m)(?:^[ \t]*(?:[-*•][ \t]*)?|[.!?;][ \t]+)"# + "(" + name + ")" + #"[ \t]*[:,]"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(withoutCode.startIndex..., in: withoutCode)
            if let match = regex.firstMatch(in: withoutCode, range: range) {
                found.append((match.range(at: 1).location, bot.id))
            }
        }
        return found.sorted { $0.position < $1.position }.map(\.id)
    }

    /// Like `ordered`, but a name counts with or without the @: what a head means when it says "Backend first, then Frontend".
    /// Only the head's turns use this, so a member mentioning a name in passing doesn't hand on the turn.
    public static func named(in text: String, bots: [(id: String, name: String)]) -> [String] {
        let withoutCode = text.replacingOccurrences(of: "(?s)```.*?(```|$)", with: " ", options: .regularExpression)
        let lower = withoutCode.lowercased()
        func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "-" || character == "_" }
        var taken: [Range<String.Index>] = []
        var found: [(position: String.Index, id: String)] = []
        for bot in bots.sorted(by: { $0.name.count > $1.name.count }) {
            let needle = bot.name.lowercased()
            guard !needle.isEmpty else { continue }
            var searchFrom = lower.startIndex
            while let range = lower.range(of: needle, range: searchFrom..<lower.endIndex) {
                searchFrom = range.upperBound
                let startsWord = range.lowerBound == lower.startIndex || !isWordCharacter(lower[lower.index(before: range.lowerBound)])
                let endsWord = range.upperBound == lower.endIndex || !isWordCharacter(lower[range.upperBound])
                guard startsWord, endsWord, !taken.contains(where: { $0.overlaps(range) }) else { continue }
                taken.append(range)
                if !found.contains(where: { $0.id == bot.id }) { found.append((range.lowerBound, bot.id)) }
            }
        }
        return found.sorted { $0.position < $1.position }.map(\.id)
    }
}

// MARK: - Who speaks next in a group chat

/// Members take turns one at a time, in the order the head named them, each reading everything said so far; then the head writes
/// one wrap-up and it stops. Who speaks is decided by the owner and the head: members the owner's message names get a turn after
/// the head even if the head forgets them, and the head can bring anyone in (twice at most). A member can hand something on with
/// @Name only to a bot that hasn't answered in this round yet, so a member can't pull others back in or keep a round going, and
/// the wrap-up is always the head's.
public struct GroupTurnPlan: Equatable, Sendable {
    public static let maximumTurns = 8
    /// A bot speaks twice at most in a round, so two members can't keep handing to each other.
    public static let maximumTurnsPerBot = 2

    public enum Step: Equatable, Sendable {
        /// This bot speaks next. `isWrapUp`: the head closing the round.
        case speak(botID: String, isWrapUp: Bool)
        /// The round's over.
        case finished
    }

    public let headID: String
    public private(set) var queue: [String]
    public private(set) var turnsTaken = 0
    public private(set) var spoke: [String: Int] = [:]
    public private(set) var isWrappingUp = false
    public private(set) var isFinished = false
    /// Someone other than the head has spoken in this round, so the head owes a wrap-up.
    public private(set) var needsWrapUp = false

    /// `first`: who was tagged, or the head when nobody was. A head who's tagged too reads it first.
    /// `asked`: members the owner's message names without tagging ("Ledger: the break-even"): they answer after whoever goes
    /// first, in the order named, whether or not the head hands them anything.
    public init(headID: String, first: [String], asked: [String] = []) {
        self.headID = headID
        var seen = Set<String>()
        let unique = (first.isEmpty ? [headID] : first).filter { seen.insert($0).inserted }
        let ordered = unique.contains(headID) ? [headID] + unique.filter { $0 != headID } : unique
        self.queue = ordered + asked.filter { $0 != headID && seen.insert($0).inserted }
    }

    /// Who goes first.
    public mutating func start() -> Step { next() }

    /// A turn ended. `mentions`: the bots it named with @, in order (empty for a turn that failed). `canHandOut`: its words may
    /// bring others in. The wrap-up never can.
    public mutating func turnEnded(by botID: String, mentions: [String], canHandOut: Bool, others: [String]) -> Step {
        turnsTaken += 1
        spoke[botID, default: 0] += 1
        if botID != headID { needsWrapUp = true }
        if isWrappingUp {
            isFinished = true
            queue = []
            return .finished
        }
        if canHandOut {
            // The head has the wrap-up anyway, so naming the head brings nobody in.
            let wanted = mentions.filter { id in
                guard id != botID, id != headID, others.contains(id), !queue.contains(id) else { return false }
                // The head may bring a bot back once; a member can only bring in someone who hasn't answered yet, so
                // a member's @Name can't hand out extra turns to bots that already had theirs.
                return botID == headID ? (spoke[id] ?? 0) < Self.maximumTurnsPerBot : (spoke[id] ?? 0) == 0
            }
            if botID == headID {
                queue += wanted
            } else {
                // Handed on by a member: that bot goes next, then whoever was waiting.
                queue.insert(contentsOf: wanted, at: 0)
            }
        }
        return next()
    }

    /// Nobody else is to speak: the owner stopped it, or spoke again.
    public mutating func finish() {
        isFinished = true
        queue = []
    }

    private mutating func next() -> Step {
        if isFinished { return .finished }
        // Always room for the wrap-up at the cap: the round ends with one answer, not mid-air.
        if turnsTaken >= Self.maximumTurns - (needsWrapUp ? 1 : 0) { queue = [] }
        if !queue.isEmpty { return .speak(botID: queue.removeFirst(), isWrapUp: false) }
        if needsWrapUp {
            isWrappingUp = true
            return .speak(botID: headID, isWrapUp: true)
        }
        isFinished = true
        return .finished
    }
}

// MARK: - The prompts

public enum BotProtocol {
    /// The house style for every bot message.
    public static func houseStyle(owner: String) -> String {
        "How you write: talk to whoever you're answering. Keep it short, 1 to 4 sentences unless asked for depth. No name or heading at the start. " +
            "Refer to what the other person actually said. Never claim something happened that hasn't. When you're waiting on someone, say who and for what. " +
            "Don't talk about your tools, sessions or sandbox: say in plain words what you can and can't do. Talking to \(owner), say you. Talking about \(owner) to anyone else, say they, never he or she."
    }

    /// Who can be reached, by name with what they do, as a line of text.
    public static func reachableList(_ bots: [(name: String, description: String)]) -> String {
        bots.map { $0.description.isEmpty ? $0.name : "\($0.name) (\($0.description.prefix(70)))" }.joined(separator: "; ")
    }

    /// The one way to reach another bot, from any chat. Inside a group chat @Name also hands that bot the next turn there, and nowhere else.
    public static func reachHowTo(reachable: [(name: String, description: String)], owner: String) -> String {
        let how = "To message another bot, put a line [TELL: their exact name: what you need] in your reply, from any chat. It's private: they answer you, and you then carry on where you were and tell \(owner) what came of it. " +
            "\(OwnerName.startingSentence(owner)) sees a small card and can open it. Only that line reaches them. @Name means something only inside a group chat, where it hands that bot the next turn. Just do it: don't explain to \(owner) how you reach them, and never ask \(owner) to pass a message on or add anyone to a group."
        return reachable.isEmpty ? how + " No other bots are on right now." : how + " Who you can reach: \(reachableList(reachable))."
    }

    /// In a group chat: @Name for this chat, [TELL:] for anything private.
    public static func groupChatHowTo(others: [(name: String, description: String)]) -> String {
        "In this group chat, @Name hands that bot the next turn here, so use it only to hand something on (a member can hand on only to a bot that hasn't answered yet in this round). For a private message to any bot, use a line [TELL: their exact name: what you need] instead. " +
            "The others here: \(reachableList(others))."
    }

    /// In a private thread.
    public static func privateThreadHowTo(partner: String) -> String {
        "This is a private thread between you and \(partner). Just write your answer: it goes back to \(partner) by itself. To ask a third bot first, put a line [TELL: their exact name: what you need]."
    }

    /// What a bot reads when another bot messages it. It holds the whole message and says who sent it and why.
    public static func privateMessagePrompt(from sender: String, senderRole: String?, message: String, ownerAsked: String?, earlier: [String], owner: String) -> String {
        var parts: [String] = []
        if !earlier.isEmpty {
            parts.append("Earlier in your private thread with \(sender):\n" + earlier.joined(separator: "\n"))
        }
        let who = senderRole.map { "\(sender) (\($0))" } ?? sender
        var head = "Private message from \(who)"
        if let ownerAsked = ownerAsked?.trimmingCharacters(in: .whitespacesAndNewlines), !ownerAsked.isEmpty {
            head += ", because \(owner) said: \"\(ownerAsked.count > 400 ? String(ownerAsked.prefix(399)) + "\u{2026}" : ownerAsked)\""
        }
        parts.append(head + ":\n\n" + message)
        parts.append("Answer \(sender) directly and fully, once. Your answer goes back to \(sender) by itself and they tell \(owner) what matters, so don't address \(owner), don't message \(sender), and don't ask them to confirm. " +
                     "If you can't do what's asked, say why and who could.")
        return parts.joined(separator: "\n\n")
    }

    /// What the sender reads when the answers are in.
    /// `reader`: who it tells: the owner, or the bot it's answering when this is inside a private thread.
    public static func repliesPrompt(_ replies: [(name: String, text: String)], notes: [String], lastRoundWith: [String], reader: String, mayMessage: Bool = true) -> String {
        var parts = replies.map { "\($0.name) answered you privately:\n\n\($0.text)" }
        parts += notes
        if !lastRoundWith.isEmpty {
            parts.append("That was your last message to \(lastRoundWith.joined(separator: " and ")) on this, so finish without them.")
        }
        parts.append("Carry on where you were and tell \(reader) what came of it, in your own words, using what they actually said. Only say what's new: don't repeat what you've already told \(reader) in this chat. " +
                     "Don't thank them or confirm with them. " + (mayMessage ? "Send another [TELL:] line only if you really need something more from them." : "Don't send any more [TELL:] lines for now: tell \(reader) where things stand."))
        return parts.joined(separator: "\n\n")
    }

    // MARK: Group turns

    /// The head reads the owner's message first.
    public static func headOpensNote(owner: String) -> String {
        "You lead this group. Read \(owner)'s message. If you can answer it yourself, answer. Otherwise hand the parts out with @Name, in the order they should answer: " +
            "they answer one at a time and each reads what the others said. Just say who answers what, without describing how the turns work. Once they've all answered you'll write one wrap-up, so don't write it now."
    }

    /// A member's turn.
    public static func memberTurnNote(name: String, headName: String) -> String {
        "It's your turn, \(name), and nobody else is writing. Read everything above first. Don't repeat a point already made: agree in a few words or add what's new. " +
            "Answer the part you were given. Use @Name only to hand something to a bot that hasn't answered yet in this round; " +
            "\(headName) wraps up after the last answer, so don't write a wrap-up or summarise for the group."
    }

    /// The head closes the round.
    public static func wrapUpNote(owner: String) -> String {
        "Everyone has answered. Read the round and write one wrap-up for \(owner): what they said that matters and what happens next. Don't @ anyone: this ends the round."
    }

    /// Saying plainly that a group member couldn't be waited for.
    public static func busyMemberLine(name: String) -> String { "\(name) is busy with something else, so it sat this one out." }

    // MARK: Bots' other how-tos

    /// Shown in the chat as a card with option tiles (BotCallCard).
    public static let askingStyle =
        "When the user really has to choose between options, end your message with one line in exactly this form, " +
        "and don't also list the options in your words: [CHOOSE: the question | First option: a few words on it | Second option: a few words on it]. " +
        "Two to four options, the one you'd pick first. Most messages need none of this."

    /// How a bot proposes a change to its own instructions (`BotSuggestion`): a card the owner answers; only their Update
    /// changes anything, and a line about permissions, apps or approvals can't be applied at all.
    public static func suggestHowTo(owner: String) -> String {
        "Proposing a change to how you work: only when \(owner) has corrected the same thing more than once, or has stated a standing preference " +
        "about how you should work from now on, end your reply with one line [SUGGEST: a short question to \(owner) | the exact instruction line to add]. " +
        "\(OwnerName.startingSentence(owner)) sees a card; nothing changes unless they press Update, which adds that line to your instructions. " +
        "Use it rarely, at most once in a reply, and never in the same reply as a [CHOOSE:] line. One-off facts (a client's terms, a date, a name) " +
        "go in your memory file, not here. Never use it to give yourself new permissions, apps or access levels, or to skip asking for a go-ahead: " +
        "those are \(owner)'s to change in Vello's settings, and such a line can't be applied."
    }

    /// Bots' screen jobs run on the hidden screens of whichever Mac has them, through Clicky.
    /// How a bot gets a PDF made: it writes the document, Theo renders it.
    public static let pdfHowTo = "For a PDF, write the document as Markdown or HTML in your memory folder, then put a line [PDF: file name] in your reply: " +
        "Vello makes the PDF next to that file and puts it in the chat. Say the PDF is made only once Vello's line says so."

    public static func screenHowTo(owner: String) -> String {
        "\(OwnerName.startingSentence(owner))'s Mac has hidden screens set aside for you, and \(owner) watches them in the VM screens panel. For a simple job in an " +
        "ordinary app (Stickies, Calculator, Clock, Notes and the like) put a line [SCREEN: what to do, in plain words] in your reply. " +
        "Pointer Assistant does it on a free tile without touching \(owner)'s own monitors, then tells you what happened. Say a job happened only if " +
        "that report says so. Browsers, terminals, mail and chat apps aren't allowed there. " +
        "To have Pointer Assistant's research agents look something up in \(owner)'s browser, put a line [RESEARCH: the question]; you'll hear the brief. " +
        "If \(owner) asks for a bot to get a screen, put a line [GIVE SCREEN: bot name: screen name, own, shared or none]; \(owner) confirms it on a card. " +
        "Writing or changing code doesn't go through this: use a ```prompt block."
    }

    /// Vello's own bot (the only one with the screen tools): how it shows the owner something on their real screen. The
    /// highlight is ClickyCore `ScreenHighlight`; the tools are in the app's MCP server (`ClaudiaMCPServer`).
    public static func highlightHowTo(owner: String) -> String {
        "When you explain or present something on \(owner)'s own screen and say \"this button\", \"here\" or \"that one\", show it: " +
            "call the vello_highlight tool and a glowing box, ring or arrow marker stays on it for a few seconds, so \(owner) and anyone watching " +
            "see exactly what you mean. Give the element's words (\"element\": \"Share\") or its number from claudia_see_screen, a rect or a point " +
            "(screen points, or \"space\": \"screenshot\" with \"screen\" for pixels of that screenshot), and optionally a short label, a style (box, ring " +
            "or marker) and seconds (1 to 15, default 4). Several can show at once; vello_clear_highlights takes them all away. It draws only: nothing is clicked."
    }

    /// How a bot sets up a routine. Theo does the scheduling, so no scheduling tool or skill is needed.
    public static func routineHowTo(owner: String) -> String {
        "Routines: when \(owner) asks for something on a schedule (\"every weekday at 8, …\"), don't use any scheduling, " +
        "cron or schedule tool or skill: Vello runs routines for you. Say what you'll do and when, then add a ```routine " +
        "block with JSON {\"name\": short name, \"when\": \"daily 08:00\" | \"weekdays 08:30\" | \"weekly mon 09:00\" | " +
        "\"hourly\" | \"every 30 minutes\", \"do\": the instruction you'll be given at each run}. Vello then runs it on " +
        "time, and \(owner) can pause, run or delete it."
    }

    /// How the CEO makes new bots and categories when the owner asks for them (`TeamBuildOrder`). `readyMadeTeams` are the
    /// names of the teams in Settings › Bot teams, which the block can add whole.
    public static func teamBuildHowTo(owner: String, readyMadeTeams: [String] = []) -> String {
        teamBuildBasics(owner: owner) + readyMadeTeamsHowTo(owner: owner, names: readyMadeTeams)
    }

    /// How to add a whole ready-made team from a ```team block. Empty when there are none.
    public static func readyMadeTeamsHowTo(owner: String, names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        return " Ready-made teams, each a category with a manager and its bots, all written already: " +
            TeamBuildOrder.listedInWords(names) + ". When \(owner) asks for one of them (or for a team that one of them fits and " +
            "they agree), put its name in the block's \"teams\" list, as {\"teams\": [\"\(names[0])\"]}, rather than writing its bots " +
            "out; it can go with the other lists. Adding one again makes a second copy with numbered names. These teams can be " +
            "changed, and new ones made, in Settings › Bot teams."
    }

    private static func teamBuildBasics(owner: String) -> String {
        "Bots, categories and managers: you can set them up yourself. When \(owner) asks for a new bot, agent, team or category, " +
        "a category's manager, a bot moved to another team, or a bot's model or brain, don't tell them to use a button and don't write files for it: " +
        "say in a line what you'll do, then add one ```team block with JSON {\"categories\": [{\"name\": \"Marketing\", " +
        "\"purpose\": \"one line\", \"manager\": \"Ada\"}], \"bots\": [{\"name\": \"Ada\", \"does\": \"one line on its job\", " +
        "\"instructions\": \"its full instructions, written to it as 'You are …'\", \"category\": \"Marketing\", " +
        "\"model\": \"haiku\"}]}. Either list can be left out. \"model\" picks a bot's model (\"opus\", \"sonnet\", \"haiku\", or an " +
        "exact model id) and \"brain\" its brain (\"Claude Code\", \"Codex\", or an API key's provider such as \"OpenAI\"), only when " +
        "asked; without them it runs on your brain and its usual model. List an existing bot with a model or brain to switch it. " +
        "A category or bot that already exists is used, not made twice: list an existing category to give it a " +
        "manager (\"manager\": \"none\" for everyone reporting to you), and an existing bot with a category to move it there. " +
        "A manager is a bot in that team (it joins if it isn't), never you. A category with no manager named gets its first bot " +
        "as manager by itself, unless it's set to \"none\". At most \(TeamBuildOrder.mostBots) bots and " +
        "\(TeamBuildOrder.mostCategories) categories at a time: make all of what was asked in one block, a whole squad included. Vello does it and says so in the chat; never say it's done " +
        "before that line shows. Only when \(owner) asked for it in their own words."
    }

    /// How any bot starts a coding run. Bots don't edit code themselves: a harness does it in its own branch.
    public static func codingHowTo(harnessLabel: String) -> String {
        "Coding: when the owner asks to build, fix or change code, don't edit files yourself. Plan it in a sentence or two, then write: a line " +
            "\"Project: <short name>\", a line \"Repo: <path>\" when they named an existing folder (\"New folder: <name>\" for a new one), and the full instructions for the coding agent " +
            "in a ```prompt fenced block. Vello makes the folder and starts the agent inside it, so never tell the agent to create or go to a folder. Vello then runs it on \(harnessLabel): an existing git repo gets its own branch and " +
            "worktree, and the result comes back with the changes, tests and a draft pull request. A folder that isn't a git repo is worked on in place, with no branch. The run goes on the Mac your \"where you are\" note says; if the owner names their other Mac, add a line \"Mac: <that Mac>\". " +
            "To carry on an earlier harness chat instead of starting a new one, add a line \"Continue: <chat id or title>\". For a change to the run you already started, " +
            "put it in a ```followup fenced block instead. Writing a block doesn't start anything by itself: never say a run has started or been passed on until the list of runs shows it, or Vello's own line in the chat says so."
    }

    /// One team a bot is on, for its reporting lines.
    public struct TeamFacts: Equatable, Sendable {
        public var name: String
        public var purpose: String?
        public var mates: [String]
        public var isManager: Bool
        public var managerName: String?
        public init(name: String, purpose: String? = nil, mates: [String] = [], isManager: Bool = false, managerName: String? = nil) {
            self.name = name
            self.purpose = purpose
            self.mates = mates
            self.isManager = isManager
            self.managerName = managerName
        }
    }

    /// Who a bot reports to. Reports and messages go by [TELL:]; @Name is only for handing over inside a group chat.
    public static func reportingLine(_ team: TeamFacts, ceoName: String) -> String {
        var line = "Your team: \(team.name)" + (team.purpose.map { " (\($0))" } ?? "") + (team.mates.isEmpty ? "" : ", with \(team.mates.joined(separator: ", "))") + ". "
        if team.isManager {
            line += "You are its manager: they send you their reports and messages. Give them work with a [TELL:] line, roll their reports up, and report to \(ceoName), the CEO."
        } else if let manager = team.managerName {
            line += "\(manager) is your manager: send your reports and messages to \(manager) with a [TELL:] line, not to \(ceoName). \(manager) passes on what matters."
        } else {
            line += "It has no manager, so you report straight to \(ceoName), the CEO, with a [TELL:] line when something is worth knowing."
        }
        return line
    }

    // MARK: A group chat's discussion, step by step

    public static func planNote(hasOthers: Bool, owner: String) -> String {
        hasOthers
            ? "Lay out your plan for the group in a few lines, so they can pick it apart. No ```prompt block yet, and don't say anything has been sent or started."
            : mergeNote(owner: owner)
    }

    public static let critiqueNote = "Give a real critique of the plan above from your own role: what's missing, what's likely to go wrong, what you'd change. Be specific and disagree where you do. Don't write the final prompt."

    public static func mergeNote(owner: String) -> String { "Now write the outcome. Say briefly what each person raised and what changed because of it, then a line \"Project: <short name>\" and the complete final instructions in a ```prompt block. You don't start or send anything yourself: Vello starts the run on the harness and model \(owner) chose as soon as you've written it, and you'll see it in the list of runs. Vello makes the folder and starts the agent inside it, so the instructions must never tell the agent to create or go to a folder." }

    // MARK: What a group member reads

    /// Everything since the bot last spoke, with names, and how to behave.
    public static func groupTurnPrompt(botName: String, groupName: String, owner: String, others: [(name: String, description: String)], firstTimeIntro: [String],
                                       transcript: [(speaker: String, text: String)], includesScreenHowTo: Bool, turnNote: String) -> String {
        var parts = firstTimeIntro
        parts.append(groupChatHowTo(others: others))
        if includesScreenHowTo { parts.append(screenHowTo(owner: owner)) }
        let lines = transcript.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n\n")
        parts.append("New in the \"\(groupName)\" group chat since you last spoke:\n\n\(lines)")
        parts.append("(\(turnNote))")
        parts.append("Reply as \(botName), with only your chat message.")
        return parts.joined(separator: "\n\n")
    }

    /// What a bot reads of a group chat: everything since the owner last spoke, always, and as much from before that as fits. A bot new to a
    /// chat once got 94,000 characters to answer one line.
    public static func trimmedTranscript<Message>(_ messages: [Message], isOwner: (Message) -> Bool, length: (Message) -> Int, maximumCharacters: Int = 24_000) -> [Message] {
        let lastOwner = messages.lastIndex(where: isOwner) ?? messages.startIndex
        var kept = Array(messages[lastOwner...])
        var used = kept.reduce(0) { $0 + length($1) }
        for message in messages[..<lastOwner].reversed() {
            used += length(message)
            if used > maximumCharacters { break }
            kept.insert(message, at: 0)
        }
        return kept
    }

    // MARK: Word counts

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }
}

// MARK: - What an engine session hasn't seen

/// Each Mac has its own engine session for a chat, and the chat also goes on from the other Mac. This says what a session still has to be told.
/// Theo asking a group chat, or a turn run on the other Mac, on the owner's behalf. One message of the owner's starts that chat's limits over
/// once, however many times it's asked. Never starting them over would leave a chat the owner only reaches through Theo with no messages left.
public struct OwnerMessageMark: Equatable, Sendable {
    private var lastSeen: [String: String] = [:]

    public init() {}

    /// True the first time this chat hears of that message of the owner's.
    public mutating func isNew(room: String, message: String) -> Bool {
        guard lastSeen[room] != message else { return false }
        lastSeen[room] = message
        return true
    }
}

public enum BotCatchUp {
    public static let maximumMessages = 20
    public static let maximumCharactersEach = 1500
    public static let maximumCharactersTotal = 12_000
    /// In `heard`: nothing here has been seen yet. A session may still hold earlier words, but none of what's here is certain.
    public static let fromTheStart = ""

    /// The messages after the newest one this session has heard. With no session at all: the chat's latest, if another Mac could have written it.
    /// `messages`: all of them, since what it heard last can be a card or a note. `counts`: the ones that are words to read.
    /// No session but a record of what was heard here (after /new, or a new engine): only what came after it. /new marks the whole chat
    /// heard so the fresh session starts clean; handing it the latest messages anyway carried the old session's claims straight back in.
    public static func unheard<Message>(messages: [Message], id: (Message) -> String, heard: String?, hasSession: Bool, isLinked: Bool, counts: (Message) -> Bool = { _ in true }) -> [Message] {
        guard hasSession || heard != nil else { return isLinked ? Array(messages.filter(counts).suffix(6)) : [] }
        if heard == fromTheStart { return Array(messages.filter(counts).suffix(maximumMessages)) }
        guard let heard, let index = messages.lastIndex(where: { id($0) == heard }) else { return [] }
        return Array(messages[messages.index(after: index)...].filter(counts).suffix(maximumMessages))
    }

    /// Lines to read: each cut to a size, and the newest kept when there's too much.
    public static func lines(_ said: [(who: String, text: String)]) -> [String] {
        var kept: [String] = []
        var used = 0
        for line in said.suffix(maximumMessages).reversed() {
            let text = "\(line.who): \(line.text.prefix(maximumCharactersEach))"
            used += text.count
            if used > maximumCharactersTotal { break }
            kept.insert(text, at: 0)
        }
        return kept
    }

    /// After messages arrive from the other Mac, possibly in the middle of what's here: what a session has heard moves back so none of them is missed.
    public static func heardAfterMerge(heard: String?, merged: [String], arrived: Set<String>) -> String? {
        guard let heard, let heardAt = merged.lastIndex(of: heard), let firstArrived = merged.firstIndex(where: arrived.contains), firstArrived < heardAt else { return heard }
        return firstArrived == 0 ? fromTheStart : merged[firstArrived - 1]
    }

    /// The same for a group chat's count of how many messages a bot has read.
    public static func seenAfterMerge(seen: Int, merged: [String], arrived: Set<String>) -> Int {
        guard let firstArrived = merged.firstIndex(where: arrived.contains) else { return seen }
        return min(seen, firstArrived)
    }
}

// MARK: - Where a bot is, and who it is

/// The facts behind the "where you are" block.
public struct BotPlaceFacts: Equatable, Sendable {
    public var owner: String
    /// This Mac's short name, like "MacBook Air".
    public var thisMac: String
    /// The Mac the owner is typing on. Nil or the same as `thisMac`: this one.
    public var ownerMac: String?
    /// Why this turn runs here when the owner is on the other Mac.
    public var whyHere: String?
    /// Where folders and coding runs from this chat go (normally `thisMac`).
    public var codingMac: String
    /// Project folder names there, most recent first.
    public var projects: [String]
    /// Where those folders are, in words an agent's shell understands.
    public var projectsFolder: String
    /// "Claude Code (signed in)", "T3 Code 0.1.7", …
    public var ready: [String]
    public var otherMac: String?
    public var otherMacConnected: Bool
    /// The other Mac has the hidden screens and the research browser.
    public var otherMacHasScreens: Bool
    public var thisMacHasScreens: Bool
    /// The bot's engine has file tools (every engine but a plain model API). Then it hears what it may read (BotReadScope),
    /// so it asks for a path instead of trying a folder its instructions mention and asking the owner to "allow" a tool.
    public var canReadFiles: Bool

    public init(owner: String, thisMac: String, ownerMac: String? = nil, whyHere: String? = nil, codingMac: String? = nil, projects: [String] = [], projectsFolder: String = "~/Projects", ready: [String] = [],
                otherMac: String? = nil, otherMacConnected: Bool = false, otherMacHasScreens: Bool = false, thisMacHasScreens: Bool = false, canReadFiles: Bool = true) {
        self.canReadFiles = canReadFiles
        self.projectsFolder = projectsFolder
        self.owner = owner
        self.thisMac = thisMac
        self.ownerMac = ownerMac
        self.whyHere = whyHere
        self.codingMac = codingMac ?? thisMac
        self.projects = projects
        self.ready = ready
        self.otherMac = otherMac
        self.otherMacConnected = otherMacConnected
        self.otherMacHasScreens = otherMacHasScreens
        self.thisMacHasScreens = thisMacHasScreens
    }
}

/// The facts behind the "who you are" block.
public struct BotIdentityFacts: Equatable, Sendable {
    public var name: String
    public var owner: String
    /// One line on what it's for.
    public var job: String
    public var isCEO: Bool
    public var teams: [String]
    public var managerName: String?
    public var managesTeams: [String]
    public var ceoName: String?
    public var apps: [String]
    /// Clicky's helpers get their jobs from Clicky: no chat-style purpose talk.
    public var canStartCoding: Bool
    public var canMessageOthers: Bool
    public var canSetRoutines: Bool
    /// Its memory file, said every turn: a session that began before the file moved still remembers the old place.
    public var memoryPath: String?

    public init(name: String, owner: String, job: String, isCEO: Bool = false, teams: [String] = [], managerName: String? = nil, managesTeams: [String] = [],
                ceoName: String? = nil, apps: [String] = [], canStartCoding: Bool = true, canMessageOthers: Bool = true, canSetRoutines: Bool = true, memoryPath: String? = nil) {
        self.name = name
        self.owner = owner
        self.job = job
        self.isCEO = isCEO
        self.teams = teams
        self.managerName = managerName
        self.managesTeams = managesTeams
        self.ceoName = ceoName
        self.apps = apps
        self.canStartCoding = canStartCoding
        self.canMessageOthers = canMessageOthers
        self.canSetRoutines = canSetRoutines
        self.memoryPath = memoryPath
    }
}

public enum BotAwareness {
    public static let maximumProjectsShown = 12
    public static let maximumJobCharacters = 160

    /// A bot's job line, from its description: whole sentences when they fit, else whole words and an ellipsis. Cut at a fixed
    /// character count it read "…claims). Se." to the bot, a word it had to guess.
    public static func shortJob(_ description: String, limit: Int = maximumJobCharacters) -> String {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        if let sentenceEnd = head.range(of: ". ", options: .backwards), head.distance(from: head.startIndex, to: sentenceEnd.lowerBound) >= limit / 3 {
            return String(head[..<sentenceEnd.upperBound]).trimmingCharacters(in: .whitespaces)
        }
        let words = head.split(separator: " ").dropLast()
        let cut = words.isEmpty ? head : words.joined(separator: " ")
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:(")) + "…"
    }

    /// Short, refreshed every turn, since a resumed engine session keeps old context.
    public static func whereYouAre(_ facts: BotPlaceFacts) -> String {
        var lines: [String] = []
        let ownerMac = facts.ownerMac ?? facts.thisMac
        if ownerMac == facts.thisMac {
            lines.append("Where you are now: you're running on \(facts.owner)'s \(facts.thisMac), the Mac \(facts.owner) is using.")
        } else {
            lines.append("Where you are now: you're running on \(facts.owner)'s \(facts.thisMac), while \(facts.owner) is typing on their \(ownerMac)" + (facts.whyHere.map { " (\($0))" } ?? "") + ".")
        }
        let shown = facts.projects.prefix(maximumProjectsShown)
        let more = facts.projects.count - shown.count
        let names = shown.isEmpty ? "none yet" : shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
        lines.append("Folders and coding runs from this chat are on the \(facts.codingMac) (\(facts.projectsFolder): \(names)).")
        if facts.canReadFiles {
            // BotReadScope: nothing else is readable, and no setting widens it, so the only way in is the owner's own words.
            lines.append("You can read only your memory folder, \(facts.projectsFolder) and files or folders \(facts.owner) names in the message; " +
                         "for anything else, use your app's connector or ask \(facts.owner) to name its path.")
        }
        if !facts.ready.isEmpty { lines.append("Ready on the \(facts.thisMac): \(facts.ready.joined(separator: ", ")).") }
        if let other = facts.otherMac {
            var line = "\(OwnerName.startingSentence(facts.owner))'s other Mac, the \(other), is \(facts.otherMacConnected ? "connected" : "not connected right now")"
            if facts.otherMacHasScreens { line += "; it has the hidden screens for [SCREEN:] jobs and the research browser" }
            lines.append(line + ".")
        } else {
            lines.append("There's no other Mac linked.")
        }
        if facts.thisMacHasScreens { lines.append("The hidden screens for [SCREEN:] jobs and the research browser are on this Mac.") }
        lines.append("Never offer a folder on one Mac and run on the other.")
        return lines.joined(separator: " ")
    }

    /// Identity and purpose, built from the bot's own settings.
    public static func whoYouAre(_ facts: BotIdentityFacts) -> String {
        var lines: [String] = []
        let job = facts.job.trimmingCharacters(in: .whitespacesAndNewlines)
        var opening = "Who you are: you're \(facts.name), \(facts.owner)'s " + (facts.isCEO ? "CEO bot" : "bot")
        if !job.isEmpty { opening += ". Your job: \(job.hasSuffix(".") ? String(job.dropLast()) : job)" }
        // A job cut short ends in an ellipsis: no full stop after it.
        let jobEndsOpen = job.hasSuffix("…")
        lines.append(jobEndsOpen ? opening : opening + ".")
        for team in facts.managesTeams { lines.append("You manage the \(team) team.") }
        if let team = facts.teams.first(where: { !facts.managesTeams.contains($0) }) {
            if let manager = facts.managerName {
                lines.append("You're on the \(team) team; your manager is \(manager).")
            } else if let ceo = facts.ceoName, !facts.isCEO {
                lines.append("You're on the \(team) team and report to \(ceo), the CEO.")
            } else {
                lines.append("You're on the \(team) team.")
            }
        }
        var can = ["chat"]
        if facts.canMessageOthers { can.append("message other bots privately with [TELL:]") }
        if facts.canStartCoding { can.append("hand coding to a harness with a ```prompt block") }
        if facts.canSetRoutines { can.append("set routines") }
        if !facts.apps.isEmpty { can.append("use \(facts.apps.joined(separator: ", "))") }
        lines.append("You can: \(can.joined(separator: ", ")).")
        if let memory = facts.memoryPath { lines.append("Your memory file is \(memory).") }
        if facts.canMessageOthers { lines.append("When a request is outside your job, say who on the team fits and offer to message them.") }
        lines.append("Work out what \(facts.owner) actually wants, not just the literal words; if the next step is obvious and safe, take it; ask one short question only when you really can't tell.")
        return lines.joined(separator: " ")
    }
}

// MARK: - The owner's coding threads (Vello's own bot only)

extension BotProtocol {
    /// How Vello sends coding work into one of the owner's projects: one [THREAD:] line, a thread only when it clearly matches, never a
    /// project or id that isn't in the block, and a question in words when it can't tell which project. The owner confirms on a card.
    public static func codingThreadsHowTo(owner: String) -> String {
        "When \(owner) asks for coding work in one of their projects without saying where, use the block \"\(CodingThreadIndex.blockHeading)\": " +
            "write ONE line [THREAD: <project name> | <agent> | <thread id or \"new\"> | <the prompt to send>] and a short sentence saying where it goes. " +
            "Pick a thread only when its title clearly matches what \(owner) asked; otherwise write \"new\". Use only a project name and thread id exactly as the block shows them, never one that isn't there. " +
            "If you can't tell which project, ask \(owner) in words and write no line. \(OwnerName.startingSentence(owner)) confirms on a card before anything is sent, so don't say it has started. " +
            "For work in a folder that isn't in the block, the [TELL:] line for a harness still applies."
    }
}
