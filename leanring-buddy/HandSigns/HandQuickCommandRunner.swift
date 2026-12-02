//
//  HandQuickCommandRunner.swift
//  leanring-buddy
//
//  Hand quick commands in the app: a dozen one-hand gestures (ClickyCore HandQuickCommands.swift) for what's hard to
//  sign, on in Sign to text (beside the signing) and in Hand shortcuts. The detector watches the hands the camera gives;
//  a command that fires is turned into its effect in context (HandQuickCommandActions), and anything that touches
//  another app is judged by Vello's action tiers (ActionTierClassifier) on what is really under the pointer or in front:
//  free runs, countdown waits 1.5 s (another gesture, a fist or a pointer move cancels), confirm waits for a thumb up,
//  refused is said on the panel. A gesture never skips a tier.
//
//  Nothing fires while Vello is being taught a sign (the walk-through takes examples, or Spell to text's teaching),
//  and in Sign to text the signs a gesture made are taken off the line.
//
//  `handSigns {action: quickCommand, name}` (test profile) fires one as if seen, in dry run: everything is decided
//  and reported, nothing is clicked, pressed, sent or stopped.
//

import AppKit
import ApplicationServices
import ClickyCore
import Combine
import QuartzCore

final class HandQuickCommandRunner: ObservableObject {
    enum Keys {
        static let enabled = "v5.handSigns.quickCommands.enabled"
        static let book = "v5.handSigns.quickCommands.book"
    }

