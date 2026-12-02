//
//  HandQuickCommands.swift
//  ClickyCore
//
//  Quick commands: a dozen easy one-hand gestures for the things that are hard to sign (click, scroll, back, undo,
//  yes, stop …), for someone who signs and wants to drive the Mac and talk to Vello without voice or keyboard. They
//  work beside Sign to text and in Hand shortcuts.
//
//  Rule based (no model): each frame's hand becomes a shape (`HandQuickShapeReader`: which fingers are out and which
//  way the hand, thumb or index points), and a gesture is a shape held STILL for a moment, or a "squeeze" (an open
//  hand held still, then closed to a fist where it is). Signing moves; a hand held still in one shape for a second,
//  with no second hand in the picture, is rare while signing (measured on PopSign, INCLUDE, FSboard and the stranger
//  sets with `quick-command-eval`; the numbers are in docs/SIGN-LANGUAGE.md, "Hand quick commands").
//
//  Pure: joints come in as numbers, so every rule is tested on made-up hands. The app's side (what each command does,
//  through Vello's hands and their safety tiers) is leanring-buddy/HandSigns/HandQuickCommandRunner.swift.
//

import Foundation

// MARK: - Shapes

/// One frame's hand, read for quick commands. Directions are the signer's own (the camera picture is not mirrored, so
/// the signer's left is the picture's right).
public enum HandQuickShape: String, CaseIterable, Codable, Sendable {
    /// Four fingers out, pointing up (thumb out or in).
    case openHandUp
    /// Four fingers out, pointing down.
    case openHandDown
    /// Four fingers out, pointing to either side.
    case openHandSideways
    /// Four fingers folded, thumb in.
    case fist
    /// Four fingers folded, thumb out: pointing up, down, to the signer's left or right.
    case thumbUp
    case thumbDown
    case thumbToYourLeft
    case thumbToYourRight
    /// Only the index out (thumb in): pointing up, down, to the signer's left or right.
    case indexUp
    case indexDown
    case indexToYourLeft
    case indexToYourRight
    /// The fixed shapes of `HandSign` that need finer finger control, offered as spares.
    case peace
    case loveYou
    case callMe
    case okay
}

/// Reads a `HandQuickShape` from the joints, with `HandSignClassifier`'s finger reading.
public enum HandQuickShapeReader {
    /// A hand, thumb or index counts as pointing up or down when it's within this angle of straight up or down,
    /// and sideways within this angle of flat. In between (a diagonal) is no shape, so up and sideways never blur.
    public static let pointingConeDegrees = 40.0

    /// The palm's direction (wrist to the middle finger's knuckle), the thumb's (its middle joint to its tip) and the
    /// index's (knuckle to tip), as unit vectors, y up.
    public enum Direction: Equatable, Sendable {
        case up, down, toYourLeft, toYourRight
    }

    public static func direction(from start: HandPoint, to end: HandPoint) -> Direction? {
        let deltaX = end.x - start.x
        let deltaY = end.y - start.y
        let length = (deltaX * deltaX + deltaY * deltaY).squareRoot()
        guard length > 0.000_1 else { return nil }
        let cone = cos(pointingConeDegrees * .pi / 180)
        if deltaY / length >= cone { return .up }
        if deltaY / length <= -cone { return .down }
        // The picture isn't mirrored: the signer's left is toward the picture's right (x growing).
        if deltaX / length >= cone { return .toYourLeft }
        if deltaX / length <= -cone { return .toYourRight }
        return nil
    }

    public static func read(_ pose: HandPose) -> HandQuickShape? {
        guard let reading = HandSignClassifier.read(pose) else { return nil }
        return shape(for: reading, pose: pose)
    }

