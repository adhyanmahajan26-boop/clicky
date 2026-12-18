import CoreGraphics
import Foundation
import Testing
@testable import ClickyCore

/// 5 Dec: Pointer Assistant stopped after one or two actions: "Display 1 isn't available to ScreenCaptureKit",
/// "Swift.CancellationError error 1", "Stopped (you moved the mouse)" with nobody at the Mac, and runs that ran out of
/// their twelve steps on reloads, scrolls and opt+tab loops.
struct PointerAssistantKeepsGoingTests {
    // MARK: Its own mouse moves never stop it

    @Test func theEchoOfItsOwnWarpLandingWhereItPutThePointerNeverCancels() {
        var logic = ActionCancelLogic()
        logic.arm(pointerLocation: CGPoint(x: 100, y: 100))
        // Clicky clicks at (900, 500): tagged events, then macOS's untagged echo with the whole warp as its delta, late.
        #expect(logic.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 800, deltaY: 400), eventSourceUserData: SyntheticEventTag.value,
                                                timestamp: 10, location: CGPoint(x: 900, y: 500))) == .ignore)
        for (offset, time) in [10.2, 11.0, 11.5, 12.0].enumerated() {
            #expect(logic.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 800, deltaY: 400), timestamp: time,
                                                    location: CGPoint(x: 900 + CGFloat(offset), y: 500))) == .ignore)
        }
    }

    @Test func untaggedMovesRightAfterAnyEventItMadeAreItsOwn() {
        var logic = ActionCancelLogic()
        logic.arm(pointerLocation: CGPoint(x: 100, y: 100))
        // An event posted to a process (never seen tagged here), noted through the ledger.
        logic.noteSyntheticPointerEvent(at: 20)
        for time in [20.05, 20.2, 20.45] {
            #expect(logic.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 300, deltaY: 0), timestamp: time, location: CGPoint(x: 400, y: 100))) == .ignore)
        }
        // A modifier echo right after Clicky's own opt+tab isn't the owner either; a key still is.
        logic.noteSyntheticKeyEvent(at: 30)
        #expect(logic.handle(PhysicalInputEvent(kind: .flagsChanged, timestamp: 30.1)) == .ignore)
        #expect(logic.handle(PhysicalInputEvent(kind: .keyDown(keyCode: 0), timestamp: 30.1)) == .cancel(reason: "you pressed a key"))
    }

    @Test func aSmallNudgeOrOneJumpDoesNotStopIt() {
        var logic = ActionCancelLogic()
        logic.arm(pointerLocation: CGPoint(x: 500, y: 500))
        // Desk bump: 30 pt away over many events.
        for step in 1...10 {
            #expect(logic.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 3, deltaY: 0), timestamp: Double(step), location: CGPoint(x: 500 + CGFloat(step * 3), y: 500))) == .ignore)
        }
        // One single far event (a jump) isn't a hand on the mouse.
        var jump = ActionCancelLogic()
        jump.arm(pointerLocation: CGPoint(x: 0, y: 0))
        #expect(jump.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 600, deltaY: 0), timestamp: 1, location: CGPoint(x: 600, y: 0))) == .ignore)
    }

    @Test func aRealMoveStillStopsItAndSaysHowFar() {
        var logic = ActionCancelLogic()
        logic.arm(pointerLocation: CGPoint(x: 500, y: 500))
        var decisions: [ActionCancelDecision] = []
        for step in 1...5 {
            decisions.append(logic.handle(PhysicalInputEvent(kind: .mouseMoved(deltaX: 15, deltaY: 0), timestamp: Double(step), location: CGPoint(x: 500 + CGFloat(step * 15), y: 500))))
        }
        #expect(decisions.contains(.cancel(reason: "you moved the mouse")))
        #expect(logic.lastCancelDetail?.contains("pt over") == true)
        // A click is still the owner at once.
        var click = ActionCancelLogic()
        click.arm()
        #expect(click.handle(PhysicalInputEvent(kind: .mouseDown, timestamp: 1)) == .cancel(reason: "you clicked"))
    }

    @Test func everyEventClickyMakesIsNotedInTheLedger() throws {
        let before = SyntheticInputLedger.shared.latestPointerPost?.uptime ?? 0
        let event = try #require(SyntheticEvents.mouseEvent(.mouseMoved, at: CGPoint(x: 12, y: 34)))
        #expect(SyntheticEventTag.isTagged(userData: event.getIntegerValueField(.eventSourceUserData)))
        let post = try #require(SyntheticInputLedger.shared.latestPointerPost)
        #expect(post.uptime >= before)
        #expect(post.location == CGPoint(x: 12, y: 34))
        let keyBefore = SyntheticInputLedger.shared.latestKeyUptime ?? 0
        _ = SyntheticEvents.keyEvent(virtualKey: 0, keyDown: true)
        #expect((SyntheticInputLedger.shared.latestKeyUptime ?? 0) >= keyBefore)
    }

    // MARK: Budget, time and repeats

    @Test func everyTaskGetsFortyStepsAndFiveMinutes() {
        let loop = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        #expect(loop.stepLimit == 40)
        #expect(loop.observeTurnLimit == 30)
        #expect(loop.timeLimit == 300)
        #expect(loop.timeLimitWords == "5 minutes")
    }

    @Test func theTimeBudgetEndsItAndWaitingForAYesDoesNotCount() {
        let start = Date(timeIntervalSince1970: 1_000)
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x", startedAt: start)
        #expect(loop.gate(.key(ActionKeyCombo.parse("cmd+t")!), screenChangedEarlierInBatch: false, now: start.addingTimeInterval(299)) == .run)
        #expect(loop.gate(.key(ActionKeyCombo.parse("cmd+t")!), screenChangedEarlierInBatch: false, now: start.addingTimeInterval(301)) == .skipTimeLimit)
        #expect(!loop.needsObserveTurn(planWasDone: false, wasCancelled: false, now: start.addingTimeInterval(301)))
        loop.addPausedSeconds(120)
        #expect(!loop.isOverTime(now: start.addingTimeInterval(301)))
        #expect(loop.timeLimitReachedLine.contains("5 minutes"))
        #expect(ActionTaskLoop.skipReason(for: .skipTimeLimit, timeLimitWords: loop.timeLimitWords).contains("5 minutes"))
        #expect(loop.continuationMessage(now: start.addingTimeInterval(60)).contains("min"))
    }

    @Test func theSameActionRunsAtMostTwice() {
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        let reload = ActionStep.key(ActionKeyCombo.parse("cmd+r")!)
        let switchApp = ActionStep.key(ActionKeyCombo.parse("opt+tab")!)
        #expect(loop.repeatGate(reload, targetLabel: nil) == .run)
        loop.record(reload, tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(switchApp, tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(reload, tier: .free, tierReason: nil, outcome: .failed(reason: "x"))
        #expect(loop.repeatGate(reload, targetLabel: nil) == .skipRepeat(times: 2))
        #expect(loop.repeatGate(switchApp, targetLabel: nil) == .run)
        loop.record(switchApp, tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(loop.repeatGate(switchApp, targetLabel: nil) == .skipRepeat(times: 2))
        // The same button by its words, whatever its number on each screen.
        loop.record(.click(elementID: 12), tier: .countdown, tierReason: nil, outcome: .done(detail: nil), targetLabel: "Add to cart")
        loop.record(.click(elementID: 40), tier: .countdown, tierReason: nil, outcome: .done(detail: nil), targetLabel: "add to cart")
        #expect(loop.repeatGate(.click(elementID: 77), targetLabel: "Add to Cart") == .skipRepeat(times: 2))
        #expect(loop.repeatGate(.clickText("Add to cart"), targetLabel: nil) == .skipRepeat(times: 2))
        #expect(loop.repeatGate(.click(elementID: 77), targetLabel: "Checkout") == .run)
        // Skipped steps and waits never count.
        #expect(loop.repeatGate(.wait(seconds: 2), targetLabel: nil) == .run)
        #expect(ActionTaskLoop.skipReason(for: .skipRepeat(times: 2)).contains("twice"))
    }

    @Test func scrollingCountsOnlyInARow() {
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        let down = ActionStep.scroll(elementID: nil, direction: .down, amount: 5)
        loop.record(down, tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(.wait(seconds: 1), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(down, tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(loop.repeatGate(down, targetLabel: nil) == .skipRepeat(times: 2))
        loop.record(.click(elementID: 3), tier: .free, tierReason: nil, outcome: .done(detail: nil), targetLabel: "More")
        #expect(loop.repeatGate(down, targetLabel: nil) == .run)
    }

    // MARK: Clicking what it can see

    @Test func aButtonCanBeClickedByItsWordsOrItsPosition() throws {
        let byWords = try ActionDSL.parse(#"{"steps":[{"do":"click","text":"Add to cart"},{"do":"click","x":812,"y":440},{"do":"click","x":10,"y":20,"screen":2},{"do":"click","id":"Checkout"}]}"#).get()
        #expect(byWords.steps == [.clickText("Add to cart"), .clickAt(screen: 1, x: 812, y: 440), .clickAt(screen: 2, x: 10, y: 20), .clickText("Checkout")])
        #expect(byWords.steps.allSatisfy { $0.isClick && $0.changesScreen && $0.verb == "click" })
        #expect(ActionStep.clickText("Add to cart").shortDescription == "click \u{201C}Add to cart\u{201D}")
        #expect(ActionStep.clickAt(screen: 2, x: 10, y: 20).shortDescription == "click at (10, 20) on screen 2")
        let bad = try ActionDSL.parse(#"{"steps":[{"do":"click"}],"done":true}"#).get()
        #expect(bad.rejectedSteps.first?.reason.contains("position") == true)
    }

    @Test func clickingByWordsFindsTheButtonOnScreen() {
        let candidates = [
            ActionClickTarget.Candidate(elementID: 1, label: "Add to cart and pay later", value: nil, frameCG: CGRect(x: 0, y: 0, width: 300, height: 40), isInteractive: true, isInFrontWindow: true, isBehind: false),
            ActionClickTarget.Candidate(elementID: 2, label: "Add to cart", value: nil, frameCG: CGRect(x: 0, y: 50, width: 100, height: 30), isInteractive: false, isInFrontWindow: true, isBehind: false),
            ActionClickTarget.Candidate(elementID: 3, label: "ADD TO CART", value: nil, frameCG: CGRect(x: 0, y: 90, width: 100, height: 30), isInteractive: true, isInFrontWindow: true, isBehind: false),
            ActionClickTarget.Candidate(elementID: 4, label: "Add to cart", value: nil, frameCG: CGRect(x: 0, y: 130, width: 100, height: 30), isInteractive: true, isInFrontWindow: true, isBehind: true),
        ]
        #expect(ActionClickTarget.bestMatch(forText: "add to cart", in: candidates) == 3)
        #expect(ActionClickTarget.bestMatch(forText: "pay later", in: candidates) == 1)
        #expect(ActionClickTarget.bestMatch(forText: "checkout", in: candidates) == nil)
        // By position: the smallest pressable thing there, never a whole page.
        let page = ActionClickTarget.Candidate(elementID: 9, label: "page", value: nil, frameCG: CGRect(x: 0, y: 0, width: 1400, height: 900), isInteractive: false, isInFrontWindow: true, isBehind: false)
        #expect(ActionClickTarget.element(at: CGPoint(x: 50, y: 100), in: candidates + [page]) == 3)
        #expect(ActionClickTarget.element(at: CGPoint(x: 1000, y: 800), in: candidates + [page]) == nil)
    }

    @Test func clicksByWordsOrPositionKeepTheSafetyTiers() {
        var target = ActionTargetFacts(bundleIdentifier: "com.google.Chrome", applicationName: "Google Chrome")
        target.label = "Place order"
        let context = ActionTurnContext(ownerTranscript: "find me a pizza", now: Date())
        #expect(ActionTierClassifier.classify(.clickAt(screen: 1, x: 5, y: 5), target: target, context: context).tier
            == ActionTierClassifier.classify(.click(elementID: 3), target: target, context: context).tier)
        #expect(ActionTierClassifier.classify(.clickText("Place order"), target: target, context: context).tier == .confirm)
    }

    @Test func thePromptTeachesClickingWhatItSees() {
        let text = ActionsPromptSection.text(leavesSafariAlone: false)
        #expect(text.contains("forty steps and five minutes"))
        #expect(text.contains(#"{"do":"click","text":"#))
        #expect(text.contains("never reach something visible with tab"))
    }

    // MARK: Capture recovery

    @Test func theDisplayIsFoundAgainByIdBoundsOrAsTheMainOne() {
        let wanted = DisplayInfo(displayID: 1, localizedName: "Studio Display", boundsCG: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                 visibleCG: .zero, frameAppKit: .zero, isMain: true)
        let renumbered = DisplayInfo(displayID: 5, localizedName: "Studio Display", boundsCG: wanted.boundsCG, visibleCG: .zero, frameAppKit: .zero, isMain: true)
        let resized = DisplayInfo(displayID: 7, localizedName: "Studio Display", boundsCG: CGRect(x: 0, y: 0, width: 1920, height: 1080), visibleCG: .zero, frameAppKit: .zero, isMain: true)
        #expect(CaptureRecovery.resolve(wanted: wanted, in: [wanted]) == wanted)
        #expect(CaptureRecovery.resolve(wanted: wanted, in: [renumbered]) == renumbered)
        #expect(CaptureRecovery.resolve(wanted: wanted, in: [resized]) == resized)
        #expect(CaptureRecovery.screenCaptureKitDisplayID(for: wanted, listed: [(displayID: 9, boundsCG: wanted.boundsCG)]) == 9)
        #expect(CaptureRecovery.screenCaptureKitDisplayID(for: wanted, listed: []) == nil)
    }

    @Test func failedCapturesAreRetriedButNotAMissingPermissionOrAStop() {
        struct Glitch: Error {}
        #expect(CaptureRecovery.shouldRetry(after: Glitch(), attempt: 0, turnWasCancelled: false))
        #expect(CaptureRecovery.shouldRetry(after: CancellationError(), attempt: 1, turnWasCancelled: false))
        #expect(!CaptureRecovery.shouldRetry(after: Glitch(), attempt: 2, turnWasCancelled: false))
        #expect(!CaptureRecovery.shouldRetry(after: CancellationError(), attempt: 0, turnWasCancelled: true))
        #expect(!CaptureRecovery.shouldRetry(after: CapturePermissionError(), attempt: 0, turnWasCancelled: false))
        #expect(CaptureRecovery.delayBeforeAttempt(0) == 0)
        #expect(CaptureRecovery.delayBeforeAttempt(2) > CaptureRecovery.delayBeforeAttempt(1))
        #expect(CapturePermissionError().localizedDescription.contains("Screen & System Audio Recording"))
        #expect(CaptureRecovery.describe(CancellationError()) == "the capture was cancelled")
        #expect(CaptureRecovery.failureMessage(displayID: 1, attempts: 3, lastError: CancellationError(), fallbackTried: true).contains("CGDisplayCreateImage"))
    }

    // MARK: Always says why it stopped

    @Test func everyEndingSaysWhy() {
        let record = ActionStepRecord(number: 1, step: .openURL(URL(string: "https://swiggy.com")!), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(ActionTaskReport.summary(records: [record], ending: .failed, cancelReason: "couldn't see the screen").contains("couldn't see the screen"))
        #expect(ActionTaskReport.summary(records: [record], ending: .failed).contains("no reason was given"))
        #expect(ActionTaskReport.summary(records: [record], ending: .cancelled).contains("no reason was given"))
        #expect(ActionTaskReport.summary(records: [record], ending: .outOfTime).hasPrefix("Not finished: it ran out of time"))
        #expect(!ActionTaskReport.isFinished(.outOfTime))
    }

    @Test func eachStepIsLoggedWithItsTiming() throws {
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x", startedAt: Date(timeIntervalSince1970: 0))
        loop.record(.clickText("Add"), tier: .countdown, tierReason: nil, outcome: .done(detail: "pressed"))
        let entry = ActionStepLog.stepEntry(taskID: "t1", record: try #require(loop.records.last), loop: loop, milliseconds: 412, target: "Add",
                                            now: Date(timeIntervalSince1970: 48))
        #expect(ActionStepLog.line(entry) == "step 1 click \u{201C}Add\u{201D} [Add] — done (pressed) tier countdown 412 ms · 1/40 steps · 48/300 s")
        let json = try #require(ActionStepLog.jsonLine(entry))
        #expect(json.contains(#""milliseconds":412"#))
        let end = ActionStepLog.endEntry(taskID: "t1", ended: "cancelled", why: "you moved the mouse", loop: loop, now: Date(timeIntervalSince1970: 60))
        #expect(ActionStepLog.line(end).hasPrefix("ended cancelled: you moved the mouse"))
    }
}