    /// On unless the person turned it off.
    @Published var isOn: Bool = UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Keys.enabled)
            reset()
        }
    }
    @Published private(set) var book: HandQuickCommandBook = HandQuickCommandBook.decode(UserDefaults.standard.string(forKey: Keys.book))
    /// The command a held gesture is on its way to, and how far (0 to 1), for the panel.
    @Published private(set) var heldCommand: HandQuickCommand?
    @Published private(set) var heldFraction: Double = 0
    /// A step waiting on its tier: a countdown, or a question for a thumb up.
    @Published private(set) var pendingStep: HandQuickPendingStep?
    @Published private(set) var pendingLine = ""

    private unowned let controller: HandSignController
    private var detector = HandQuickCommandDetector(book: HandQuickCommandBook.decode(UserDefaults.standard.string(forKey: Keys.book)))
    private var pendingIsDryRun = false
    /// Where the pointer was when a click's countdown started: moving it cancels.
    private var pendingPointerLocation: CGPoint?
    private var pendingTimer: Timer?
    private var recentFires: [[String: Any]] = []
    /// Apps brought forward, most recent first (Vello itself left out), for "switch app".
    private var appsMostRecentFirst: [pid_t] = []
    private var workspaceObserver: NSObjectProtocol?

    /// The pointer moving further than this cancels a click's countdown.
    private static let pointerMoveThatCancels: CGFloat = 6
    /// One scroll step, in pixels.
    private static let scrollPixels = 240

    init(controller: HandSignController) {
        self.controller = controller
        if let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.processIdentifier != getpid() {
            appsMostRecentFirst = [frontmost.processIdentifier]
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.noteAppCameForward(application.processIdentifier) }
        }
    }

    deinit {
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }

    private func noteAppCameForward(_ processIdentifier: pid_t) {
        guard processIdentifier != getpid() else { return }
        appsMostRecentFirst.removeAll { $0 == processIdentifier }
        appsMostRecentFirst.insert(processIdentifier, at: 0)
        if appsMostRecentFirst.count > 12 { appsMostRecentFirst.removeLast(appsMostRecentFirst.count - 12) }
    }

    // MARK: Settings

    func setGesture(_ gesture: HandQuickGesture, for command: HandQuickCommand) {
        var changed = book
        changed.setGesture(gesture, for: command)
        save(changed)
    }

    func turnOff(_ command: HandQuickCommand) {
        var changed = book
        changed.turnOff(command)
        save(changed)
    }

    func restoreDefaults() { save(.defaults) }

    private func save(_ newBook: HandQuickCommandBook) {
        book = newBook
        UserDefaults.standard.set(newBook.encode(), forKey: Keys.book)
        detector.book = newBook
        detector.reset()
    }

    /// Quick commands run in Sign to text and Hand shortcuts.
    func isActive(in mode: HandSignMode) -> Bool { isOn && (mode == .signs || mode == .control) }

    /// Teaching takes examples of the person's own signs: nothing may fire then (least of all send or click).
    private var isTeaching: Bool { controller.commandTeacher.isTakingExamples || controller.teachingLabel != nil }

    func reset() {
        detector.reset()
        publishProgress(nil)
        cancelPending(line: nil)
    }

    // MARK: Frames

    /// Sign to text's yes / no question took the frames (a held thumb answers it): the hand must let go before a quick
    /// command can fire, so the thumb that answered never also sends.
    func framesWentElsewhere() {
        detector.waitForRelease()
        publishProgress(nil)
    }

    /// One frame's hands (pixels, y up). Returns the command that fired, after acting on it.
    @discardableResult
    func observe(hands: [HandPose], at time: Double, mode: HandSignMode) -> HandQuickCommandDetection? {
        guard isActive(in: mode), !isTeaching else {
            if detector.heldShape != nil { detector.reset() }
            publishProgress(nil)
            return nil
        }
        let detection = detector.observe(hands: hands, at: time)
        let progress = detector.progress(at: time)
        // A fist with nothing to stop is part of the signing: no hold ring for it.
        publishProgress(progress.map { HandQuickCommandActions.isLive($0.command, in: currentSituation()) } == false ? nil : progress)
        guard let detection else { return nil }
        // The test profile has no camera: its frames come from `signsFeed` clips, which must never click or send.
        handle(detection, dryRun: TheoProfile.isTest, seenInFrames: true)
        return detection
    }

    private func publishProgress(_ progress: (command: HandQuickCommand, fraction: Double)?) {
        if heldCommand != progress?.command { heldCommand = progress?.command }
        let fraction = progress?.fraction ?? 0
        if abs(fraction - heldFraction) > 0.02 || (fraction == 0) != (heldFraction == 0) { heldFraction = fraction }
    }

    /// What is going on now, for what a gesture means.
    private func currentSituation() -> HandQuickCommandSituation {
        let companionManager = controller.companionManagerForQuickCommands
        return HandQuickCommandSituation(
            mode: controller.mode,
            questionIsWaiting: (companionManager?.actionTaskController.isAwaitingConfirmation ?? false) || pendingStep != nil,
            signedLineHasWords: !controller.signedEntries.isEmpty,
            handsFreeSessionIsOn: companionManager?.isHandsFreeSessionActive ?? false,
            velloIsBusy: companionManager?.hasSomethingAFistCanStop ?? false
        )
    }

    // MARK: Acting

    /// What the debug inbox fires: the command as if its gesture had just been seen, in dry run.
    func fireForTest(_ command: HandQuickCommand) -> [String: Any] {
        let now = CACurrentMediaTime()
        let detection = HandQuickCommandDetection(command: command, gesture: book.gesture(for: command) ?? command.defaultGesture,
                                                  gestureStartTime: now, time: now)
        return handle(detection, dryRun: true, seenInFrames: false)
    }

    @discardableResult
    /// `seenInFrames`: the gesture came from the frames (its times are the reader's), not from the debug inbox.
    private func handle(_ detection: HandQuickCommandDetection, dryRun: Bool, seenInFrames: Bool) -> [String: Any] {
        let command = detection.command
        var report: [String: Any] = ["command": command.rawValue, "gesture": detection.gesture.rawValue, "dryRun": dryRun]
        let situation = currentSituation()

        // A fist with nothing to stop (and no step of our own waiting on it) is part of the signing: it stays on the line
        // and does nothing.
        if pendingStep == nil, !HandQuickCommandActions.isLive(command, in: situation) {
            report["outcome"] = "nothing to stop"
            recordFire(report)
            return report
        }

        // In Sign to text the reader may have read the gesture as a sign: it comes off the line (Vello's own line, so
        // a dry run does it too).
        if controller.mode == .signs, seenInFrames, !detection.isRepeat {
            controller.dropSignsMadeByQuickCommand(since: detection.signsMadeFrom)
        }

        // Something already waits on its tier: this gesture answers it (or cancels it), and does nothing else, except
        // that a fist also stops Vello.
        if let pendingStep {
            let outcome = HandQuickTierGate.answer(pendingStep, with: command)
            report["answered"] = pendingStep.command.rawValue
            switch outcome {
            case .run:
                report["outcome"] = "approved"
                runPending()
            case .cancelled(let line):
                report["outcome"] = "cancelled"
                cancelPending(line: line)
            case .waiting:
                break
            }
            if command == .stop, !dryRun { controller.companionManagerForQuickCommands?.stopEverythingLikeEscape() }
            recordFire(report)
            return report
        }

        let effect = HandQuickCommandActions.effect(for: command, in: situation)
        report["effect"] = Self.describe(effect)

        let step = HandQuickCommandActions.tierStep(for: effect)
        var decision: ActionTierDecision?
        let pointer = Self.pointerLocationCG()
        if let step {
            let facts = Self.targetFacts(for: effect, pointer: pointer, previousApp: previousApp())
            decision = ActionTierClassifier.classify(step, target: facts, context: ActionTurnContext(ownerTranscript: ""))
            report["step"] = step.shortDescription
            report["tier"] = decision?.tier.rawValue ?? "none"
            report["reason"] = decision?.reason ?? ""
            report["target"] = facts.map { [$0.applicationName, $0.role, $0.label].compactMap { $0 }.joined(separator: " · ") } ?? "nothing"
        } else {
            report["tier"] = "none (Vello's own)"
        }

        let now = CACurrentMediaTime()
        switch HandQuickTierGate.plan(command: command, effect: effect, decision: decision, at: now,
                                      countdownSeconds: ClickySettings.actionsCountdownSeconds) {
        case .runNow:
            report["plan"] = "run"
            if dryRun {
                report["wouldRun"] = true
                show(effect.panelLine + " (dry run)")
            } else {
                perform(effect, pointer: pointer)
            }
        case .wait(let pending):
            report["plan"] = pending.kind.rawValue
            startPending(pending, pointer: pointer, dryRun: dryRun)
        case .refuse(let line):
            report["plan"] = "refused"
            show(line)
        }
        recordFire(report)
        return report
    }

    private func recordFire(_ report: [String: Any]) {
        var entry = report
        entry["at"] = ISO8601DateFormatter().string(from: Date())
        recentFires.append(entry)
        if recentFires.count > 20 { recentFires.removeFirst(recentFires.count - 20) }
    }

    private func show(_ line: String) {
        controller.showQuickCommandLine(line)
    }

    // MARK: Waiting on a tier

    private func startPending(_ pending: HandQuickPendingStep, pointer: CGPoint?, dryRun: Bool) {
        pendingStep = pending
        pendingIsDryRun = dryRun
        pendingPointerLocation = pointer
        pendingLine = pending.waitingLine(at: CACurrentMediaTime())
        show(pendingLine)
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickPending() }
        }
    }

    private func tickPending() {
        guard let pendingStep else { return }
        let now = CACurrentMediaTime()
        // The camera went off, or the pointer moved off what a click was going to hit.
        if !pendingIsDryRun && !controller.isRunning && !TheoProfile.isTest {
            cancelPending(line: "Cancelled: the camera is off.")
            return
        }
        if case .click = pendingStep.effect, pendingStep.kind == .countdown, let start = pendingPointerLocation, let current = Self.pointerLocationCG(),
           hypot(current.x - start.x, current.y - start.y) > Self.pointerMoveThatCancels {
            cancelPending(line: "Cancelled: the pointer moved.")
            return
        }
        switch HandQuickTierGate.tick(pendingStep, at: now) {
        case .waiting:
            let line = pendingStep.waitingLine(at: now)
            if line != pendingLine {
                pendingLine = line
                show(line)
            }
        case .run:
            runPending()
        case .cancelled(let line):
            cancelPending(line: line)
        }
    }

    private func runPending() {
        guard let pendingStep else { return }
        let effect = pendingStep.effect
        let wasDryRun = pendingIsDryRun
        clearPending()
        if wasDryRun {
            show(effect.panelLine + " (dry run)")
            recordFire(["command": pendingStep.command.rawValue, "outcome": "wouldRun", "dryRun": true])
        } else {
            // A click lands where the pointer is now (unmoved, or the countdown would have been cancelled).
            perform(effect, pointer: Self.pointerLocationCG())
        }
    }

    private func cancelPending(line: String?) {
        guard pendingStep != nil else { return }
        clearPending()
        if let line { show(line) }
    }

    private func clearPending() {
        pendingTimer?.invalidate()
        pendingTimer = nil
        pendingStep = nil
        pendingLine = ""
        pendingPointerLocation = nil
        pendingIsDryRun = false
    }

    // MARK: Doing it

    private func perform(_ effect: HandQuickCommandEffect, pointer: CGPoint?) {
        let companionManager = controller.companionManagerForQuickCommands
        switch effect {
        case .click(let count):
            guard let pointer else { return show("Couldn't tell where the pointer is.") }
            Self.postClick(at: pointer, count: count)
            show(effect.panelLine)
        case .scroll(let direction):
            guard let pointer else { return show("Couldn't tell where the pointer is.") }
            BackgroundInput.scroll(atCG: pointer, pixels: direction == .up ? -Self.scrollPixels : Self.scrollPixels)
            show(effect.panelLine)
        case .switchToPreviousApp:
            guard let previousApp = previousApp() else { return show("No other app to switch to yet.") }
            Task { _ = await BackgroundInput.bringToFront(previousApp) }
            show("Switched to \(previousApp.localizedName ?? "the last app")")
        case .pressKeys(let combo):
            guard let frontmost = NSWorkspace.shared.frontmostApplication else { return show("No app in front.") }
            BackgroundInput.postKey(processIdentifier: frontmost.processIdentifier, combo: combo)
            show(effect.panelLine)
        case .openTypingToVello:
            guard TheoProducts.isOn(.theo), let companionManager else { return show("Vello is off. Turn it on in Settings › Products.") }
            TheoHomeWindowController.show(companionManager: companionManager, tab: .bots)
            NotificationCenter.default.post(name: .theoOpenBot, object: "theo")
            show(effect.panelLine)
        case .answerQuestion(let yes):
            if companionManager?.actionTaskController.answerConfirmation(withWords: yes ? "yes" : "no") == true {
                show(yes ? "Yes. Going ahead." : "No. Stopped that step.")
            } else {
                show("Nothing is waiting for a yes or no.")
            }
        case .sendSignedLine:
            guard controller.mode == .signs, !controller.signedEntries.isEmpty else {
                return show("Nothing is waiting for a yes, and there are no signed words to send.")
            }
            controller.sendSignedLine()
        case .undoLastSignedWord:
            controller.undoLastSign()
            show(effect.panelLine)
        case .stopEverything:
            companionManager?.stopEverythingLikeEscape()
            show(effect.panelLine)
        case .startListening:
            guard TheoProducts.isOn(.clicky), let companionManager else {
                return show("Pointer Assistant is off. Turn it on in Settings › Products to talk to it.")
            }
            companionManager.startHandsFreeSession()
            show(effect.panelLine)
        case .endListening:
            companionManager?.endHandsFreeSession()
            show(effect.panelLine)
        }
    }

    private func previousApp() -> NSRunningApplication? {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for processIdentifier in appsMostRecentFirst where processIdentifier != frontmost {
            if let application = NSRunningApplication(processIdentifier: processIdentifier), !application.isTerminated { return application }
        }
        return nil
    }

    /// The pointer, in Core Graphics' global coordinates (top-left origin), as events use.
    static func pointerLocationCG() -> CGPoint? { CGEvent(source: nil)?.location }

    /// A real click (or double click) where the pointer already is, tagged as Vello's own so Vello's input watch
    /// doesn't take it for the owner's hand.
    private static func postClick(at point: CGPoint, count: Int) {
        for clickNumber in 1...max(1, count) {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                guard let event = SyntheticEvents.mouseEvent(type, at: point) else { continue }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(clickNumber))
                event.post(tap: .cghidEventTap)
            }
        }
    }

    /// What the tiers judge: the element under the pointer for a click or scroll, the app in front (and its focused
    /// element) for keys, the app to switch to. Vello's own windows are read without Accessibility (it would wait on
    /// itself).
    private static func targetFacts(for effect: HandQuickCommandEffect, pointer: CGPoint?, previousApp: NSRunningApplication?) -> ActionTargetFacts? {
        switch effect {
        case .click, .scroll:
            guard let pointer else { return nil }
            if pointIsOverOwnWindow(pointer) { return ActionExecutor.facts(processIdentifier: getpid(), element: nil, groundingElement: nil) }
            guard let element = BackgroundInput.element(atCG: pointer), let processIdentifier = BackgroundInput.processIdentifier(of: element) else { return nil }
            return ActionExecutor.facts(processIdentifier: processIdentifier, element: element, groundingElement: nil)
        case .pressKeys:
            guard let frontmost = NSWorkspace.shared.frontmostApplication else { return nil }
            if frontmost.processIdentifier == getpid() { return ActionExecutor.facts(processIdentifier: getpid(), element: nil, groundingElement: nil) }
            return ActionExecutor.facts(processIdentifier: frontmost.processIdentifier, element: focusedElement(of: frontmost.processIdentifier),
                                        groundingElement: nil)
        case .switchToPreviousApp:
            return previousApp.map { ActionExecutor.facts(processIdentifier: $0.processIdentifier, element: nil, groundingElement: nil) }
        default:
            return nil
        }
    }

    private static func focusedElement(of processIdentifier: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(processIdentifier), kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement)
    }

    /// True over one of Vello's own windows (the hand sign panel, the notch, a main window), from AppKit alone.
    private static func pointIsOverOwnWindow(_ pointCG: CGPoint) -> Bool {
        guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return false }
        let pointAppKit = NSPoint(x: pointCG.x, y: mainScreenHeight - pointCG.y)
        return NSApp.windows.contains { $0.isVisible && $0.frame.contains(pointAppKit) }
    }

    // MARK: Debug

    static func describe(_ effect: HandQuickCommandEffect) -> String {
        switch effect {
        case .click(let count): return count == 2 ? "doubleClick" : "click"
        case .scroll(let direction): return "scroll \(direction.rawValue)"
        case .switchToPreviousApp: return "switchToPreviousApp"
        case .pressKeys(let combo): return "keys \(combo.displayText)"
        case .openTypingToVello: return "openTypingToVello"
        case .answerQuestion(let yes): return yes ? "answer yes" : "answer no"
        case .sendSignedLine: return "sendSignedLine"
        case .undoLastSignedWord: return "undoLastSignedWord"
        case .stopEverything: return "stopEverything"
        case .startListening: return "startListening"
        case .endListening: return "endListening"
        }
    }

    func statusSnapshot() -> [String: Any] {
        var commands: [String: Any] = [:]
        for command in HandQuickCommand.allCases { commands[command.rawValue] = book.gesture(for: command)?.rawValue ?? "off" }
        var snapshot: [String: Any] = ["isOn": isOn, "commands": commands, "recent": recentFires,
                                       "isTeaching": isTeaching, "heldCommand": heldCommand?.rawValue ?? NSNull()]
        if let pendingStep {
            snapshot["pending"] = ["command": pendingStep.command.rawValue, "kind": pendingStep.kind.rawValue, "reason": pendingStep.reason,
                                   "secondsLeft": pendingStep.secondsLeft(at: CACurrentMediaTime()), "dryRun": pendingIsDryRun]
        }
        return snapshot
    }
}

// MARK: - The controller's side

extension HandSignController {
    /// Hand shortcuts' frames: the quick commands see the hands first; the mode's own fixed signs keep only the shapes
    /// the quick commands don't use (`HandQuickCommandBook.leavesToHandShortcuts`). Returns the sign left for them.
    func observeQuickCommandsInHandShortcuts(_ handPoses: [HandPose], sign: HandSign?, at time: Double) -> HandSign? {
        guard quickCommands.isActive(in: mode), mode == .control else { return sign }
        quickCommands.observe(hands: handPoses, at: time, mode: mode)
        guard let sign, quickCommands.book.leavesToHandShortcuts(sign) else { return nil }
        return sign
    }

    /// Sign to text's frames, beside the sign reader.
    func observeQuickCommandsInSignToText(_ frame: SignLandmarkFrame, at time: Double, pictureWidth: Double, pictureHeight: Double) {
        guard quickCommands.isActive(in: mode), mode == .signs else { return }
        let hands = HandQuickCommandHands.hands(in: frame, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
        quickCommands.observe(hands: hands, at: time, mode: mode)
    }

    var companionManagerForQuickCommands: CompanionManager? { CompanionManager.current }
}