    public static func shape(for reading: HandSignClassifier.Reading, pose: HandPose) -> HandQuickShape? {
        let fourFingers = [reading.index, reading.middle, reading.ring, reading.little]
        let fourExtended = fourFingers.allSatisfy { $0 == .extended }
        let fourCurled = fourFingers.allSatisfy { $0 == .curled }

        if reading.thumbAndIndexTipsTouch, reading.middle == .extended, reading.ring == .extended, reading.little == .extended { return .okay }
        if fourExtended {
            guard let wrist = pose[.wrist], let middleKnuckle = pose[.middleMCP] else { return nil }
            switch direction(from: wrist, to: middleKnuckle) {
            case .up?: return .openHandUp
            case .down?: return .openHandDown
            case .toYourLeft?, .toYourRight?: return .openHandSideways
            case nil: return nil
            }
        }
        if fourCurled {
            guard reading.thumbIsOut else { return .fist }
            guard let thumbTip = pose[.thumbTip], let thumbFrom = pose[.thumbMP] ?? pose[.thumbCMC] else { return nil }
            switch direction(from: thumbFrom, to: thumbTip) {
            case .up?: return .thumbUp
            case .down?: return .thumbDown
            case .toYourLeft?: return .thumbToYourLeft
            case .toYourRight?: return .thumbToYourRight
            case nil: return nil
            }
        }
        if reading.index == .extended, reading.middle == .curled, reading.ring == .curled, reading.little == .curled {
            // An index with the thumb out is "L" (a common letter), not a point.
            guard !reading.thumbIsOut else { return nil }
            guard let indexKnuckle = pose[.indexMCP], let indexTip = pose[.indexTip] else { return nil }
            switch direction(from: indexKnuckle, to: indexTip) {
            case .up?: return .indexUp
            case .down?: return .indexDown
            case .toYourLeft?: return .indexToYourLeft
            case .toYourRight?: return .indexToYourRight
            case nil: return nil
            }
        }
        switch HandSignClassifier.sign(for: reading) {
        case .peace?: return .peace
        case .loveYou?: return .loveYou
        case .callMe?: return .callMe
        default: return nil
        }
    }
}

// MARK: - Gestures

/// What the person does for a command: a shape held still, or a squeeze (open hand held still, then closed to a fist).
public enum HandQuickGesture: String, CaseIterable, Codable, Sendable {
    case openHandUp
    case openHandDown
    case openHandSideways
    case fist
    case thumbUp
    case thumbDown
    case thumbToYourLeft
    case thumbToYourRight
    case indexUp
    case indexDown
    case indexToYourLeft
    case indexToYourRight
    case peace
    case loveYou
    case callMe
    case okay
    /// Open hand (fingers up) held still, then closed into a fist where it is, and the fist held a moment.
    case squeeze
    /// The same, twice quickly: open, fist, open, fist.
    case squeezeTwice

    /// The shape held, for the held gestures; nil for the squeezes.
    public var heldShape: HandQuickShape? {
        switch self {
        case .squeeze, .squeezeTwice: return nil
        default: return HandQuickShape(rawValue: rawValue)
        }
    }

    /// The plain words for it, on the cheat sheet and in Settings.
    public var plainWords: String {
        switch self {
        case .openHandUp: return "Open hand, fingers up, held still"
        case .openHandDown: return "Open hand, fingers pointing down, held still"
        case .openHandSideways: return "Flat hand on its side, fingers pointing sideways, held still"
        case .fist: return "Fist, held still"
        case .thumbUp: return "Thumb up, held still"
        case .thumbDown: return "Thumb down, held still"
        case .thumbToYourLeft: return "Fist with the thumb pointing to your left, held still"
        case .thumbToYourRight: return "Fist with the thumb pointing to your right, held still"
        case .indexUp: return "One finger pointing up, held"
        case .indexDown: return "One finger pointing down, held"
        case .indexToYourLeft: return "One finger pointing to your left, held still"
        case .indexToYourRight: return "One finger pointing to your right, held still"
        case .peace: return "Two fingers up (peace), held still"
        case .loveYou: return "Thumb, index and little finger out, held still"
        case .callMe: return "Thumb and little finger out, held still"
        case .okay: return "Thumb touching the index tip (OK), held still"
        case .squeeze: return "Open hand held still, then close it into a fist"
        case .squeezeTwice: return "Open hand held still, then fist, open, fist"
        }
    }

    /// A short name for the cheat sheet.
    public var shortName: String {
        switch self {
        case .openHandUp: return "Open hand"
        case .openHandDown: return "Hand pointing down"
        case .openHandSideways: return "Flat hand sideways"
        case .fist: return "Fist"
        case .thumbUp: return "Thumb up"
        case .thumbDown: return "Thumb down"
        case .thumbToYourLeft: return "Thumb to your left"
        case .thumbToYourRight: return "Thumb to your right"
        case .indexUp: return "Point up"
        case .indexDown: return "Point down"
        case .indexToYourLeft: return "Point to your left"
        case .indexToYourRight: return "Point to your right"
        case .peace: return "Two fingers"
        case .loveYou: return "I love you"
        case .callMe: return "Call me"
        case .okay: return "OK"
        case .squeeze: return "Squeeze"
        case .squeezeTwice: return "Squeeze twice"
        }
    }

