//
//  ActionCancelLogic.swift
//  ClickyCore
//
//  P7: while Clicky executes steps (and during a countdown), ANY physical
//  input from the owner cancels the task at once — a key, a click, a
//  scroll, a modifier press (push-to-talk too), or a real mouse move.
//  Clicky's own events carry SyntheticEventTag in eventSourceUserData and
//  never cancel. Pure: the app feeds every NSEvent from its global and local
//  monitors in, with uptime timestamps.
//
//  Allowances, all only for mouse *moves* (5 Dec: runs kept ending with
//  "Stopped (you moved the mouse)" while nobody touched the Mac):
//   - a threshold: the pointer must end up more than `ownerMouseTolerance`
//     (40 pt) away from where it was when the run was armed, or from where
//     Clicky last put it, over at least `minimumMoveEventsToCancel` real
//     move events. It used to add up every delta since arming and stop at
//     3 pt, so the echo of Clicky's own warp (a mouse-moved event macOS
//     emits untagged, carrying the whole warp as its delta) or minutes of
//     sensor noise ended the run. Where the pointer is, not how far its
//     deltas add up, is what tells the owner's hand apart;
//   - the cursor jump of Clicky's own click: an untagged move within
//     `syntheticPointerGraceSeconds` (0.5 s) of a pointer event Clicky
//     posted is ignored, and where it lands becomes the new resting place
//     (WindowServer emits one for the warp). Every event Clicky makes goes
//     through `SyntheticEvents`, which notes it in `SyntheticInputLedger`,
//     so posts to a process (no tag seen here) are covered too. A modifier
//     change within the same grace of a key Clicky pressed is its own
//     shortcut's echo. Keys and clicks are never excused.
//   - after the owner's click on the confirm card: moves until the given
//     uptime are ignored (`arm(excusingMouseMovesUntilUptime:)`), since the
//     hand is still on the mouse; it used to cancel the very step he had
//     just said yes to ("confirmed by click", then "you moved the mouse").
//  While disarmed (idle, waiting for Claude, waiting for the owner's yes)
//  nothing cancels: the owner's click on the confirm card is his answer.
//

import CoreGraphics
import Foundation

public struct PhysicalInputEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case mouseMoved(deltaX: CGFloat, deltaY: CGFloat)
        case mouseDown
        case mouseDragged
        case scrollWheel
        case keyDown(keyCode: UInt16)
        case flagsChanged
    }

    public var kind: Kind
    public var eventSourceUserData: Int64
    /// Seconds (systemUptime, NSEvent.timestamp's clock).
    public var timestamp: TimeInterval
    /// Where the pointer is after the event, in global Core Graphics coordinates (top-left origin), when known.
    public var location: CGPoint?

    public init(kind: Kind, eventSourceUserData: Int64 = 0, timestamp: TimeInterval, location: CGPoint? = nil) {
        self.kind = kind
        self.eventSourceUserData = eventSourceUserData
        self.timestamp = timestamp
        self.location = location
    }
}

public enum ActionCancelDecision: Equatable, Sendable {
    case ignore
    case cancel(reason: String)
}

public struct ActionCancelLogic: Equatable, Sendable {
    /// How far the owner's pointer must end up from where it rested before a move counts (Pointer Assistant's own runs).
    public static let ownerMouseTolerance: CGFloat = 40
    /// Kept for callers that still name it: the default tolerance.
    public static let mouseJitterTolerance: CGFloat = ownerMouseTolerance
    /// While Vello works on a call the owner's hand often rests on the trackpad: a brush of it moved the pointer a few
    /// points and stopped the work ("you moved the mouse" ended seven tasks on the Air). Only a real move counts then.
    public static let handsFreeMouseTolerance: CGFloat = 80
    /// Real moves it takes: a single event is a jump (a warp's echo), a hand makes a stream of them.
    public static let minimumMoveEventsToCancel = 3
    public static let syntheticPointerGraceSeconds: TimeInterval = 0.5

    public private(set) var isArmed = false
    /// Distance from the resting place (by location), or the deltas added up when events carry no location.
    public private(set) var accumulatedMouseDistance: CGFloat = 0
    /// Untagged, unexcused move events since arming.
    public private(set) var realMoveEventCount = 0
    /// How far the mouse may move before it counts as the owner taking over.
    public private(set) var mouseTolerance: CGFloat = ActionCancelLogic.ownerMouseTolerance
    /// Where the pointer rests: where it was when armed, or where Clicky last put it.
    public private(set) var restingLocation: CGPoint?
    private var lastSyntheticPointerEventTime: TimeInterval?
    private var lastSyntheticKeyEventTime: TimeInterval?
    /// Mouse moves before this uptime don't cancel (right after a click on the confirm card).
    private var mouseMovesExcusedUntilUptime: TimeInterval?
    /// Once cancelled, stays cancelled until re-armed (one cancel per run).
    public private(set) var hasCancelled = false
    /// What decided the last cancel ("moved 52 pt over 6 events"), for the log.
    public private(set) var lastCancelDetail: String?

