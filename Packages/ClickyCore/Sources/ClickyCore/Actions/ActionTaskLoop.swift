//
//  ActionTaskLoop.swift
//  ClickyCore
//
//  P7's observe → act loop, as pure state. One task = the owner's request
//  ("open chrome, google ramen, open the second result and summarize it").
//  Each Claude answer may carry one <actions> block; Clicky runs its steps,
//  then (unless the block said "done") re-captures the screen and asks
//  Claude again with ActionTaskLoop.continuationMessage — the step results
//  plus "new screen, ids are fresh". A task runs at most 40 steps and 5 minutes in all (5 Dec: twelve ran out after a
//  few reloads and scrolls, and the job stopped half done), and the same action at most twice (a reload, a scroll or an
//  opt+tab loop used to eat the budget).
//
//  Within one block, a step that changes the screen (open, search, click,
//  key, scroll, Return) makes every later step that names an element id
//  stale: those are skipped and reported, and Claude re-plans them on the
//  fresh screen.
//

import Foundation

public enum ActionStepOutcome: Equatable, Sendable {
    case done(detail: String?)
    case failed(reason: String)
    case refused(reason: String)
    case skipped(reason: String)
    case cancelled
    case declined
}

public struct ActionStepRecord: Equatable, Sendable {
    /// 1-based over the whole task.
    public var number: Int
    public var step: ActionStep
    public var tier: ActionTier?
    public var tierReason: String?
    public var outcome: ActionStepOutcome

    public init(number: Int, step: ActionStep, tier: ActionTier?, tierReason: String?, outcome: ActionStepOutcome) {
        self.number = number
        self.step = step
        self.tier = tier
        self.tierReason = tierReason
        self.outcome = outcome
    }

    /// "3. click #14 — done" (for Claude's results and the logs).
    public var resultLine: String {
        let outcomeText: String
        switch outcome {
        case .done(let detail): outcomeText = "done" + (detail.map { " (\($0))" } ?? "")
        case .failed(let reason): outcomeText = "failed: \(reason)"
        case .refused(let reason): outcomeText = "refused: \(reason) — don't retry it"
        case .skipped(let reason): outcomeText = "not run: \(reason)"
        case .cancelled: outcomeText = "cancelled"
        case .declined: outcomeText = "the user said no"
        }
        return "\(number). \(step.verb) — \(step.shortDescription) — \(outcomeText)"
    }

    /// "✓ open Chrome" (notch / dashboard).
    public var displayLine: String {
        let symbol: String
        switch outcome {
        case .done: symbol = "✓"
        case .failed: symbol = "!"
        case .refused: symbol = "✕"
        case .skipped: symbol = "–"
        case .cancelled, .declined: symbol = "■"
        }
        return "\(symbol) \(step.shortDescription)"
    }
}

/// What the executor should do with one step of a block, before it looks at the target.
public enum ActionBatchGate: Equatable, Sendable {
    case run
    case skipStaleIDs
    case skipStepLimit
    /// The same page (or search) again with nothing clicked, typed or opened since that step: it would only reload it.
    case skipReopen(stepNumber: Int)
    /// The very same action already ran `ActionTaskLoop.maximumRepeatsOfOneAction` times in this task.
    case skipRepeat(times: Int)
    /// The task has used its whole time budget.
    case skipTimeLimit
}

public struct ActionTaskLoop: Equatable, Sendable {
    /// 5 Dec: Pointer Assistant stopped after a few steps of a real job (twelve went on reloads, scrolls and opt+tab), so
    /// every task gets what Vello's own call work gets, with a time budget as the backstop.
    public static let maximumStepsPerTask = 40
    /// Observe turns after the first answer (one per batch), a backstop against ping-pong.
    public static let maximumObserveTurns = 30
    /// Seconds one task may work (time spent waiting for the owner's yes isn't counted).
    public static let maximumSecondsPerTask: TimeInterval = 5 * 60
    /// The same action (the same keys, the same page, the same button, the same scroll) runs at most this many times
    /// in one task; a third try is skipped and the model is told to do something else.
    public static let maximumRepeatsOfOneAction = 2
    /// A job Vello hands Pointer Assistant can take many screens (ordering food on Swiggy: the site, the restaurant, its
    /// menu search, the item, its options, the cart), so it gets the steps Vello's own call work gets (`CallHands`).
    /// Twelve ran out on 4 Dec after three reloads of swiggy.com, and the order was reported as done.
    public static let maximumStepsForOrderedTask = CallHands.stepLimit
    public static let maximumObserveTurnsForOrderedTask = CallHands.observeTurnLimit