    /// Easy with little finger control: whole-hand shapes and the thumb. The rest need one finger on its own.
    public var needsFineFingerControl: Bool {
        switch self {
        case .openHandUp, .openHandDown, .openHandSideways, .fist, .thumbUp, .thumbDown, .thumbToYourLeft, .thumbToYourRight, .squeeze, .squeezeTwice:
            return false
        case .indexUp, .indexDown, .indexToYourLeft, .indexToYourRight, .peace, .loveYou, .callMe, .okay:
            return true
        }
    }
}

// MARK: - Commands

/// How much a command can do, which sets how long its gesture is held (and how its action is gated in the app).
public enum HandQuickCommandWeight: String, Sendable {
    /// Moves around only (scroll, back, switch app, listen): the shortest hold.
    case light
    /// Acts on what's on screen (click, close, undo): a longer hold, and the action tiers.
    case acts
    /// Sends, or says yes to what's waiting: the longest hold.
    case sends
    /// Stops things. As long as acting: a fist is the commonest shape in finger-spelling, and a stop that fires by
    /// mistake cuts Vello off.
    case stops
}

public enum HandQuickCommand: String, CaseIterable, Codable, Sendable {
    case click
    case doubleClick
    case typeToVello
    case scrollUp
    case scrollDown
    case switchApp
    case back
    case close
    /// No to the question waiting (a step that wants a yes, or its countdown); otherwise undo.
    case noOrUndo
    /// Yes to the question waiting; otherwise send the signed line.
    case yesOrSend
    case stop
    /// Start talking to Vello (a hands-free session), or end it when one is on.
    case listenOrDone

    public var displayName: String {
        switch self {
        case .click: return "Click"
        case .doubleClick: return "Double click"
        case .typeToVello: return "Type to Vello"
        case .scrollUp: return "Scroll up"
        case .scrollDown: return "Scroll down"
        case .switchApp: return "Switch app"
        case .back: return "Back"
        case .close: return "Close"
        case .noOrUndo: return "No / undo"
        case .yesOrSend: return "Yes / send"
        case .stop: return "Stop"
        case .listenOrDone: return "Listen / done"
        }
    }

    /// One plain line on what it does.
    public var detail: String {
        switch self {
        case .click: return "Clicks where the pointer is."
        case .doubleClick: return "Double-clicks where the pointer is."
        case .typeToVello: return "Opens Vello's chat to type or sign a message to it."
        case .scrollUp: return "Scrolls up where the pointer is, again every moment you keep holding."
        case .scrollDown: return "Scrolls down where the pointer is, again every moment you keep holding."
        case .switchApp: return "Goes back to the app you used before this one."
        case .back: return "Goes back (⌘[), like a browser's back button."
        case .close: return "Closes the window in front (⌘W), after a short countdown."
        case .noOrUndo: return "No to what Vello is asking; otherwise takes back the last signed word, or undoes (⌘Z)."
        case .yesOrSend: return "Yes to what Vello is asking; otherwise sends the signed line."
        case .stop: return "Stops Vello talking or acting, like Esc."
        case .listenOrDone: return "Starts talking to Vello; again when you're done."
        }
    }

    public var weight: HandQuickCommandWeight {
        switch self {
        case .click, .doubleClick, .close, .noOrUndo: return .acts
        case .yesOrSend: return .sends
        case .stop: return .stops
        case .typeToVello, .scrollUp, .scrollDown, .switchApp, .back, .listenOrDone: return .light
        }
    }

    /// Scrolling keeps going while the gesture is held.
    public var repeatsWhileHeld: Bool { self == .scrollUp || self == .scrollDown }

    /// The gesture each command starts with. Whole-hand shapes and the thumb go to the commands used most; one finger
    /// pointing goes to scrolling (pointing which way to go). Chosen from the false-trigger numbers measured on signing
    /// (docs/SIGN-LANGUAGE.md).
    public var defaultGesture: HandQuickGesture {
        switch self {
        case .click: return .squeeze
        case .doubleClick: return .squeezeTwice
        case .typeToVello: return .indexToYourRight
        case .scrollUp: return .indexUp
        case .scrollDown: return .indexDown
        case .switchApp: return .thumbToYourRight
        case .back: return .thumbToYourLeft
        case .close: return .openHandDown
        case .noOrUndo: return .thumbDown
        case .yesOrSend: return .thumbUp
        case .stop: return .fist
        case .listenOrDone: return .openHandUp
        }
    }
}

