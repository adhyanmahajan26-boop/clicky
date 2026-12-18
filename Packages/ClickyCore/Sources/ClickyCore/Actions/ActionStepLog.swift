//
//  ActionStepLog.swift
//  ClickyCore
//
//  One line per Pointer Assistant step, and one per task ending, for theo.log and
//  ~/Library/Logs/Clicky/pointer-steps.jsonl (5 Dec: runs stopped after a step or two and nothing said which step, how
//  long it took, or why the task ended). Pure: the app writes the lines.
//

import Foundation

public enum ActionStepLog {
    public struct StepEntry: Equatable, Sendable, Codable {
        public var at: String
        public var task: String
        public var number: Int
        public var verb: String
        public var step: String
        public var tier: String?
        public var outcome: String
        public var detail: String?
        public var milliseconds: Int
        public var stepsUsed: Int
        public var stepLimit: Int
        public var workedSeconds: Int
        public var timeLimitSeconds: Int
        public var target: String?
    }

    public struct EndEntry: Equatable, Sendable, Codable {
        public var at: String
        public var task: String
        public var ended: String
        public var why: String
        public var stepsUsed: Int
        public var stepLimit: Int
        public var observeTurns: Int
        public var workedSeconds: Int
    }

    /// "done" / "failed" / "refused" / "skipped" / "cancelled" / "declined", and the reason or detail.
    public static func outcomeParts(_ outcome: ActionStepOutcome) -> (String, String?) {
        switch outcome {
        case .done(let detail): return ("done", detail)
        case .failed(let reason): return ("failed", reason)
        case .refused(let reason): return ("refused", reason)
        case .skipped(let reason): return ("skipped", reason)
        case .cancelled: return ("cancelled", nil)
        case .declined: return ("declined", nil)
        }
    }

    public static func stepEntry(taskID: String, record: ActionStepRecord, loop: ActionTaskLoop, milliseconds: Int, target: String?, now: Date) -> StepEntry {
        let (outcome, detail) = outcomeParts(record.outcome)
        return StepEntry(at: timestamp(now), task: taskID, number: record.number, verb: record.step.verb, step: record.step.shortDescription,
                         tier: record.tier?.rawValue, outcome: outcome, detail: detail, milliseconds: milliseconds,
                         stepsUsed: loop.executedStepCount, stepLimit: loop.stepLimit, workedSeconds: Int(loop.workedSeconds(now: now).rounded()),
                         timeLimitSeconds: Int(loop.timeLimit.rounded()), target: target)
    }

    public static func endEntry(taskID: String, ended: String, why: String, loop: ActionTaskLoop, now: Date) -> EndEntry {
        EndEntry(at: timestamp(now), task: taskID, ended: ended, why: why, stepsUsed: loop.executedStepCount, stepLimit: loop.stepLimit,
                 observeTurns: loop.observeTurnCount, workedSeconds: Int(loop.workedSeconds(now: now).rounded()))
    }

    /// "step 3 click “Add” — done (pressed) 412 ms · 3/40 steps · 48/300 s".
    public static func line(_ entry: StepEntry) -> String {
        "step \(entry.number) \(entry.step)" + (entry.target.map { " [\($0)]" } ?? "") + " — \(entry.outcome)" + (entry.detail.map { " (\($0))" } ?? "")
            + (entry.tier.map { " tier \($0)" } ?? "") + " \(entry.milliseconds) ms · \(entry.stepsUsed)/\(entry.stepLimit) steps · \(entry.workedSeconds)/\(entry.timeLimitSeconds) s"
    }

    /// "ended failed: Couldn't capture display 1 … · 7/40 steps, 3 looks, 95 s".
    public static func line(_ entry: EndEntry) -> String {
        "ended \(entry.ended): \(entry.why) · \(entry.stepsUsed)/\(entry.stepLimit) steps, \(entry.observeTurns) looks, \(entry.workedSeconds) s"
    }

    public static func jsonLine<T: Encodable>(_ entry: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(entry) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
