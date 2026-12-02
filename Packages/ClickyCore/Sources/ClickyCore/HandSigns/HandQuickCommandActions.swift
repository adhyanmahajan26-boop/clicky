//
//  HandQuickCommandActions.swift
//  ClickyCore
//
//  What a quick command (HandQuickCommands.swift) does in the moment, and how its action waits on Vello's safety
//  tiers (ActionTierClassifier). Pure, so every rule is tested:
//
//  - `HandQuickCommandActions.effect`: the command in context (a question waiting, signed words on the line, a
//    hands-free session on) becomes one effect: thumb up is "yes" when Vello asks, else "send the line".
//  - `HandQuickCommandActions.tierStep`: the effect as the `ActionStep` the tiers judge. Click is a click on whatever
//    is under the pointer, close is ⌘W, undo ⌘Z, back ⌘[, switch app a window switch, scroll a scroll. Vello's own
//    things (its chat, the signed line, listening, stop) touch no other app and have no step.
//  - `HandQuickTierGate`: the tier's decision becomes run now (free), a countdown that any other gesture, a stop or a
//    pointer move cancels (countdown), a wait for a thumb up (confirm), or a refusal said on the panel (refused). A
//    gesture never skips a tier: a confirm still needs its yes, given as its own held gesture after the question.
//

import Foundation

/// What's going on when a command fires.
public struct HandQuickCommandSituation: Equatable, Sendable {
    public var mode: HandSignMode
    /// A step is waiting for a yes or no: Vello's hands (a confirm card) or a quick command of its own.
    public var questionIsWaiting: Bool
    /// Sign to text has words on the line, not yet sent.
    public var signedLineHasWords: Bool
    public var handsFreeSessionIsOn: Bool
    /// Vello is speaking, thinking or doing steps: something a stop would stop.
    public var velloIsBusy: Bool

    public init(mode: HandSignMode, questionIsWaiting: Bool = false, signedLineHasWords: Bool = false, handsFreeSessionIsOn: Bool = false,
                velloIsBusy: Bool = false) {
        self.mode = mode
        self.questionIsWaiting = questionIsWaiting
        self.signedLineHasWords = signedLineHasWords
        self.handsFreeSessionIsOn = handsFreeSessionIsOn
        self.velloIsBusy = velloIsBusy
    }

    /// A held fist is common in signing (it is several finger-spelled letters), and fired stop 0.13 times a minute while
    /// other people signed (0.23 while finger-spelling). So it counts as stop only while there is something to stop:
    /// Vello speaking, thinking or doing steps, or a question waiting. Otherwise it is just part of the signing.
    public var hasSomethingToStop: Bool { velloIsBusy || questionIsWaiting }
}

public enum HandQuickCommandEffect: Equatable, Sendable {
    /// One click, or a double click, where the pointer is.
    case click(count: Int)
    case scroll(ActionScrollDirection)
    /// The app used before the one in front.
    case switchToPreviousApp
    /// Keys to the app in front: back ⌘[, close ⌘W, undo ⌘Z.
    case pressKeys(ActionKeyCombo)
    /// Vello's chat comes forward with its box ready, to type or sign a message to Vello.
    case openTypingToVello
    case answerQuestion(yes: Bool)
    case sendSignedLine
    case undoLastSignedWord
    case stopEverything
    case startListening
    case endListening

    /// What the panel says when it's done (or starts).
    public var panelLine: String {
        switch self {
        case .click(let count): return count == 2 ? "Double click" : "Click"
        case .scroll(let direction): return direction == .up ? "Scrolling up" : "Scrolling down"
        case .switchToPreviousApp: return "Switching app"
        case .pressKeys(let combo): return HandQuickCommandActions.plainName(of: combo)
        case .openTypingToVello: return "Vello's chat is open. Sign or type your message."
        case .answerQuestion(let yes): return yes ? "Yes" : "No"
        case .sendSignedLine: return "Sending your signed words"
        case .undoLastSignedWord: return "Took back the last word"
        case .stopEverything: return "Stopped."
        case .startListening: return "Listening. Talk to me."
        case .endListening: return "Done. Stopped listening."
        }
    }
}

public enum HandQuickCommandActions {
    public static let backKeys = ActionKeyCombo.parse("cmd+[")!
    public static let closeKeys = ActionKeyCombo.parse("cmd+w")!
    public static let undoKeys = ActionKeyCombo.parse("cmd+z")!

    public static func plainName(of combo: ActionKeyCombo) -> String {
        switch combo {
        case backKeys: return "Back"
        case closeKeys: return "Close window"
        case undoKeys: return "Undo"
        default: return combo.displayText
        }
    }

    /// False when the gesture means nothing now and is left to the signing (only stop, with nothing to stop).
    public static func isLive(_ command: HandQuickCommand, in situation: HandQuickCommandSituation) -> Bool {
        command != .stop || situation.hasSomethingToStop
    }