// MARK: - Which gesture does what

/// The person's choices: which gesture each command uses, and which commands are off. Saved as JSON
/// `{"click": "squeeze", "close": "off"}`; a command that isn't in it keeps its default gesture.
public struct HandQuickCommandBook: Equatable, Sendable {
    /// The value saved for a command that's turned off.
    public static let offValue = "off"

    public private(set) var gestureByCommand: [HandQuickCommand: HandQuickGesture]

    /// Every command on, with its default gesture.
    public static let defaults = HandQuickCommandBook(
        gestureByCommand: Dictionary(uniqueKeysWithValues: HandQuickCommand.allCases.map { ($0, $0.defaultGesture) })
    )

    public init(gestureByCommand: [HandQuickCommand: HandQuickGesture]) {
        self.gestureByCommand = gestureByCommand
    }

    public func gesture(for command: HandQuickCommand) -> HandQuickGesture? { gestureByCommand[command] }

    public func isOn(_ command: HandQuickCommand) -> Bool { gestureByCommand[command] != nil }

    public func command(for gesture: HandQuickGesture) -> HandQuickCommand? {
        HandQuickCommand.allCases.first { gestureByCommand[$0] == gesture }
    }

    public var gesturesInUse: Set<HandQuickGesture> { Set(gestureByCommand.values) }

    /// Turns a command off.
    public mutating func turnOff(_ command: HandQuickCommand) { gestureByCommand[command] = nil }

    /// Gives `command` the gesture. A gesture is never shared: the command that had it swaps to `command`'s old
    /// gesture (or goes off when `command` had none).
    public mutating func setGesture(_ gesture: HandQuickGesture, for command: HandQuickCommand) {
        let previousGesture = gestureByCommand[command]
        if let commandThatHadIt = self.command(for: gesture), commandThatHadIt != command {
            gestureByCommand[commandThatHadIt] = previousGesture
        }
        gestureByCommand[command] = gesture
    }

    public static func decode(_ json: String?) -> HandQuickCommandBook {
        var book = defaults
        guard let data = json?.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return book }
        // Turned-off commands first, then the moved gestures, in a fixed order so the result never depends on the
        // dictionary's order.
        for command in HandQuickCommand.allCases where raw[command.rawValue] == offValue { book.turnOff(command) }
        for command in HandQuickCommand.allCases {
            guard let value = raw[command.rawValue], let gesture = HandQuickGesture(rawValue: value) else { continue }
            book.setGesture(gesture, for: command)
        }
        return book
    }

    /// Only what differs from the defaults is saved, so a later change of default still reaches the person.
    public func encode() -> String {
        var raw: [String: String] = [:]
        for command in HandQuickCommand.allCases {
            let gesture = gestureByCommand[command]
            if gesture == command.defaultGesture { continue }
            raw[command.rawValue] = gesture?.rawValue ?? Self.offValue
        }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }
}

// MARK: - Timing

/// Every number that decides when a gesture counts. Tuned with `quick-command-eval` on people signing normally.
public struct HandQuickCommandSettings: Equatable, Sendable {
    /// How long a shape is held still before its command fires, by the command's weight.
    public var lightHoldSeconds: Double
    public var actsHoldSeconds: Double
    public var sendsHoldSeconds: Double
    public var stopsHoldSeconds: Double
    /// While a shape is held, the hand may drift this far (in palm lengths, wrist to middle knuckle) from where the
    /// hold began; further and the hold starts over. Signing moves the hand; a held command doesn't.
    public var stillPalmLengths: Double
    /// Frames with no shape (Vision unsure for a moment) shorter than this don't break a hold.
    public var bridgedGapSeconds: Double
    /// Nothing fires for this long after a command fired.
    public var cooldownSeconds: Double
    /// Scrolling repeats this often while held, after the first.
    public var repeatSeconds: Double
    /// Commands only count with one hand in the picture: most two-handed signing then never comes close.
    public var needsOnlyOneHand: Bool
    /// Squeeze: the open hand is held still this long first (the "arming"), then closes within `squeezeCloseSeconds`
    /// to a fist held `squeezeFistSeconds` (click), or opens and closes again (double click), the hand staying within
    /// `squeezeStayPalmLengths` of where it was.
    public var squeezeOpenSeconds: Double
    public var squeezeCloseSeconds: Double
    public var squeezeFistSeconds: Double
    public var squeezeStayPalmLengths: Double