    public let goal: String
    public let ownerTranscript: String
    /// Steps one task may run: 12 for Pointer Assistant's turns, more for Vello's own work on a call (`CallHands.stepLimit`).
    public let stepLimit: Int
    /// Observe turns one task may take.
    public let observeTurnLimit: Int
    /// Seconds the task may work (`maximumSecondsPerTask`).
    public let timeLimit: TimeInterval
    /// When the task started (the clock `now` arguments use; Date by default).
    public let startedAt: Date
    /// Time that doesn't count against `timeLimit` (waiting for the owner's yes).
    public private(set) var pausedSeconds: TimeInterval = 0
    public private(set) var records: [ActionStepRecord] = []
    /// Steps that actually ran (done or failed), counted against the limit. Waits aren't counted.
    public private(set) var executedStepCount = 0
    public private(set) var observeTurnCount = 0
    /// Page text read by a summarize step without text, for the next observe turn.
    public var pendingPageText: String?
    /// P8: the whole article read by read_article (title, URL, source and text), for the next observe turn.
    public var pendingArticleText: String?
    /// The last block had steps that couldn't be read (a click on "Send" instead of its number). They get one more
    /// look even when that block said "done", so a misread step is fixed instead of the task ending with nothing done.
    public private(set) var lastBlockHadUnreadableSteps = false
    public private(set) var unreadableStepRetries = 0
    public static let maximumUnreadableStepRetries = 1
    /// A block that says "done" gets one more look at the screen before the task ends, to check the goal really is
    /// reached (a job Vello gave: "done" came right after typing into Domino's menu search, with nothing in the cart).
    public let looksAgainAfterDone: Bool
    /// The last block said "done": the next look checks that before anything else.
    public var lastBatchSaidDone = false

    public init(goal: String, ownerTranscript: String, stepLimit: Int = ActionTaskLoop.maximumStepsPerTask,
                observeTurnLimit: Int = ActionTaskLoop.maximumObserveTurns, looksAgainAfterDone: Bool = false,
                timeLimit: TimeInterval = ActionTaskLoop.maximumSecondsPerTask, startedAt: Date = Date()) {
        self.goal = goal
        self.ownerTranscript = ownerTranscript
        self.stepLimit = stepLimit
        self.observeTurnLimit = observeTurnLimit
        self.looksAgainAfterDone = looksAgainAfterDone
        self.timeLimit = timeLimit
        self.startedAt = startedAt
    }

    // MARK: Time