    public static func effect(for command: HandQuickCommand, in situation: HandQuickCommandSituation) -> HandQuickCommandEffect {
        switch command {
        case .click: return .click(count: 1)
        case .doubleClick: return .click(count: 2)
        case .typeToVello: return .openTypingToVello
        case .scrollUp: return .scroll(.up)
        case .scrollDown: return .scroll(.down)
        case .switchApp: return .switchToPreviousApp
        case .back: return .pressKeys(backKeys)
        case .close: return .pressKeys(closeKeys)
        case .noOrUndo:
            if situation.questionIsWaiting { return .answerQuestion(yes: false) }
            if situation.mode == .signs && situation.signedLineHasWords { return .undoLastSignedWord }
            return .pressKeys(undoKeys)
        case .yesOrSend:
            if situation.questionIsWaiting { return .answerQuestion(yes: true) }
            return .sendSignedLine
        case .stop: return .stopEverything
        case .listenOrDone: return situation.handsFreeSessionIsOn ? .endListening : .startListening
        }
    }

    /// The step Vello's tiers judge for this effect; nil for Vello's own things, which touch no other app.
    public static func tierStep(for effect: HandQuickCommandEffect) -> ActionStep? {
        switch effect {
        // The element under the pointer is the target: the app reads its facts (role, label, app) for the tiers.
        case .click: return .click(elementID: 0)
        case .scroll(let direction): return .scroll(elementID: nil, direction: direction, amount: 1)
        case .switchToPreviousApp: return .switchWindow(app: nil, title: nil)
        case .pressKeys(let combo): return .key(combo)
        case .openTypingToVello, .answerQuestion, .sendSignedLine, .undoLastSignedWord, .stopEverything, .startListening, .endListening:
            return nil
        }
    }
}

// MARK: - Waiting on a tier

/// A quick command's step held by its tier: a countdown, or a question waiting for a thumb up.
public struct HandQuickPendingStep: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case countdown
        case waitingForYes
    }

    public var command: HandQuickCommand
    public var effect: HandQuickCommandEffect
    public var kind: Kind
    public var startedAt: Double
    /// The countdown's end, or how long the yes is waited for.
    public var endsAt: Double
    /// The tier's reason ("a button", "“Delete” deletes"), for the panel.
    public var reason: String

    public init(command: HandQuickCommand, effect: HandQuickCommandEffect, kind: Kind, startedAt: Double, endsAt: Double, reason: String) {
        self.command = command
        self.effect = effect
        self.kind = kind
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.reason = reason
    }

    public func secondsLeft(at time: Double) -> Double { max(0, endsAt - time) }

    /// The panel's line while it waits.
    public func waitingLine(at time: Double) -> String {
        let action = effect.panelLine
        switch kind {
        case .countdown:
            return "\(action) in \(String(format: "%.1f", secondsLeft(at: time))) s. Fist, another gesture or moving the pointer cancels."
        case .waitingForYes:
            return "\(action)? \(reason). Thumb up for yes, thumb down or fist for no."
        }
    }
}

public enum HandQuickTierGate {
    /// How long a confirm waits for its thumb up.
    public static let yesWindowSeconds = 20.0

    public enum Plan: Equatable, Sendable {
        case runNow
        case wait(HandQuickPendingStep)
        case refuse(line: String)
    }

    /// What to do with a command's step, given its tier. `countdownSeconds` is Vello's own (ClickySettings).
    public static func plan(command: HandQuickCommand, effect: HandQuickCommandEffect, decision: ActionTierDecision?, at time: Double,
                            countdownSeconds: Double) -> Plan {
        guard let decision else { return .runNow }
        switch decision.tier {
        case .free:
            return .runNow
        case .countdown:
            return .wait(HandQuickPendingStep(command: command, effect: effect, kind: .countdown, startedAt: time,
                                              endsAt: time + max(0, countdownSeconds), reason: decision.reason))
        case .confirm:
            return .wait(HandQuickPendingStep(command: command, effect: effect, kind: .waitingForYes, startedAt: time,
                                              endsAt: time + yesWindowSeconds, reason: decision.reason))
        case .refused:
            let action = effect.panelLine
            return .refuse(line: "\(action): not done, \(decision.reason).")
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Still waiting.
        case waiting
        /// Go ahead with the step now.
        case run
        case cancelled(line: String)
    }

    /// Time passing: a countdown runs at its end; a question unanswered in its window is dropped.
    public static func tick(_ pending: HandQuickPendingStep, at time: Double) -> Outcome {
        guard time >= pending.endsAt else { return .waiting }
        switch pending.kind {
        case .countdown: return .run
        case .waitingForYes: return .cancelled(line: "No answer, so I didn't \(pending.effect.panelLine.lowercased()).")
        }
    }

    /// Another command fired while one waits. A countdown is cancelled by anything (like any key during Vello's own
    /// countdown); a question takes yes (thumb up) or no (thumb down, fist), and anything else cancels it too.
    public static func answer(_ pending: HandQuickPendingStep, with command: HandQuickCommand) -> Outcome {
        switch pending.kind {
        case .countdown:
            return .cancelled(line: "Cancelled: \(pending.effect.panelLine.lowercased()).")
        case .waitingForYes:
            if command == .yesOrSend { return .run }
            return .cancelled(line: "No: didn't \(pending.effect.panelLine.lowercased()).")
        }
    }
}