    public init(
        lightHoldSeconds: Double = 1.0,
        actsHoldSeconds: Double = 1.2,
        sendsHoldSeconds: Double = 1.5,
        stopsHoldSeconds: Double = 1.2,
        stillPalmLengths: Double = 0.35,
        bridgedGapSeconds: Double = 0.25,
        cooldownSeconds: Double = 1.0,
        repeatSeconds: Double = 0.6,
        needsOnlyOneHand: Bool = true,
        squeezeOpenSeconds: Double = 0.6,
        squeezeCloseSeconds: Double = 0.6,
        squeezeFistSeconds: Double = 0.7,
        squeezeStayPalmLengths: Double = 0.8
    ) {
        self.lightHoldSeconds = lightHoldSeconds
        self.actsHoldSeconds = actsHoldSeconds
        self.sendsHoldSeconds = sendsHoldSeconds
        self.stopsHoldSeconds = stopsHoldSeconds
        self.stillPalmLengths = stillPalmLengths
        self.bridgedGapSeconds = bridgedGapSeconds
        self.cooldownSeconds = cooldownSeconds
        self.repeatSeconds = repeatSeconds
        self.needsOnlyOneHand = needsOnlyOneHand
        self.squeezeOpenSeconds = squeezeOpenSeconds
        self.squeezeCloseSeconds = squeezeCloseSeconds
        self.squeezeFistSeconds = squeezeFistSeconds
        self.squeezeStayPalmLengths = squeezeStayPalmLengths
    }

    public func holdSeconds(for command: HandQuickCommand) -> Double {
        switch command.weight {
        case .light: return lightHoldSeconds
        case .acts: return actsHoldSeconds
        case .sends: return sendsHoldSeconds
        case .stops: return stopsHoldSeconds
        }
    }
}

// MARK: - Seeing a gesture

/// One command that fired.
public struct HandQuickCommandDetection: Equatable, Sendable {
    public var command: HandQuickCommand
    public var gesture: HandQuickGesture
    /// When the gesture began (the hold's start, or the squeeze's open hand), so whatever the sign reader made of
    /// those frames can be dropped.
    public var gestureStartTime: Double
    public var time: Double
    /// A scroll repeated while held: not the first of its hold.
    public var isRepeat: Bool

    /// The hand comes up into the gesture before its shape settles, and Sign to text's stretches start a few frames
    /// early (their lead-in): whatever the sign reader made from this long before the gesture on was the gesture too.
    public static let secondsBeforeTheGestureItsSignsStart = 1.0

    /// Sign to text drops the signs that started from here on (`SignLiveReader.dropSignsMade(since:)`).
    public var signsMadeFrom: Double { gestureStartTime - Self.secondsBeforeTheGestureItsSignsStart }

    public init(command: HandQuickCommand, gesture: HandQuickGesture, gestureStartTime: Double, time: Double, isRepeat: Bool = false) {
        self.command = command
        self.gesture = gesture
        self.gestureStartTime = gestureStartTime
        self.time = time
        self.isRepeat = isRepeat
    }
}

/// Watches the hands frame by frame and says when a quick command fires. One hand only (with `needsOnlyOneHand`),
/// held still; one fire per hold (scrolling repeats), then the hand must change shape; nothing within the cooldown.
public struct HandQuickCommandDetector: Sendable {
    public var settings: HandQuickCommandSettings
    public var book: HandQuickCommandBook

    /// A stretch of frames with one shape, the hand staying put.
    struct ShapeRun: Equatable, Sendable {
        var shape: HandQuickShape
        var startTime: Double
        var lastSeenTime: Double
        var anchor: HandPoint
        var palmLength: Double
        /// The latest hand centre seen in the run.
        var latestCentre: HandPoint
        /// Fired once already (or a repeat is due at `nextRepeatTime`).
        var hasFired = false
        var nextRepeatTime: Double?
    }