    public init() {}

    /// `pointerLocation`: where the pointer is right now (global CG), the resting place moves are measured from.
    public mutating func arm(excusingMouseMovesUntilUptime: TimeInterval? = nil, mouseTolerance: CGFloat = ActionCancelLogic.ownerMouseTolerance,
                             pointerLocation: CGPoint? = nil) {
        isArmed = true
        self.mouseTolerance = mouseTolerance
        accumulatedMouseDistance = 0
        realMoveEventCount = 0
        restingLocation = pointerLocation
        hasCancelled = false
        lastCancelDetail = nil
        mouseMovesExcusedUntilUptime = excusingMouseMovesUntilUptime
    }

    public mutating func disarm() {
        isArmed = false
        accumulatedMouseDistance = 0
        realMoveEventCount = 0
    }

    /// Clicky just posted a pointer event (its cursor may warp to `location`).
    public mutating func noteSyntheticPointerEvent(at timestamp: TimeInterval, location: CGPoint? = nil) {
        if lastSyntheticPointerEventTime.map({ timestamp > $0 }) ?? true { lastSyntheticPointerEventTime = timestamp }
        if let location { restAt(location) }
    }

    /// Clicky just pressed a key (its modifiers echo as flag changes).
    public mutating func noteSyntheticKeyEvent(at timestamp: TimeInterval) {
        if lastSyntheticKeyEventTime.map({ timestamp > $0 }) ?? true { lastSyntheticKeyEventTime = timestamp }
    }

    private mutating func restAt(_ location: CGPoint) {
        restingLocation = location
        accumulatedMouseDistance = 0
        realMoveEventCount = 0
    }

    private func isWithinGrace(of syntheticTime: TimeInterval?, _ timestamp: TimeInterval) -> Bool {
        guard let syntheticTime else { return false }
        return timestamp >= syntheticTime - 0.05 && timestamp - syntheticTime <= Self.syntheticPointerGraceSeconds
    }

    public mutating func handle(_ event: PhysicalInputEvent) -> ActionCancelDecision {
        guard isArmed, !hasCancelled else { return .ignore }
        if SyntheticEventTag.isTagged(userData: event.eventSourceUserData) {
            switch event.kind {
            case .mouseMoved, .mouseDown, .mouseDragged, .scrollWheel:
                noteSyntheticPointerEvent(at: event.timestamp, location: event.location)
            case .keyDown, .flagsChanged:
                noteSyntheticKeyEvent(at: event.timestamp)
            }
            return .ignore
        }
        let reason: String
        switch event.kind {
        case .mouseMoved(let deltaX, let deltaY):
            if isWithinGrace(of: lastSyntheticPointerEventTime, event.timestamp) {
                // The echo of Clicky's own warp: where it lands is where the pointer rests now.
                if let location = event.location { restAt(location) }
                return .ignore
            }
            if let mouseMovesExcusedUntilUptime, event.timestamp < mouseMovesExcusedUntilUptime {
                if let location = event.location { restAt(location) }
                return .ignore
            }
            realMoveEventCount += 1
            if let location = event.location {
                guard let restingLocation else {
                    restAt(location)
                    return .ignore
                }
                accumulatedMouseDistance = hypot(location.x - restingLocation.x, location.y - restingLocation.y)
            } else {
                accumulatedMouseDistance += hypot(deltaX, deltaY)
            }
            guard accumulatedMouseDistance > mouseTolerance, realMoveEventCount >= Self.minimumMoveEventsToCancel else { return .ignore }
            lastCancelDetail = "moved \(Int(accumulatedMouseDistance.rounded())) pt over \(realMoveEventCount) events (limit \(Int(mouseTolerance)) pt)"
            reason = "you moved the mouse"
        case .flagsChanged:
            if isWithinGrace(of: lastSyntheticKeyEventTime, event.timestamp) { return .ignore }
            reason = "you pressed a modifier key"
        case .mouseDown: reason = "you clicked"
        case .mouseDragged: reason = "you dragged the mouse"
        case .scrollWheel: reason = "you scrolled"
        case .keyDown(let keyCode): reason = keyCode == 53 ? "you pressed Escape" : "you pressed a key"
        }
        if lastCancelDetail == nil { lastCancelDetail = reason }
        hasCancelled = true
        return .cancel(reason: reason)
    }
}
