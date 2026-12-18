//
//  SyntheticInputLedger.swift
//  ClickyCore
//
//  When Clicky last made a pointer or key event, and where the pointer events went. Every event Clicky makes comes
//  through `SyntheticEvents`, which notes it here as it is made, so the physical-input monitor (ActionCancelLogic) can
//  tell Clicky's own clicks, scrolls and warps, and the untagged echoes macOS sends for them, from the owner's hand,
//  even for events posted straight to a process that the monitor never sees tagged (5 Dec: "Stopped (you moved the
//  mouse)" with nobody at the Mac).
//
//  Thread-safe: events are made on the main actor and in background tasks.
//

import CoreGraphics
import Foundation

public final class SyntheticInputLedger: @unchecked Sendable {
    public static let shared = SyntheticInputLedger()

    public struct PointerPost: Equatable, Sendable {
        /// systemUptime when the event was made.
        public var uptime: TimeInterval
        /// Where it goes, in global CG coordinates (nil for a scroll, which doesn't move the pointer).
        public var location: CGPoint?
    }

    private let lock = NSLock()
    private var lastPointer: PointerPost?
    private var lastKeyUptime: TimeInterval?
    /// For tests: a clock other than the process uptime.
    private let clock: @Sendable () -> TimeInterval

    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    public func notePointer(location: CGPoint?) {
        let now = clock()
        lock.lock(); defer { lock.unlock() }
        lastPointer = PointerPost(uptime: now, location: location ?? lastPointer?.location)
    }

    public func noteKey() {
        let now = clock()
        lock.lock(); defer { lock.unlock() }
        lastKeyUptime = now
    }

    public var latestPointerPost: PointerPost? {
        lock.lock(); defer { lock.unlock() }
        return lastPointer
    }

    public var latestKeyUptime: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return lastKeyUptime
    }

    /// Notes an event Clicky just made, by its type.
    public func note(_ event: CGEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            notePointer(location: event.location)
        case .scrollWheel:
            notePointer(location: nil)
        case .keyDown, .keyUp, .flagsChanged:
            noteKey()
        default:
            break
        }
    }
}