    private(set) var currentRun: ShapeRun?
    /// The runs before the current one, newest last, for the squeezes (a few seconds' worth).
    private(set) var earlierRuns: [ShapeRun] = []
    private var lastFireTime: Double?
    /// The squeeze that fired: its fist run's start, so the same fist can't fire again.
    private var lastSqueezeFistStart: Double?
    /// Set by `waitForRelease()`: the next shape seen counts as already used, so a hand still held from elsewhere must
    /// change shape (or go) before anything fires.
    private var nextRunIsAlreadyUsed = false

    static let earlierRunsKept = 8
    /// A run shorter than this is a hand passing between shapes, not a shape.
    static let shortestRealRunSeconds = 0.12

    public init(settings: HandQuickCommandSettings = HandQuickCommandSettings(), book: HandQuickCommandBook = .defaults) {
        self.settings = settings
        self.book = book
    }

    public mutating func reset() {
        currentRun = nil
        earlierRuns = []
        lastFireTime = nil
        lastSqueezeFistStart = nil
        nextRunIsAlreadyUsed = false
    }

    /// The frames went elsewhere for a while (Sign to text's yes / no question took a thumb): forget the holds, and
    /// treat the shape the hand comes back with as used, so a thumb held to answer can't then also send.
    public mutating func waitForRelease() {
        reset()
        nextRunIsAlreadyUsed = true
    }

    /// The shape being held right now, if any.
    public var heldShape: HandQuickShape? { currentRun?.shape }

    /// The command being held toward and how far, 0 to 1, for the panel's ring. Nil when nothing is on its way.
    public func progress(at time: Double) -> (command: HandQuickCommand, fraction: Double)? {
        guard let run = currentRun, !run.hasFired else { return nil }
        if let gesture = HandQuickGesture(rawValue: run.shape.rawValue), let command = book.command(for: gesture) {
            let fraction = min(1, max(0, (time - run.startTime) / holdSeconds(for: command, gesture: gesture)))
            return (command, fraction)
        }
        return nil
    }

    /// One frame: the hands seen (any number, y up, any units as long as x and y match). Returns a command when this
    /// frame completes its gesture.
    public mutating func observe(hands: [HandPose], at time: Double) -> HandQuickCommandDetection? {
        // Frames that stopped coming for longer than a blink (the camera paused, frames taken elsewhere) end a hold.
        if let run = currentRun, time - run.lastSeenTime > settings.bridgedGapSeconds { endCurrentRun() }
        let handsWithAPalm = hands.filter { $0[.wrist] != nil && $0[.middleMCP] != nil }
        let shapeAndHand: (HandQuickShape, HandPose)?
        if settings.needsOnlyOneHand && handsWithAPalm.count > 1 {
            // Two hands up is signing: whatever was held is over.
            endCurrentRun()
            return nil
        } else if let hand = handsWithAPalm.first, let shape = HandQuickShapeReader.read(hand) {
            shapeAndHand = (shape, hand)
        } else {
            shapeAndHand = nil
        }

        guard let (shape, hand) = shapeAndHand else {
            // No shape: a short gap keeps the run (Vision unsure for a frame); a longer one ended it above, on its
            // next frame. A hand gone or unread lets go of a shape held from elsewhere.
            if currentRun == nil { nextRunIsAlreadyUsed = false }
            return nil
        }

        let wrist = hand[.wrist]!
        let middleKnuckle = hand[.middleMCP]!
        let centre = HandPoint(x: (wrist.x + middleKnuckle.x) / 2, y: (wrist.y + middleKnuckle.y) / 2)
        let palmLength = wrist.distance(to: middleKnuckle)

        if var run = currentRun, run.shape == shape {
            if centre.distance(to: run.anchor) > settings.stillPalmLengths * run.palmLength {
                // Same shape but the hand moved: a hold starts over from here (a moving hand is signing).
                let hadFired = run.hasFired
                endCurrentRun()
                currentRun = ShapeRun(shape: shape, startTime: time, lastSeenTime: time, anchor: centre, palmLength: palmLength,
                                      latestCentre: centre, hasFired: hadFired)
            } else {
                run.lastSeenTime = time
                run.latestCentre = centre
                currentRun = run
            }
        } else {
            let isAlreadyUsed = nextRunIsAlreadyUsed && currentRun == nil
            nextRunIsAlreadyUsed = false
            endCurrentRun()
            currentRun = ShapeRun(shape: shape, startTime: time, lastSeenTime: time, anchor: centre, palmLength: palmLength, latestCentre: centre,
                                  hasFired: isAlreadyUsed)
        }

        return fireIfDue(at: time)
    }