    /// Seconds the task has worked by `now`, not counting time paused for the owner's yes.
    public func workedSeconds(now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(startedAt) - pausedSeconds)
    }

    public func isOverTime(now: Date = Date()) -> Bool { workedSeconds(now: now) >= timeLimit }

    public func remainingSeconds(now: Date = Date()) -> TimeInterval { max(0, timeLimit - workedSeconds(now: now)) }

    /// Time spent waiting for the owner (a confirm card) doesn't count against the time budget.
    public mutating func addPausedSeconds(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        pausedSeconds += seconds
    }

    /// "5 minutes" / "90 seconds", for lines said and sent to the model.
    public var timeLimitWords: String {
        let minutes = Int((timeLimit / 60).rounded())
        if timeLimit >= 60, Double(minutes) * 60 == timeLimit.rounded() { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        return "\(Int(timeLimit.rounded())) seconds"
    }

    // MARK: Repeats

    /// What makes two steps "the same action": the same keys, the same page or search, the same app or window, the
    /// same button (by its words, since ids are new on every screen), the same text into the same field, the same scroll.
    /// Nil for steps that may repeat freely (waits, reading, marks). `targetLabel`: the words of what the step acts on.
    public static func repeatKey(for step: ActionStep, targetLabel: String? = nil) -> String? {
        let label = targetLabel.map { ActionWordMatch.normalized($0).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        switch step {
        case .key(let combo): return "key:" + combo.displayText
        case .openURL(let url): return "page:" + pageKey(url)
        case .search(let query, let engine): return "page:" + (engine.resultsURL(for: query).map(pageKey) ?? "search:\(query.lowercased())")
        case .openApp(let name, let bundleIdentifier): return "app:" + (bundleIdentifier ?? name ?? "").lowercased()
        case .switchWindow(let app, let title): return "window:" + (app ?? "").lowercased() + "|" + (title ?? "").lowercased()
        case .click(let elementID): return label.map { "click:" + $0 } ?? "click:#\(elementID)"
        case .clickText(let text): return "click:" + (label ?? ActionWordMatch.normalized(text))
        case .clickAt(let screen, let x, let y):
            // The same spot (within ~10 px) on the same screen, unless we know the button's words.
            return label.map { "click:" + $0 } ?? "clickat:\(screen):\(Int((x / 10).rounded())):\(Int((y / 10).rounded()))"
        case .type(let elementID, let text, let pressesReturn):
            return "type:" + (label ?? elementID.map { "#\($0)" } ?? "focused") + "|" + text + (pressesReturn ? "|return" : "")
        case .scroll(_, let direction, _): return "scroll:" + direction.rawValue + (label.map { "|" + $0 } ?? "")
        case .wait, .highlight, .summarize, .readArticle, .notes, .point, .outline, .selectCopy, .codeTask: return nil
        }
    }

    /// How many times this very action already ran (done or failed) in this task. A scroll counts only the scrolls in a
    /// row just before it (anything else in between, waits aside, starts the count again), since reading down a long page
    /// is real progress; every other action counts across the whole task.
    public func timesAlreadyRun(_ step: ActionStep, targetLabel: String? = nil) -> Int {
        guard let key = Self.repeatKey(for: step, targetLabel: targetLabel) else { return 0 }
        let ran = records.filter { record in
            switch record.outcome {
            case .done, .failed: return true
            default: return false
            }
        }
        if case .scroll = step {
            var count = 0
            for record in ran.reversed() {
                if case .wait = record.step { continue }
                guard Self.repeatKey(for: record.step, targetLabel: repeatLabels[record.number]) == key else { break }
                count += 1
            }
            return count
        }
        return ran.filter { Self.repeatKey(for: $0.step, targetLabel: repeatLabels[$0.number]) == key }.count
    }

    /// The words of what each step acted on, by step number (for `timesAlreadyRun`).
    public private(set) var repeatLabels: [Int: String] = [:]

    /// Gate for a step once its target is known: skipped when it already ran twice.
    public func repeatGate(_ step: ActionStep, targetLabel: String?) -> ActionBatchGate {
        let times = timesAlreadyRun(step, targetLabel: targetLabel)
        return times >= Self.maximumRepeatsOfOneAction ? .skipRepeat(times: times) : .run
    }

    /// The loop for a job Vello (or another bot) handed Pointer Assistant: more steps, and a check before "done".
    public static func forOrderedTask(goal: String, ownerTranscript: String) -> ActionTaskLoop {
        ActionTaskLoop(goal: goal, ownerTranscript: ownerTranscript, stepLimit: maximumStepsForOrderedTask,
                       observeTurnLimit: maximumObserveTurnsForOrderedTask, looksAgainAfterDone: true)
    }

    public var remainingStepBudget: Int { max(0, stepLimit - executedStepCount) }
    public var isStepBudgetExhausted: Bool { remainingStepBudget == 0 }
    public var nextStepNumber: Int { records.count + 1 }

    /// Whether the step at this point of a batch runs. `screenChangedEarlierInBatch`
    /// is true once a screen-changing step of this same block ran.
    /// `previousStepInBatch`: the step just before it in the same block. Typing into the field the step before clicked
    /// still runs: the click only put the caret there (a field known only from the screenshot can't be told apart from a
    /// button, and "click #65, type into #65" lost its typing as stale).
    public func gate(_ step: ActionStep, screenChangedEarlierInBatch: Bool, previousStepInBatch: ActionStep? = nil, now: Date = Date()) -> ActionBatchGate {
        if isStepBudgetExhausted { return .skipStepLimit }
        if case .wait = step {} else if isOverTime(now: now) { return .skipTimeLimit }
        if let earlierStepNumber = reopenedStepNumber(for: step) { return .skipReopen(stepNumber: earlierStepNumber) }
        if screenChangedEarlierInBatch && !step.referencedElementIDs.isEmpty {
            if case .type(let typedID?, _, _) = step, case .click(let clickedID)? = previousStepInBatch, typedID == clickedID { return .run }
            return .skipStaleIDs
        }
        return .run
    }

    public static func skipReason(for gate: ActionBatchGate, stepLimit: Int = maximumStepsPerTask, timeLimitWords: String = "5 minutes") -> String {
        switch gate {
        case .run: return ""
        case .skipStaleIDs: return "the screen changed earlier in this batch; use the fresh ids"
        case .skipStepLimit: return "the \(stepLimit)-step limit for one task was reached"
        case .skipTimeLimit: return "the task has used its \(timeLimitWords)"
        case .skipRepeat(let times):
            return "this exact action already ran \(times == 2 ? "twice" : "\(times) times") and didn't get there, so it wasn't run again. do something different: click the button you can see by its number, its words ({\"do\":\"click\",\"text\":\"…\"}) or its position ({\"do\":\"click\",\"x\":…,\"y\":…}) instead of keys, reloads or scrolling"
        case .skipReopen(let stepNumber):
            return "it's already open from step \(stepNumber) and nothing was clicked or typed since, so it would only reload. carry on from the fresh screen; if the page is still loading, send {\"do\":\"wait\",\"seconds\":3}"
        }
    }

    /// The step opens the page (or runs the search) an earlier step already opened, and nothing since then moved away
    /// from it: the number of that earlier step. Pointer Assistant reloaded swiggy.com three times in a row while the
    /// page was still loading, and spent a quarter of its steps on it.
    public func reopenedStepNumber(for step: ActionStep) -> Int? {
        let pageKey: String
        switch step {
        case .openURL(let url): pageKey = Self.pageKey(url)
        case .search(let query, let engine): pageKey = engine.resultsURL(for: query).map(Self.pageKey) ?? "search:\(query.lowercased())"
        default: return nil
        }
        for record in records.reversed() {
            guard case .done = record.outcome else { continue }
            switch record.step {
            case .openURL(let earlierURL):
                return Self.pageKey(earlierURL) == pageKey ? record.number : nil
            case .search(let earlierQuery, let earlierEngine):
                let earlierKey = earlierEngine.resultsURL(for: earlierQuery).map(Self.pageKey) ?? "search:\(earlierQuery.lowercased())"
                return earlierKey == pageKey ? record.number : nil
            case .wait, .scroll, .highlight, .summarize, .readArticle, .notes, .point, .selectCopy:
                // These leave the page where it is.
                continue
            default:
                // A click, typing, a key, another app or window: the page may have moved on, so opening it again is real.
                return nil
            }
        }
        return nil
    }

    /// A page by its host (without www.), path and query, so "https://www.swiggy.com/" and "swiggy.com" are one page.
    static func pageKey(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        let query = url.query.map { "?" + $0 } ?? ""
        return host.isEmpty ? url.absoluteString.lowercased() : host + path + query
    }

    public mutating func record(_ step: ActionStep, tier: ActionTier?, tierReason: String?, outcome: ActionStepOutcome, targetLabel: String? = nil) {
        if let targetLabel, !targetLabel.isEmpty { repeatLabels[nextStepNumber] = targetLabel }
        records.append(ActionStepRecord(number: nextStepNumber, step: step, tier: tier, tierReason: tierReason, outcome: outcome))
        // A wait doesn't use the budget: it acts on nothing, and the Swiggy order of 4 Dec spent 5 of its 12 steps
        // waiting for pages to load. (The look-again limit still ends a task that only waits.)
        if case .wait = step { return }
        switch outcome {
        case .done, .failed: executedStepCount += 1
        default: break
        }
    }

    /// Records the parser's rejections (they count as "not run").
    public mutating func recordRejections(_ rejections: [ActionStepRejection]) {
        lastBlockHadUnreadableSteps = !rejections.isEmpty
        for rejection in rejections {
            records.append(ActionStepRecord(number: nextStepNumber, step: .wait(seconds: 0), tier: nil, tierReason: nil,
                                            outcome: .skipped(reason: "step \(rejection.position) (\(rejection.verb ?? "?")) couldn't be read: \(rejection.reason)")))
        }
    }

    /// After a batch: is there another observe turn?
    public func needsObserveTurn(planWasDone: Bool, wasCancelled: Bool, now: Date = Date()) -> Bool {
        if wasCancelled { return false }
        if observeTurnCount >= observeTurnLimit { return false }
        if isOverTime(now: now) { return false }
        // A summarize step read the page: Claude still has to write the summary.
        if (pendingPageText != nil || pendingArticleText != nil) && !isStepBudgetExhausted { return true }
        if planWasDone {
            if looksAgainAfterDone && !isStepBudgetExhausted { return true }
            return lastBlockHadUnreadableSteps && unreadableStepRetries < Self.maximumUnreadableStepRetries && !isStepBudgetExhausted
        }
        return !isStepBudgetExhausted
    }

    public mutating func beginObserveTurn() {
        observeTurnCount += 1
        if lastBlockHadUnreadableSteps { unreadableStepRetries += 1 }
    }

    /// The follow-up user text for the observe turn (the new screen follows it).
    public func continuationMessage(newRecordsFrom firstNewRecordIndex: Int = 0, now: Date = Date()) -> String {
        var lines: [String] = []
        lines.append("ACTION TASK IN PROGRESS — continue it.")
        lines.append("goal: \(goal.isEmpty ? ownerTranscript : goal)")
        lines.append("steps used: \(executedStepCount) of \(stepLimit) (\(remainingStepBudget) left), about \(Int((remainingSeconds(now: now) / 60).rounded(.down))) min \(Int(remainingSeconds(now: now).truncatingRemainder(dividingBy: 60))) s left")
        lines.append("results so far:")
        if records.isEmpty { lines.append("(none)") }
        lines += records.map(\.resultLine)
        if let pendingPageText {
            lines.append("")
            lines.append("PAGE TEXT (read from the front window, for your summary):")
            lines.append(pendingPageText)
            lines.append("END PAGE TEXT")
            lines.append("now reply with {\"do\":\"summarize\",\"text\":\"- point one\\n- point two …\"} (short bullet points) and \"done\":true, and say one short line.")
        }
        if let pendingArticleText {
            lines.append("")
            lines.append("ARTICLE (read from the front browser window):")
            lines.append(pendingArticleText)
            lines.append("END ARTICLE")
            lines.append(Self.articleFollowUpInstruction)
        }
        lines.append("")
        if records.contains(where: { if case .refused = $0.outcome { return true } else { return false } }) {
            lines.append("clicky already told the user out loud why a step was refused; don't repeat that at length.")
        }
        if lastBatchSaidDone {
            lines.append("you said those were the last steps. check the fresh screen really shows the goal reached (for shopping or food: the item is in the cart). if it does, say so in one short line with no actions block. if it doesn't, carry on with the next steps.")
        }
        if lastBlockHadUnreadableSteps {
            lines.append("some steps couldn't be read and didn't run (see above). use the element's number from the fresh list; text you can see on screen is listed with a number too. the task isn't done until those steps ran.")
        }
        if records.contains(where: { if case .skipped(let reason) = $0.outcome { return reason.contains("already ran") } else { return false } }) {
            lines.append("a step was skipped because it repeated an action that already ran twice. don't send it again; pick a different way (a visible button by its number, words or position).")
        }
        lines.append("to press something you can see, click it (by its number, {\"do\":\"click\",\"text\":\"its words\"} or {\"do\":\"click\",\"x\":…,\"y\":…,\"screen\":1} in the screenshot's pixels); don't reach it with tab, arrow keys or opt+tab.")
        lines.append("the screen lists and screenshots below are fresh: the element ids are new. reply with the next <actions> block, or, when the goal is reached, say so in one short line with no actions block. don't repeat steps that are done, and don't retry refused ones.")
        return lines.joined(separator: "\n")
    }

    /// What the model does with the article it just read.
    public static let articleFollowUpInstruction = "now reply with ONE <actions> block with \"done\":true: a highlight step whose targets are the 7 to 8 most important sentences (5 to 6 only for a short page) copied WORD FOR WORD from the article above (whole sentences, exactly as written, no paraphrase), then a notes step {\"do\":\"notes\",\"title\":\"…\",\"summary\":\"one or two sentences\",\"items\":[{\"note\":\"at most 15 words\",\"quote\":\"the same sentence, verbatim\"}]} with one item per highlighted sentence in the same order; for a plain summary request use summarize instead. say the summary as your one spoken line."

    /// The final spoken line when the loop stops on its own.
    public var limitReachedLine: String {
        "i've used all \(stepLimit) steps for this task, so i'm stopping here."
    }

    /// The final spoken line when the time budget runs out.
    public var timeLimitReachedLine: String {
        "i've worked on this for \(timeLimitWords), so i'm stopping here."
    }

    /// The task ended because the steps ran out, not because the goal was reached.
    public var endedOnStepLimit: Bool { isStepBudgetExhausted }
}

/// The owner's answer to a confirm-tier step ("should i press send?").
public enum ActionConfirmReply: Equatable, Sendable {
    case yes
    case no
    case notAReply

    static let fillerWords: Set<String> = ["clicky", "vello", "pointer", "assistant", "hey", "please", "ok", "okay", "um", "uh", "so", "well", "just"]
    static let yesPhrases: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "confirm", "confirmed", "do it", "go ahead", "go for it", "send it", "press it", "click it", "yes do it",
        "yes please", "yes send it", "yes go ahead", "yes confirm", "approved", "approve", "affirmative", "correct", "thats right", "yes thats right",
        "submit it", "post it", "delete it", "buy it", "ok do it", "okay do it", "yes press it",
        // Hindi / Hinglish
        "haan", "ha", "haa", "han", "haan ji", "haanji", "ha ji", "ji", "ji haan", "theek hai", "thik hai", "kar do", "kardo", "haan kar do",
        "haan karo", "karo", "bilkul", "haan bhai", "chalo"
    ]
    static let noPhrases: Set<String> = [
        "no", "nope", "nah", "cancel", "cancel it", "stop", "dont", "do not", "never mind", "nevermind", "abort", "no thanks", "no dont",
        "dont do it", "dont send it", "no stop", "wait no", "hold on", "dont press it", "skip it", "skip",
        "nahi", "nahin", "na", "mat karo", "mat", "ruko", "rehne do", "nahi karo"
    ]

    public static func parse(_ transcript: String) -> ActionConfirmReply {
        let words = normalizedWords(transcript)
        guard !words.isEmpty, words.count <= 6 else { return .notAReply }
        let joined = words.joined(separator: " ")
        if noPhrases.contains(joined) { return .no }
        if yesPhrases.contains(joined) { return .yes }
        let withoutFiller = words.filter { !fillerWords.contains($0) }.joined(separator: " ")
        if withoutFiller.isEmpty { return words.contains("ok") || words.contains("okay") ? .yes : .notAReply }
        if noPhrases.contains(withoutFiller) { return .no }
        if yesPhrases.contains(withoutFiller) { return .yes }
        return .notAReply
    }

    /// A yes passed on by someone else, in a longer sentence ("Yes, Addy confirmed. Click #88 to open Displays."):
    /// the first clause decides when it is a yes. A no still has to be the whole reply, since "No, open Safari
    /// instead" is a new request rather than only a no.
    public static func parseRelayed(_ text: String) -> ActionConfirmReply {
        let wholeReply = parse(text)
        if wholeReply != .notAReply { return wholeReply }
        let firstClause = text.components(separatedBy: CharacterSet(charactersIn: ",.!;:\u{2014}-")).first ?? ""
        return parse(firstClause) == .yes ? .yes : .notAReply
    }

    static func normalizedWords(_ transcript: String) -> [String] {
        ActionWordMatch.normalized(transcript)
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
    }
}

