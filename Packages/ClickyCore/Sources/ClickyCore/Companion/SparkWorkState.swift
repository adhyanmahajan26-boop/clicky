//
//  SparkWorkState.swift
//  ClickyCore
//
//  What the spark under the pointer shows while work goes on. Since every voice
//  entry became a Vello call (PR #90), the old Pointer Assistant turn that set
//  `voiceState` no longer runs, so the spark has to read the work itself: an
//  action task's steps (Pointer Assistant's, Vello's call steps, text-chat
//  orders), the call's brain thinking or looking at the screen, and the
//  helper workers. Pure: the app feeds plain values in.
//
//  It spins while something is being thought about or done for the owner,
//  never while a step waits for the owner's yes (that is the owner's turn),
//  and never while the answer is being spoken (as voiceState `.responding`).
//

import CoreGraphics
import Foundation

/// Where Pointer Assistant's own voice turn is (the app's `CompanionVoiceState`).
public enum SparkVoicePhase: String, Sendable, Equatable, CaseIterable {
    case idle, listening, processing, responding
}

/// Where the running action task is (the app's `ActionTaskController.Phase`, or none).
public enum SparkActionTaskPhase: String, Sendable, Equatable, CaseIterable {
    /// No task.
    case none
    /// A step is being performed.
    case executing
    /// A step's short countdown before it acts.
    case countdown
    /// A step waits for the owner's spoken or clicked yes.
    case awaitingConfirmation
    /// The batch ran and the brain is planning the next one.
    case waitingForModel
}

/// What a call with Vello is doing, as far as the spark cares.
public struct SparkCallWork: Sendable, Equatable {
    public var isCallLive: Bool
    /// The call's brain is writing a reply.
    public var isBrainThinking: Bool
    /// A screen turn is in flight: the screen is being captured for Vello to look at.
    public var isLookingAtScreen: Bool
    /// Vello's answer is being spoken.
    public var isSpeaking: Bool
    /// The owner muted the call.
    public var isMuted: Bool

    public init(isCallLive: Bool = false, isBrainThinking: Bool = false, isLookingAtScreen: Bool = false,
                isSpeaking: Bool = false, isMuted: Bool = false) {
        self.isCallLive = isCallLive
        self.isBrainThinking = isBrainThinking
        self.isLookingAtScreen = isLookingAtScreen
        self.isSpeaking = isSpeaking
        self.isMuted = isMuted
    }

    public static let noCall = SparkCallWork()
}

public struct SparkWorkInputs: Sendable, Equatable {
    public var voicePhase: SparkVoicePhase
    public var actionTaskPhase: SparkActionTaskPhase
    public var call: SparkCallWork
    /// Any other activity source (helper workers' coordinator, research, the debug simulation) says it is thinking.
    public var otherSourcesThinking: Bool
    /// Helper workers still working (they orbit; they don't spin the spark by themselves).
    public var workingWorkerCount: Int

    public init(voicePhase: SparkVoicePhase = .idle, actionTaskPhase: SparkActionTaskPhase = .none, call: SparkCallWork = .noCall,
                otherSourcesThinking: Bool = false, workingWorkerCount: Int = 0) {
        self.voicePhase = voicePhase
        self.actionTaskPhase = actionTaskPhase
        self.call = call
        self.otherSourcesThinking = otherSourcesThinking
        self.workingWorkerCount = workingWorkerCount
    }
}

public enum SparkWorkState {
    /// What the spark shows.
    public struct Look: Sendable, Equatable {
        public var spins: Bool
        public var showsOrbitingWorkers: Bool
    }

    public static func look(for inputs: SparkWorkInputs) -> Look {
        Look(spins: spins(inputs), showsOrbitingWorkers: inputs.workingWorkerCount > 0)
    }

    public static func spins(_ inputs: SparkWorkInputs) -> Bool {
        inputs.voicePhase == .processing
            || actionTaskSpins(inputs.actionTaskPhase)
            || callSpins(inputs.call)
            || inputs.otherSourcesThinking
    }

    /// An action task spins the spark while it is working or planning, never while a step waits for the owner's yes.
    public static func actionTaskSpins(_ phase: SparkActionTaskPhase) -> Bool {
        switch phase {
        case .executing, .countdown, .waitingForModel: return true
        case .none, .awaitingConfirmation: return false
        }
    }

    /// A call spins the spark while Vello thinks or looks at the screen, and stops when the answer is spoken, the call is
    /// muted or it ended (as Pointer Assistant's `.responding` never spun).
    public static func callSpins(_ call: SparkCallWork) -> Bool {
        guard call.isCallLive, !call.isMuted, !call.isSpeaking else { return false }
        return call.isBrainThinking || call.isLookingAtScreen
    }
}

/// When a spark flight's target (`detectedElementScreenLocation`) must be let go. While it is set the riding spark is
/// hidden on every screen, so a flight that never lands must never leave it behind.
public enum SparkFlightClearing {
    public enum Event: String, Sendable, Equatable, CaseIterable {
        /// A flight was asked for and a screen with the overlay took it.
        case flightStarted
        /// The spark flew home and landed (the overlay clears it itself).
        case flightLanded
        /// The overlay ignored the flight (the hello greeting is up).
        case flightIgnoredDuringGreeting
        /// No screen with an overlay holds the target (a VM screen, a screen that went away, the overlay hidden).
        case noScreenTookTarget
        /// The same target again: no change is seen, so nothing would fly.
        case sameTargetRepeated
        /// A call started.
        case callStarted
        /// A call ended.
        case callEnded
        /// An action task (Pointer Assistant's, Vello's call steps, an order) ended in any way.
        case actionTaskEnded
        /// The watchdog ran out: longer than any flight, hold and flight home take.
        case flightWatchdogExpired
    }

    /// True when the target must be cleared for this event.
    public static func mustClear(after event: Event) -> Bool {
        switch event {
        case .flightStarted: return false
        case .flightLanded, .flightIgnoredDuringGreeting, .noScreenTookTarget, .sameTargetRepeated,
             .callStarted, .callEnded, .actionTaskEnded, .flightWatchdogExpired:
            return true
        }
    }

    /// The longest a flight there, its hold and the flight home can take (each flight is at most 1.3 s), plus a margin.
    public static func watchdogSeconds(pointHoldSeconds: Double) -> Double {
        1.3 + pointHoldSeconds + 1.3 + 1.0
    }

    /// The screen frame (any coordinate space, as long as both agree) that holds a point, or nil when none does.
    public static func screenFrame(holding point: CGPoint, among screenFrames: [CGRect]) -> CGRect? {
        screenFrames.first { $0.contains(point) }
    }
}