    private mutating func endCurrentRun() {
        guard let run = currentRun else { return }
        currentRun = nil
        earlierRuns.append(run)
        if earlierRuns.count > Self.earlierRunsKept { earlierRuns.removeFirst(earlierRuns.count - Self.earlierRunsKept) }
    }

    /// How long `gesture` is held for `command`. A squeeze starts from the open hand, so while a squeeze is in use the open
    /// hand's own command waits until a squeeze could no longer be coming (armed, then the time to close, and a little).
    public func holdSeconds(for command: HandQuickCommand, gesture: HandQuickGesture) -> Double {
        let seconds = settings.holdSeconds(for: command)
        let squeezeIsInUse = book.command(for: .squeeze) != nil || book.command(for: .squeezeTwice) != nil
        guard gesture == .openHandUp, squeezeIsInUse else { return seconds }
        return max(seconds, settings.squeezeOpenSeconds + settings.squeezeCloseSeconds + Self.openHandWaitAfterSqueezeSeconds)
    }

    /// See `holdSeconds(for:gesture:)`.
    static let openHandWaitAfterSqueezeSeconds = 0.4

    private func isCoolingDown(at time: Double) -> Bool {
        guard let lastFireTime else { return false }
        return time - lastFireTime < settings.cooldownSeconds
    }

    private mutating func fireIfDue(at time: Double) -> HandQuickCommandDetection? {
        guard var run = currentRun else { return nil }

        // Squeezes end in a fist: checked first, so a squeeze's fist is never also read as the fist held.
        if run.shape == .fist, let squeeze = squeezeIfDue(fistRun: run, at: time) {
            run.hasFired = true
            currentRun = run
            return squeeze
        }

        guard let heldGesture = HandQuickGesture(rawValue: run.shape.rawValue), let command = book.command(for: heldGesture) else { return nil }
        if run.hasFired {
            // Held on after firing: only scrolling repeats.
            guard command.repeatsWhileHeld, let nextRepeatTime = run.nextRepeatTime, time >= nextRepeatTime else { return nil }
            run.nextRepeatTime = time + settings.repeatSeconds
            currentRun = run
            lastFireTime = time
            return HandQuickCommandDetection(command: command, gesture: heldGesture, gestureStartTime: run.startTime, time: time, isRepeat: true)
        }
        guard time - run.startTime >= holdSeconds(for: command, gesture: heldGesture), !isCoolingDown(at: time) else { return nil }
        run.hasFired = true
        run.nextRepeatTime = command.repeatsWhileHeld ? time + settings.repeatSeconds : nil
        currentRun = run
        lastFireTime = time
        return HandQuickCommandDetection(command: command, gesture: heldGesture, gestureStartTime: run.startTime, time: time)
    }

    /// The runs before the fist, newest first, leaving out the short ones a hand passes through between shapes.
    private func realEarlierRuns() -> [ShapeRun] {
        earlierRuns.reversed().filter { $0.lastSeenTime - $0.startTime >= Self.shortestRealRunSeconds || $0.shape == .fist || $0.shape == .openHandUp }
    }