/// "stop" / "cancel" said while a task runs (local, never sent to Claude).
public enum ActionStopCommand {
    static let phrases: Set<String> = [
        "stop", "stop it", "stop that", "stop stop", "cancel", "cancel that", "cancel it", "abort", "halt", "stop clicky", "clicky stop", "stop vello", "vello stop",
        "wait stop", "stop now", "never mind", "nevermind", "stop doing that", "cancel the task", "stop the task", "enough"
    ]

    public static func isStop(_ transcript: String) -> Bool {
        let words = ActionConfirmReply.normalizedWords(transcript)
        guard !words.isEmpty, words.count <= 5 else { return false }
        if phrases.contains(words.joined(separator: " ")) { return true }
        let withoutFiller = words.filter { !ActionConfirmReply.fillerWords.contains($0) }.joined(separator: " ")
        return phrases.contains(withoutFiller)
    }
}

/// A real click on the confirm card: untagged, and not in its first 0.5 s on screen.
public enum ActionConfirmClickGate {
    public static let minimumSecondsVisible: TimeInterval = 0.5

    public static func accepts(eventSourceUserData: Int64, secondsSinceShown: TimeInterval) -> Bool {
        !SyntheticEventTag.isTagged(userData: eventSourceUserData) && secondsSinceShown >= minimumSecondsVisible
    }
}
