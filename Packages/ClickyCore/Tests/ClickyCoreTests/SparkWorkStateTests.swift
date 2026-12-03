import CoreGraphics
import Testing
@testable import ClickyCore

@Test func sparkBreathesWhenNothingIsGoingOn() {
    let look = SparkWorkState.look(for: SparkWorkInputs())
    #expect(look.spins == false)
    #expect(look.showsOrbitingWorkers == false)
}

@Test func sparkSpinsWhilePointerAssistantProcessesButNotWhileItSpeaksOrListens() {
    #expect(SparkWorkState.spins(SparkWorkInputs(voicePhase: .processing)))
    #expect(!SparkWorkState.spins(SparkWorkInputs(voicePhase: .responding)))
    #expect(!SparkWorkState.spins(SparkWorkInputs(voicePhase: .listening)))
    #expect(!SparkWorkState.spins(SparkWorkInputs(voicePhase: .idle)))
}

@Test func sparkSpinsWhileAnActionTaskWorksOrPlans() {
    for phase in [SparkActionTaskPhase.executing, .countdown, .waitingForModel] {
        #expect(SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: phase)), "phase \(phase.rawValue)")
    }
}

@Test func sparkNeverSpinsWhileAStepWaitsForTheOwnersYes() {
    #expect(!SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: .awaitingConfirmation)))
    #expect(!SparkWorkState.actionTaskSpins(.awaitingConfirmation))
    // Even with a call live and quiet around it.
    let quietCall = SparkCallWork(isCallLive: true)
    #expect(!SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: .awaitingConfirmation, call: quietCall)))
}

@Test func anyTaskEndingReturnsTheSparkToIdle() {
    for phase in SparkActionTaskPhase.allCases where phase != .none {
        #expect(SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: phase)) == SparkWorkState.actionTaskSpins(phase))
        // The task ended: the phase is none and nothing else is going on.
        #expect(!SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: .none)))
    }
}

@Test func sparkSpinsWhileTheCallThinksOrLooks() {
    #expect(SparkWorkState.spins(SparkWorkInputs(call: SparkCallWork(isCallLive: true, isBrainThinking: true))))
    #expect(SparkWorkState.spins(SparkWorkInputs(call: SparkCallWork(isCallLive: true, isLookingAtScreen: true))))
    #expect(!SparkWorkState.spins(SparkWorkInputs(call: SparkCallWork(isCallLive: true))))
}

@Test func callStopsSpinningWhenItSpeaksIsMutedOrEnds() {
    let thinkingAndLooking = SparkCallWork(isCallLive: true, isBrainThinking: true, isLookingAtScreen: true)
    var speaking = thinkingAndLooking
    speaking.isSpeaking = true
    #expect(!SparkWorkState.callSpins(speaking))
    var muted = thinkingAndLooking
    muted.isMuted = true
    #expect(!SparkWorkState.callSpins(muted))
    var ended = thinkingAndLooking
    ended.isCallLive = false
    #expect(!SparkWorkState.callSpins(ended))
    #expect(!SparkWorkState.callSpins(.noCall))
}

@Test func callStepsKeepSpinningWhileVelloTalksThroughALongJob() {
    let speakingCall = SparkCallWork(isCallLive: true, isSpeaking: true)
    #expect(SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: .executing, call: speakingCall)))
    #expect(!SparkWorkState.spins(SparkWorkInputs(actionTaskPhase: .awaitingConfirmation, call: speakingCall)))
}

@Test func otherSourcesStillSpinAndWorkersOnlyOrbit() {
    #expect(SparkWorkState.spins(SparkWorkInputs(otherSourcesThinking: true)))
    let workersOnly = SparkWorkState.look(for: SparkWorkInputs(workingWorkerCount: 2))
    #expect(workersOnly.spins == false)
    #expect(workersOnly.showsOrbitingWorkers)
}

@Test func flightTargetIsLetGoForEveryEventButAStartedFlight() {
    for event in SparkFlightClearing.Event.allCases {
        #expect(SparkFlightClearing.mustClear(after: event) == (event != .flightStarted), "event \(event.rawValue)")
    }
}

@Test func flightWatchdogOutlastsTheLongestFlight() {
    let seconds = SparkFlightClearing.watchdogSeconds(pointHoldSeconds: 3.5)
    #expect(seconds > 1.3 + 3.5 + 1.3)
    #expect(seconds < 10)
}

@Test func targetOnAScreenWithNoOverlayIsFoundByNoScreen() {
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let side = CGRect(x: 1920, y: 0, width: 1440, height: 900)
    #expect(SparkFlightClearing.screenFrame(holding: CGPoint(x: 2000, y: 100), among: [main, side]) == side)
    // A VM screen far to the right isn't an owner screen, so nothing takes it.
    #expect(SparkFlightClearing.screenFrame(holding: CGPoint(x: 5000, y: 100), among: [main, side]) == nil)
    #expect(SparkFlightClearing.screenFrame(holding: CGPoint(x: 10, y: 10), among: []) == nil)
}