    private mutating func squeezeIfDue(fistRun: ShapeRun, at time: Double) -> HandQuickCommandDetection? {
        guard !fistRun.hasFired, lastSqueezeFistStart != fistRun.startTime, !isCoolingDown(at: time) else { return nil }
        let clickCommand = book.command(for: .squeeze)
        let doubleClickCommand = book.command(for: .squeezeTwice)
        guard clickCommand != nil || doubleClickCommand != nil else { return nil }
        let fistHeld = time - fistRun.startTime

        /// An open hand right before `laterRun`, close in time and place.
        func openHandBefore(_ laterStart: Double, laterAnchor: HandPoint, in runs: ArraySlice<ShapeRun>, needsArming: Bool) -> (ShapeRun, Int)? {
            for (offset, run) in runs.enumerated() {
                if laterStart - run.lastSeenTime > settings.squeezeCloseSeconds { return nil }
                guard run.shape == .openHandUp else { continue }
                if needsArming && run.lastSeenTime - run.startTime < settings.squeezeOpenSeconds { return nil }
                if run.anchor.distance(to: laterAnchor) > settings.squeezeStayPalmLengths * run.palmLength { return nil }
                return (run, offset)
            }
            return nil
        }

        let runsBefore = ArraySlice(realEarlierRuns())

        // Twice: open (armed) → fist → open → fist (this one).
        if let doubleClickCommand, fistHeld >= Self.shortestRealRunSeconds,
           let (secondOpen, secondOpenOffset) = openHandBefore(fistRun.startTime, laterAnchor: fistRun.anchor, in: runsBefore, needsArming: false) {
            let afterSecondOpen = runsBefore.dropFirst(secondOpenOffset + 1)
            if let firstFistOffset = afterSecondOpen.firstIndex(where: { $0.shape == .fist }),
               secondOpen.startTime - runsBefore[firstFistOffset].lastSeenTime <= settings.squeezeCloseSeconds,
               runsBefore[firstFistOffset].startTime != lastSqueezeFistStart,
               let (firstOpen, _) = openHandBefore(runsBefore[firstFistOffset].startTime, laterAnchor: runsBefore[firstFistOffset].anchor,
                                                   in: runsBefore.dropFirst(firstFistOffset + 1 - runsBefore.startIndex), needsArming: true) {
                lastSqueezeFistStart = fistRun.startTime
                lastFireTime = time
                return HandQuickCommandDetection(command: doubleClickCommand, gesture: .squeezeTwice, gestureStartTime: firstOpen.startTime, time: time)
            }
        }

        // Once: open (armed) → fist held. With double click on, the fist is held a little longer so a second squeeze can
        // still come.
        guard let clickCommand, fistHeld >= settings.squeezeFistSeconds,
              let (open, _) = openHandBefore(fistRun.startTime, laterAnchor: fistRun.anchor, in: runsBefore, needsArming: true) else { return nil }
        lastSqueezeFistStart = fistRun.startTime
        lastFireTime = time
        return HandQuickCommandDetection(command: clickCommand, gesture: .squeeze, gestureStartTime: open.startTime, time: time)
    }
}

// MARK: - Hands from Sign to text's frames

public enum HandQuickCommandHands {
    /// Most of a hand has to be seen, as in Hand shortcuts (HandSignCamera): half a hand at the picture's edge reads as
    /// anything.
    public static let fewestSeenJoints = 16

    /// The hands in one of Sign to text's frames (x right, y down, 0–1 of the picture) as `HandPose`s in pixels, y up,
    /// the way Hand shortcuts' camera gives them. The signer's right hand first.
    public static func hands(in frame: SignLandmarkFrame, pictureWidth: Double, pictureHeight: Double) -> [HandPose] {
        let width = pictureWidth > 0 ? pictureWidth : 1
        let height = pictureHeight > 0 ? pictureHeight : 1
        var hands: [HandPose] = []
        for side in SignSide.allCases {
            var joints: [HandJoint: HandPoint] = [:]
            for joint in SignLandmarkLayout.handJointOrder {
                let point = frame.handJoint(side: side, joint: joint)
                guard point.isSeen else { continue }
                joints[joint] = HandPoint(x: Double(point.x) * width, y: (1 - Double(point.y)) * height)
            }
            if joints.count >= fewestSeenJoints { hands.append(HandPose(joints: joints)) }
        }
        return hands
    }
}

// MARK: - Beside Hand shortcuts' fixed signs

extension HandQuickCommandBook {
    /// With quick commands on in Hand shortcuts, the mode's own fixed signs (HandSignActions) keep only the shapes quick
    /// commands don't use, so one shape never does two things. Open palm, fist, thumbs up / down and one finger up are
    /// always the quick commands' (listen, stop, yes, no, scroll); peace, I love you, call me and OK still say their
    /// phrase unless a quick command was given that gesture.
    public func leavesToHandShortcuts(_ sign: HandSign) -> Bool {
        switch sign {
        case .openPalm, .fist, .thumbsUp, .thumbsDown, .pointingUp: return false
        case .peace: return !gesturesInUse.contains(.peace)
        case .loveYou: return !gesturesInUse.contains(.loveYou)
        case .callMe: return !gesturesInUse.contains(.callMe)
        case .okay: return !gesturesInUse.contains(.okay)
        }
    }
}
