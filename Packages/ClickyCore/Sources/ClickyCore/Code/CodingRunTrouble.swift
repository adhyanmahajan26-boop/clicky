//
//  CodingRunTrouble.swift
//  ClickyCore
//
//  Why a coding run in a terminal stopped, in words, and whether trying again could help. Two runs failed with no word on 23 Nov and
//  3 Dec: the Valyonics build ended mid-download with nothing said, and a read-only search sat behind Claude Code's one-time
//  "Autocompact now defaults to 400k tokens" picker until the owner stopped it. Now a one-time notice over the agent's screen is
//  closed (Esc, which keeps every setting as it was), an ending is read for its error line, and a run that died of something passing
//  (a network drop, an overloaded API, a crash) is started again on the same chat, up to `maximumRetries` times, saying so each time.
//  Pure: the app reads the screen and the exit code and hands them here.
//

import Foundation

public enum CodingRunTrouble {
    public static let maximumRetries = 2
    /// Seconds before each retry.
    public static let retryWaits: [Double] = [10, 45]

    // MARK: One-time notices over the agent's screen

    /// A harness's own one-time announcement or picker that waits for a key, with nothing to decide for the run: the agent's
    /// screen is stuck behind it. Esc closes each of these without changing a setting.
    public static func isDismissibleNotice(_ screen: String) -> Bool {
        let tail = screen.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
        let notices = [
            #"(?i)autocompact now defaults"#,
            #"(?i)what's new in claude code"#,
            #"(?i)new in this version"#,
            #"(?i)release notes"#,
            #"(?i)now available:? .{0,60}\n(?s).*esc to (close|dismiss|skip)"#,
            #"(?i)update (available|complete)"#,
            #"(?i)try the new model"#,
            #"(?i)introducing "#,
        ]
        let closes = tail.range(of: #"(?i)esc to (close|dismiss|skip|continue)|press esc|\(esc\)"#, options: .regularExpression) != nil
        return closes && notices.contains { tail.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: Reading an ending

    public enum Kind: Equatable, Sendable {
        /// Worth another go on the same chat: the network, an overloaded or erroring API, a crash.
        case passing
        /// Needs the owner: signed out, out of credits, a model the plan can't use.
        case needsOwner
        /// Nothing on the screen says why.
        case unknown
    }

    public struct Reading: Equatable, Sendable {
        public var kind: Kind
        /// The line that says what went wrong, as the agent printed it, or nil.
        public var errorLine: String?
    }

    static let passingPatterns = [
        #"(?i)api error:? ?(5\d\d|429|overloaded)"#, #"(?i)\boverloaded\b"#, #"(?i)rate.?limit"#, #"(?i)internal server error"#,
        #"(?i)connection (error|reset|refused|closed)"#, #"(?i)\bECONNRESET\b|\bETIMEDOUT\b|\bEAI_AGAIN\b|\bENOTFOUND\b|socket hang up"#,
        #"(?i)fetch failed|network error|request timed out|timed out waiting"#, #"(?i)stream (error|ended unexpectedly)|unexpected end of"#,
        #"(?i)segmentation fault|panic:|fatal error|uncaught exception|killed: 9|out of memory"#,
    ]

    static let needsOwnerPatterns = [
        #"(?i)not (logged|signed) in|please (log|sign) in|run .{0,20}(login|auth)|invalid api key|authentication (failed|error)|oauth token has expired"#,
        #"(?i)usage limit|out of credits|quota exceeded|credit balance|billing|free limit|limit reached"#,
        #"(?i)model .{0,40}(not (found|supported|available))|is not supported when using"#,
        #"(?i)permission denied \(publickey\)"#,
    ]

    /// What the end of the agent's screen says about why it stopped. `exitCode` nil: still running.
    public static func read(screen: String, exitCode: Int32?) -> Reading {
        let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "│┃╹▀╭╮╰╯─⎿⏺✗✘ ").union(.whitespaces)) }
            .filter { !$0.isEmpty }.suffix(40)
        let reversed = Array(lines.reversed())
        if let line = reversed.first(where: { line in needsOwnerPatterns.contains { line.range(of: $0, options: .regularExpression) != nil } }) {
            return Reading(kind: .needsOwner, errorLine: String(line.prefix(240)))
        }
        if let line = reversed.first(where: { line in passingPatterns.contains { line.range(of: $0, options: .regularExpression) != nil } }) {
            return Reading(kind: .passing, errorLine: String(line.prefix(240)))
        }
        let anyError = reversed.first { $0.range(of: #"(?i)\b(error|failed|exception|traceback|cannot|can't|couldn't|denied)\b"#, options: .regularExpression) != nil }
        // A crash with nothing printed (a non-zero exit, a signal) is worth one more go.
        if let exitCode, exitCode != 0 { return Reading(kind: .passing, errorLine: anyError.map { String($0.prefix(240)) } ?? "it exited with code \(exitCode)") }
        return Reading(kind: .unknown, errorLine: anyError.map { String($0.prefix(240)) })
    }

    /// Whether to start the run again on its chat: something passing, retries left, and not stopped by the owner.
    public static func shouldRetry(_ reading: Reading, retriesSoFar: Int, stoppedByOwner: Bool) -> Bool {
        !stoppedByOwner && reading.kind == .passing && retriesSoFar < maximumRetries
    }

    public static func retryWait(after retriesSoFar: Int) -> Double { retryWaits[min(retriesSoFar, retryWaits.count - 1)] }

    /// What the agent is told when its run starts again.
    public static func retryPrompt(errorLine: String?) -> String {
        "Your last turn on this task stopped" + (errorLine.map { " with: \($0)" } ?? " before you finished") +
            ". Carry on from where you got to: check what's already done in the folder first, and don't start over or redo finished steps."
    }

    /// The chat's line when a run is started again.
    public static func retryNote(title: String, errorLine: String?, attempt: Int) -> String {
        "**\(title)** stopped" + (errorLine.map { ": `\(cleanForChat($0))`" } ?? " before it finished") +
            ". Trying again on the same chat (\(attempt) of \(maximumRetries))."
    }

    /// The chat's line when a run ends badly for good: always the reason, never a bare "failed".
    public static func failureNote(title: String, reading: Reading, retries: Int) -> String {
        let why = reading.errorLine.map { "It stopped with: `\(cleanForChat($0))`." } ?? "Its screen didn't say why."
        let tried = retries > 0 ? " Vello tried it again \(retries) time\(retries == 1 ? "" : "s")." : ""
        let next: String
        switch reading.kind {
        case .needsOwner: next = " This needs you: open \"Watch\" on its card to fix it in the terminal, then write @code to carry on."
        case .passing: next = " The work so far is in its folder; write @code to carry on."
        case .unknown: next = " Open \"Watch\" on its card to see its screen; write @code to carry on."
        }
        return "**\(title)** didn't finish. " + why + tried + next
    }

    static func cleanForChat(_ text: String) -> String {
        text.replacingOccurrences(of: "`", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
