//
//  CaptureRecovery.swift
//  ClickyCore
//
//  How a screen capture recovers instead of ending the job (5 Dec: "Display 1 isn't available to ScreenCaptureKit"
//  and "Swift.CancellationError error 1" killed Pointer Assistant's runs after a step or two):
//   1. Screen Recording permission is checked first, so a missing permission is said plainly, with where to turn it on,
//      instead of surfacing as a display that "isn't available".
//   2. Each attempt re-resolves the display: by its id in a fresh display list, else by the same bounds (an id that
//      changed after sleep, a reconnect or a resolution switch), else the main display when the main one was wanted.
//   3. A failed attempt (the display missing from ScreenCaptureKit's list, a capture error, or a CancellationError that
//      ScreenCaptureKit threw while nobody cancelled the turn) is retried with a fresh shareable-content list, after a
//      short wait.
//   4. After the last ScreenCaptureKit attempt, the old CGDisplayCreateImage path is tried once.
//  Pure: the app does the capturing.
//

import CoreGraphics
import Foundation

public enum CaptureRecovery {
    /// ScreenCaptureKit attempts before the CGDisplayCreateImage fallback.
    public static let maximumAttempts = 3
    /// Waits before the second and third attempts.
    public static let retryDelaysNanoseconds: [UInt64] = [150_000_000, 450_000_000]

    public static func delayBeforeAttempt(_ attempt: Int) -> UInt64 {
        guard attempt >= 1 else { return 0 }
        return retryDelaysNanoseconds[min(attempt - 1, retryDelaysNanoseconds.count - 1)]
    }

    /// What the owner (and whoever ordered the job) hears when Screen Recording is off.
    public static let permissionMissingMessage =
        "Vello can't see the screen: Screen Recording permission is off. Turn on Vello in System Settings › Privacy & Security › Screen & System Audio Recording, then try again."

    /// A display the capture wants, found again in the displays connected now: the same id, else the same bounds,
    /// else (when the main display was wanted) whichever display is main now. Nil when it's gone.
    public static func resolve(wanted: DisplayInfo, in current: [DisplayInfo]) -> DisplayInfo? {
        if let sameID = current.first(where: { $0.displayID == wanted.displayID }) { return sameID }
        if let sameBounds = current.first(where: { $0.boundsCG == wanted.boundsCG }) { return sameBounds }
        if wanted.isMain, let main = current.first(where: \.isMain) { return main }
        return nil
    }

    /// The id ScreenCaptureKit lists for a display: the same id, else the one whose CG bounds match.
    public static func screenCaptureKitDisplayID(for display: DisplayInfo, listed: [(displayID: CGDirectDisplayID, boundsCG: CGRect)]) -> CGDirectDisplayID? {
        if listed.contains(where: { $0.displayID == display.displayID }) { return display.displayID }
        return listed.first(where: { $0.boundsCG == display.boundsCG })?.displayID
    }

    /// Whether a failed attempt is worth another one. `turnWasCancelled`: the caller's own task was cancelled (a newer
    /// question, a stop): then nothing is retried.
    public static func shouldRetry(after error: Error, attempt: Int, turnWasCancelled: Bool) -> Bool {
        if turnWasCancelled { return false }
        if attempt + 1 >= maximumAttempts { return false }
        if error is CapturePermissionError { return false }
        return true
    }

    /// One line for the log and, when every attempt failed, the error the turn reports.
    public static func failureMessage(displayID: CGDirectDisplayID, attempts: Int, lastError: Error?, fallbackTried: Bool) -> String {
        let last = lastError.map { describe($0) } ?? "no image"
        return "Couldn't capture display \(displayID) after \(attempts) ScreenCaptureKit attempt\(attempts == 1 ? "" : "s")" +
            (fallbackTried ? " and the CGDisplayCreateImage fallback" : "") + " (last error: \(last))."
    }

    /// An error in words, with CancellationError named plainly instead of "Swift.CancellationError error 1".
    public static func describe(_ error: Error) -> String {
        if error is CancellationError { return "the capture was cancelled" }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// Screen Recording permission is off: the one capture error that isn't retried.
public struct CapturePermissionError: LocalizedError, Equatable, Sendable {
    public init() {}
    public var errorDescription: String? { CaptureRecovery.permissionMissingMessage }
}
