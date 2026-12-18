//
//  ActionInputMonitor.swift
//  leanring-buddy
//
//  P7: while an action batch runs (and during its countdowns), any physical
//  input from the owner cancels the task. Global + local NSEvent monitors
//  feed ActionCancelLogic (ClickyCore), which ignores Clicky's own tagged
//  events, their untagged echoes (SyntheticInputLedger) and any move that
//  doesn't take the pointer 40 pt from where it rested. Installed only while
//  armed, so nothing is watched the rest of the time. Every cancel is logged
//  with what decided it.
//

import AppKit
import ClickyCore

@MainActor
final class ActionInputMonitor {
    /// Called once per armed run with the reason ("you moved the mouse").
    var onPhysicalInput: (String) -> Void = { _ in }
    /// What decided the last cancel ("moved 52 pt over 6 events (limit 40 pt)"), for the task's log.
    private(set) var lastCancelDetail: String?

    private var logic = ActionCancelLogic()
    private var monitors: [Any] = []

    static let watchedEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                                       .rightMouseDragged, .keyDown, .scrollWheel, .flagsChanged]

    var isArmed: Bool { logic.isArmed }

    /// `excusingMouseMovesUntilUptime`: right after the owner clicked the confirm card, moving the mouse away doesn't cancel.
    /// `mouseTolerance`: how far the mouse may move before it cancels (more while Vello works on a call).
    func arm(excusingMouseMovesUntilUptime: TimeInterval? = nil, mouseTolerance: CGFloat = ActionCancelLogic.ownerMouseTolerance) {
        logic.arm(excusingMouseMovesUntilUptime: excusingMouseMovesUntilUptime, mouseTolerance: mouseTolerance,
                  pointerLocation: CGEvent(source: nil)?.location)
        lastCancelDetail = nil
        syncedPointerUptime = SyntheticInputLedger.shared.latestPointerPost?.uptime ?? 0
        syncedKeyUptime = SyntheticInputLedger.shared.latestKeyUptime ?? 0
        guard monitors.isEmpty else { return }
        if let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.watchedEvents, handler: { [weak self] event in
            let physicalEvent = Self.physicalEvent(from: event)
            MainActor.assumeIsolated { self?.handle(physicalEvent) }
        }) {
            monitors.append(globalMonitor)
        }
        if let localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.watchedEvents, handler: { [weak self] event in
            self?.handle(Self.physicalEvent(from: event))
            return event
        }) {
            monitors.append(localMonitor)
        }
    }

    func disarm() {
        logic.disarm()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func noteSyntheticPointerEvent() {
        logic.noteSyntheticPointerEvent(at: ProcessInfo.processInfo.systemUptime)
    }

    private var syncedPointerUptime: TimeInterval = 0
    private var syncedKeyUptime: TimeInterval = 0

    /// Clicky's own events made since the last look (posted to a process, or by any other part of the app) give their
    /// echoes the same grace as the ones seen tagged here. Only the time is used: an event posted to a process doesn't
    /// move the real pointer, so its location isn't where the pointer rests.
    private func syncLedger() {
        if let pointer = SyntheticInputLedger.shared.latestPointerPost, pointer.uptime > syncedPointerUptime {
            syncedPointerUptime = pointer.uptime
            logic.noteSyntheticPointerEvent(at: pointer.uptime)
        }
        if let key = SyntheticInputLedger.shared.latestKeyUptime, key > syncedKeyUptime {
            syncedKeyUptime = key
            logic.noteSyntheticKeyEvent(at: key)
        }
    }

    private func handle(_ physicalEvent: PhysicalInputEvent?) {
        guard let physicalEvent else { return }
        syncLedger()
        if case .cancel(let reason) = logic.handle(physicalEvent) {
            lastCancelDetail = logic.lastCancelDetail
            print("🛑 Actions: physical input — \(reason) [\(logic.lastCancelDetail ?? "-")]")
            onPhysicalInput(reason)
        }
    }

    nonisolated static func physicalEvent(from event: NSEvent) -> PhysicalInputEvent? {
        let kind: PhysicalInputEvent.Kind
        switch event.type {
        case .mouseMoved: kind = .mouseMoved(deltaX: event.deltaX, deltaY: event.deltaY)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .leftMouseDragged, .rightMouseDragged: kind = .mouseDragged
        case .keyDown: kind = .keyDown(keyCode: event.keyCode)
        case .scrollWheel: kind = .scrollWheel
        case .flagsChanged: kind = .flagsChanged
        default: return nil
        }
        return PhysicalInputEvent(kind: kind, eventSourceUserData: GateEventMapping.eventSourceUserData(of: event), timestamp: event.timestamp,
                                  location: event.cgEvent?.location)
    }
}
