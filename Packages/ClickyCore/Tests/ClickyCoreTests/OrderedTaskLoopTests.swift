import Foundation
import Testing
@testable import ClickyCore

/// A Swiggy order Vello gave Pointer Assistant (4 Dec): swiggy.com opened three times, "pepperoni" typed into Domino's
/// menu search, then the job reported as done with nothing in the cart.
struct OrderedTaskLoopTests {
    private let swiggy = URL(string: "https://www.swiggy.com/")!

    @Test func openingTheSamePageAgainWithNothingInBetweenIsSkipped() {
        var loop = ActionTaskLoop(goal: "order a pepperoni pizza", ownerTranscript: "x")
        #expect(loop.gate(.openURL(swiggy), screenChangedEarlierInBatch: false) == .run)
        loop.record(.openURL(swiggy), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        // "swiggy.com" without www or the slash is the same page.
        #expect(loop.gate(.openURL(URL(string: "https://swiggy.com")!), screenChangedEarlierInBatch: false) == .skipReopen(stepNumber: 1))
        // A wait or a scroll doesn't leave the page either.
        loop.record(.wait(seconds: 3), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(.scroll(elementID: nil, direction: .down, amount: 3), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(loop.gate(.openURL(swiggy), screenChangedEarlierInBatch: false) == .skipReopen(stepNumber: 1))
        #expect(ActionTaskLoop.skipReason(for: .skipReopen(stepNumber: 1)).contains("wait"))
        // A skipped reopen costs no step.
        loop.record(.openURL(swiggy), tier: nil, tierReason: nil, outcome: .skipped(reason: "reopen"))
        // The wait was free too: open and scroll are the two steps used.
        #expect(loop.executedStepCount == 2)
    }

    @Test func openingItAgainAfterMovingOnStillRuns() {
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        loop.record(.openURL(swiggy), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        loop.record(.click(elementID: 12), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(loop.gate(.openURL(swiggy), screenChangedEarlierInBatch: false) == .run)
        // Another page, and an open that failed, never count as the same page.
        var other = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        other.record(.openURL(swiggy), tier: .free, tierReason: nil, outcome: .failed(reason: "no browser"))
        #expect(other.gate(.openURL(swiggy), screenChangedEarlierInBatch: false) == .run)
        #expect(other.gate(.openURL(URL(string: "https://www.swiggy.com/restaurants")!), screenChangedEarlierInBatch: false) == .run)
    }

    @Test func theSameSearchTwiceInARowIsSkipped() {
        var loop = ActionTaskLoop(goal: "g", ownerTranscript: "x")
        loop.record(.search(query: "dominos", engine: .google), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        #expect(loop.gate(.search(query: "dominos", engine: .google), screenChangedEarlierInBatch: false) == .skipReopen(stepNumber: 1))
        #expect(loop.gate(.search(query: "pizza hut", engine: .google), screenChangedEarlierInBatch: false) == .run)
    }

    @Test func anOrderedTaskGetsFortyStepsAndChecksBeforeDone() {
        var loop = ActionTaskLoop.forOrderedTask(goal: "order pizza", ownerTranscript: "x")
        #expect(loop.stepLimit == 40)
        #expect(loop.looksAgainAfterDone)
        // "done" right after typing into the menu search: one more look checks the cart first.
        #expect(loop.needsObserveTurn(planWasDone: true, wasCancelled: false))
        loop.lastBatchSaidDone = true
        #expect(loop.continuationMessage().contains("in the cart"))
        // The owner's own tasks end on "done" as before.
        let ownersTask = ActionTaskLoop(goal: "open safari", ownerTranscript: "open safari")
        #expect(!ownersTask.needsObserveTurn(planWasDone: true, wasCancelled: false))
        #expect(ownersTask.stepLimit == 40)
    }

    @Test func runningOutOfStepsIsNotReportedAsDone() {
        let records = [
            ActionStepRecord(number: 1, step: .openURL(swiggy), tier: .free, tierReason: nil, outcome: .done(detail: nil)),
            ActionStepRecord(number: 2, step: .type(elementID: 9, text: "pepperoni", pressesReturn: false), tier: .free, tierReason: nil, outcome: .done(detail: nil))
        ]
        let report = ActionTaskReport.summary(records: records, ending: .outOfSteps)
        #expect(report.hasPrefix("Not finished"))
        #expect(!report.contains("Done on screen"))
        #expect(!ActionTaskReport.isFinished(.outOfSteps))
        #expect(!ActionTaskReport.isFinished(.cancelled))
        #expect(ActionTaskReport.isFinished(.done))
    }

    @Test func thePromptSaysWhenATaskIsReallyDone() {
        let prompt = ActionsPromptSection.text(leavesSafariAlone: false)
        #expect(prompt.contains("the item in the cart"))
        #expect(prompt.contains("never open the same page again"))
    }
}
